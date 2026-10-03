import Foundation
import UniformTypeIdentifiers

enum PreparedFile {
    struct Item {
        var url: URL
        var filename: String
        var size: Int64
        var mimeType: String
        var sha256: Data
    }

    static func prepare(_ urls: [URL]) throws -> [Item] {
        guard !urls.isEmpty else {
            throw NearbyError.protocolViolation("No files selected")
        }
        guard urls.count <= ProtocolConstants.maxFilesPerTransfer else {
            throw NearbyError.unsupported("Too many files")
        }
        var items: [Item] = []
        var total: Int64 = 0
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw NearbyError.fileSystem("File does not exist")
            }
            if isDirectory.boolValue {
                throw NearbyError.unsupported("Folders are not supported yet")
            }
            guard let filename = FilenameSanitizer.sanitize(url.lastPathComponent) else {
                throw NearbyError.invalidFilename
            }
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard size >= 0, size <= ProtocolConstants.maxFileBytes else {
                throw NearbyError.unsupported("File is too large")
            }
            total += size
            guard total <= ProtocolConstants.maxFileBytes else {
                throw NearbyError.unsupported("Transfer is too large")
            }
            let digest = try FileHasher.sha256(of: url)
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            items.append(Item(url: url, filename: filename, size: size, mimeType: mime, sha256: digest))
        }
        return items
    }
}

enum TransferValidator {
    static func validate(_ metadata: FileMetadataMessage, transferId: UUID, expectedIndex: Int) throws {
        guard metadata.kind == "file" else {
            throw NearbyError.unsupported("Folders are not supported yet")
        }
        guard WireUUID.parse(metadata.transferId) == transferId else {
            throw NearbyError.protocolViolation("Transfer id mismatch")
        }
        guard metadata.fileIndex == expectedIndex else {
            throw NearbyError.protocolViolation("Unexpected file index")
        }
        guard metadata.size >= 0, metadata.size <= ProtocolConstants.maxFileBytes else {
            throw NearbyError.unsupported("File is too large")
        }
        guard FilenameSanitizer.sanitize(metadata.filename) != nil else {
            throw NearbyError.invalidFilename
        }
        guard let digest = Hex.decode(metadata.sha256), digest.count == 32 else {
            throw NearbyError.protocolViolation("Missing file hash")
        }
        if metadata.mimeType.count > 255 || metadata.mimeType.contains("\0") {
            throw NearbyError.protocolViolation("Bad mime type")
        }
    }
}
