//
//  PlayerViewController.swift
//  AerialLandscapes
//
//  Root UIViewController:
//  - Two AVPlayerLayers for 4-second automatic crossfade (end-of-clip)
//    and 1.2-second manual crossfade (← / → skip)
//  - SidebarViewController child for category selection (slides in from left)
//  - UIKeyCommand for tvOS Simulator; pressesBegan for physical remote
//

import UIKit
import AVFoundation
import SwiftUI

// MARK: - PlayerViewController

class PlayerViewController: UIViewController {

    let model: StreamingPlayerModel

    // Two layers — one per AVPlayer — for crossfade via CALayer opacity
    private var layerA: AVPlayerLayer!
    private var layerB: AVPlayerLayer!

    // SwiftUI overlay (arrows, caption, section badge, minimap)
    private var overlayController: UIHostingController<PlayerOverlayView>!

    // Sidebar
    private var sidebarVC: SidebarViewController!
    private var dimView: UIView!
    private var sidebarVisible = false
    private static let sidebarWidth: CGFloat = 380

    // Debounce — UIKeyCommand and pressesBegan can both fire for the same
    // physical remote press; the 80 ms window collapses duplicates.
    private var lastActionAt: CFTimeInterval = 0
    private func debounced(_ action: () -> Void) {
        let now = CACurrentMediaTime()
        guard now - lastActionAt > 0.08 else { return }
        lastActionAt = now
        action()
    }

