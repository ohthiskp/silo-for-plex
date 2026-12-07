import Foundation

/// An intro or end-credits stretch of a title, in seconds, from IntroDB
/// (KP, 2026-11-24: "only use intro db from now on, forget plex").
public struct SkipMarker: Sendable, Hashable {
  public enum Kind: String, Sendable { case intro, credits }

  public var kind: Kind
  public var start: Double
  public var end: Double
  /// Credits that run to the end of the file (no scene after them).
  public var isFinal: Bool

  public init(kind: Kind, start: Double, end: Double, isFinal: Bool = false) {
    self.kind = kind
    self.start = start
    self.end = end
    self.isFinal = isFinal
  }
}

/// The skip button the player shows at a given moment (KP, 2026-11-24).
public enum SkipPrompt: Equatable, Sendable {
  /// "Skip Intro": jumps to the end of the intro.
  case intro(to: Double)
  /// "Skip Credits": jumps to the end of the credits (a movie, or an episode with no next one).
  case credits(to: Double)
  /// "Next Episode": tap-only, never plays on its own. Shown from the start of
  /// an episode's final credits, or in its last `nextEpisodeLead` seconds.
  case nextEpisode

  /// Which prompt shows at `position`. `hasNext` is true when there is a next
  /// episode and Settings → Playback → Next Episode is on.
  public static func at(
    _ position: Double, duration: Double, markers: [SkipMarker], hasNext: Bool, nextEpisodeLead: Double = 15
  ) -> SkipPrompt? {
    guard duration > 0, position >= 0 else { return nil }
    let left = duration - position
    if hasNext, left > 0, left <= nextEpisodeLead { return .nextEpisode }
    // Not in the last second of a marker, so the button doesn't flash up as it ends.
    guard let marker = markers.first(where: { $0.end - $0.start > 1 && position >= $0.start && position < $0.end - 1 })
    else { return nil }
    switch marker.kind {
    case .intro:
      return .intro(to: marker.end)
    case .credits:
      // Credits mid-episode (with a scene after) skip to that scene instead.
      let runsToEnd = marker.isFinal || marker.end >= duration - 2
      if hasNext, runsToEnd { return .nextEpisode }
      return .credits(to: min(marker.end, duration))
    }
  }
}

extension SkipPrompt {
  public var title: String {
    switch self {
    case .intro: "Skip Intro"
    case .credits: "Skip Credits"
    case .nextEpisode: "Next Episode"
    }
  }

  /// SF Symbol after the title.
  public var symbol: String {
    switch self {
    case .intro, .credits: "forward.fill"
    case .nextEpisode: "forward.end.fill"
    }
  }
}

/// Auto-skip (KP, 2026-11-25): with Settings → Skip Intros (or Credits)
/// Automatically on, the skip button fills up over the chosen delay of
/// playback, then skips by itself. A delay of 0 skips at once, with no fill. Counted in playback time, so pausing pauses
/// the fill. Each intro or credits runs its countdown once; a cancelled or
/// finished one doesn't start again if the viewer seeks back into it.
/// Next Episode never plays on its own.
public struct AutoSkipCountdown: Sendable, Equatable {
  /// Settings → Auto-skip delay choices, in seconds (0 = right away).
  public static let delays = [0, 3, 5, 10]
  public static let defaultDelay = 5

  public struct Step: Equatable, Sendable {
    /// 0…1 while the button fills; nil when no countdown runs.
    public var progress: Double?
    /// True once: the countdown just finished, so skip now.
    public var fire: Bool
  }

  private var running: SkipPrompt?
  private var startedAt: Double = 0
  private var done: Set<Double> = []

  public init() {}

  /// Advances the countdown for the prompt showing at `position`.
  public mutating func update(
    prompt: SkipPrompt?, position: Double, intro: Bool, credits: Bool, delay: Double = Double(defaultDelay)
  ) -> Step {
    guard let prompt, let end = Self.end(of: prompt), !done.contains(end) else {
      running = nil
      return Step(progress: nil, fire: false)
    }
    switch prompt {
    case .intro where !intro, .credits where !credits:
      running = nil
      return Step(progress: nil, fire: false)
    default: break
    }
    if running != prompt || position < startedAt {
      running = prompt
      startedAt = position
    }
    let progress = delay > 0 ? min(max((position - startedAt) / delay, 0), 1) : 1
    if progress >= 1 {
      done.insert(end)
      running = nil
      return Step(progress: delay > 0 ? 1 : nil, fire: true)
    }
    return Step(progress: progress, fire: false)
  }

  /// Stops the countdown showing now (Apple TV: Back); the button stays, to tap.
  public mutating func cancel() {
    if let running, let end = Self.end(of: running) { done.insert(end) }
    running = nil
  }

  private static func end(of prompt: SkipPrompt) -> Double? {
    switch prompt {
    case .intro(let end), .credits(let end): end
    case .nextEpisode: nil
    }
  }
}

/// Whether a title closed at `position` counts as watched to the end, so it is
/// marked watched and leaves Continue Watching (KP, 2026-12-07: finishing a
/// movie didn't do either). Past 90% (Plex's own default), or anywhere in
/// credits that run to the end of the file, or the last frame.
public enum PlaybackCompletion {
  public static let watchedFraction = 0.9

  public static func isFinished(
    position: Double, duration: Double, markers: [SkipMarker], reachedEnd: Bool = false
  ) -> Bool {
    guard duration > 0, position > 0 else { return reachedEnd }
    if reachedEnd || position >= duration * watchedFraction { return true }
    let finalCredits = markers.filter { $0.kind == .credits && ($0.isFinal || $0.end >= duration - 2) }
    // Final credits in the first half are a bad timing, not the end.
    guard let start = finalCredits.map(\.start).min(), start >= duration * 0.5 else { return false }
    return position >= start
  }
}
