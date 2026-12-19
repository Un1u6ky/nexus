import Foundation
import XCTest
@testable import NexusQuietMode

final class FocusFileRevisionTests: XCTestCase {
    func testDetectsAFileReplacementWithoutReadingItsContents() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Assertions.json")
        XCTAssertNil(FocusFileRevision.read(path: file.path))
        try Data("first".utf8).write(to: file)
        let first = try XCTUnwrap(FocusFileRevision.read(path: file.path))
        XCTAssertEqual(first, FocusFileRevision.read(path: file.path))
        try Data("other".utf8).write(to: file, options: .atomic)
        XCTAssertNotEqual(first, FocusFileRevision.read(path: file.path))
    }
}
