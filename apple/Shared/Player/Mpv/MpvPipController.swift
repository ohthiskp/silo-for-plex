// Astra's own mpv player core: iPhone Picture in Picture.
// Written for Astra from a functional specification; no third-party code.

import AVFoundation
import Foundation

#if os(iOS)
  import AVKit
#endif

/// The player side of Picture in Picture. Every call arrives on the main thread.
protocol MpvPipDelegate: AnyObject {
  func pipWillStart()
  func pipDidStart()
  func pipDidStop(restored: Bool)
  func pipDidFailToStart(error: Error?)
  func pipSetPlaying(_ playing: Bool)
  func pipSkip(byInterval seconds: Double, completion: @escaping () -> Void)
  var isPipPlaying: Bool { get }
  var pipDuration: Double { get }
  var pipPosition: Double { get }
}

#if os(iOS)
  /// Drives AVKit's Picture in Picture on the layer mpv draws into.
  final class MpvPipController: NSObject {
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    weak var delegate: MpvPipDelegate?

    private weak var layer: AVSampleBufferDisplayLayer?
    private var system: AVPictureInPictureController?
    private var callbacks: PipCallbacks?
    private var autoStart = false
    private var tornDown = false

    // Session state
    private var expectingSystemStart = false
    private var pendingStart: ((Bool) -> Void)?
    private var startGeneration = 0
    private var sessionActive = false
    private var restoredThisSession = false

    // Timeline
    private var timelineTimer: Timer?
    private var shownStart: CMTime?
    private var shownDuration: Double?
    private var shownPosition: Double?

    private static let readinessInterval = 0.05
    private static let readinessTries = 40
    private static let startTimeout = 3.0

    init(sampleBufferDisplayLayer: AVSampleBufferDisplayLayer) {
      layer = sampleBufferDisplayLayer
      super.init()
      let session = AVAudioSession.sharedInstance()
      do {
        try session.setCategory(.playback, mode: .moviePlayback)
        try session.setActive(true)
      } catch {
        MpvLog.error("PiP audio session: \(error.localizedDescription)")
      }
      let callbacks = PipCallbacks(owner: self)
      self.callbacks = callbacks
      let source = AVPictureInPictureController.ContentSource(
        sampleBufferDisplayLayer: sampleBufferDisplayLayer, playbackDelegate: callbacks)
      let controller = AVPictureInPictureController(contentSource: source)
      controller.delegate = callbacks
      controller.canStartPictureInPictureAutomaticallyFromInline = autoStart
      system = controller
    }

    deinit {
      timelineTimer?.invalidate()
      if let pendingStart {
        DispatchQueue.main.async { pendingStart(false) }
      }
    }

    // MARK: Public

    func setAutoStart(_ enabled: Bool) {
      guard !tornDown else { return }
      if enabled && !autoStart { expectingSystemStart = false }
      autoStart = enabled
      system?.canStartPictureInPictureAutomaticallyFromInline = enabled
    }

    /// Diagnostic only: mpv's renderer owns the layer's clock.
    func warmLayer(currentTime: Double, isPlaying: Bool) {
      MpvLog.debug("PiP warm at \(currentTime), playing \(isPlaying)")
    }

    func startPip(waitForFrame: Bool = true, completion: @escaping (Bool) -> Void) {
      guard !tornDown, system != nil else {
        completion(false)
        return
      }
      guard pendingStart == nil else {
        completion(false)
        return
      }
      pendingStart = completion
      startGeneration += 1
      pollReadiness(generation: startGeneration, triesLeft: Self.readinessTries, waitForFrame: waitForFrame)
    }

    func stopPip() {
      finishPendingStart(false)
      expectingSystemStart = false
      system?.stopPictureInPicture()
    }

    func invalidatePlaybackState() {
      guard !tornDown else { return }
      system?.invalidatePlaybackState()
    }

    func teardown() {
      guard !tornDown else { return }
      finishPendingStart(false)
      tornDown = true
      sessionActive = false
      expectingSystemStart = false
      restoredThisSession = false
      stopTimeline()
      if let system {
        system.delegate = nil
        system.canStartPictureInPictureAutomaticallyFromInline = false
        system.stopPictureInPicture()
      }
      system = nil
      callbacks?.owner = nil
      delegate = nil
    }

    // MARK: Starting

    private func isReady(waitForFrame: Bool) -> Bool {
      guard let system, system.isPictureInPicturePossible, let layer, layer.controlTimebase != nil else {
        return false
      }
      if waitForFrame, #available(iOS 17.4, *) { return layer.isReadyForDisplay }
      return true
    }

    private func pollReadiness(generation: Int, triesLeft: Int, waitForFrame: Bool) {
      guard generation == startGeneration, pendingStart != nil, !tornDown else { return }
      if isReady(waitForFrame: waitForFrame) {
        system?.startPictureInPicture()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startTimeout) { [weak self] in
          self?.startTimedOut(generation: generation)
        }
        return
      }
      guard triesLeft > 0 else {
        finishPendingStart(false)
        return
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.readinessInterval) { [weak self] in
        self?.pollReadiness(generation: generation, triesLeft: triesLeft - 1, waitForFrame: waitForFrame)
      }
    }

    private func startTimedOut(generation: Int) {
      guard generation == startGeneration, pendingStart != nil else { return }
      stopTimeline()
      system?.stopPictureInPicture()
      finishPendingStart(false)
    }

    private func finishPendingStart(_ started: Bool) {
      guard let done = pendingStart else { return }
      pendingStart = nil
      startGeneration += 1
      done(started)
    }

    // MARK: AVKit callbacks (main thread)

    fileprivate func willStart(_ controller: AVPictureInPictureController) {
      guard controller === system, !tornDown else { return }
      expectingSystemStart = true
      startTimeline()
      delegate?.pipWillStart()
    }

    fileprivate func didStart(_ controller: AVPictureInPictureController) {
      guard controller === system, !tornDown else { return }
      guard expectingSystemStart || pendingStart != nil else {
        // Nobody asked for this one.
        controller.stopPictureInPicture()
        return
      }
      expectingSystemStart = false
      sessionActive = true
      restoredThisSession = false
      finishPendingStart(true)
      delegate?.pipDidStart()
    }

    fileprivate func failedToStart(_ controller: AVPictureInPictureController, error: Error) {
      guard controller === system, !tornDown else { return }
      guard expectingSystemStart || pendingStart != nil else { return }
      expectingSystemStart = false
      stopTimeline()
      delegate?.pipDidFailToStart(error: error)
      finishPendingStart(false)
    }

    fileprivate func didStop(_ controller: AVPictureInPictureController) {
      guard controller === system, !tornDown else { return }
      stopTimeline()
      guard sessionActive else { return }
      sessionActive = false
      let restored = restoredThisSession
      restoredThisSession = false
      delegate?.pipDidStop(restored: restored)
    }

    fileprivate func restoreInterface(_ controller: AVPictureInPictureController) -> Bool {
      let answer = controller === system && !tornDown && sessionActive && delegate != nil
      if answer { restoredThisSession = true }
      return answer
    }

    fileprivate func setPlaying(_ controller: AVPictureInPictureController, _ playing: Bool) {
      guard controller === system, !tornDown else { return }
      delegate?.pipSetPlaying(playing)
    }

    fileprivate func skip(_ controller: AVPictureInPictureController, by interval: CMTime, done: @escaping () -> Void) {
      guard controller === system, !tornDown, let delegate else {
        done()
        return
      }
      delegate.pipSkip(byInterval: interval.seconds, completion: done)
    }

    fileprivate func isPaused(_ controller: AVPictureInPictureController) -> Bool {
      guard let delegate else { return true }
      return !delegate.isPipPlaying
    }

    // MARK: Timeline (mpv presents on a free-running clock)

    fileprivate func timeRange(_ controller: AVPictureInPictureController) -> CMTimeRange {
      guard let timebase = layer?.controlTimebase, let delegate, delegate.pipDuration > 0 else {
        shownStart = nil
        shownDuration = nil
        shownPosition = nil
        return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
      }
      let length = delegate.pipDuration
      let position = min(max(delegate.pipPosition, 0), length)
      let now = CMTimebaseGetTime(timebase)
      let start = CMTimeSubtract(now, CMTime(seconds: position, preferredTimescale: 1_000_000_000))
      shownStart = start
      shownDuration = length
      shownPosition = position
      return CMTimeRange(start: start, duration: CMTime(seconds: length, preferredTimescale: 1_000_000_000))
    }

    private func startTimeline() {
      stopTimeline()
      let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.checkDrift() }
      RunLoop.main.add(timer, forMode: .common)
      timelineTimer = timer
    }

    private func stopTimeline() {
      timelineTimer?.invalidate()
      timelineTimer = nil
    }

    private func checkDrift() {
      guard !tornDown, let delegate else { return }
      let length = delegate.pipDuration
      guard let start = shownStart else {
        if length > 0 { invalidatePlaybackState() }
        return
      }
      if let shownDuration, abs(shownDuration - length) > 0.001 {
        invalidatePlaybackState()
        return
      }
      let actual = min(max(delegate.pipPosition, 0), max(length, 0))
      let shown: Double
      if delegate.isPipPlaying, let timebase = layer?.controlTimebase {
        shown = CMTimeSubtract(CMTimebaseGetTime(timebase), start).seconds
      } else {
        shown = shownPosition ?? actual
      }
      if abs(shown - actual) > 0.25 { invalidatePlaybackState() }
    }
  }

  /// AVKit's delegates, kept apart so AVKit never holds the controller itself.
  private final class PipCallbacks: NSObject, AVPictureInPictureControllerDelegate,
    AVPictureInPictureSampleBufferPlaybackDelegate
  {
    weak var owner: MpvPipController?

    init(owner: MpvPipController) { self.owner = owner }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
      owner?.willStart(controller)
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
      owner?.didStart(controller)
    }

    func pictureInPictureController(
      _ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error
    ) {
      owner?.failedToStart(controller, error: error)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
      owner?.didStop(controller)
    }

    func pictureInPictureController(
      _ controller: AVPictureInPictureController,
      restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
      completionHandler(owner?.restoreInterface(controller) ?? false)
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
      owner?.setPlaying(controller, playing)
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
      owner?.timeRange(controller) ?? CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
      owner?.isPaused(controller) ?? true
    }

    func pictureInPictureController(
      _ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    func pictureInPictureController(
      _ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
      completion completionHandler: @escaping () -> Void
    ) {
      if let owner { owner.skip(controller, by: skipInterval, done: completionHandler) } else { completionHandler() }
    }
  }
#else
  /// Apple TV has no Picture in Picture here: a stand-in that does nothing.
  final class MpvPipController: NSObject {
    static var isSupported: Bool { false }
    weak var delegate: MpvPipDelegate?

    init(sampleBufferDisplayLayer: AVSampleBufferDisplayLayer) { super.init() }

    func setAutoStart(_ enabled: Bool) {}
    func warmLayer(currentTime: Double, isPlaying: Bool) {}
    func startPip(waitForFrame: Bool = true, completion: @escaping (Bool) -> Void) { completion(false) }
    func stopPip() {}
    func invalidatePlaybackState() {}
    func teardown() {}
  }
#endif
