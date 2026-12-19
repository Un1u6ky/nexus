import Foundation
import XCTest
@testable import NexusQuietMode

final class FocusShortcutTests: XCTestCase {
    private func actions(_ shortcut: FocusShortcut) throws -> [[String: Any]] {
        let plist = try PropertyListSerialization.propertyList(from: shortcut.workflow(), options: [], format: nil)
        return try XCTUnwrap((plist as? [String: Any])?["WFWorkflowActions"] as? [[String: Any]])
    }

    func testConfirmationWaitsForTheSystemToReportTheChangedFocus() async {
        var readings: [Bool?] = [false, nil, true]
        let actual = await ShortcutsTool.confirmedStatus(expected: true, read: { readings.removeFirst() }, pause: {})
        XCTAssertEqual(actual, true)
        XCTAssertTrue(readings.isEmpty)
    }

    func testConfirmationReturnsTheActualValueIfTheChangeNeverArrives() async {
        var count = 0
        let actual = await ShortcutsTool.confirmedStatus(expected: false, read: { count += 1; return true }, pause: {})
        XCTAssertEqual(actual, true)
        XCTAssertEqual(count, 3)
    }

    func testSetFocusCommandsSelectDefaultMode() throws {
        for (shortcut, enabled) in [(FocusShortcut.on, 1), (.off, 0)] {
            let actions = try actions(shortcut)
            XCTAssertEqual(actions.count, 1)
            XCTAssertEqual(actions[0]["WFWorkflowActionIdentifier"] as? String, "is.workflow.actions.dnd.set")
            let params = try XCTUnwrap(actions[0]["WFWorkflowActionParameters"] as? [String: Any])
            XCTAssertEqual(params["Enabled"] as? Int, enabled)
            XCTAssertNil(params["FocusModes"])
            if enabled == 1 { XCTAssertEqual(params["AssertionType"] as? String, "Turned Off") }
        }
    }

    func testStatusCommandReturnsTextForBothBranches() throws {
        let actions = try actions(.status)
        XCTAssertEqual(actions.count, 6)
        XCTAssertEqual(actions[0]["WFWorkflowActionIdentifier"] as? String, "is.workflow.actions.dnd.getfocus")
        let focus = try XCTUnwrap(actions[0]["WFWorkflowActionParameters"] as? [String: Any])
        let branch = try XCTUnwrap(actions[1]["WFWorkflowActionParameters"] as? [String: Any])
        let input = try XCTUnwrap(branch["WFInput"] as? [String: Any])
        let variable = try XCTUnwrap(input["Variable"] as? [String: Any])
        let source = try XCTUnwrap(variable["Value"] as? [String: Any])
        XCTAssertEqual(source["OutputUUID"] as? String, focus["UUID"] as? String)
        XCTAssertEqual(branch["WFCondition"] as? Int, 100)
        let on = try XCTUnwrap(actions[2]["WFWorkflowActionParameters"] as? [String: Any])
        let off = try XCTUnwrap(actions[4]["WFWorkflowActionParameters"] as? [String: Any])
        XCTAssertEqual(on["WFTextActionText"] as? String, "on")
        XCTAssertEqual(off["WFTextActionText"] as? String, "off")
        for index in [3, 5] {
            let params = try XCTUnwrap(actions[index]["WFWorkflowActionParameters"] as? [String: Any])
            XCTAssertEqual(params["GroupingIdentifier"] as? String, branch["GroupingIdentifier"] as? String)
        }
    }
}
