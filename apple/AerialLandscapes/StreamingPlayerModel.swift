//
//  StreamingPlayerModel.swift
//  AerialLandscapes
//
//  Two-player crossfade engine — three-bug rewrite.
//
//  Bug 1 fixed: layer cleanup race
//    performCrossfade() no longer has an asyncAfter cleanup.
//    finalizeLayersCallback is called inside completeFade() AFTER
//    isFrontA.toggle(), so PlayerVC always reads the correct state.
//
//  Bug 2 fixed: preloaded item destroyed on every manual skip
//    startCrossfade checks whether backPlayer already has the target
//    URL loaded (from preloadBack). If it does, we reuse it and skip
//    the replaceCurrentItem+seek sequence, giving the user instant playback.
//
//  Bug 3 fixed: caption updated too late / wrong player state
//    Caption updates at the START of crossfadeCallback (when the new
//    video begins fading in) rather than only on completeFade().
//

import AVFoundation
import SwiftUI
import os

// MARK: - Telemetry
//
// All crossfade/preview state transitions log to this subsystem so we can
// stream them from the simulator and see EXACTLY what the engine did:
//   xcrun simctl spawn booted log stream --style compact \
//     --predicate 'subsystem == "com.aeriallandscapes.crossfade"'
// Critically, this includes a playback STUCK watchdog that measures actual
// currentTime advancement on the visible front player — not just whether the
// queue-index state machine completed. A "stuck video" is precisely the case
// where completeFade() ran (index advanced) yet currentTime is frozen.
let xfadeLog = Logger(subsystem: "com.aeriallandscapes.crossfade", category: "engine")

// MARK: - StreamingPlayerModel

class StreamingPlayerModel: ObservableObject {

    // ── Two players ───────────────────────────────────────────────────────
    let playerA = AVPlayer()
    let playerB = AVPlayer()

    private(set) var isFrontA = true
    var frontPlayer: AVPlayer { isFrontA ? playerA : playerB }
    var backPlayer:  AVPlayer { isFrontA ? playerB : playerA }

    // ── Callbacks (set by PlayerViewController) ───────────────────────────
    /// Fired with the crossfade duration when a fade should start.
    var crossfadeCallback: ((TimeInterval) -> Void)?
    /// Fired when a crossfade is cancelled — VC snaps layers to a clean baseline.
    var resetLayersCallback: (() -> Void)?
    /// Fired inside completeFade() AFTER isFrontA.toggle() — VC finalises opacities.
    var finalizeLayersCallback: (() -> Void)?

    // ── Published state ───────────────────────────────────────────────────
    @Published private(set) var currentTitle = ""
    @Published private(set) var currentQueueIndex = 0   // exposed for UI tests

    // Number of times the stuck-watchdog has detected the visible front player
    // frozen (currentTime not advancing while it should be playing). Surfaced as
    // a hidden accessibility value so UI tests can assert it stays 0 — the prior
    // suite could only see the queue-index state machine, never actual playback,
    // which is why a frozen frame passed every test.
    @Published private(set) var stuckEventCount = 0
    @Published private(set) var activeSection: String? = nil

    // Tracks the last user-confirmed section (committed via Select or initial load).
    // previewSection() changes activeSection without touching committedSection;
    // cancelPreview() reverts activeSection back to committedSection.
    private(set) var committedSection: String? = nil

    // True while the user is browsing the sidebar without committing a section.
    // Suppresses auto-crossfade so preview clips don't auto-advance.
    private var isPreviewMode = false
    @Published private(set) var currentLat: Double? = nil
    @Published private(set) var currentLng: Double? = nil
    @Published var leftFlash     = false
    @Published var rightFlash    = false
    /// Horizontal offset applied to bottom-left UI (caption, minimap) when
    /// the sidebar slides in, so they don't straddle the sidebar edge.
    @Published var captionOffset: CGFloat = 0

