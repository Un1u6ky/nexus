import XCTest
@testable import NexusRemoteInput

final class PhoneTrackpadTests: XCTestCase {
    func testPointerCrossesToDisplayOnLeftAndStopsAtOuterEdge() {
        let frames = [CGRect(x: -100, y: 0, width: 100, height: 80), CGRect(x: 0, y: 0, width: 100, height: 100)]
        XCTAssertEqual(PhoneTrackpad.constrained(CGPoint(x: -5, y: 10), to: frames), CGPoint(x: -5, y: 10))
        XCTAssertEqual(PhoneTrackpad.constrained(CGPoint(x: -110, y: 85), to: frames), CGPoint(x: -100, y: 79))
    }
}
