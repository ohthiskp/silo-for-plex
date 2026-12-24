import Foundation

/// The For You trending list (TMDB's trending this week, in TMDB's order),
/// saved on disk so Home shows the hero and Top Trending the moment the app
/// opens; it's refreshed in the background.
public struct TrendingSnapshot: Codable, Sendable {
  public var savedAt: Date
  public var items: [TMDBItem]

  public init(savedAt: Date, items: [TMDBItem]) {
    self.savedAt = savedAt
    self.items = items
  }

  public static func url(in folder: URL) -> URL { folder.appendingPathComponent("TrendingTMDB.json") }

  public static func load(from url: URL) -> TrendingSnapshot? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(TrendingSnapshot.self, from: data)
  }

  public func save(to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(self).write(to: url, options: .atomic)
  }

  /// Newer than this, no refresh is needed at all.
  public static let freshFor: TimeInterval = 3600
  public func isFresh(now: Date = Date()) -> Bool { now.timeIntervalSince(savedAt) < Self.freshFor }
}

/// For You's Recently Released and All-Time Greats lists from TMDB, saved on
/// the device so For You opens with them instead of waiting on 14 TMDB
/// requests every launch. Refreshed in the background.
public struct ForYouRowsSnapshot: Codable, Sendable {
  public var savedAt: Date
  public var recent: [TMDBItem]
  public var greats: [TMDBItem]

  public init(savedAt: Date, recent: [TMDBItem], greats: [TMDBItem]) {
    self.savedAt = savedAt
    self.recent = recent
    self.greats = greats
  }

  public var isEmpty: Bool { recent.isEmpty && greats.isEmpty }

  public static func url(in folder: URL) -> URL { folder.appendingPathComponent("ForYouRows.json") }

  public static func load(from url: URL) -> ForYouRowsSnapshot? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(ForYouRowsSnapshot.self, from: data)
  }

  public func save(to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(self).write(to: url, options: .atomic)
  }

  /// These rows change slowly: newer than this, no refresh at all.
  public static let freshFor: TimeInterval = 6 * 3600
  public func isFresh(now: Date = Date()) -> Bool { now.timeIntervalSince(savedAt) < Self.freshFor }
}