    /// Single source of truth for the visibility of ALL bottom overlay chrome
    /// (caption, minimap, progress bar — and any component added later).
    ///
    /// CONVENTION — keep the overlay seamless: every on-screen overlay element
    /// must bind its opacity to `overlayVisible` and animate with
    /// `overlayFadeDuration`, so the whole overlay fades OUT together when a
    /// crossfade starts and fades IN together at the crossfade midpoint (after
    /// the new clip's metadata/map/progress have been swapped in while
    /// invisible). Mirrors the website, which toggles a `.fade`/`.visible`
    /// class on each overlay element in lock-step with the video crossfade.
    /// When you add a new overlay view, wire it to these two — do not give it
    /// its own independent fade.
    @Published var overlayVisible = true
    static let overlayFadeDuration: TimeInterval = 0.6

    /// Playback progress (0…1) of the current front clip, driving the thin
    /// bottom progress bar — mirrors the website's #bar width.
    ///
    /// Computed live from the front player's real `currentTime` (like the
    /// website, which sets the bar width from currentTime every frame). The
    /// view samples this via TimelineView(.animation), so the bar is exactly
    /// as smooth as the video itself: it freezes automatically when the feed
    /// stalls and never needs reset/pause/resume bookkeeping.
    ///
    /// During a crossfade the outgoing clip's bar keeps advancing while the
    /// overlay fades out (so the forward motion never visibly stops or jumps
    /// back); once the overlay has fully faded (overlayFadeDuration in), it
    /// returns 0 while still invisible, so the bar fades back in empty for
    /// the new clip with no backwards animation.
    var progressFraction: Double {
        if isCrossfading,
           Date().timeIntervalSince(crossfadeStartedAt) >= Self.overlayFadeDuration {
            return 0
        }
        guard let effectiveDur = effectivePlayDuration() else { return 0 }
        let cur = frontPlayer.currentTime().seconds
        guard cur.isFinite else { return 0 }
        // effectivePlayDuration ends at the auto-fade start point (universal
        // semantic, matching web), so the bar reaches the right edge exactly
        // as the fade-out begins.
        return min(1, max(0, cur / effectiveDur))
    }

    // ── Sections ──────────────────────────────────────────────────────────
    static let sections: [(id: String, name: String)] = [
        ("cities",    "Cities"),
        ("coastal",   "Coastal"),
        ("mountains", "Mountains"),
        ("desert",    "Desert"),
    ]

    // ── Queue ─────────────────────────────────────────────────────────────
    // Continuous randomized playback with minimal repetition (Scott
    // Goldman's request): `queue` only ever grows forward. Each "lap" is one
    // shuffle of `currentPool`, appended once the queue is within 2 clips of
    // running out (see extendQueueIfNeeded, called from completeFade after
    // every advance) — so next()/auto-advance/preload can all just use
    // `currentQueueIndex + 1` with no modulo, and a session never replays
    // the same shuffle order lap after lap the way a single `.shuffled()`
    // cycled via `% queue.count` would over hours of continuous use.
    private var queue: [Video] = []
    private var currentPool: [Video] = []

    /// Videos eligible for `section` (nil = all) with premium ones filtered
    /// out unless unlocked. Single source of truth for loadSection/
    /// previewSection so the two can't drift out of sync on this filter.
    private func eligiblePool(for section: String?) -> [Video] {
        let bySection = section == nil
            ? VideoConfig.allVideos
            : VideoConfig.allVideos.filter { $0.geozone == section }
        // Feature-flagged off (see FeatureFlags.enablePremiumTier): behave
        // exactly as before the premium tier existed — nothing filtered.
        guard FeatureFlags.enablePremiumTier, !PremiumStore.shared.isUnlocked else { return bySection }
        let free = bySection.filter { !$0.isPremium }
        return free.isEmpty ? bySection : free   // never present an empty section
    }

    private func extendQueueIfNeeded() {
        guard currentQueueIndex >= queue.count - 2, !currentPool.isEmpty else { return }
        var lap = currentPool.shuffled()
        if lap.count > 1, let last = queue.last, lap[0].id == last.id {
            lap.swapAt(0, Int.random(in: 1..<lap.count))
        }
        queue.append(contentsOf: lap)
    }

    // ── Crossfade state ───────────────────────────────────────────────────
    private var crossfadeGeneration = 0
    private(set) var isCrossfading = false
    /// When the in-progress crossfade began — gates progressFraction's reset
    /// to after the overlay has finished fading out.
    private var crossfadeStartedAt = Date.distantPast
    private var autoFadeArmed  = false

