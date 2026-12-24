import Foundation

/// Watch state kept by Astra itself for a profile that isn't the Plex
/// account (KP, 2026-12-07: "Profiles kept inside Astra"). Progress, watched
/// marks and Continue Watching for that profile live here and are never sent
/// to Plex, so the account's own state stays the account owner's.
///
/// Thread-safe; saved as JSON after every change.
public final class LocalWatchStore: @unchecked Sendable {
  public struct Entry: Codable, Sendable, Equatable {
    public var watched: Bool
    public var offsetMs: Int?
    public var durationMs: Int?
    public var lastViewedAt: Int?
    /// The show and season of an episode, so shows and seasons can count watched episodes.
    public var showKey: String?
    public var seasonKey: String?
    /// Whether the parents above were looked up (movies have none).
    public var parentsKnown: Bool?
    /// Taken off Continue Watching by hand; cleared when it is played again.
    public var hidden: Bool?

    public init(watched: Bool = false) { self.watched = watched }
  }

  /// Past this share of the runtime a title counts as watched, as on Plex.
  public static let watchedShare = 0.9

  public let profileKey: String
  private let url: URL?
  private let now: @Sendable () -> Date
  private let lock = NSLock()
  private var entries: [String: Entry]

  public init(profileKey: String, url: URL?, now: @escaping @Sendable () -> Date = Date.init) {
    self.profileKey = profileKey
    self.url = url
    self.now = now
    if let url, let data = try? Data(contentsOf: url),
      let saved = try? JSONDecoder().decode([String: Entry].self, from: data)
    {
      entries = saved
    } else {
      entries = [:]
    }
  }

  /// Where a profile's watch state is saved.
  public static func fileURL(for profileKey: String) -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    let safe = profileKey.filter { $0.isLetter || $0.isNumber || $0 == "-" }
    return base.appendingPathComponent("Astra/Profiles/watch-\(safe).json")
  }

  public func entry(_ key: String) -> Entry? { lock.withLock { entries[key] } }

  // MARK: - Changes

  /// A playback progress report: the position, or watched past 90%.
  public func report(_ report: TimelineReport) {
    let time = Int(now().timeIntervalSince1970)
    update { entries in
      var entry = entries[report.ratingKey] ?? Entry()
      if report.durationMs > 0 { entry.durationMs = report.durationMs }
      entry.lastViewedAt = time
      entry.hidden = nil
      if report.durationMs > 0, Double(report.timeMs) >= Self.watchedShare * Double(report.durationMs) {
        entry.watched = true
        entry.offsetMs = nil
      } else if report.timeMs > 0 {
        entry.watched = false
        entry.offsetMs = report.timeMs
      }
      entries[report.ratingKey] = entry
    }
  }

  /// Marks movies or episodes watched or unwatched (either way, off Continue Watching).
  public func setWatched(_ items: [(key: String, show: String?, season: String?)], watched: Bool) {
    let time = Int(now().timeIntervalSince1970)
    update { entries in
      for item in items {
        var entry = entries[item.key] ?? Entry()
        entry.watched = watched
        entry.offsetMs = nil
        if watched { entry.lastViewedAt = time }
        if item.show != nil || item.season != nil {
          entry.showKey = item.show
          entry.seasonKey = item.season
        }
        entry.parentsKnown = true
        entries[item.key] = entry
      }
    }
  }

  /// "Remove from Continue Watching": the position goes, the watched mark stays.
  public func removeFromContinueWatching(_ key: String) {
    update {
      $0[key]?.offsetMs = nil
      $0[key]?.hidden = true
    }
  }

  public func needsParents(_ key: String) -> Bool {
    lock.withLock { entries[key].map { $0.parentsKnown != true } ?? false }
  }

  public func setParents(_ key: String, show: String?, season: String?) {
    update { entries in
      guard var entry = entries[key] else { return }
      entry.showKey = show
      entry.seasonKey = season
      entry.parentsKnown = true
      entries[key] = entry
    }
  }

  // MARK: - Reading

  /// What Continue Watching starts from, most recent first: titles left part
  /// way, and episodes finished (their show's next episode comes up), one per
  /// show when the show is known. Nothing taken off by hand.
  public func recentlyPlayed() -> [String] {
    lock.withLock {
      var seenShows = Set<String>()
      return entries.filter { _, e in
        guard e.hidden != true, (e.lastViewedAt ?? 0) > 0 else { return false }
        if (e.offsetMs ?? 0) > 0 { return true }
        // Finished: an episode (its show goes on), or not yet known to be a movie.
        return e.watched && (e.showKey != nil || e.parentsKnown != true)
      }
      .sorted { ($0.value.lastViewedAt ?? 0) > ($1.value.lastViewedAt ?? 0) }
      .filter { _, e in e.showKey.map { seenShows.insert($0).inserted } ?? true }
      .map(\.key)
    }
  }

  /// Started and not finished, most recent first.
  public func inProgress() -> [String] {
    lock.withLock {
      entries.filter { !$0.value.watched && ($0.value.offsetMs ?? 0) > 0 }
        .sorted { ($0.value.lastViewedAt ?? 0) > ($1.value.lastViewedAt ?? 0) }
        .map(\.key)
    }
  }

  /// `item` as this profile sees it: its own position and watched mark (and,
  /// for shows and seasons, its own count of watched episodes).
  public func apply(to item: PlexMetadata) -> PlexMetadata {
    var item = item
    switch item.type {
    case .movie, .episode:
      let entry = self.entry(item.ratingKey)
      item.viewOffset = entry?.watched == true ? nil : entry?.offsetMs
      item.viewCount = entry?.watched == true ? 1 : 0
      item.lastViewedAt = entry?.lastViewedAt
    case .show, .season:
      let key = item.ratingKey
      let isShow = item.type == .show
      item.viewedLeafCount = lock.withLock {
        entries.values.filter { $0.watched && (isShow ? $0.showKey == key : $0.seasonKey == key) }.count
      }
      item.viewOffset = nil
      item.viewCount = 0
      item.lastViewedAt = nil
    default:
      break
    }
    return item
  }

  public func apply(_ items: [PlexMetadata]) -> [PlexMetadata] { items.map(apply(to:)) }

  // MARK: - Saving

  private func update(_ change: (inout [String: Entry]) -> Void) {
    let snapshot: [String: Entry] = lock.withLock {
      change(&entries)
      return entries
    }
    guard let url, let data = try? JSONEncoder().encode(snapshot) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: url, options: .atomic)
  }
}
