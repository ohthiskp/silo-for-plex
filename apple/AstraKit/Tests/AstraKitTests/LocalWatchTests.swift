import XCTest

@testable import AstraKit

final class LocalWatchTests: XCTestCase {
  private func store() -> LocalWatchStore {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString).json")
    return LocalWatchStore(profileKey: "local-m", url: url, now: { Date(timeIntervalSince1970: 1_000) })
  }

  private func report(_ key: String, _ time: Int, of duration: Int = 100_000) -> TimelineReport {
    TimelineReport(ratingKey: key, key: "/library/metadata/\(key)", state: .paused, timeMs: time, durationMs: duration)
  }

  func testProgressThenWatchedPast90Percent() {
    let s = store()
    s.report(report("10", 30_000))
    var movie = PlexMetadata(ratingKey: "10", type: .movie, title: "Dune", duration: 100_000, viewOffset: 55_000)
    movie.viewCount = 3
    var seen = s.apply(to: movie)
    XCTAssertEqual(seen.viewOffset, 30_000)
    XCTAssertEqual(seen.viewCount, 0)
    XCTAssertEqual(s.inProgress(), ["10"])
    s.report(report("10", 95_000))
    seen = s.apply(to: movie)
    XCTAssertNil(seen.viewOffset)
    XCTAssertTrue(seen.isWatched)
    XCTAssertEqual(s.inProgress(), [])
  }

  func testUntouchedTitleIsUnwatchedForTheProfile() {
    var movie = PlexMetadata(ratingKey: "11", type: .movie, title: "Heat", duration: 100_000, viewOffset: 40_000)
    movie.viewCount = 1
    let seen = store().apply(to: movie)
    XCTAssertNil(seen.viewOffset)
    XCTAssertFalse(seen.isWatched)
  }

  func testShowsCountTheirOwnWatchedEpisodes() {
    let s = store()
    s.setWatched([(key: "e1", show: "show", season: "s1"), (key: "e2", show: "show", season: "s1")], watched: true)
    var show = PlexMetadata(ratingKey: "show", type: .show, title: "Severance")
    show.leafCount = 2
    show.viewedLeafCount = 0
    XCTAssertTrue(s.apply(to: show).isWatched)
    s.setWatched([(key: "e2", show: "show", season: "s1")], watched: false)
    XCTAssertEqual(s.apply(to: show).viewedLeafCount, 1)
  }

  func testSavedAndReadBack() {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString).json")
    LocalWatchStore(profileKey: "m", url: url).report(report("7", 20_000))
    XCTAssertEqual(LocalWatchStore(profileKey: "m", url: url).entry("7")?.offsetMs, 20_000)
  }

  func testClientKeepsTheProfilesProgressAwayFromPlex() async throws {
    let transport = FakeTransport { request in
      XCTAssertNotEqual(request.url?.path, "/:/timeline", "progress must not reach Plex")
      XCTAssertNotEqual(request.url?.path, "/:/scrobble", "watched must not reach Plex")
      if request.url?.path == "/library/metadata/5" {
        return (200, Data(#"{"MediaContainer":{"Metadata":[{"ratingKey":"5","type":"episode","title":"Ep","duration":100000,"viewOffset":90000,"grandparentRatingKey":"show","parentRatingKey":"s1"}]}}"#.utf8))
      }
      return (404, Data())
    }
    let s = store()
    let client = PlexServerClient(
      baseURL: URL(string: "http://omega:32400")!, token: "t", serverName: "Omega", info: testInfo, transport: transport
    ).with(localWatch: s)
    try await client.reportTimeline(report("5", 20_000))
    XCTAssertEqual(s.entry("5")?.showKey, "show")
    let cw = try await client.continueWatching(count: 5)
    XCTAssertEqual(cw.map(\.ratingKey), ["5"])
    XCTAssertEqual(cw.first?.viewOffset, 20_000)
    try await client.markWatched(ratingKey: "5")
    XCTAssertEqual(s.entry("5")?.watched, true)
    let after = try await client.continueWatching(count: 5)
    XCTAssertTrue(after.isEmpty)
  }
}