    private var timeObserver: Any?
    private var timeObserverOwner: AVPlayer?
    private var bufferingObservation: NSKeyValueObservation?

    // Stuck-watchdog state: tracks whether the VISIBLE front player's currentTime
    // is actually advancing. The queue-index state machine can complete while the
    // on-screen video is frozen — this is the symptom the old tests could not see.
    //
    // CRITICAL: runs on a wall-clock Timer, NOT the AVPlayer periodic time
    // observer — that observer is tied to the advancing timeline and stops
    // firing the moment playback stalls, so an observer-driven watchdog never
    // fires on a real stall (learned the hard way on the Mac wallpaper; see
    // WallpaperPlayerModel).
    private var stallTimer: Timer?
    private var lastProgressTime: Double = -1
    private var lastProgressWall = Date()
    private var loggedStall = false
    private var kickedStall = false
    private var reloadedStall = false
    // Circuit breaker (mirrors the website's MAX_AUTO_SKIPS): after this many
    // consecutive stall-skips with no healthy playback in between, stop
    // strobing through the catalog and just keep retrying the current clip.
    private var consecutiveStallSkips = 0

    // Unified stall-recovery ladder — same rungs on tvOS and Mac:
    // kick play() at 4s (system pause), reload the clip once at 8s,
    // skip to the next clip at 12s.
    static let stallKickAfter:   TimeInterval = 4
    static let stallReloadAfter: TimeInterval = 8
    static let stallSkipAfter:   TimeInterval = 12
    static let maxConsecutiveStallSkips = 5

    // Unified buffer-readiness timeout before a crossfade proceeds anyway
    // (same value on the Mac engine).
    static let bufferReadyTimeout: TimeInterval = 5.0
    static let autoDuration:   TimeInterval = 4.0
    static let manualDuration: TimeInterval = 4.0   // uniform 4s fade across all platforms/triggers
    // Cap every clip at maxPlaySeconds so long clips don't linger. Default on.
    static let limitPlayTime = true
    static let maxPlaySeconds: TimeInterval = 60

    // UI-test accelerant: when launched with "UITEST_FAST_AUTOFADE", the
    // end-of-clip auto-crossfade fires a few seconds in (instead of ~4 s
    // before the clip's natural end) so a test can confirm auto-advance
    // happens with no user input, without waiting out an 89 s clip.
    // The crossfade itself is identical to production — only the trigger
    // threshold changes.
    private let fastAutoFade =
        ProcessInfo.processInfo.arguments.contains("UITEST_FAST_AUTOFADE")

    // MARK: Init

    init() {
        // Mix with whatever is already playing (e.g. AirPlay audio from another
        // app) rather than interrupting it. The aerial footage is visual-only —
        // both players stay muted for the lifetime of the app.
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        playerA.isMuted = true
        playerB.isMuted = true

        // Diagnostic (ported from Mac engine, where it found the wallpaper
        // freeze): AVFoundation reports WHY a rate changed. A rate->0 with
        // reason=nil is a system-side stall/pause no code in this file caused.
        observeRateChanges(playerA, tag: "A")
        observeRateChanges(playerB, tag: "B")

        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil)

        // A just-completed purchase/restore should let premium clips join
        // rotation right away rather than waiting for the next section
        // change or app relaunch (see PremiumStore.entitlementChangedNotification).
        NotificationCenter.default.addObserver(
            self, selector: #selector(premiumEntitlementChanged),
            name: PremiumStore.entitlementChangedNotification, object: nil)

        loadSection(nil)

