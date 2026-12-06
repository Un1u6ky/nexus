import AppKit
import XCTest
@testable import NexusRemoteInput

final class PhoneTrackpadTests: XCTestCase {
    func testAppKitDecodesPhasedMagnification() throws {
        let phases: [(TrackpadMagnification.Phase, NSEvent.Phase, Double)] =
            [(.began, .began, 0), (.changed, .changed, 0.25), (.ended, .ended, 0)]
        for (phase, expected, delta) in phases {
            let cg = try XCTUnwrap(TrackpadMagnification.event(phase, delta: delta, at: .zero))
            let event = try XCTUnwrap(NSEvent(cgEvent: cg))
            XCTAssertEqual(event.type, .magnify)
            XCTAssertEqual(event.phase, expected)
            XCTAssertEqual(event.magnification, delta, accuracy: 0.001)
        }
    }

    func testPointerCrossesToDisplayOnLeftAndStopsAtOuterEdge() {
        let frames = [CGRect(x: -100, y: 0, width: 100, height: 80), CGRect(x: 0, y: 0, width: 100, height: 100)]
        XCTAssertEqual(PhoneTrackpad.constrained(CGPoint(x: -5, y: 10), to: frames), CGPoint(x: -5, y: 10))
        XCTAssertEqual(PhoneTrackpad.constrained(CGPoint(x: -110, y: 85), to: frames), CGPoint(x: -100, y: 79))
    }
}
