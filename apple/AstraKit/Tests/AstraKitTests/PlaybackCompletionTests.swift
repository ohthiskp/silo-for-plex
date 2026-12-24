import XCTest

@testable import AstraKit

final class PlaybackCompletionTests: XCTestCase {
  func testPastNinetyPercentIsFinished() {
    XCTAssertTrue(PlaybackCompletion.isFinished(position: 5_400, duration: 6_000, markers: []))
    XCTAssertFalse(PlaybackCompletion.isFinished(position: 5_000, duration: 6_000, markers: []))
  }

  func testFinalCreditsCountAsFinished() {
    let credits = SkipMarker(kind: .credits, start: 4_800, end: 6_000, isFinal: true)
    XCTAssertTrue(PlaybackCompletion.isFinished(position: 4_850, duration: 6_000, markers: [credits]))
    XCTAssertFalse(PlaybackCompletion.isFinished(position: 4_700, duration: 6_000, markers: [credits]))
  }

  func testMidFileCreditsDoNotCount() {
    let midCredits = SkipMarker(kind: .credits, start: 4_000, end: 4_300)
    XCTAssertFalse(PlaybackCompletion.isFinished(position: 4_100, duration: 6_000, markers: [midCredits]))
  }

  func testLastFrameIsFinished() {
    XCTAssertTrue(PlaybackCompletion.isFinished(position: 0, duration: 0, markers: [], reachedEnd: true))
    XCTAssertFalse(PlaybackCompletion.isFinished(position: 0, duration: 6_000, markers: []))
  }
}
