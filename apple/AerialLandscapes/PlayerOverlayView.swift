//
//  PlayerOverlayView.swift
//  AerialLandscapes
//
//  Passive overlay drawn on top of the video layers.
//  All user interaction is handled by PlayerViewController / SidebarViewController.
//

import SwiftUI

// MARK: - Root overlay

struct PlayerOverlayView: View {
    @ObservedObject var model: StreamingPlayerModel
    @ObservedObject private var display = DisplaySettings.shared
    @ObservedObject private var premiumStore = PremiumStore.shared

    var body: some View {
        ZStack {
            navArrows
            bottomRow
            progressBar
            testProbes
            premiumWidgets
        }
    }

    // ── Clock/date + weather — premium, each independently toggled and
    // positioned via DisplaySettings. Gated on isUnlocked as well as
    // isVisible: if a subscription lapses, the widgets simply stop
    // drawing rather than requiring the user to turn them off themselves.
    private var premiumWidgets: some View {
        Group {
            // Defense in depth: the Settings row that could ever turn these
            // on is itself hidden behind the same flag, but check it here
            // too in case DisplaySettings' persisted isVisible was somehow
            // already true from a prior build with the flag on.
            if FeatureFlags.enablePremiumTier {
                if premiumStore.isUnlocked && display.clockDate.isVisible {
                    PositionedOverlayElement(settings: display.clockDate) { ClockDateWidgetView() }
                }
                if premiumStore.isUnlocked && display.weather.isVisible {
                    PositionedOverlayElement(settings: display.weather) { WeatherWidgetView() }
                }
            }
        }
        .opacity(model.overlayVisible ? 1 : 0)
        .animation(.easeInOut(duration: StreamingPlayerModel.overlayFadeDuration),
                   value: model.overlayVisible)
    }

    // Hidden UI-test probes — previously siblings of the caption Text inside
    // one shared HStack; pulled out since caption/minimap no longer share a
    // layout container (each can now sit in any of the four corners
    // independently). Position is irrelevant — both are 1×1 and invisible.
    private var testProbes: some View {
        ZStack {
            Text("\(model.currentQueueIndex)")
                .accessibilityIdentifier("queue-index")
                .accessibilityValue("\(model.currentQueueIndex)")
            Text("\(model.stuckEventCount)")
                .accessibilityIdentifier("stuck-count")
                .accessibilityValue("\(model.stuckEventCount)")
        }
        .opacity(0)
        .frame(width: 1, height: 1)
    }

    // ── Translucent progress bar pinned to the bottom edge ────────────────
    // Width is sampled every frame from the player's real currentTime
    // (model.progressFraction) via TimelineView — the same approach as the
    // website's rAF-driven #bar. No SwiftUI value animation, so it can never
    // run backwards or drift; it freezes exactly when the video freezes.
    //
    // Fades out/in with the rest of the overlay via `overlayVisible` (see the
    // convention on StreamingPlayerModel.overlayVisible) so it disappears
    // during the crossfade and reappears, empty, with the new clip.

