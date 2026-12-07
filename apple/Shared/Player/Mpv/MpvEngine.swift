// Astra's own mpv player core: the part every platform shares.
// Written for Astra from a functional specification; no third-party code.
//
// One engine owns one mpv instance. The main thread talks to it through
// non-blocking requests; mpv's events are drained on a private serial queue
// and handed back to the delegate on the main thread, in order.

import AVFoundation
import Foundation
import Libmpv

/// What a TV needs to know to pick its HDMI mode, gathered from mpv.
struct MpvVideoSignal: Equatable {
  var containerFps = 0.0
  var measuredFps = 0.0
  var deinterlacing = false
  var inverseTelecine = false
  var width = 0
  var height = 0
  var sigPeak = 0.0
  var gamma: String?
  var primaries: String?
  var matrix: String?
  var dvProfile = 0
  var dvLevel = 0
}

/// The thing mpv's wakeup callback points at. It only ever holds the engine
/// weakly, and is cut loose before mpv is destroyed, so a late wakeup can't
/// reach a freed engine or a newer one.
private final class WakeupLink {
  private let lock = NSLock()
  private weak var target: MpvEngine?

  init(_ engine: MpvEngine) { target = engine }

  var engine: MpvEngine? { lock.withLock { target } }
  func cut() { lock.withLock { target = nil } }
}

private func astraMpvWakeup(_ context: UnsafeMutableRawPointer?) {
  guard let context else { return }
  Unmanaged<WakeupLink>.fromOpaque(context).takeUnretainedValue().engine?.mpvWokeUp()
}

/// Overloads so the end-file reason reads the same whichever way the C header
/// declares the field.
private func endFileReasonCode(_ value: Int32) -> Int { Int(value) }
private func endFileReasonCode(_ value: mpv_end_file_reason) -> Int { Int(value.rawValue) }

class MpvEngine: NSObject {
  weak var delegate: MpvPlayerDelegate?

  // MARK: Shared state (guarded by `lock`)

  let lock = NSLock()
  private var handle: OpaquePointer?
  private var finished = false
  private var link: Unmanaged<WakeupLink>?
  private var drainQueued = false
  private var nextReplyID: UInt64 = 1
  private var pending: [UInt64: PendingRequest] = [:]
  private var backgrounded = false
  private var pipActive = false
  private var pipStarting = false

  private var cachedTime = 0.0
  private var cachedDuration = 0.0
  private var cachedWidth = 0.0
  private var cachedHeight = 0.0

  private var pauseWrites: [PauseWrite] = []
  private var confirmedPause = true
  private var pauseObservations: UInt64 = 0
  private var pauseWriteCounter: UInt64 = 0
  private var newestAppliedPauseWrite: UInt64 = 0

  private var signalState = MpvVideoSignal()
  private var signalHeld = true

  private var hdrOn = true
  private var dolbyVisionOutputOn = true
  private var dvMode = "auto"
  private var dvLogging = false

  // MARK: Event-queue-only state

  let eventQueue = DispatchQueue(label: "app.astra.mpv.events", qos: .userInitiated)
  private let queueKey = DispatchSpecificKey<ObjectIdentifier>()
  private var currentSource: Int64?
  private var holdingAfterError = false
  private var heldDeliveries: [(MpvPlayerDelegate) -> Void] = []
  private var heldCount = 0
  private var replayOrder: [String] = []
  private var replayValues: [String: (value: Any?, source: Int64?)] = [:]

  /// Reply ids at or above this belong to the core's own observations.
  private static let internalObservationBase: UInt64 = 1 << 40

  private static let liveWhileBackgrounded: Set<String> = [
    "pause", "eof-reached", "paused-for-cache", "time-pos", "duration", "seekable",
    "track-list", "aid", "sid", "secondary-sid",
  ]

  private enum PendingRequest {
    case write((Result<Void, Error>) -> Void)
    case command((Result<Int64?, Error>) -> Void)
    case silent
  }

