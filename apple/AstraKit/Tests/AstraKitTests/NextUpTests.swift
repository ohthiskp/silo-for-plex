import XCTest

@testable import AstraKit

final class NextUpTests: XCTestCase {
  private func ep(
    _ s: Int, _ e: Int, viewed: Int? = nil, watched: Bool = false, offset: Int? = nil
  ) -> PlexMetadata {
    var item = PlexMetadata(ratingKey: "\(s)x\(e)", type: .episode, title: "S\(s)E\(e)")
    item.parentIndex = s
    item.index = e
    item.lastViewedAt = viewed
    item.viewCount = watched ? 1 : 0
    item.viewOffset = offset
    return item
  }

  func testFinishedEpisodeGivesTheNextOne() {
    let show = [ep(1, 1, viewed: 10, watched: true), ep(1, 2, viewed: 20, watched: true), ep(1, 3)]
    XCTAssertEqual(NextUp.pick(show)?.ratingKey, "1x3")
  }

  func testOlderHalfWatchedEpisodeDoesNotPullBackASeason() {
    // KP: an episode left part way in season 1 kept coming back after season 3.
    let show = [
      ep(1, 4, viewed: 5, offset: 600_000),
      ep(3, 1, viewed: 50, watched: true), ep(3, 2, viewed: 60, watched: true), ep(3, 3),
    ]
    XCTAssertEqual(NextUp.pick(show)?.ratingKey, "3x3")
  }

  func testLastPlayedLeftPartWayComesBack() {
    let show = [ep(2, 1, viewed: 10, watched: true), ep(2, 2, viewed: 20, offset: 300_000), ep(2, 3)]
    XCTAssertEqual(NextUp.pick(show)?.ratingKey, "2x2")
  }

  func testNextSeasonStartsAfterAFinale() {
    let show = [ep(1, 10, viewed: 10, watched: true), ep(2, 1), ep(2, 2)]
    XCTAssertEqual(NextUp.pick(show)?.ratingKey, "2x1")
  }

  func testSkipsEpisodesAlreadyWatchedAndSpecials() {
    let show = [ep(0, 1), ep(1, 1, viewed: 30, watched: true), ep(1, 2, viewed: 10, watched: true), ep(1, 3)]
    XCTAssertEqual(NextUp.pick(show)?.ratingKey, "1x3")
  }

  func testWholeSeasonMarkedAtOnceGoesToTheEnd() {
    let show = [ep(1, 1, viewed: 99, watched: true), ep(1, 2, viewed: 99, watched: true), ep(2, 1)]
    XCTAssertEqual(NextUp.pick(show)?.ratingKey, "2x1")
  }

  func testFinishedShowHasNothingNext() {
    XCTAssertNil(NextUp.pick([ep(1, 1, viewed: 10, watched: true)]))
    XCTAssertNil(NextUp.pick([ep(1, 1)]), "never played")
  }
}