    private var progressBar: some View {
        VStack(spacing: 0) {
            Spacer()
            GeometryReader { geo in
                TimelineView(.animation) { _ in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.11))
                        Rectangle().fill(Color.white.opacity(0.50))
                            .frame(width: max(0, geo.size.width * CGFloat(model.progressFraction)))
                    }
                }
            }
            .frame(height: 7)
        }
        .ignoresSafeArea()
        .opacity(model.overlayVisible ? 1 : 0)
        .animation(.easeInOut(duration: StreamingPlayerModel.overlayFadeDuration),
                   value: model.overlayVisible)
    }

    // ── Nav arrows ────────────────────────────────────────────────────────
    // Invisible at rest (opacity 0) — flash briefly when a direction is pressed.
    // Matches website behaviour: arrows are hidden after the initial hint and
    // only flash during key presses so they never leave a persistent seam.

    private var navArrows: some View {
        HStack(spacing: 0) {
            NavArrowView(pointsLeft: true,  lit: model.leftFlash)
            Spacer()
            NavArrowView(pointsLeft: false, lit: model.rightFlash)
        }
        .ignoresSafeArea()
    }

    // ── Caption + minimap — independently positioned per DisplaySettings.
    // Visibility toggle is free (both existed, always-on, before this); the
    // position/size/opacity customization itself is premium (see
    // SettingsView) — but the stored corner/scale/opacity still apply even
    // for a free user who never opens Settings, since the defaults exactly
    // match the old hardcoded bottom-left/bottom-right layout.

    private var bottomRow: some View {
        Group {
            if display.caption.isVisible {
                PositionedOverlayElement(settings: display.caption) {
                    Text(model.currentTitle)
                        .font(.system(size: 38, weight: .medium))
                        .foregroundColor(.white)
                        // Deep shadow stack so the title floats clearly over any footage
                        .shadow(color: .black.opacity(0.95), radius: 2, x: 0, y: 1)
                        .shadow(color: .black.opacity(0.75), radius: 8, x: 0, y: 2)
                        .shadow(color: .black.opacity(0.45), radius: 20, x: 0, y: 4)
                        // Slide right when the sidebar is open so the caption clears
                        // its edge — only meaningful while caption sits on the left,
                        // since the sidebar always opens from the left.
                        .offset(x: display.caption.corner == .topLeading
                                  || display.caption.corner == .bottomLeading
                                  ? model.captionOffset : 0)
                        .accessibilityIdentifier("video-caption")
                        .accessibilityValue(model.currentTitle)
                }
                // Fade out at crossfade start, fade in at the midpoint —
                // mirrors the website's 0.6s ease-in-out caption fade.
                .opacity(model.overlayVisible ? 1 : 0)
                .animation(.easeInOut(duration: StreamingPlayerModel.overlayFadeDuration),
                           value: model.overlayVisible)
            }

            if display.minimap.isVisible, let lat = model.currentLat, let lng = model.currentLng {
                PositionedOverlayElement(settings: display.minimap) {
                    MinimapView(lat: lat, lng: lng)
                }
                // Fade out at crossfade start, fade in at the midpoint — same
                // lifecycle as the caption, so the map image (and any zone
                // change, e.g. California → US) swaps while invisible instead
                // of flickering.
                .opacity(model.overlayVisible ? 1 : 0)
                .animation(.easeInOut(duration: StreamingPlayerModel.overlayFadeDuration),
                           value: model.overlayVisible)
                .transition(.opacity)
            }
        }
    }
}

// MARK: - Nav arrow
//
// Replicates the website's nav-flash CSS keyframe exactly:
//
//   0 %   opacity 0
//   10%   opacity 1   (0 → 1 over 240 ms  — quick fade-in)
//   55%   opacity 1   (hold at full opacity until 1320 ms)
//   100%  opacity 0   (1 → 0 over 1080 ms — slow fade-out)
//   total: 2400 ms
//
// The arrow is fully invisible at rest so ultraThinMaterial never
// leaves a persistent frosted seam at the screen edges.

struct NavArrowView: View {
    let pointsLeft: Bool
    let lit: Bool         // becomes true on press, false 2.4 s later

    @State private var opacity: Double = 0

    var body: some View {
        GeometryReader { geo in
            VStack {
                Spacer()
                ZStack {
                    TaperedArrowShape(pointsLeft: pointsLeft).fill(.ultraThinMaterial).opacity(0.55)
                    TaperedArrowShape(pointsLeft: pointsLeft).fill(.white.opacity(0.06))
                    TaperedArrowShape(pointsLeft: pointsLeft).stroke(.white.opacity(0.18), lineWidth: 1)
                    Image(systemName: pointsLeft ? "chevron.left" : "chevron.right")
                        .font(.system(size: 26, weight: .light))
                        .foregroundColor(.white.opacity(0.9))
                        .shadow(color: .black.opacity(0.5), radius: 4)
                        .offset(x: pointsLeft ? 4 : -4)
                }
                .frame(width: 70, height: geo.size.height * 0.38)
                .opacity(opacity)
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: pointsLeft ? .leading : .trailing)
        }
        .onChange(of: lit) {
            guard lit else { return }   // only fire on rising edge
            // 0 → 1 in 240 ms (10% of 2400 ms)
            withAnimation(.easeOut(duration: 0.24)) { opacity = 1.0 }
            // Hold until 1320 ms (55%), then fade out over 1080 ms
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.32) {
                withAnimation(.easeOut(duration: 1.08)) { opacity = 0.0 }
            }
        }
    }
}

struct TaperedArrowShape: Shape {
    let pointsLeft: Bool
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let pinch = rect.height * 0.15
        if pointsLeft {
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + pinch))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - pinch))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            p.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + pinch))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - pinch))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
        p.closeSubpath()
        return p
    }
}
