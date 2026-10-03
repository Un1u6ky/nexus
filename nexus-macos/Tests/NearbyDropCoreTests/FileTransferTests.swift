import CryptoKit
import Foundation
@testable import NearbyDropCore

struct FileTransferTests {
    func streamingHashMatchesFullBuffer() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let payload = Data((0..<200_000).map { UInt8($0 % 251) })
        try payload.write(to: url)
        let streamed = try FileHasher.sha256(of: url)
        let direct = Data(SHA256.hash(data: payload))
        try expectEqual(streamed, direct)
        try expectEqual(FileHasher.sha256(data: payload), direct)
    }

    func filenameSanitizerRejectsTraversalAndReservedNames() throws {
        try expect(FilenameSanitizer.sanitize("../../some/file") == nil)
        try expect(FilenameSanitizer.sanitize("..\\..\\some\\file") == nil)
        try expect(FilenameSanitizer.sanitize("..") == nil)
        try expect(FilenameSanitizer.sanitize("foo/bar") == nil)
        try expect(FilenameSanitizer.sanitize("CON.txt") == nil)
        try expect(FilenameSanitizer.sanitize("aux") == nil)
        try expect(FilenameSanitizer.sanitize("nul") == nil)
        try expect(FilenameSanitizer.sanitize("COM1") == nil)
        try expect(FilenameSanitizer.sanitize("bad\u{0000}name") == nil)
        try expectEqual(FilenameSanitizer.sanitize("photo.jpg"), "photo.jpg")
        try expectEqual(FilenameSanitizer.sanitize("  report.pdf  "), "report.pdf")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = try FilenameSanitizer.destination(directory: directory, filename: "photo.jpg")
        let root = directory.standardizedFileURL.resolvingSymlinksInPath().path
        try expect(destination.path.hasPrefix(root + "/"))
        try expectThrows(NearbyError.invalidFilename) {
            try FilenameSanitizer.destination(directory: directory, filename: "../../some/file")
        }
    }

    func transferStateMachine() throws {
        var machine = TransferStateMachine()
        try machine.apply(.request)
        try machine.apply(.metadataReady)
        try machine.apply(.accept)
        try machine.apply(.startBytes)
        try machine.apply(.bytesFinished)
        try machine.apply(.hashOk)
        try expectEqual(machine.phase, .completed)

        var rejected = TransferStateMachine()
        try rejected.apply(.request)
        try rejected.apply(.metadataReady)
        try rejected.apply(.reject)
        try expectEqual(rejected.phase, .rejected)

        var cancelled = TransferStateMachine()
        try cancelled.apply(.request)
        try cancelled.apply(.cancel)
        try expectEqual(cancelled.phase, .cancelled)

        var failed = TransferStateMachine(phase: .verifying)
        try failed.apply(.hashFailed)
        try expectEqual(failed.phase, .failed)

        try expectThrows { try machine.apply(.accept) }
        try expectThrows { _ = try TransferStateMachine.transition(from: .idle, event: .accept) }
        try expectThrows { _ = try TransferStateMachine.transition(from: .completed, event: .cancel) }
    }

    func metadataRejectsFoldersAndTraversal() throws {
        let id = UUID()
        var folder = sample(id)
        folder.kind = "folder"
        try expectThrows { try TransferValidator.validate(folder, transferId: id, expectedIndex: 0) }
        var traversal = sample(id)
        traversal.filename = "../../some/file"
        try expectThrows(NearbyError.invalidFilename) {
            try TransferValidator.validate(traversal, transferId: id, expectedIndex: 0)
        }
    }

    private func sample(_ id: UUID) -> FileMetadataMessage {
        FileMetadataMessage(
            transferId: id.uuidString.lowercased(),
            fileIndex: 0,
            filename: "photo.jpg",
            size: 12,
            mimeType: "image/jpeg",
            sha256: String(repeating: "ab", count: 32),
            kind: "file"
        )
    }
}