  private struct PauseWrite {
    let serial: UInt64
    let value: Bool
    let observationsAtStart: UInt64
  }

  override init() {
    super.init()
    eventQueue.setSpecific(key: queueKey, value: ObjectIdentifier(self))
  }

  // MARK: Read-only state for the app and PiP

  var timePos: Double { lock.withLock { cachedTime } }
  var duration: Double { lock.withLock { cachedDuration } }
  var isPaused: Bool { lock.withLock { pauseWrites.last?.value ?? confirmedPause } }
  var videoSize: CGSize { lock.withLock { CGSize(width: cachedWidth, height: cachedHeight) } }

  var isPipActive: Bool {
    get { lock.withLock { pipActive } }
    set { lock.withLock { pipActive = newValue } }
  }

  var isPipStarting: Bool {
    get { lock.withLock { pipStarting } }
    set { lock.withLock { pipStarting = newValue } }
  }

  var isRunning: Bool { lock.withLock { handle != nil && !finished } }
  var isFinished: Bool { lock.withLock { finished } }
  var hdrEnabled: Bool { lock.withLock { hdrOn } }
  var dolbyVisionOutputAllowed: Bool { lock.withLock { dolbyVisionOutputOn } }
  var dolbyVisionConversionMode: String { lock.withLock { dvMode } }
  var isBackgrounded: Bool { lock.withLock { backgrounded } }

  /// The latest video facts, and whether they're held between files.
  var videoSignal: (signal: MpvVideoSignal, held: Bool) { lock.withLock { (signalState, signalHeld) } }

  // MARK: Hooks for the platform hosts

  /// Event queue: something the TV display mode depends on changed.
  func hostVideoSignalChanged() {}
  /// Main thread: the content's peak brightness changed (EDR).
  func hostPeakBrightnessChanged(_ peak: Double) {}
  /// Main thread: the HDR switch changed.
  func hostHDRSettingChanged() {}
  /// Main thread: Dolby Vision output was allowed or refused.
  func hostDolbyVisionOutputChanged() {}
  /// Main thread: how the picture should fill the layer.
  func hostApplyVideoGravity(_ gravity: AVLayerVideoGravity) {}

  // MARK: Starting mpv

  /// The audio outputs mpv tries, in order, on this platform.
  private static var audioOutputList: String? {
    #if os(macOS)
      return "coreaudio,avfoundation"
    #elseif os(tvOS)
      if #available(tvOS 26.0, *) { return "spatial," }
      return nil
    #else
      if #available(iOS 26.0, *) { return "spatial,avfoundation,audiounit" }
      return "avfoundation,audiounit"
    #endif
  }

  /// Creates and starts mpv drawing into `layer`. False when anything fails.
  func startMpv(rendering layer: AVSampleBufferDisplayLayer) -> Bool {
    if isRunning { return true }
    if isFinished { return false }
    exportDolbyVisionEnvironment()
    guard let mpv = mpv_create() else {
      MpvLog.error("mpv_create failed")
      return false
    }
    mpv_request_log_messages(mpv, MpvLog.verbose ? "v" : "warn")

    func option(_ name: String, _ value: String) {
      let status = mpv_set_option_string(mpv, name, value)
      if status < 0 { MpvLog.error("option \(name)=\(value): \(MpvCoreError.status(status).localizedDescription)") }
    }

    #if os(macOS)
      option("ytdl", "no")
    #endif
    if let outputs = Self.audioOutputList { option("ao", outputs) }

    var layerAddress = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
    let widStatus = mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &layerAddress)
    if widStatus < 0 { MpvLog.error("option wid: \(MpvCoreError.status(widStatus).localizedDescription)") }
    option("vo", "avfoundation")
    option("avfoundation-presentation", "host")
    option("avfoundation-composite-osd", "no")
    #if targetEnvironment(simulator)
      option("hwdec", "no")
    #else
      option("hwdec", "videotoolbox")
    #endif
    option("hwdec-codecs", "all")
    option("hwdec-software-fallback", "yes")
    option("target-colorspace-hint", hdrEnabled ? "auto" : "no")
    option("keep-open", "yes")

