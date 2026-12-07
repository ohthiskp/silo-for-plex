// Astra's own mpv player core: the iPhone and Apple TV host.
// Written for Astra from a functional specification; no third-party code.
//
// The picture lives in a view at the very bottom of the app's window, under
// the root view controller's (clear) view and so under the SwiftUI controls.

#if os(iOS) || os(tvOS)
  import AVFoundation
  import UIKit

  /// A plain, non-interactive view whose layer holds the video layer.
  final class AstraVideoHostView: UIView {
    let videoLayer: AstraVideoLayer

    init(frame: CGRect, videoLayer: AstraVideoLayer) {
      self.videoLayer = videoLayer
      super.init(frame: frame)
      backgroundColor = .black
      isUserInteractionEnabled = false
      layer.addSublayer(videoLayer)
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
      super.layoutSubviews()
      fillVideo()
    }

    func fillVideo() {
      withoutAnimation {
        videoLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        videoLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
      }
    }
  }

  final class MpvPlayerCore: MpvEngine {
    private weak var window: UIWindow?
    private(set) var hostView: AstraVideoHostView?
    private var videoLayer: AstraVideoLayer?
    private var blanking: UIView?
    private var observers: [NSObjectProtocol] = []
    private(set) var wantsVisible = false
    private var lastPeak = 0.0
    private var disposed = false
    #if os(tvOS)
      private let displayModes = TVDisplayModeController()
    #endif

    /// The layer mpv renders into (for Picture in Picture).
    var sampleBufferDisplayLayer: AVSampleBufferDisplayLayer? { videoLayer }

    // MARK: Start

    func initialize(in window: UIWindow) -> Bool {
      if isRunning { return true }
      guard !disposed else { return false }
      let video = AstraVideoLayer.make()
      video.contentsScale = Self.scale(for: window)
      let host = AstraVideoHostView(frame: window.bounds, videoLayer: video)
      self.window = window
      videoLayer = video
      hostView = host
      withoutAnimation {
        window.insertSubview(host, at: 0)
        host.fillVideo()
      }
      guard startMpv(rendering: video) else {
        host.removeFromSuperview()
        hostView = nil
        videoLayer = nil
        return false
      }
      watchLifecycle(window)
      #if os(iOS)
        ExternalScreenRouter.shared.attach(self)
      #endif
      return true
    }

    private static func scale(for window: UIWindow?) -> CGFloat {
      #if os(iOS)
        let screen = window?.windowScene?.screen ?? window?.screen
      #else
        let screen = window?.screen
      #endif
      if let screen {
        if screen.nativeScale > 0 { return screen.nativeScale }
        if screen.scale > 0 { return screen.scale }
      }
      return window?.traitCollection.displayScale ?? 2
    }

    // MARK: Visibility and layout

    func setVisible(_ visible: Bool) {
      wantsVisible = visible
      #if os(iOS)
        if visible { ExternalScreenRouter.shared.place(self) }
      #endif
      withoutAnimation {
        hostView?.isHidden = !visible
        if !visible { blanking?.isHidden = true }
      }
    }

    func updateFrame(_ rect: CGRect? = nil) {
      guard let hostView else { return }
      withoutAnimation {
        hostView.frame = rect ?? hostView.superview?.bounds ?? window?.bounds ?? hostView.frame
        hostView.fillVideo()
        if let window { blanking?.frame = window.bounds }
        videoLayer?.contentsScale = Self.scale(for: hostView.window ?? window)
      }
      #if os(iOS)
        applyEDR()
      #endif
    }

    /// Burns subtitles into the picture while in Picture in Picture, where
    /// the separate subtitle layer isn't shown.
    func setPipSubtitleCompositing(_ enabled: Bool) {
      #if os(iOS)
        setRendererOption("avfoundation-pip-composite-osd", enabled ? "yes" : "no")
      #endif
    }

    // MARK: External screens (iPhone and iPad)

    #if os(iOS)
      /// Moves the picture to `externalRoot` (phone shows black, controls stay
      /// on the phone), or back to the phone when it's nil.
      func placeVideo(on externalRoot: UIView?) {
        guard let hostView, let window else { return }
        withoutAnimation {
          if wantsVisible, !isPipActive, !isPipStarting, let externalRoot {
            if hostView.superview !== externalRoot {
              hostView.removeFromSuperview()
              externalRoot.insertSubview(hostView, at: 0)
            }
            hostView.frame = externalRoot.bounds
            hostView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            let cover = blanking ?? Self.makeBlanking()
            blanking = cover
            cover.frame = window.bounds
            cover.isHidden = false
            if cover.superview !== window { window.insertSubview(cover, at: 0) }
          } else {
            if wantsVisible, hostView.superview !== window {
              hostView.removeFromSuperview()
              window.insertSubview(hostView, at: 0)
            }
            blanking?.removeFromSuperview()
            blanking = nil
          }
          hostView.isHidden = !wantsVisible
        }
        updateFrame()
      }

      private static func makeBlanking() -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        return view
      }
    #endif

    // MARK: HDR

    override func hostPeakBrightnessChanged(_ peak: Double) {
      lastPeak = peak
      #if os(iOS)
        applyEDR()
      #endif
    }

    override func hostHDRSettingChanged() {
      #if os(iOS)
        applyEDR()
      #else
        scheduleDisplayMatch()
      #endif
    }

    override func hostDolbyVisionOutputChanged() {
      #if os(tvOS)
        scheduleDisplayMatch()
      #endif
    }

    override func hostApplyVideoGravity(_ gravity: AVLayerVideoGravity) {
      withoutAnimation { videoLayer?.videoGravity = gravity }
    }

    #if os(iOS)
      private func applyEDR() {
        let on = hdrEnabled && lastPeak > 1.0
        withoutAnimation { videoLayer?.setExtendedRange(on) }
      }
    #endif

    // MARK: Apple TV display matching

    override func hostVideoSignalChanged() {
      #if os(tvOS)
        scheduleDisplayMatch()
      #endif
    }

    #if os(tvOS)
      private func scheduleDisplayMatch() {
        displayModes.scheduleEvaluation { [weak self] in self?.matchDisplay() }
      }

      private func matchDisplay() {
        guard !disposed, let target = hostView?.window ?? window else { return }
        let (signal, held) = videoSignal
        guard !held else { return }
        let modes = AVPlayer.availableHDRModes
        let plan = TVDisplayPlanner.plan(
          signal: signal, hdrEnabled: hdrEnabled, dolbyVisionAllowed: dolbyVisionOutputAllowed,
          conversionMode: dolbyVisionConversionMode, supportsHDR10: modes.contains(.hdr10),
          supportsHLG: modes.contains(.hlg))
        displayModes.commit(plan, on: target)
      }
    #endif

    /// Apple TV: calls back once any HDMI mode switch for this file is done.
    func awaitDisplayModeSwitch(extraDelayMs: Int, completion: @escaping () -> Void) {
      #if os(tvOS)
        displayModes.awaitSwitch(on: hostView?.window ?? window, extraDelayMs: extraDelayMs, completion: completion)
      #else
        completion()
      #endif
    }

    // MARK: App lifecycle

    private func watchLifecycle(_ window: UIWindow) {
      let center = NotificationCenter.default
      #if os(iOS)
        let scene = window.windowScene
        observers.append(
          center.addObserver(forName: UIScene.didEnterBackgroundNotification, object: scene, queue: .main) {
            [weak self] _ in self?.enteredBackground()
          })
        observers.append(
          center.addObserver(forName: UIScene.willEnterForegroundNotification, object: scene, queue: .main) {
            [weak self] _ in self?.returningToForeground()
          })
        observers.append(
          center.addObserver(forName: UIScene.didActivateNotification, object: scene, queue: .main) {
            [weak self] _ in self?.becameActive()
          })
      #else
        observers.append(
          center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
          ) { [weak self] _ in self?.enteredBackground() })
        observers.append(
          center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
          ) { [weak self] _ in self?.returningToForeground() })
      #endif
    }

    /// Video decoding stops in the background (sound carries on) unless
    /// Picture in Picture is showing it.
    private func enteredBackground() {
      guard isRunning else { return }
      setBackgrounded(true)
      if !isPipActive && !isPipStarting { setProperty("vid", value: "no") }
    }

    private func returningToForeground() {
      guard isRunning else { return }
      setBackgrounded(false)
      if !isPipActive { setProperty("vid", value: "auto") }
    }

    #if os(iOS)
      private func becameActive() {
        guard isRunning else { return }
        setBackgrounded(false)
        guard !isPipActive else { return }
        setProperty("vid", value: "auto")
        ExternalScreenRouter.shared.place(self)
        videoLayer?.recoverIfNeeded()
        applyEDR()
        if isPaused { forceDraw() }
      }
    #endif

    // MARK: Teardown

    func dispose(preserveDisplayCriteria: Bool = false) {
      guard !disposed else { return }
      disposed = true
      #if os(tvOS)
        // Cleared right now: a late clear would leave the TV in the last
        // film's mode once this player is gone.
        if !preserveDisplayCriteria { displayModes.clear(on: hostView?.window ?? window) }
        displayModes.cancelWaiting()
      #endif
      observers.forEach { NotificationCenter.default.removeObserver($0) }
      observers = []
      #if os(iOS)
        ExternalScreenRouter.shared.detach(self)
      #endif
      shutDownEngine(waitForDestroy: false)
      withoutAnimation {
        hostView?.removeFromSuperview()
        blanking?.removeFromSuperview()
      }
      hostView = nil
      blanking = nil
      videoLayer = nil
      wantsVisible = false
    }

    deinit {
      observers.forEach { NotificationCenter.default.removeObserver($0) }
      shutDownEngine(waitForDestroy: false)
      let views = [hostView, blanking].compactMap { $0 }
      if !views.isEmpty {
        DispatchQueue.main.async { views.forEach { $0.removeFromSuperview() } }
      }
    }
  }
#endif
