import XCTest
@testable import NexusQuietMode

final class QuietModeTests: XCTestCase {
    func testOlderStateDoesNotWin() {
        let local = QuietState(on: false, since: 20)
        XCTAssertFalse(local.takes(QuietState(on: true, since: 19)))
        XCTAssertTrue(local.takes(QuietState(on: true, since: 20)))
        XCTAssertFalse(QuietState(on: true, since: 20).takes(local))
        XCTAssertTrue(local.takes(QuietState(on: false, since: 21)))
        XCTAssertFalse(local.takes(QuietState(on: false, since: 20)))
    }
}
