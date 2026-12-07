// Astra's own mpv player core: Apple TV "Match Content" (frame rate and
// dynamic range). Written for Astra from a functional specification; no
// third-party code.

#if os(tvOS)
  import AVFoundation
  import AVKit
  import CoreMedia
  import UIKit

  enum TVDynamicRange: String {
    case sdr, hdr10, hlg, dolbyVision
  }

  /// What the TV should switch to for one file.
  struct TVDisplayPlan: Equatable {
    var range: TVDynamicRange
    var refreshRate: Double
    var width: Int
    var height: Int
    var dvProfile = 0
    var dvLevel = 0
    var dvCompatibility = 0
    /// The base layer's range, used when a Dolby Vision hint can't be made.
    var fallbackRange: TVDynamicRange = .sdr

    var key: String {
      "\(range.rawValue)|\(refreshRate)|\(width)x\(height)|\(dvProfile)|\(dvLevel)|\(dvCompatibility)"
    }
  }

  /// Pure decisions, kept apart from AVKit so they read (and test) simply.
  enum TVDisplayPlanner {
    /// 'dvh1': Dolby Vision in HEVC.
    static let dolbyVisionHEVC: CMVideoCodecType = 0x6476_6831
    static let modeSwitchStarted = Notification.Name("AVDisplayManagerModeSwitchStartNotification")
    static let modeSwitchEnded = Notification.Name("AVDisplayManagerModeSwitchEndNotification")

    static let nominalRates: [Double] = [23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60, 100, 119.88, 120]

    /// The rate the TV will actually see: inverse telecine gives 4 frames
    /// for every 5, deinterlacing to fields doubles it.
    static func presentedRate(_ signal: MpvVideoSignal) -> Double {
      let base = signal.containerFps
      if signal.inverseTelecine { return base * 4 / 5 }
      var doubled = signal.deinterlacing
      if !doubled, signal.measuredFps > 0, base > 0 {
        let ratio = signal.measuredFps / base
        doubled = ratio > 1.7 && ratio < 2.3
      }
      return doubled ? base * 2 : base
    }

    /// Snaps to the TV rate within 1 %, else keeps the measured rate.
    static func nominal(_ rate: Double) -> Double {
      guard rate > 0 else { return 0 }
      let nearest = nominalRates.min { abs($0 - rate) < abs($1 - rate) } ?? rate
      return abs(nearest - rate) <= nearest * 0.01 ? nearest : rate
    }

    static func validSize(width: Int, height: Int) -> Bool {
      width > 0 && height > 0 && width <= 16384 && height <= 16384 && width * height <= 64 * 1024 * 1024
    }

    private static func squash(_ tag: String?) -> String {
      (tag ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The range the colour tags (or the Dolby Vision compatibility id) describe.
    static func baseRange(gamma: String?, primaries: String?, matrix: String?, sigPeak: Double, compatibility: Int)
      -> TVDynamicRange
    {
      let transfer = squash(gamma)
      if transfer.contains("hlg") || transfer.contains("arib") { return .hlg }
      if transfer.contains("pq") || transfer.contains("smpte2084") || transfer.contains("st2084") || sigPeak > 1
        || squash(primaries).contains("bt2020") || squash(matrix).contains("bt2020")
      {
        return .hdr10
      }
      switch compatibility {
      case 1, 6: return .hdr10
      case 4: return .hlg
      default: return .sdr
      }
    }

    /// nil means "clear the TV's criteria".
    static func plan(
      signal: MpvVideoSignal, hdrEnabled: Bool, dolbyVisionAllowed: Bool, conversionMode: String,
      supportsHDR10: Bool, supportsHLG: Bool
    ) -> TVDisplayPlan? {
      guard validSize(width: signal.width, height: signal.height) else { return nil }
      let rate = nominal(presentedRate(signal))

      var profile = signal.dvProfile
      var level = signal.dvLevel
      var compatibility = 0
      var gamma = signal.gamma
      var primaries = signal.primaries
      var matrix = signal.matrix

      if profile == 7 {
        // Profile 7 is converted on the fly: to 8.1, or to plain HEVC.
        if conversionMode == "auto" || conversionMode == "dv81" {
          profile = 8
        } else {
          profile = 0
          level = 0
        }
        compatibility = 1
        gamma = gamma ?? "smpte2084"
        primaries = primaries ?? "bt2020"
        matrix = matrix ?? "bt2020nc"
      } else if profile == 8 {
        compatibility = 1
      }

      if profile > 0, !dolbyVisionAllowed {
        if profile == 5 {
          gamma = "smpte2084"
          primaries = "bt2020"
        }
        profile = 0
        level = 0
      }

      let hasTags = gamma != nil || primaries != nil || matrix != nil
      if rate == 0, profile == 0, signal.sigPeak == 0, !hasTags { return nil }

      let base = baseRange(
        gamma: gamma, primaries: primaries, matrix: matrix, sigPeak: signal.sigPeak, compatibility: compatibility)
      let supportedBase: TVDynamicRange
      switch base {
      case .hdr10: supportedBase = supportsHDR10 ? .hdr10 : .sdr
      case .hlg: supportedBase = supportsHLG ? .hlg : .sdr
      default: supportedBase = .sdr
      }

      let range: TVDynamicRange
      if !hdrEnabled {
        range = .sdr
      } else if profile > 0 {
        range = .dolbyVision
      } else {
        range = supportedBase
      }

      return TVDisplayPlan(
        range: range, refreshRate: rate, width: signal.width, height: signal.height,
        dvProfile: range == .dolbyVision ? profile : 0, dvLevel: range == .dolbyVision ? level : 0,
        dvCompatibility: compatibility, fallbackRange: hdrEnabled ? supportedBase : .sdr)
    }

    /// The 24-byte Dolby Vision decoder configuration record (ETSI TS 103 572).
    static func dolbyVisionRecord(profile: Int, level: Int, compatibility: Int) -> Data {
      var bytes = [UInt8](repeating: 0, count: 24)
      bytes[0] = 1  // version major
      bytes[1] = 0  // version minor
      let packed = (UInt16(profile & 0x7F) << 9) | (UInt16(level & 0x3F) << 3) | (1 << 2) | 1  // RPU + BL, no EL
      bytes[2] = UInt8(packed >> 8)
      bytes[3] = UInt8(packed & 0xFF)
      bytes[4] = UInt8((compatibility & 0x0F) << 4)
      return Data(bytes)
    }

    static func formatDescription(for plan: TVDisplayPlan, range: TVDynamicRange) -> CMFormatDescription? {
      var extensions: [String: Any] = [:]
      var codec = kCMVideoCodecType_HEVC
      switch range {
      case .sdr:
        extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        extensions[kCMFormatDescriptionExtension_TransferFunction as String] = kCMFormatDescriptionTransferFunction_ITU_R_709_2
        extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
      case .hdr10, .dolbyVision:
        extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_ITU_R_2020
        extensions[kCMFormatDescriptionExtension_TransferFunction as String] =
          kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
      case .hlg:
        extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] = kCMFormatDescriptionColorPrimaries_ITU_R_2020
        extensions[kCMFormatDescriptionExtension_TransferFunction as String] =
          kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
      }
      if range == .dolbyVision {
        codec = Self.dolbyVisionHEVC
        let compatibility = plan.dvCompatibility != 0 ? plan.dvCompatibility : (plan.dvProfile == 8 ? 1 : 0)
        let record = dolbyVisionRecord(profile: plan.dvProfile, level: plan.dvLevel, compatibility: compatibility)
        let atom = plan.dvProfile > 7 ? "dvvC" : "dvcC"
        extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] = [atom: record]
      }
      var description: CMFormatDescription?
      let status = CMVideoFormatDescriptionCreate(
        allocator: kCFAllocatorDefault, codecType: codec, width: Int32(plan.width), height: Int32(plan.height),
        extensions: extensions as CFDictionary, formatDescriptionOut: &description)
      return status == noErr ? description : nil
    }
  }

  /// Applies plans to the TV and waits out mode switches.
  final class TVDisplayModeController {
    /// The last plan handed to the TV, shared by every player (a new film
    /// with the same needs doesn't trigger a second switch).
    private static var committedKey: String?

    /// Set by any write to the TV's criteria; consumed by `awaitSwitch`.
    private(set) var writePending = false
    private var evaluationQueued = false
    private var waiter: ModeSwitchWaiter?

    /// The window's display manager, or nil where UIKit doesn't provide one
    /// (the tvOS simulator throws on `avDisplayManager`).
    private static func displayManager(of window: UIWindow?) -> AVDisplayManager? {
      guard let window, window.responds(to: Selector(("avDisplayManager"))) else { return nil }
      return window.avDisplayManager
    }

    func scheduleEvaluation(_ evaluate: @escaping () -> Void) {
      guard !evaluationQueued else { return }
      evaluationQueued = true
      DispatchQueue.main.async { [weak self] in
        self?.evaluationQueued = false
        evaluate()
      }
    }

    func commit(_ plan: TVDisplayPlan?, on window: UIWindow) {
      guard let manager = Self.displayManager(of: window) else { return }
      guard let plan, manager.isDisplayCriteriaMatchingEnabled else {
        clear(on: window)
        return
      }
      var description = TVDisplayPlanner.formatDescription(for: plan, range: plan.range)
      var applied = plan
      if description == nil, plan.range == .dolbyVision {
        applied.range = plan.fallbackRange
        applied.dvProfile = 0
        applied.dvLevel = 0
        description = TVDisplayPlanner.formatDescription(for: applied, range: applied.range)
      }
      guard let description else {
        clear(on: window)
        return
      }
      if applied.key == Self.committedKey, manager.preferredDisplayCriteria != nil { return }
      manager.preferredDisplayCriteria = AVDisplayCriteria(
        refreshRate: Float(applied.refreshRate), formatDescription: description)
      Self.committedKey = applied.key
      writePending = true
    }

    func clear(on window: UIWindow?) {
      let manager = Self.displayManager(of: window)
      guard Self.committedKey != nil || manager?.preferredDisplayCriteria != nil else { return }
      manager?.preferredDisplayCriteria = nil
      Self.committedKey = nil
      writePending = true
    }

    func awaitSwitch(on window: UIWindow?, extraDelayMs: Int, completion: @escaping () -> Void) {
      guard let manager = Self.displayManager(of: window) else {
        completion()
        return
      }
      let expectStart = writePending
      if !expectStart, !manager.isDisplayModeSwitchInProgress {
        completion()
        return
      }
      waiter?.cancel()
      let next = ModeSwitchWaiter(
        manager: manager, expectStart: expectStart, extraDelayMs: min(max(extraDelayMs, 0), 10_000),
        completion: completion)
      waiter = next
      writePending = false
      next.begin()
    }

    func cancelWaiting() {
      waiter?.cancel()
      waiter = nil
    }
  }

  /// Waits for the TV to start and finish switching modes, with timeouts
  /// in case a notification never comes.
  private final class ModeSwitchWaiter {
    private let manager: AVDisplayManager
    private let expectStart: Bool
    private let extraDelayMs: Int
    private var completion: (() -> Void)?
    private var tokens: [NSObjectProtocol] = []
    private var timers: [DispatchWorkItem] = []

    init(manager: AVDisplayManager, expectStart: Bool, extraDelayMs: Int, completion: @escaping () -> Void) {
      self.manager = manager
      self.expectStart = expectStart
      self.extraDelayMs = extraDelayMs
      self.completion = completion
    }

    func begin() {
      if manager.isDisplayModeSwitchInProgress {
        switchStarted()
        return
      }
      guard expectStart else {
        finish(waited: false)
        return
      }
      tokens.append(
        NotificationCenter.default.addObserver(forName: TVDisplayPlanner.modeSwitchStarted, object: nil, queue: .main) {
          [weak self] _ in self?.switchStarted()
        })
      after(500) { [weak self] in
        guard let self else { return }
        if self.manager.isDisplayModeSwitchInProgress { self.switchStarted() } else { self.finish(waited: false) }
      }
    }

    private var inSwitch = false

    private func switchStarted() {
      guard completion != nil, !inSwitch else { return }
      inSwitch = true
      stopWatching()
      tokens.append(
        NotificationCenter.default.addObserver(forName: TVDisplayPlanner.modeSwitchEnded, object: nil, queue: .main) {
          [weak self] _ in self?.finish(waited: true)
        })
      // The progress flag lags the start notification: look again shortly.
      after(500) { [weak self] in
        guard let self, !self.manager.isDisplayModeSwitchInProgress else { return }
        self.finish(waited: true)
      }
      after(8000) { [weak self] in self?.finish(waited: true) }
    }

    private func after(_ ms: Int, _ work: @escaping () -> Void) {
      let item = DispatchWorkItem(block: work)
      timers.append(item)
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms), execute: item)
    }

    private func stopWatching() {
      tokens.forEach { NotificationCenter.default.removeObserver($0) }
      tokens = []
      timers.forEach { $0.cancel() }
      timers = []
    }

    private func finish(waited: Bool) {
      guard let done = completion else { return }
      completion = nil
      stopWatching()
      if waited {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200 + extraDelayMs), execute: done)
      } else {
        done()
      }
    }

    func cancel() { finish(waited: false) }
  }
#endif
