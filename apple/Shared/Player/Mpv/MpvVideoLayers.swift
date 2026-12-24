// Astra's own mpv player core: the layers the picture is drawn into.
// Written for Astra from a functional specification; no third-party code.

import AVFoundation
import QuartzCore

/// The layer mpv's AVFoundation output draws into. It never animates.
final class AstraVideoLayer: AVSampleBufferDisplayLayer {
  override func action(forKey event: String) -> CAAction? { nil }

  /// Brings a stalled or failed layer back (after sleep, occlusion or the
  /// app returning). True when it had to be flushed.
  @discardableResult
  func recoverIfNeeded() -> Bool {
    let stuck = status == .failed || requiresFlushToResumeDecoding
    if stuck { flush() }
    return stuck
  }

  /// EDR on for HDR content, off otherwise.
  func setExtendedRange(_ on: Bool) {
    #if os(macOS) || os(iOS)
      if #available(macOS 26.0, iOS 26.0, *) {
        preferredDynamicRange = on ? .high : .standard
      } else {
        wantsExtendedDynamicRangeContent = on
      }
    #endif
  }
}

/// Holds the video layer (and the subtitle layer mpv adds beside it). It
/// never animates, and fills the video layer to its own bounds using bounds
/// and position, never `frame`.
final class AstraVideoContainerLayer: CALayer {
  let video: AstraVideoLayer

  init(video: AstraVideoLayer) {
    self.video = video
    super.init()
    backgroundColor = CGColor(gray: 0, alpha: 1)
    isOpaque = true
    addSublayer(video)
  }

  override init(layer: Any) {
    video = (layer as? AstraVideoContainerLayer)?.video ?? AstraVideoLayer()
    super.init(layer: layer)
  }

  required init?(coder: NSCoder) { return nil }

  override func action(forKey event: String) -> CAAction? { nil }

  override func layoutSublayers() {
    super.layoutSublayers()
    fillVideo()
  }

  func fillVideo() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    video.bounds = CGRect(origin: .zero, size: bounds.size)
    video.position = CGPoint(x: bounds.midX, y: bounds.midY)
    CATransaction.commit()
  }
}

extension AstraVideoLayer {
  static func make() -> AstraVideoLayer {
    let layer = AstraVideoLayer()
    layer.isOpaque = true
    layer.backgroundColor = CGColor(gray: 0, alpha: 1)
    layer.videoGravity = .resizeAspect
    return layer
  }
}

/// Runs `body` with implicit animations off.
func withoutAnimation(_ body: () -> Void) {
  CATransaction.begin()
  CATransaction.setDisableActions(true)
  body()
  CATransaction.commit()
}