    guard mpv_initialize(mpv) >= 0 else {
      MpvLog.error("mpv_initialize failed")
      mpv_terminate_destroy(mpv)
      return false
    }

    let newLink = Unmanaged.passRetained(WakeupLink(self))
    let accepted: Bool = lock.withLock {
      guard !finished else { return false }
      handle = mpv
      link = newLink
      return true
    }
    guard accepted else {
      newLink.release()
      mpv_terminate_destroy(mpv)
      return false
    }
    mpv_set_wakeup_callback(mpv, astraMpvWakeup, newLink.toOpaque())
    observeInternally(mpv)
    return true
  }

  private func observeInternally(_ mpv: OpaquePointer) {
    let watched: [(String, mpv_format)] = [
      ("video-params/sig-peak", MPV_FORMAT_DOUBLE),
      ("width", MPV_FORMAT_DOUBLE),
      ("height", MPV_FORMAT_DOUBLE),
      ("current-tracks/video/dolby-vision-profile", MPV_FORMAT_INT64),
      ("current-tracks/video/dolby-vision-level", MPV_FORMAT_INT64),
      ("container-fps", MPV_FORMAT_DOUBLE),
      ("deinterlace-active", MPV_FORMAT_FLAG),
      ("ivtc-active", MPV_FORMAT_FLAG),
      ("video-params/gamma", MPV_FORMAT_STRING),
      ("video-params/primaries", MPV_FORMAT_STRING),
      ("video-params/colormatrix", MPV_FORMAT_STRING),
    ]
    for (offset, entry) in watched.enumerated() {
      mpv_observe_property(mpv, Self.internalObservationBase + UInt64(offset), entry.0, entry.1)
    }
  }

  // MARK: Requests from the app

  func observeProperty(_ name: String, format: String) {
    let mpvFormat: mpv_format
    switch format {
    case "double": mpvFormat = MPV_FORMAT_DOUBLE
    case "flag": mpvFormat = MPV_FORMAT_FLAG
    case "node": mpvFormat = MPV_FORMAT_NODE
    case "string": mpvFormat = MPV_FORMAT_STRING
    default: return
    }
    guard let mpv = liveHandle() else { return }
    mpv_observe_property(mpv, 0, name, mpvFormat)
  }

  func setProperty(_ name: String, value: String) {
    applyProperty(name, value: value, completion: nil)
  }

  func setPropertyAsync(_ name: String, value: String, completion: @escaping (Result<Void, Error>) -> Void) {
    applyProperty(name, value: value, completion: completion)
  }

  func command(_ args: [String]) {
    guard !args.isEmpty else { return }
    submitCommand(args, completion: nil)
  }

  func commandAsync(_ args: [String], completion: @escaping (Result<Int64?, Error>) -> Void) {
    guard !args.isEmpty else {
      Self.onMain(completion, .success(nil))
      return
    }
    submitCommand(args, completion: completion)
  }

  /// Sets a renderer option the app itself isn't allowed to touch.
  func setRendererOption(_ name: String, _ value: String) {
    submitSet(name, value) { result in
      if case .failure(let error) = result { MpvLog.error("\(name)=\(value): \(error.localizedDescription)") }
    }
  }

  /// Re-shows the current frame (used while paused).
  func forceDraw() {
    command(["seek", "0", "relative+exact"])
  }

  private func applyProperty(_ name: String, value: String, completion: ((Result<Void, Error>) -> Void)?) {
    guard isRunning else {
      if let completion { Self.onMain(completion, .failure(MpvCoreError.notRunning)) }
      return
    }
    var value = value
    #if targetEnvironment(simulator)
      if name == "hwdec" { value = "no" }
    #endif
    switch name {
    case "vo", "wid", "gpu-api", "gpu-context", "avfoundation-composite-osd", "avfoundation-pip-composite-osd":
      // The core owns the renderer; the app can't change it.
      if let completion { Self.onMain(completion, .success(())) }
    case "panscan", "video-aspect-override":
      submitSet(name, value, completion: completion)
      updateGravity(changing: name, to: value)
    case "pause":
      let paused = MpvText.isTruthy(value)
      let serial = beginPauseWrite(paused)
      submitSet(name, value) { [weak self] result in
        self?.endPauseWrite(serial, succeeded: (try? result.get()) != nil)
        completion?(result)
      }
    case "speed":
      changeSpeed(value, completion: completion)
    case "hdr-enabled":
      let on = MpvText.isTruthy(value)
      lock.withLock { hdrOn = on }
      submitSet("target-colorspace-hint", on ? "auto" : "no", completion: nil)
      Self.onMain { [weak self] in self?.hostHDRSettingChanged() }
      if let completion { Self.onMain(completion, .success(())) }
    case "dv-conversion-mode":
      let mode = Self.normalizedConversionMode(value)
      lock.withLock { dvMode = mode }
      exportDolbyVisionEnvironment()
      if let completion { Self.onMain(completion, .success(())) }
    case "dolby-vision-output":
      let on = MpvText.isTruthy(value)
      lock.withLock { dolbyVisionOutputOn = on }
      Self.onMain { [weak self] in self?.hostDolbyVisionOutputChanged() }
      if let completion { Self.onMain(completion, .success(())) }
    case "dv-conversion-log":
      let on = MpvText.isTruthy(value)
      lock.withLock { dvLogging = on }
      exportDolbyVisionEnvironment()
      if let completion { Self.onMain(completion, .success(())) }
    default:
      submitSet(name, value, completion: completion)
    }
  }

  /// Aspect override stretches, a positive panscan crops, otherwise fit.
  private var aspectOverride = "no"
  private var panscan = 0.0

  private func updateGravity(changing name: String, to value: String) {
    if name == "panscan" { panscan = Double(value) ?? 0 } else { aspectOverride = value }
    let trimmed = aspectOverride.trimmingCharacters(in: .whitespaces).lowercased()
    let stretched = !(trimmed.isEmpty || trimmed == "no" || trimmed == "-1" || Double(trimmed) == 0)
    let gravity: AVLayerVideoGravity = stretched ? .resize : (panscan > 0 ? .resizeAspectFill : .resizeAspect)
    Self.onMain { [weak self] in self?.hostApplyVideoGravity(gravity) }
  }

  /// AVFoundation audio already holds a few seconds at the old rate: jump to
  /// where we are so sound and picture stay together.
  private func changeSpeed(_ value: String, completion: ((Result<Void, Error>) -> Void)?) {
    eventQueue.async { [weak self] in
      guard let self, let mpv = self.liveHandle() else {
        if let completion { Self.onMain(completion, .failure(MpvCoreError.notRunning)) }
        return
      }
      if self.readString(mpv, "current-ao") == "avfoundation", let position = self.readDouble(mpv, "time-pos") {
        self.submitSet("speed", value, completion: completion)
        self.submitCommand(["seek", String(format: "%.3f", position), "absolute+exact"], completion: nil)
      } else {
        self.submitSet("speed", value, completion: completion)
      }
    }
  }

  private func submitSet(_ name: String, _ value: String, completion: ((Result<Void, Error>) -> Void)?) {
    guard let mpv = liveHandle() else {
      if let completion { Self.onMain(completion, .failure(MpvCoreError.notRunning)) }
      return
    }
    let id = register(completion.map { PendingRequest.write($0) } ?? PendingRequest.silent)
    var text: UnsafeMutablePointer<CChar>? = strdup(value)
    let status = mpv_set_property_async(mpv, id, name, MPV_FORMAT_STRING, &text)
    free(text)
    if status < 0 { failRequest(id, MpvCoreError.status(status)) }
  }

  private func submitCommand(_ args: [String], completion: ((Result<Int64?, Error>) -> Void)?) {
    guard let mpv = liveHandle() else {
      if let completion { Self.onMain(completion, .failure(MpvCoreError.notRunning)) }
      return
    }
    let id = register(completion.map { PendingRequest.command($0) } ?? PendingRequest.silent)
    let strings = args.map { strdup($0) }
    defer { strings.forEach { free($0) } }
    var argv: [UnsafePointer<CChar>?] = strings.map { $0.map { UnsafePointer($0) } } + [nil]
    let status = mpv_command_async(mpv, id, &argv)
    if status < 0 { failRequest(id, MpvCoreError.status(status)) }
  }

  private func register(_ request: PendingRequest) -> UInt64 {
    lock.withLock {
      let id = nextReplyID
      nextReplyID += 1
      pending[id] = request
      return id
    }
  }

  private func failRequest(_ id: UInt64, _ error: Error) {
    guard let request = lock.withLock({ pending.removeValue(forKey: id) }) else { return }
    Self.complete(request, with: .failure(error))
  }

  private static func complete(_ request: PendingRequest, with outcome: Result<Int64?, Error>) {
    switch request {
    case .write(let completion):
      onMain(completion, outcome.map { _ in () })
    case .command(let completion):
      onMain(completion, outcome)
    case .silent:
      if case .failure(let error) = outcome { MpvLog.debug("request failed: \(error.localizedDescription)") }
    }
  }

  // MARK: Pause bookkeeping

  private func beginPauseWrite(_ value: Bool) -> UInt64 {
    lock.withLock {
      pauseWriteCounter += 1
      pauseWrites.append(PauseWrite(serial: pauseWriteCounter, value: value, observationsAtStart: pauseObservations))
      return pauseWriteCounter
    }
  }

  private func endPauseWrite(_ serial: UInt64, succeeded: Bool) {
    lock.withLock {
      guard let index = pauseWrites.firstIndex(where: { $0.serial == serial }) else { return }
      let write = pauseWrites.remove(at: index)
      // A write only becomes the truth if mpv hasn't reported pause since it
      // was sent, and nothing newer has already been applied.
      if succeeded, write.observationsAtStart == pauseObservations, serial > newestAppliedPauseWrite {
        confirmedPause = write.value
        newestAppliedPauseWrite = serial
      }
    }
  }

  // MARK: Backgrounding

  /// While backgrounded only the properties playback depends on are sent
  /// live; the rest wait and are replayed (latest value) when it ends.
  func setBackgrounded(_ value: Bool) {
    let leaving: Bool = lock.withLock {
      let was = backgrounded
      backgrounded = value
      return was && !value
    }
    if leaving { eventQueue.async { [weak self] in self?.replayWaitingProperties() } }
  }

  private func replayWaitingProperties() {
    guard !isBackgrounded else { return }
    let order = replayOrder
    let values = replayValues
    replayOrder = []
    replayValues = [:]
    for name in order {
      guard let entry = values[name] else { continue }
      deliver { $0.onPropertyChange(name: name, value: entry.value, sourceId: entry.source) }
    }
  }

  // MARK: Dolby Vision conversion (read by the custom FFmpeg from the environment)

  static func normalizedConversionMode(_ raw: String) -> String {
    switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
    case "disabled", "native": return "disabled"
    case "dv81", "p8", "p7_to_p8", "p7-to-p8": return "dv81"
    case "hevc", "hevc_strip", "p7_to_hevc", "p7-to-hevc": return "hevc_strip"
    default: return "auto"
    }
  }

  private func exportDolbyVisionEnvironment() {
    let (mode, logging) = lock.withLock { (dvMode, dvLogging) }
    setenv("PLEZY_DV_CONVERSION_MODE", mode, 1)
    setenv("PLEZY_DV_CONVERSION_LOG", logging ? "1" : "0", 1)
  }

  // MARK: Event loop

  /// Called from any mpv thread: drain on our queue (once per burst).
  fileprivate func mpvWokeUp() {
    let schedule: Bool = lock.withLock {
      guard !drainQueued, !finished else { return false }
      drainQueued = true
      return true
    }
    guard schedule else { return }
    eventQueue.async { [weak self] in self?.drainEvents() }
  }

  private func drainEvents() {
    lock.withLock { drainQueued = false }
    guard let mpv = liveHandle() else { return }
    while true {
      guard let event = mpv_wait_event(mpv, 0) else { break }
      let id = event.pointee.event_id
      if id == MPV_EVENT_NONE { break }
      handleEvent(event.pointee, mpv: mpv)
      if holdingAfterError {
        heldCount += 1
        if heldCount > 10_000 { releaseHeldDeliveries() }
      }
      if id == MPV_EVENT_SHUTDOWN { break }
    }
    releaseHeldDeliveries()
  }

  private func handleEvent(_ event: mpv_event, mpv: OpaquePointer) {
    switch event.event_id {
    case MPV_EVENT_PROPERTY_CHANGE:
      guard let raw = event.data else { return }
      let property = raw.assumingMemoryBound(to: mpv_event_property.self).pointee
      guard let name = MpvText.string(property.name) else { return }
      let value = MpvValueReader.value(format: property.format, data: property.data)
      updateCaches(name, value)
      if event.reply_userdata >= Self.internalObservationBase {
        internalPropertyChanged(name, value)
      } else {
        forwardProperty(name, value)
      }

    case MPV_EVENT_SET_PROPERTY_REPLY, MPV_EVENT_GET_PROPERTY_REPLY:
      finishReply(event, payload: nil)

    case MPV_EVENT_COMMAND_REPLY:
      var entryID: Int64?
      if event.error >= 0, let raw = event.data {
        let result = raw.assumingMemoryBound(to: mpv_event_command.self).pointee.result
        entryID = (MpvValueReader.node(result) as? [String: Any])?["playlist_entry_id"] as? Int64
      }
      finishReply(event, payload: entryID)

    case MPV_EVENT_START_FILE:
      if let raw = event.data {
        currentSource = raw.assumingMemoryBound(to: mpv_event_start_file.self).pointee.playlist_entry_id
      }
      lock.withLock {
        signalHeld = true
        signalState.measuredFps = 0
      }
      emitEvent("start-file", [:])

    case MPV_EVENT_FILE_LOADED:
      emitEvent("file-loaded", [:])

    case MPV_EVENT_END_FILE:
      lock.withLock { signalHeld = true }
      var info: [String: Any] = [:]
      var failed = false
      if let raw = event.data {
        let ended = raw.assumingMemoryBound(to: mpv_event_end_file.self).pointee
        let reason = endFileReasonCode(ended.reason)
        info["reason"] = reason
        info["sourceId"] = ended.playlist_entry_id
        if reason == Int(MPV_END_FILE_REASON_ERROR.rawValue) {
          failed = true
          info["error"] = Int(ended.error)
          info["message"] = MpvCoreError.status(ended.error).localizedDescription
        }
      }
      if failed {
        // mpv's explanation (HTTP status, "Failed to open") may still be
        // queued behind this event: let the log lines overtake it.
        holdingAfterError = true
        heldCount = 0
      }
      let data = info
      deliver { $0.onEvent(name: "end-file", data: data) }

    case MPV_EVENT_PLAYBACK_RESTART:
      takeSignalSnapshot(mpv)
      var info: [String: Any] = [:]
      if let position = readDouble(mpv, "time-pos") { info["positionSeconds"] = position }
      emitEvent("playback-restart", info)

    case MPV_EVENT_LOG_MESSAGE:
      guard let raw = event.data else { return }
      let message = raw.assumingMemoryBound(to: mpv_event_log_message.self).pointee
      let level = MpvText.string(message.level) ?? ""
      if isBackgrounded, !["fatal", "error", "warn"].contains(level) { return }
      let data: [String: Any] = [
        "prefix": MpvText.string(message.prefix) ?? "",
        "level": level,
        "text": MpvText.string(message.text) ?? "",
      ]
      deliver(skippingHold: true) { $0.onEvent(name: "log-message", data: data) }

    default:
      break
    }
  }

  private func finishReply(_ event: mpv_event, payload: Int64?) {
    guard let request = lock.withLock({ pending.removeValue(forKey: event.reply_userdata) }) else { return }
    if event.error < 0 {
      Self.complete(request, with: .failure(MpvCoreError.status(event.error)))
    } else {
      Self.complete(request, with: .success(payload))
    }
  }

  private func emitEvent(_ name: String, _ data: [String: Any]) {
    var data = data
    if let currentSource { data["sourceId"] = currentSource }
    let payload = data
    deliver { $0.onEvent(name: name, data: payload) }
  }

  private func updateCaches(_ name: String, _ value: Any?) {
    lock.withLock {
      switch name {
      case "time-pos": if let number = value as? Double { cachedTime = number }
      case "duration": if let number = value as? Double { cachedDuration = number }
      case "width": if let number = value as? Double { cachedWidth = number }
      case "height": if let number = value as? Double { cachedHeight = number }
      case "pause":
        if let paused = value as? Bool {
          confirmedPause = paused
          pauseObservations += 1
        }
      default: break
      }
    }
  }

  private func forwardProperty(_ name: String, _ value: Any?) {
    let source = currentSource
    if isBackgrounded, !Self.liveWhileBackgrounded.contains(name) {
      if replayValues[name] == nil { replayOrder.append(name) }
      replayValues[name] = (value, source)
      return
    }
    if replayValues.removeValue(forKey: name) != nil { replayOrder.removeAll { $0 == name } }
    deliver { $0.onPropertyChange(name: name, value: value, sourceId: source) }
  }

  /// The core's own observations: TV display matching and EDR. Only
  /// available values count; a property going away keeps the last one.
  private func internalPropertyChanged(_ name: String, _ value: Any?) {
    guard let value else { return }
    var peak: Double?
    lock.withLock {
      switch name {
      case "video-params/sig-peak":
        if let number = value as? Double {
          signalState.sigPeak = number
          peak = number
        }
      case "width": if let number = value as? Double { signalState.width = Int(number) }
      case "height": if let number = value as? Double { signalState.height = Int(number) }
      case "current-tracks/video/dolby-vision-profile":
        if let number = value as? Int64 { signalState.dvProfile = Int(number) }
      case "current-tracks/video/dolby-vision-level":
        if let number = value as? Int64 { signalState.dvLevel = Int(number) }
      case "container-fps": if let number = value as? Double { signalState.containerFps = number }
      case "deinterlace-active": if let flag = value as? Bool { signalState.deinterlacing = flag }
      case "ivtc-active": if let flag = value as? Bool { signalState.inverseTelecine = flag }
      case "video-params/gamma": signalState.gamma = value as? String
      case "video-params/primaries": signalState.primaries = value as? String
      case "video-params/colormatrix": signalState.matrix = value as? String
      default: break
      }
    }
    if let peak { Self.onMain { [weak self] in self?.hostPeakBrightnessChanged(peak) } }
    hostVideoSignalChanged()
  }

  /// At the first frame of a file (and after seeks) read every display fact
  /// at once, so the TV's mode is chosen from one consistent picture.
  private func takeSignalSnapshot(_ mpv: OpaquePointer) {
    var signal = MpvVideoSignal()
    signal.measuredFps = readDouble(mpv, "estimated-vf-fps") ?? 0
    signal.containerFps = readDouble(mpv, "container-fps") ?? 0
    signal.deinterlacing = readFlag(mpv, "deinterlace-active") ?? false
    signal.inverseTelecine = readFlag(mpv, "ivtc-active") ?? false
    if let params = readNode(mpv, "video-params") as? [String: Any] {
      signal.width = Self.integer(params["w"])
      signal.height = Self.integer(params["h"])
      signal.sigPeak = (params["sig-peak"] as? Double) ?? 0
      signal.gamma = params["gamma"] as? String
      signal.primaries = params["primaries"] as? String
      signal.matrix = params["colormatrix"] as? String
    }
    if let video = readNode(mpv, "current-tracks/video") as? [String: Any] {
      signal.dvProfile = Self.integer(video["dolby-vision-profile"])
      signal.dvLevel = Self.integer(video["dolby-vision-level"])
    }
    lock.withLock {
      signalState = signal
      signalHeld = false
    }
    hostVideoSignalChanged()
  }

  private static func integer(_ value: Any?) -> Int {
    switch value {
    case let number as Int64: return Int(number)
    case let number as Int: return number
    case let number as Double: return Int(number)
    default: return 0
    }
  }

  // MARK: Delivery to the app (main thread, in order)

  private func deliver(skippingHold: Bool = false, _ work: @escaping (MpvPlayerDelegate) -> Void) {
    if holdingAfterError, !skippingHold {
      heldDeliveries.append(work)
      return
    }
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.isFinished, let delegate = self.delegate else { return }
      work(delegate)
    }
  }

  private func releaseHeldDeliveries() {
    guard holdingAfterError else { return }
    holdingAfterError = false
    heldCount = 0
    let waiting = heldDeliveries
    heldDeliveries = []
    for work in waiting { deliver(work) }
  }

  // MARK: Synchronous reads (event queue only)

  func readDouble(_ mpv: OpaquePointer, _ name: String) -> Double? {
    var value = 0.0
    return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
  }

  func readFlag(_ mpv: OpaquePointer, _ name: String) -> Bool? {
    var value: Int32 = 0
    return mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &value) >= 0 ? value != 0 : nil
  }

  func readString(_ mpv: OpaquePointer, _ name: String) -> String? {
    guard let text = mpv_get_property_string(mpv, name) else { return nil }
    defer { mpv_free(text) }
    return MpvText.string(UnsafePointer(text))
  }

  func readNode(_ mpv: OpaquePointer, _ name: String) -> Any? {
    var node = mpv_node()
    guard mpv_get_property(mpv, name, MPV_FORMAT_NODE, &node) >= 0 else { return nil }
    defer { mpv_free_node_contents(&node) }
    return MpvValueReader.node(node)
  }

  // MARK: Teardown

  func liveHandle() -> OpaquePointer? {
    lock.withLock { finished ? nil : handle }
  }

  /// Ends the engine once: fails waiting requests, cuts the wakeup link and
  /// destroys mpv on the event queue (inline when already there).
  /// `afterDestroy` runs on the event queue once mpv is gone.
  @discardableResult
  func shutDownEngine(waitForDestroy: Bool, afterDestroy: (() -> Void)? = nil) -> Bool {
    let taken: (OpaquePointer?, Unmanaged<WakeupLink>?, [PendingRequest])? = lock.withLock {
      guard !finished else { return nil }
      finished = true
      signalState = MpvVideoSignal()
      signalHeld = true
      let requests = Array(pending.values)
      pending = [:]
      let result = (handle, link, requests)
      handle = nil
      link = nil
      return result
    }
    guard let taken else { return false }
    let (mpv, wakeLink, requests) = taken
    for request in requests { Self.complete(request, with: .failure(MpvCoreError.disposed)) }
    wakeLink?.takeUnretainedValue().cut()

    let destroy = {
      if let mpv {
        mpv_set_wakeup_callback(mpv, nil, nil)
        mpv_terminate_destroy(mpv)
      }
      wakeLink?.release()
      afterDestroy?()
    }
    if DispatchQueue.getSpecific(key: queueKey) == ObjectIdentifier(self) {
      destroy()
    } else if waitForDestroy {
      eventQueue.sync(execute: destroy)
    } else {
      eventQueue.async(execute: destroy)
    }
    return true
  }

  // MARK: Main-thread helpers

  static func onMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
  }

  static func onMain<T>(_ completion: @escaping (Result<T, Error>) -> Void, _ result: Result<T, Error>) {
    if Thread.isMainThread {
      completion(result)
    } else {
      DispatchQueue.main.async { completion(result) }
    }
  }
}