    // Dev-mode unlock: 5 select-button taps within 3s (sidebar closed only)
    private var devTapCount = 0
    private var devTapTimer: Timer?
    private func recordDevTap() {
        devTapTimer?.invalidate()
        devTapCount += 1
        devTapTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            self?.devTapCount = 0
        }
        if devTapCount >= 5 {
            devTapCount = 0
            devTapTimer?.invalidate()
            devTapTimer = nil
            DevMode.toggle()
            sidebarVC.reloadForDevMode()
            showDevModeToast()
        }
    }

    private func showDevModeToast() {
        let label = UILabel()
        label.text = DevMode.isEnabled ? "DEV MODE ON" : "DEV MODE OFF"
        label.font = UIFont.monospacedSystemFont(ofSize: 18, weight: .medium)
        label.textColor = DevMode.isEnabled ? UIColor(red: 0.85, green: 0.60, blue: 0.10, alpha: 1) : .white
        label.alpha = 0
        label.sizeToFit()
        label.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        label.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin,
                                  .flexibleLeftMargin, .flexibleRightMargin]
        view.addSubview(label)
        UIView.animate(withDuration: 0.25) { label.alpha = 1.0 } completion: { _ in
            UIView.animate(withDuration: 0.4, delay: 1.2) { label.alpha = 0 } completion: { _ in
                label.removeFromSuperview()
            }
        }
    }

    init(model: StreamingPlayerModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupVideoLayers()
        setupDimView()
        setupSidebar()
        setupOverlay()

        model.crossfadeCallback = { [weak self] duration in
            self?.performCrossfade(duration: duration)
        }

        // Cancel: snap layers to known baseline (front=1, back=0)
        model.resetLayersCallback = { [weak self] in
            self?.setLayerOpacities()
        }

        // Finalize: called after isFrontA.toggle() — MUST read new state
        model.finalizeLayersCallback = { [weak self] in
            self?.setLayerOpacities()
        }

        // Keep tvOS's own idle timer (system sleep / Apple's own aerial
        // screensaver) from kicking in over our already-playing video.
        // AVPlayerViewController does this automatically; our raw
        // AVPlayerLayer setup doesn't, so it's not optional here. Mirrored
        // via notifications (not just viewDidAppear/viewWillDisappear)
        // because backgrounding the app doesn't trigger either of those —
        // only app-active/app-background notifications fire reliably then.
        NotificationCenter.default.addObserver(
            self, selector: #selector(disableIdleTimer),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(enableIdleTimer),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layerA.frame = view.bounds
        layerB.frame = view.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        disableIdleTimer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        enableIdleTimer()
    }

    @objc private func disableIdleTimer() { UIApplication.shared.isIdleTimerDisabled = true }
    @objc private func enableIdleTimer()  { UIApplication.shared.isIdleTimerDisabled = false }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var canBecomeFirstResponder: Bool { true }

    // MARK: - Video layers

    private func setupVideoLayers() {
        layerA = AVPlayerLayer(player: model.playerA)
        layerA.videoGravity = .resizeAspectFill
        layerA.opacity = 1.0
        view.layer.addSublayer(layerA)

        layerB = AVPlayerLayer(player: model.playerB)
        layerB.videoGravity = .resizeAspectFill
        layerB.opacity = 0.0
        view.layer.addSublayer(layerB)
    }

    // MARK: - Crossfade animation
    //
    // Called by StreamingPlayerModel.crossfadeCallback with a duration — 4.0 s
    // for both the automatic end-of-clip crossfade and manual ← / → skip
    // (StreamingPlayerModel.autoDuration / .manualDuration).

    // Bug 1 fix: no asyncAfter cleanup here.
    // Cleanup is now driven by finalizeLayersCallback which fires inside
    // completeFade() AFTER isFrontA has been toggled — so setLayerOpacities()
    // always reads the correct (post-toggle) front/back assignment.
    //
    // Dissolve-through-black: the outgoing layer fades out over the first
    // half of `duration`, then the incoming layer fades in over the second
    // half — instead of both fading simultaneously — for a more cinematic
    // transition. Total wall-clock time is unchanged; StreamingPlayerModel's
    // midpoint caption/minimap swap already lines up with the black point.
    func performCrossfade(duration: TimeInterval) {
        let fadingIn  = model.isFrontA ? layerB : layerA   // back layer
        let fadingOut = model.isFrontA ? layerA : layerB   // front layer
        let half = duration / 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let fadeOut = CABasicAnimation(keyPath: "opacity")
        fadeOut.fromValue = 1; fadeOut.toValue = 0
        fadeOut.duration  = half
        fadeOut.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fadeOut.fillMode = .forwards; fadeOut.isRemovedOnCompletion = false

        let fadeIn = CABasicAnimation(keyPath: "opacity")
        fadeIn.fromValue = 0; fadeIn.toValue = 1
        fadeIn.beginTime = CACurrentMediaTime() + half
        fadeIn.duration  = half
        fadeIn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fadeIn.fillMode = .forwards; fadeIn.isRemovedOnCompletion = false

        fadingOut?.add(fadeOut, forKey: "fadeOut")
        fadingIn?.add(fadeIn,   forKey: "fadeIn")
        CATransaction.commit()
    }

    // Called by both resetLayersCallback (cancel) and finalizeLayersCallback (complete).
    // Reads model.isFrontA which is already in its final state at both call sites.
    private func setLayerOpacities() {
        let front = model.isFrontA ? layerA : layerB
        let back  = model.isFrontA ? layerB : layerA
        front?.removeAllAnimations()
        back?.removeAllAnimations()
        front?.opacity = 1.0
        back?.opacity  = 0.0
    }

    // MARK: - Dim view (behind sidebar, over video)

    private func setupDimView() {
        dimView = UIView()
        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dimView.alpha = 0
        dimView.frame = view.bounds
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(dimView)
    }

    // MARK: - Sidebar

    private func setupSidebar() {
        sidebarVC = SidebarViewController()
        sidebarVC.model    = model
        sidebarVC.onClose  = { [weak self] in self?.closeSidebar() }
        sidebarVC.onCancel = { [weak self] in self?.model.cancelPreview() }
        sidebarVC.onOpenSettings = { [weak self] in
            self?.closeSidebar()
            self?.presentSettings()
        }

        addChild(sidebarVC)
        let w = Self.sidebarWidth
        sidebarVC.view.frame = CGRect(x: -w, y: 0, width: w, height: view.bounds.height)
        sidebarVC.view.autoresizingMask = [.flexibleHeight]
        // Hidden when closed: UIVisualEffectView renders even when off-screen,
        // which creates a visible frosted-glass seam at the screen edge.
        sidebarVC.view.isHidden = true
        view.addSubview(sidebarVC.view)
        sidebarVC.didMove(toParent: self)
    }

    func openSidebar() {
        guard !sidebarVisible else { return }
        sidebarVisible = true
        sidebarVC.view.isHidden = false   // un-hide before animating in

        UIView.animate(withDuration: 0.42, delay: 0,
                       usingSpringWithDamping: 0.88, initialSpringVelocity: 0,
                       options: .curveEaseOut) {
            self.sidebarVC.view.frame.origin.x = 0
            self.dimView.alpha = 1
        }
        // Slide caption + minimap right so they clear the sidebar edge
        withAnimation(.spring(duration: 0.42, bounce: 0.12)) {
            model.captionOffset = Self.sidebarWidth
        }

        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    func closeSidebar() {
        guard sidebarVisible else { return }
        sidebarVisible = false

        UIView.animate(withDuration: 0.32, delay: 0,
                       usingSpringWithDamping: 0.92, initialSpringVelocity: 0,
                       options: .curveEaseIn,
                       animations: {
                           self.sidebarVC.view.frame.origin.x = -Self.sidebarWidth
                           self.dimView.alpha = 0
                       },
                       completion: { _ in
                           // Hide after animation so the blur doesn't render off-screen
                           self.sidebarVC.view.isHidden = true
                       })
        // Slide caption back to its resting position
        withAnimation(.spring(duration: 0.32, bounce: 0.12)) {
            model.captionOffset = 0
        }

        // Return focus to PlayerViewController
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        becomeFirstResponder()
    }

    // Route focus into the sidebar when it's open; nowhere specific when closed
    // (PlayerViewController handles everything via key commands / pressesBegan)
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        sidebarVisible ? [sidebarVC] : []
    }

    // MARK: - Settings (Scott Goldman's requested customization + paywall)

    private func presentSettings() {
        let settings = SettingsView()
        present(UIHostingController(rootView: settings), animated: true)
    }

    // MARK: - SwiftUI overlay

    private func setupOverlay() {
        let overlay = PlayerOverlayView(model: model)
        overlayController = UIHostingController(rootView: overlay)
        overlayController.view.backgroundColor = .clear
        overlayController.view.isUserInteractionEnabled = false

        addChild(overlayController)
        view.addSubview(overlayController.view)
        overlayController.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            overlayController.view.topAnchor.constraint(equalTo: view.topAnchor),
            overlayController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlayController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlayController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        overlayController.didMove(toParent: self)
    }

    // MARK: - Input (UIKeyCommand + pressesBegan)
    //
    // UIKeyCommand fires for simulator keyboard; pressesBegan fires for the
    // physical Siri Remote. Both call the same private action methods.
    // The 80 ms debounce in `debounced` prevents double-execution.

    // When the sidebar is open: expose only Escape (to close it) and let the
    // tvOS focus engine drive Up/Down/Select inside the table view.
    override var keyCommands: [UIKeyCommand]? {
        if sidebarVisible {
            return [
                UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(kClose)),
            ]
        }
        return [
            UIKeyCommand(input: UIKeyCommand.inputLeftArrow,  modifierFlags: [], action: #selector(kLeft)),
            UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(kRight)),
            UIKeyCommand(input: UIKeyCommand.inputUpArrow,    modifierFlags: [], action: #selector(kOpen)),
            UIKeyCommand(input: " ",                          modifierFlags: [], action: #selector(kOpen)),
        ]
    }

    @objc private func kLeft()  { debounced { self.model.prev() } }
    @objc private func kRight() { debounced { self.model.next() } }
    @objc private func kOpen()  { debounced { self.openSidebar() } }
    @objc private func kClose() { debounced { self.closeSidebar() } }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if sidebarVisible {
            for press in presses where press.type == .menu { closeSidebar(); return }
            super.pressesBegan(presses, with: event)
            return
        }
        for press in presses {
            switch press.type {
            case .leftArrow:            debounced { self.model.prev() }
            case .rightArrow:           debounced { self.model.next() }
            case .upArrow, .playPause:  debounced { self.openSidebar() }
            case .select:               debounced { self.recordDevTap() }
            default: break
            }
        }
        super.pressesBegan(presses, with: event)
    }
}