        // Upgrade to the shared cloud catalog in the background; if it brings
        // new videos, rebuild the current section's queue. Falls back silently
        // to the bundled catalog on any failure.
        Task { @MainActor [weak self] in
            let changed = await VideoConfig.load()
            guard let self, changed else { return }
            self.loadSection(self.committedSection)
        }
    }

    @objc private func appDidBecomeActive() {
        frontPlayer.play()
        // After a background stint the player's buffer may have been evicted.
        // Give AVPlayer a moment to resume; if it's still not playing, reload
        // the current clip from the top so we're never stuck on a frozen frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            let tcs = self.frontPlayer.timeControlStatus
            let itemBroken = self.frontPlayer.currentItem == nil
                || self.frontPlayer.currentItem?.status == .failed
            if tcs != .playing || itemBroken {
                xfadeLog.notice("appDidBecomeActive: player still not playing after 1.5s (tcs=\(tcs.rawValue)) — reloading clip idx=\(self.currentQueueIndex)")
                self.loadClip(at: self.currentQueueIndex, onFront: true, startPlaying: true)
            }
        }
    }

    /// Only refreshes `currentPool` (what future laps draw from, via
    /// extendQueueIfNeeded) — doesn't touch the clip already queued up next,
    /// so unlocking never yanks away what the user was already about to see.
    @objc private func premiumEntitlementChanged() {
        currentPool = eligiblePool(for: activeSection)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        removeTimeObserver()
        bufferingObservation?.invalidate()
    }

    // MARK: Section loading

    /// Jump directly to a specific video by id (dev-mode video picker).
    func jumpToVideo(id: String) {
        if let idx = queue.firstIndex(where: { $0.id == id }) {
            currentQueueIndex = idx
        } else if let video = VideoConfig.allVideos.first(where: { $0.id == id }) {
            queue.insert(video, at: 0)
            currentQueueIndex = 0
        } else { return }
        loadClip(at: currentQueueIndex, onFront: true, startPlaying: true)
        updateMetadata(from: currentQueueIndex)
    }

    func loadSection(_ section: String?) {
        xfadeLog.notice("loadSection(\(section ?? "nil", privacy: .public)) [COMMIT] activeWas=\(self.activeSection ?? "nil", privacy: .public)")
        committedSection = section   // this is a confirmed commit
        isPreviewMode = false
        hardCancel()
        activeSection = section
        currentPool = eligiblePool(for: section)
        queue = currentPool.shuffled()
        currentQueueIndex = 0
        loadClip(at: 0, onFront: true, startPlaying: true)
        overlayVisible = true        // initial overlay shows immediately (no fade)
        updateMetadata(from: 0)
        preloadBack()
        startTimeObserver()
    }

    // MARK: Section preview (fired by sidebar D-pad focus, before user commits)

    /// Immediately crossfades to the first clip of `section` without committing.
    /// Call cancelPreview() to revert, or loadSection() to commit.
    func previewSection(_ section: String?) {
        xfadeLog.notice("previewSection(\(section ?? "nil", privacy: .public)) activeWas=\(self.activeSection ?? "nil", privacy: .public) committed=\(self.committedSection ?? "nil", privacy: .public) isCrossfading=\(self.isCrossfading) gen=\(self.crossfadeGeneration)")
        guard section != activeSection else {
            xfadeLog.notice("previewSection IGNORED (same as active)")
            return
        }
        isPreviewMode = true
        activeSection = section
        currentPool = eligiblePool(for: section)
        queue = currentPool.shuffled()
        currentQueueIndex = 0
        startCrossfade(to: 0, duration: Self.manualDuration, isAutoFade: false)
    }

    /// Reverts to the last committed section (called when user cancels the sidebar).
    func cancelPreview() {
        xfadeLog.notice("cancelPreview active=\(self.activeSection ?? "nil", privacy: .public) committed=\(self.committedSection ?? "nil", privacy: .public)")
        guard committedSection != activeSection else {
            xfadeLog.notice("cancelPreview NO-OP (active==committed)")
            return
        }
        isPreviewMode = false
        loadSection(committedSection)
    }

    // MARK: Navigation

    func next() {
        flash(right: true)
        // No modulo: queue only grows forward (see extendQueueIfNeeded),
        // so currentQueueIndex + 1 is always already a valid, real clip.
        startCrossfade(to: currentQueueIndex + 1,
                       duration: Self.manualDuration, isAutoFade: false)
    }

    func prev() {
        flash(right: false)
        // Clamped, not wrapped: the queue only grows forward, so there's no
        // "end of the queue" to wrap back to from index 0 anymore.
        startCrossfade(to: max(0, currentQueueIndex - 1),
                       duration: Self.manualDuration, isAutoFade: false)
    }

    // MARK: Private — unified crossfade

    private func startCrossfade(to targetIdx: Int, duration: TimeInterval, isAutoFade: Bool) {
        guard !queue.isEmpty else { return }

        let targetURL      = queue[targetIdx].remoteVideoURL
        let preloadedURL   = (backPlayer.currentItem?.asset as? AVURLAsset)?.url
        let reusePreloaded = targetURL != nil && targetURL == preloadedURL

        xfadeLog.notice("startCrossfade -> idx=\(targetIdx) dur=\(duration, format: .fixed(precision: 1)) auto=\(isAutoFade) reuse=\(reusePreloaded) preview=\(self.isPreviewMode) frontA=\(self.isFrontA) genWas=\(self.crossfadeGeneration) url=\(targetURL?.lastPathComponent ?? "nil", privacy: .public)")

        // Cancel any in-progress crossfade
        crossfadeGeneration += 1
        removeTimeObserver()
        bufferingObservation?.invalidate()
        isCrossfading = false
        autoFadeArmed = false
        resetLayersCallback?()
        if !reusePreloaded {
            backPlayer.pause()
            backPlayer.replaceCurrentItem(with: nil)
        }

        let gen = crossfadeGeneration
        isCrossfading = true
        autoFadeArmed = true

        // Fade the whole overlay OUT immediately (web adds `.fade` at the
        // very start of the transition, before the new clip even buffers).
        overlayVisible = false
        // The bar keeps advancing while the overlay fades out, then
        // progressFraction returns 0 (while invisible) for the rest of the
        // crossfade — see progressFraction.
        crossfadeStartedAt = Date()

        if !reusePreloaded {
            guard let url = targetURL else { isCrossfading = false; return }
            backPlayer.replaceCurrentItem(with: makeItem(url: url))
        }

        backPlayer.isMuted = true
        backPlayer.seek(to: .zero)
        backPlayer.play()

        // Unified buffer-readiness timeout (same on Mac). The outgoing clip
        // keeps playing under the fade-at-cap semantic, so waiting a few
        // seconds for the incoming clip to buffer no longer freezes anything.
        let bufferTimeout = Self.bufferReadyTimeout

        waitUntilLikelyToKeepUp(gen: gen, maxWait: bufferTimeout) { [weak self] in
            guard let self = self, self.crossfadeGeneration == gen else {
                xfadeLog.notice("crossfade gen=\(gen) SUPERSEDED before fade (now=\(self?.crossfadeGeneration ?? -1))")
                return
            }
            xfadeLog.notice("crossfade gen=\(gen) FADE-START dur=\(duration, format: .fixed(precision: 1)) backReady=\(self.backPlayer.currentItem?.isPlaybackLikelyToKeepUp ?? false) backStatus=\(self.backPlayer.currentItem?.status.rawValue ?? -1)")
            self.crossfadeCallback?(duration)

            // Caption + minimap update at the midpoint of the crossfade —
            // matching the website: caption.textContent is set at CROSSFADE_MS/2.
            // This keeps the title in sync with the visible video blend.
            let half = duration * 0.5
            DispatchQueue.main.asyncAfter(deadline: .now() + half) { [weak self] in
                guard let self = self, self.crossfadeGeneration == gen else { return }
                self.updateMetadata(from: targetIdx)   // swap title/map while invisible
                self.overlayVisible = true             // then fade the whole overlay IN
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                guard let self = self, self.crossfadeGeneration == gen else { return }
                self.completeFade(to: targetIdx)
            }
        }
    }

    private func waitUntilLikelyToKeepUp(gen: Int, maxWait: TimeInterval,
                                          completion: @escaping () -> Void) {
        guard let item = backPlayer.currentItem else {
            xfadeLog.notice("waitUntil gen=\(gen) no-item -> fire immediately")
            completion(); return
        }
        if item.isPlaybackLikelyToKeepUp {
            xfadeLog.notice("waitUntil gen=\(gen) already-ready -> fire immediately")
            completion(); return
        }

        // Fire `completion` EXACTLY ONCE. Whichever happens first —
        // buffer-ready observation or maxWait timeout — wins; the other is
        // cancelled. Both paths run on the main queue, so a plain flag is a
        // safe latch.
        //
        // ROOT-CAUSE FIX (premature transition + stuck video on category
        // preview): previously both the observation AND the timeout could each
        // call completion() for the SAME crossfade generation. The generation
        // guard does not catch this — it's the same gen — so a settled preview
        // would spuriously re-crossfade ~maxWait later, toggling players and
        // niling items out of phase, landing on a half-prepared (frozen) layer.
        var fired = false
        var timeoutWork: DispatchWorkItem?
        let fireOnce: (String) -> Void = { [weak self] reason in
            guard !fired else { return }
            fired = true
            timeoutWork?.cancel()
            self?.bufferingObservation?.invalidate()
            xfadeLog.notice("waitUntil gen=\(gen) FIRE via \(reason, privacy: .public)")
            completion()
        }

        bufferingObservation?.invalidate()
        bufferingObservation = item.observe(\.isPlaybackLikelyToKeepUp,
                                             options: [.new]) { item, _ in
            guard item.isPlaybackLikelyToKeepUp else { return }
            DispatchQueue.main.async { fireOnce("observation") }
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.crossfadeGeneration == gen else { return }
            xfadeLog.error("waitUntil gen=\(gen) TIMEOUT after \(maxWait, format: .fixed(precision: 1))s (item status=\(item.status.rawValue))")
            fireOnce("timeout")
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + maxWait, execute: work)
    }

    // ── Bug 1 fix: completeFade() calls finalizeLayersCallback AFTER toggle ──
    private func completeFade(to targetIdx: Int) {
        xfadeLog.notice("completeFade idx=\(targetIdx) frontAWas=\(self.isFrontA) -> frontA=\(!self.isFrontA)")
        frontPlayer.pause()
        frontPlayer.replaceCurrentItem(with: nil)

        isFrontA.toggle()                   // swap players
        // both players stay muted — visual-only app, audio must not interrupt AirPlay

        // Ported from Mac engine: the incoming player's rate can silently
        // collapse mid-fade (rateDidChange reason=nil under double-decode).
        // Without this the promoted front sits frozen until the stall
        // watchdog kicks it seconds later.
        if frontPlayer.timeControlStatus != .playing {
            xfadeLog.error("completeFade: new front not playing (tcs=\(self.frontPlayer.timeControlStatus.rawValue)) — re-play()")
            frontPlayer.play()
        }

        currentQueueIndex = targetIdx
        extendQueueIfNeeded()
        isCrossfading = false
        autoFadeArmed = false

        // Finalize opacities only NOW that isFrontA is correct
        finalizeLayersCallback?()

        preloadBack()
        startTimeObserver()
    }

    // MARK: Private — hard cancel (destroys everything)

    private func hardCancel() {
        xfadeLog.notice("hardCancel frontA=\(self.isFrontA) isCrossfading=\(self.isCrossfading) genWas=\(self.crossfadeGeneration)")
        crossfadeGeneration += 1
        removeTimeObserver()
        bufferingObservation?.invalidate()
        isCrossfading = false
        autoFadeArmed = false
        backPlayer.pause()
        backPlayer.replaceCurrentItem(with: nil)
        resetLayersCallback?()
        if frontPlayer.timeControlStatus == .paused { frontPlayer.play() }
    }

    // MARK: Private — auto crossfade

    private func startTimeObserver() {
        removeTimeObserver()
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverOwner = frontPlayer
        timeObserver = frontPlayer.addPeriodicTimeObserver(forInterval: interval,
                                                           queue: .main) { [weak self] _ in
            self?.checkAutoFade()
        }
        // Stall detection runs on its own wall-clock timer so it keeps
        // checking even when playback (and the time observer above) is frozen.
        resetStallBaseline()
        stallTimer?.invalidate()
        stallTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.checkStall()
        }
    }

    private func resetStallBaseline() {
        lastProgressTime = -1
        lastProgressWall = Date()
        loggedStall = false
        kickedStall = false
        reloadedStall = false
        // consecutiveStallSkips deliberately NOT reset here — only healthy
        // playback advancement clears the breaker.
    }

    /// Wall-clock stall check (same ladder as the Mac wallpaper): if the front
    /// clip should be showing motion but currentTime isn't advancing —
    /// buffering underrun, an item that never reaches .readyToPlay, or a
    /// system-imposed pause — escalate: kick play(), reload the clip once,
    /// then skip to the next clip.
    private func checkStall() {
        guard !isCrossfading else { resetStallBaseline(); return }
        guard frontPlayer.currentItem != nil else { resetStallBaseline(); return }

        let item = frontPlayer.currentItem
        let ready = item?.status == .readyToPlay
        let now = frontPlayer.currentTime().seconds

        // Advancing (and finite) — reset the clock and clear the breaker.
        if ready, now.isFinite, now > lastProgressTime + 0.1 {
            if loggedStall {
                xfadeLog.notice("RECOVERED front advancing again at t=\(now, format: .fixed(precision: 2)) idx=\(self.currentQueueIndex)")
            }
            lastProgressTime = now
            lastProgressWall = Date()
            loggedStall = false
            kickedStall = false
            reloadedStall = false
            consecutiveStallSkips = 0
            return
        }

        let stuckFor = Date().timeIntervalSince(lastProgressWall)
        if stuckFor >= 2 && !loggedStall {
            loggedStall = true
            stuckEventCount += 1
            xfadeLog.error("STUCK front frozen at t=\(now, format: .fixed(precision: 2)) idx=\(self.currentQueueIndex) title=\(self.currentTitle, privacy: .public) frontA=\(self.isFrontA) rate=\(self.frontPlayer.rate) tcs=\(self.frontPlayer.timeControlStatus.rawValue) ready=\(ready) likelyKeepUp=\(item?.isPlaybackLikelyToKeepUp ?? false) bufEmpty=\(item?.isPlaybackBufferEmpty ?? false)")
        }
        // A system-imposed pause is best fixed by resuming in place.
        if stuckFor >= Self.stallKickAfter, !kickedStall,
           frontPlayer.timeControlStatus == .paused {
            kickedStall = true
            xfadeLog.error("STUCK kick: system-paused front, retrying play() idx=\(self.currentQueueIndex)")
            frontPlayer.play()
        }
        if stuckFor >= Self.stallReloadAfter, !reloadedStall {
            reloadedStall = true
            xfadeLog.error("STUCK \(Int(Self.stallReloadAfter))s — reloading clip idx=\(self.currentQueueIndex)")
            loadClip(at: currentQueueIndex, onFront: true, startPlaying: true)
        }
        if stuckFor >= Self.stallSkipAfter {
            if consecutiveStallSkips >= Self.maxConsecutiveStallSkips {
                // Breaker tripped (likely a dead network): stop strobing
                // through the catalog; keep retrying this clip instead.
                xfadeLog.error("STUCK breaker tripped (\(self.consecutiveStallSkips) skips) — retrying current clip idx=\(self.currentQueueIndex)")
                resetStallBaseline()
                loadClip(at: currentQueueIndex, onFront: true, startPlaying: true)
            } else {
                consecutiveStallSkips += 1
                xfadeLog.error("STUCK \(Int(Self.stallSkipAfter))s — skipping stuck clip idx=\(self.currentQueueIndex) (skip #\(self.consecutiveStallSkips))")
                resetStallBaseline()
                startCrossfade(to: currentQueueIndex + 1,
                               duration: Self.manualDuration, isAutoFade: false)
            }
        }
    }

    /// The play window the bar fills across: up to the auto-fade start point
    /// (one fade-length before the natural end, or the play-time cap), so the
    /// bar reaches 100% exactly as the fade begins. Returns nil until the
    /// duration is known.
    private func effectivePlayDuration() -> Double? {
        guard let item = frontPlayer.currentItem, item.status == .readyToPlay else { return nil }
        let dur = item.duration.seconds
        guard dur.isFinite, dur > 0 else { return nil }
        let capped = Self.limitPlayTime ? min(dur, Self.maxPlaySeconds) : dur
        return max(1, min(capped, dur - Self.autoDuration))
    }

    private func removeTimeObserver() {
        stallTimer?.invalidate()
        stallTimer = nil
        if let obs = timeObserver, let owner = timeObserverOwner {
            owner.removeTimeObserver(obs)
        }
        timeObserver = nil
        timeObserverOwner = nil
    }

    private func checkAutoFade() {
        guard !isPreviewMode, !autoFadeArmed, !isCrossfading,
              let item = frontPlayer.currentItem,
              item.status == .readyToPlay else { return }
        let dur = item.duration.seconds
        let elapsed = frontPlayer.currentTime().seconds
        guard dur.isFinite, dur > 0 else { return }
        // Universal semantic (matches web/Mac): the fade must COMPLETE by the
        // clip's natural end so it never plays over a frozen last frame —
        // start one fade-length early. At the 60s cap the clip keeps playing
        // underneath the fade, so the cap itself is the start time there. The
        // progress bar fills the pre-fade window and reaches 100% as the fade
        // begins.
        let effectiveDur = Self.limitPlayTime ? min(dur, Self.maxPlaySeconds) : dur
        let fireAt = max(1, min(effectiveDur, dur - Self.autoDuration))
        let rem = fireAt - elapsed

        // Production: fire when the effective end is reached (0.25s = one
        // time-observer tick of slack; no lower bound so a late tick still fires).
        // Fast test mode: fire 3 s in with a quick 1 s fade, so the
        // auto-advance is observable in seconds for any clip length.
        let shouldFade = fastAutoFade ? (elapsed >= 3.0) : (rem <= 0.25)
        guard shouldFade else { return }

        xfadeLog.notice("checkAutoFade TRIGGER elapsed=\(elapsed, format: .fixed(precision: 1)) dur=\(dur, format: .fixed(precision: 1)) rem=\(rem, format: .fixed(precision: 1)) idx=\(self.currentQueueIndex) preview=\(self.isPreviewMode)")
        autoFadeArmed = true
        let nextIdx = currentQueueIndex + 1
        let fadeDuration = fastAutoFade ? 1.0 : Self.autoDuration
        startCrossfade(to: nextIdx, duration: fadeDuration, isAutoFade: true)
    }

    // MARK: Private — helpers

    private var rateObservers: [NSObjectProtocol] = []
    private func observeRateChanges(_ player: AVPlayer, tag: String) {
        let obs = NotificationCenter.default.addObserver(
            forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main
        ) { [weak self, weak player] note in
            guard let self, let player else { return }
            let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? String ?? "nil"
            let isFront = (player === self.frontPlayer)
            xfadeLog.notice("rate player\(tag, privacy: .public)\(isFront ? "(front)" : "(back)", privacy: .public) rate->\(player.rate) reason=\(reason, privacy: .public) tcs=\(player.timeControlStatus.rawValue)")
        }
        rateObservers.append(obs)
    }

    /// Buffer ~10s ahead so brief throughput dips don't drain the buffer
    /// mid-clip (0 = AVPlayer's automatic sizing). Ported from the Mac engine.
    private func makeItem(url: URL) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 10
        return item
    }

    private func loadClip(at index: Int, onFront: Bool, startPlaying: Bool) {
        guard !queue.isEmpty, index < queue.count else { return }
        let video  = queue[index]
        let player = onFront ? frontPlayer : backPlayer
        guard let url = video.remoteVideoURL else { return }
        player.replaceCurrentItem(with: makeItem(url: url))
        if onFront {
            if startPlaying { player.seek(to: .zero); player.play() }
        }
    }

    private func preloadBack() {
        guard !queue.isEmpty else { return }
        let nextIdx = currentQueueIndex + 1
        loadClip(at: nextIdx, onFront: false, startPlaying: false)
    }

    private func updateMetadata(from index: Int) {
        guard !queue.isEmpty, index < queue.count else { return }
        let v = queue[index]
        currentTitle = v.displayTitle
        currentLat   = v.lat
        currentLng   = v.lng
    }

    private func flash(right: Bool) {
        if right {
            rightFlash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in self?.rightFlash = false }
        } else {
            leftFlash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in self?.leftFlash = false }
        }
    }
}
