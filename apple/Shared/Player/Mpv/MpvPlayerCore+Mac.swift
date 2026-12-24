// Astra's own mpv player core: the Mac host.
// Written for Astra from a functional specification; no third-party code.
//
// The picture sits at the very bottom of the player window's content view
// (a plain layer-backed NSView), under the transparent SwiftUI controls.

#if os(macOS)
  import AppKit
  import AVFoundation

  final class MpvPlayerCore: MpvEngine {
    private weak var window: NSWindow?
    private var container: AstraVideoContainerLayer?
    private var videoLayer: AstraVideoLayer?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var activity: NSObjectProtocol?
    private var wantsVisible = false
    private var occluded = false
    private var screensAsleep = false
    private var playing = true
    private var lastPeak = 0.0
    private var disposed = false

    // MARK: Start

    func initialize(in window: NSWindow) -> Bool {
      if isRunning { return true }
      guard !disposed, let content = window.contentView else { return false }
      content.wantsLayer = true
      guard let hostLayer = content.layer else { return false }

      let video = AstraVideoLayer.make()
      let box = AstraVideoContainerLayer(video: video)
      box.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
      self.window = window
      videoLayer = video
      container = box
      applyScale()
      withoutAnimation {
        hostLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        hostLayer.isOpaque = true
        attach(to: hostLayer, bounds: content.bounds)
      }

      guard startMpv(rendering: video) else {
        withoutAnimation { box.removeFromSuperlayer() }
        container = nil
        videoLayer = nil
        return false
      }
      watchWindow(window)
      return true
    }

    private func attach(to hostLayer: CALayer, bounds: CGRect) {
      guard let container else { return }
      if container.superlayer !== hostLayer || hostLayer.sublayers?.first !== container {
        container.removeFromSuperlayer()
        hostLayer.insertSublayer(container, at: 0)
      }
      container.frame = bounds
      container.fillVideo()
    }

    private func applyScale() {
      let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
      container?.contentsScale = scale
      videoLayer?.contentsScale = scale
    }

    // MARK: Visibility

    func setVisible(_ visible: Bool, restoreWhenWindowVisible: Bool = false) {
      guard isRunning, !isPipActive else { return }
      if visible {
        setBackgrounded(false)
        if !wantsVisible, let content = window?.contentView, let hostLayer = content.layer {
          withoutAnimation { attach(to: hostLayer, bounds: content.bounds) }
        }
        wantsVisible = true
        holdActivity(true)
        refreshHidden()
        recoverPicture()
      } else {
        wantsVisible = false
        setBackgrounded(true)
        holdActivity(false)
        refreshHidden()
      }
    }

    /// Only tracks the power assertion: playing keeps the Mac awake.
    func setPaused(_ paused: Bool) {
      playing = !paused
      holdActivity(!paused && wantsVisible)
    }

    func updateFrame(_ rect: CGRect? = nil) {
      guard let content = window?.contentView else { return }
      withoutAnimation {
        container?.frame = rect ?? content.bounds
        applyScale()
        container?.fillVideo()
      }
    }

    private func refreshHidden() {
      let hidden = !wantsVisible || occluded || screensAsleep
      withoutAnimation { container?.isHidden = hidden }
    }

    private func holdActivity(_ hold: Bool) {
      if hold {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
          options: [.userInitiated, .latencyCritical], reason: "Video playback")
      } else if let current = activity {
        ProcessInfo.processInfo.endActivity(current)
        activity = nil
      }
    }

    private func recoverPicture() {
      guard let videoLayer, container?.isHidden == false || isPipActive else { return }
      if videoLayer.recoverIfNeeded(), isPaused { forceDraw() }
    }

    // MARK: Window and system changes

    private func watchWindow(_ window: NSWindow) {
      let center = NotificationCenter.default
      let relayout: (Notification) -> Void = { [weak self] _ in self?.updateFrame() }
      for name in [
        NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
        NSWindow.didChangeBackingPropertiesNotification,
      ] {
        observers.append(center.addObserver(forName: name, object: window, queue: .main, using: relayout))
      }
      observers.append(
        center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) {
          [weak self] _ in self?.occlusionChanged()
        })

      let workspace = NSWorkspace.shared.notificationCenter
      workspaceObservers.append(
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) {
          [weak self] _ in self?.screensSlept()
        })
      workspaceObservers.append(
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) {
          [weak self] _ in self?.screensWoke()
        })
    }

    private func occlusionChanged() {
      guard isRunning, !isPipActive, let window else { return }
      let visible = window.occlusionState.contains(.visible)
      if !visible {
        occluded = true
        refreshHidden()
        setBackgrounded(true)
        holdActivity(false)
      } else {
        occluded = false
        guard !screensAsleep else { return }
        refreshHidden()
        recoverPicture()
        if wantsVisible { setBackgrounded(false) }
        if playing && wantsVisible { holdActivity(true) }
      }
    }

    private func screensSlept() {
      guard isRunning else { return }
      screensAsleep = true
      refreshHidden()
      setBackgrounded(true)
      holdActivity(false)
    }

    private func screensWoke() {
      guard isRunning else { return }
      screensAsleep = false
      if isPipActive {
        setBackgrounded(false)
        return
      }
      if let window, !window.occlusionState.contains(.visible) { return }
      occluded = false
      refreshHidden()
      if wantsVisible { setBackgrounded(false) }
      if playing && wantsVisible { holdActivity(true) }
      recoverPicture()
    }

    // MARK: HDR

    override func hostPeakBrightnessChanged(_ peak: Double) {
      lastPeak = peak
      applyEDR()
    }

    override func hostHDRSettingChanged() { applyEDR() }

    private func applyEDR() {
      let on = hdrEnabled && lastPeak > 1.0
      withoutAnimation { videoLayer?.setExtendedRange(on) }
    }

    override func hostApplyVideoGravity(_ gravity: AVLayerVideoGravity) {
      withoutAnimation { videoLayer?.videoGravity = gravity }
    }

    // MARK: Teardown

    /// Hide now, destroy mpv off the main thread, and only take the layers
    /// out a moment after mpv's output is gone: removing a live video layer
    /// mid-teardown can stall the window server.
    func dispose() {
      guard !disposed else { return }
      disposed = true
      holdActivity(false)
      observers.forEach { NotificationCenter.default.removeObserver($0) }
      workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
      observers = []
      workspaceObservers = []
      let box = container
      withoutAnimation { box?.isHidden = true }
      container = nil
      videoLayer = nil
      wantsVisible = false

      let removeLayers = {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
          withoutAnimation { box?.removeFromSuperlayer() }
        }
      }
      if !shutDownEngine(waitForDestroy: false, afterDestroy: removeLayers) {
        removeLayers()
      }
    }

    deinit {
      if let activity { ProcessInfo.processInfo.endActivity(activity) }
      observers.forEach { NotificationCenter.default.removeObserver($0) }
      workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
      let box = container
      if shutDownEngine(waitForDestroy: false, afterDestroy: {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { withoutAnimation { box?.removeFromSuperlayer() } }
      }) == false {
        DispatchQueue.main.async { withoutAnimation { box?.removeFromSuperlayer() } }
      }
    }
  }
#endif
