import Foundation

/// Which episode of a show Continue Watching offers (KP, 2026-12-23: "next
/// episode after what you previously watched should come up; it keeps going
/// back seasons"). The episode last played decides: if it was left part way
/// it comes back; if it was finished, the first unwatched episode after it.
/// An older episode left part way never wins over the one watched since.
public enum NextUp {
  /// `episodes` are a show's episodes, as the profile in use sees them
  /// (watched marks, positions and when each was last played).
  /// Nil when the last one played has nothing unwatched after it.
  public static func pick(_ episodes: [PlexMetadata]) -> PlexMetadata? {
    let all = episodes.filter { $0.type == .episode }
    // Ties (a whole season marked watched at once) go to the later episode.
    guard
      let latest = all.filter({ ($0.lastViewedAt ?? 0) > 0 }).max(by: {
        (($0.lastViewedAt ?? 0), order($0)) < (($1.lastViewedAt ?? 0), order($1))
      })
    else { return nil }
    if inProgress(latest) { return latest }
    let ordered = all.sorted { order($0) < order($1) }
    guard let i = ordered.firstIndex(where: { $0.ratingKey == latest.ratingKey }) else { return nil }
    // Specials (season 0) only follow a special.
    let specials = latest.parentIndex == 0
    return ordered[(i + 1)...].first { !watched($0) && (specials || $0.parentIndex != 0) }
  }

  static func order(_ e: PlexMetadata) -> Order { Order(season: e.parentIndex ?? 0, episode: e.index ?? 0) }

  struct Order: Comparable {
    var season: Int
    var episode: Int
    static func < (a: Order, b: Order) -> Bool { (a.season, a.episode) < (b.season, b.episode) }
  }

  static func inProgress(_ e: PlexMetadata) -> Bool { (e.viewOffset ?? 0) > 0 }
  static func watched(_ e: PlexMetadata) -> Bool { (e.viewCount ?? 0) > 0 }
}
