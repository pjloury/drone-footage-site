# Crossfade engine unification — strategy notes

**Status: on ice.** Captured 2026-12-07 so the analysis isn't lost; not
being acted on right now. Picking this back up should start from "My read
on cleanest" below and PJ's reply to it, not from scratch.

## Why this exists

Five independent "two-player crossfade" implementations exist across the
codebase — website (`index.html`), tvOS (`StreamingPlayerModel` +
`PlayerViewController`), Mac wallpaper (`WallpaperPlayerModel` +
`WallpaperWindowController`), Mac screensaver (same `WallpaperPlayerModel`
+ `AerialScreenSaverView`), and iOS (`AerialPlayerModel` in `WebView.swift`).
They evolved independently and have drifted into inconsistent shapes. This
doc is a comparative analysis of where they agree, where they don't, and
what unifying them could look like.

## 1. Two architectural families already exist

**"Engine + animation callback"** (tvOS, Mac wallpaper, Mac screensaver):
the model owns timing/state and fires a `crossfadeCallback(duration)`
closure; a separate UIKit/AppKit controller does the actual
`CABasicAnimation` on raw `CALayer`s. Clean separation of concerns — but
the animation half is **the same ~25 lines of Core Animation code
copy-pasted three times**:
- `apple/AerialLandscapes/PlayerViewController.swift` → `performCrossfade`
- `apple/MacWallpaper/Sources/WallpaperWindowController.swift` → `performCrossfade`
- `apple/MacScreenSaver/Sources/AerialScreenSaverView.swift` → `performCrossfade`

They differ only in which layer variables they reference (`layerA`/`layerB`
vs `viewA.layer`/`viewB.layer`). This is pure CALayer code with zero
AVFoundation/model dependencies — the single lowest-risk, highest-value
unification target.

**"Fused declarative"** (iOS SwiftUI, website CSS): model state and the
animation trigger are the same thing — iOS sets `@Published
opacityA/opacityB` inside `withAnimation`, the website toggles a CSS class
and lets `transition:` do the work. No literal duplication (different
languages), but structurally identical in spirit to each other.

## 2. The stall-recovery ladder is duplicated, not shared

tvOS's `StreamingPlayerModel` and Mac's `WallpaperPlayerModel` both carry
the same kick@4s / reload@8s / skip@12s / breaker@5-consecutive-skips
constants and nearly identical `checkStall()` logic — the comments
literally say "ported from tvOS" / "same rungs on tvOS and Mac." This is
real, actively-tuned logic (not boilerplate), which makes the duplication
riskier than the CALayer case: a future stall-handling fix has to be
remembered and manually re-applied to the sibling file.

iOS has **no stall-recovery ladder at all** — the weakest-defended engine
of the three native apps (flagged separately in the earlier crossfade
reliability critique this session also did; still outstanding).

## 3. `jumpToVideo` reveals the cost of not sharing an engine

The clearest concrete symptom of the fragmentation. Four platforms, four
different answers to "jump straight to a specific clip" (the dev-mode
video picker's core action):

| Platform | Mechanism | Risk |
|---|---|---|
| Website | Routes through the *same* `goTo()`/crossfade pipeline as everything else (`navigateToVideo`) | None — fully unified, no special case |
| Mac | Routes through `startCrossfade()` (same pipeline) | Silently no-ops if the id isn't in the current `queue` (harmless today only because `queue` happens to equal the full catalog minus `excludedHeavyIDs`, which is currently empty) |
| tvOS | **Bypasses the crossfade engine entirely** — direct `loadClip` hard-cut (`StreamingPlayerModel.jumpToVideo`) | Skips the generation-counter/reset-callback choreography the rest of the engine relies on; if called mid-crossfade, layer opacities can desync from player state |
| iOS | Same hard-cut approach as tvOS (`AerialPlayerModel.jumpToVideo`, added to match tvOS when the picker was ported) | Same desync risk — never touches `opacityA`/`opacityB` |

The website made the better call here by never inventing a bypass. tvOS's
(and now iOS's) hard-cut saves a little code but reintroduces exactly the
kind of state-consistency bug the generation-counter machinery exists to
prevent.

## My read on "which is cleanest" (for PJ to react to)

- **Most robust today:** Mac and tvOS, tied — both have the stall ladder;
  Mac additionally has the faster `AVPlayerItemPlaybackStalled` notification
  as a second line of defense.
- **Best single design decision:** the website, for routing
  `jumpToVideo`/`navigateToVideo` through the normal crossfade pipeline
  instead of special-casing it.
- **Cleanest to *read*:** iOS, by a wide margin — no callback indirection,
  SwiftUI's declarative state does in ~15 lines what the UIKit/AppKit trio
  need a closure-based callback contract for. But that simplicity is also
  *why* it has no stall defense; the complexity in the other three isn't
  accidental.
- **Most duplicated for no good reason:** the three `performCrossfade`
  CALayer blocks — these aren't even platform-specific, they're identical
  code that happens to live in three files because of Xcode target-folder
  boundaries, not because macOS/tvOS need different animation logic.

## Proposed direction, lowest risk first

1. **Extract the CALayer dissolve animation into one shared helper.**
   Trivial, no model coupling, shippable today without touching any
   AVFoundation/model code. Candidate signature:
   ```swift
   func performDissolveCrossfade(fadingOut: CALayer?, fadingIn: CALayer?, duration: TimeInterval)
   ```
   Blocked on the same thing MinimapView.swift/DevMode.swift hit: tvOS,
   Mac wallpaper, and Mac screensaver are three separate Xcode targets
   each syncing their own folder (`PBXFileSystemSynchronizedRootGroup`).
   Sharing it for real means either hand-editing `project.pbxproj` to add
   a new cross-target synced group (same risk profile as before — no
   Xcode available in this session to verify it compiles) or duplicating
   the ~25 lines a third time with a "keep these in sync" comment, same as
   the other duplicated files in this repo right now.

2. **Converge every platform's `jumpToVideo` onto "route through the real
   crossfade, no bypass"** — the website's approach. Removes the
   opacity/model desync risk on tvOS and iOS, at the cost of the picker no
   longer being an instant cut (slightly slower to preview a pick, but
   consistent and safe).

3. **Treat the stall ladder as the harder, longer-term candidate for real
   sharing** rather than hand-mirrored duplication. Only worth it once (1)
   and (2) are done and the appetite is there for a bigger structural
   move — e.g. a small cross-platform Swift package hosting the core
   "two-player queue + crossfade timing + stall ladder" logic, with each
   platform supplying only its own CALayer/AVPlayerLayer wiring and UI
   chrome. Needs `#if os(iOS)/os(tvOS)/os(macOS)` guards for the handful
   of real platform differences (AVAudioSession setup, AirPlay button,
   etc.) but the core state machine doesn't need to differ.

## Open question for PJ

Which of the five do you think reads cleanest as the "canonical" version
to converge the others toward? My own vote is iOS for readability but
tvOS/Mac for the behavior (stall ladder) that version would need to gain
before it could actually become canonical.
