import Foundation
import UniformTypeIdentifiers

/// A link or text that went to or came from a computer.
struct HandoffRecord: Identifiable, Equatable, Codable {
    var id = UUID()
    var peerName: String
    var incoming: Bool
    var shown: String
    var date = Date()
}

/// The last links and texts that went to or came from a computer, newest first: five, as on the Mac, Windows,
/// and Android. They are kept so the list is still there the next time Nexus opens.
enum HandoffHistory {
    static let limit = 5
    static let key = "Nexus.handoffHistory"

    static func adding(_ record: HandoffRecord, to history: [HandoffRecord]) -> [HandoffRecord] {
        Array(([record] + history).prefix(limit))
    }

    static func encode(_ history: [HandoffRecord]) -> Data? {
        try? JSONEncoder().encode(Array(history.prefix(limit)))
    }

    static func decode(_ data: Data?) -> [HandoffRecord] {
        guard let data, let saved = try? JSONDecoder().decode([HandoffRecord].self, from: data) else { return [] }
        return Array(saved.prefix(limit))
    }
}

/// Links saved by the Share extension stay in the app group until the person sends or discards them.
struct SharedLink: Identifiable, Equatable {
    let file: URL
    let url: URL

    var id: URL { file }
}

enum SharedLinks {
    static func canImport(_ provider: NSItemProvider) -> Bool {
        provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
    }

    static func read(from provider: NSItemProvider) async throws -> URL {
        guard canImport(provider) else { throw CocoaError(.fileReadUnsupportedScheme) }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadObject(ofClass: NSURL.self) { object, error in
                if let url = object as? URL, let link = HandoffOpen.link(from: url.absoluteString) {
                    continuation.resume(returning: link)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnsupportedScheme))
                }
            }
        }
    }


    static func recordSent(_ record: HandoffRecord, in container: URL) throws {
        let directory = container.appendingPathComponent("SharedLinkReceipts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(
            to: directory.appendingPathComponent(record.id.uuidString), options: .atomic
        )
    }

    static func sentRecords(in container: URL) -> [(file: URL, record: HandoffRecord)] {
        let directory = container.appendingPathComponent("SharedLinkReceipts", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in
            guard let id = UUID(uuidString: file.lastPathComponent),
                  let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(HandoffRecord.self, from: data),
                  record.id == id else { return nil }
            return (file, record)
        }
    }

    static func save(_ url: URL, in container: URL) throws {
        guard let link = HandoffOpen.link(from: url.absoluteString) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let directory = container.appendingPathComponent("SharedLinks", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(UUID().uuidString)
        try Data(link.absoluteString.utf8).write(to: file, options: .atomic)
    }

    static func pending(in container: URL) -> [SharedLink] {
        let directory = container.appendingPathComponent("SharedLinks", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles
        )) ?? []
        return files.sorted {
            let left = try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate
            let right = try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate
            if left == right { return $0.lastPathComponent < $1.lastPathComponent }
            return (left ?? .distantPast) < (right ?? .distantPast)
        }.compactMap { file in
            guard UUID(uuidString: file.lastPathComponent) != nil,
                  let text = try? String(contentsOf: file, encoding: .utf8),
                  let url = HandoffOpen.link(from: text) else { return nil }
            return SharedLink(file: file, url: url)
        }
    }

    private static let presentedPrefix = ".presented-"

    private static func presentationMarker(for file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(presentedPrefix + file.lastPathComponent)
    }

    static func markPresented(_ links: [SharedLink]) {
        for link in links {
            try? Data().write(to: presentationMarker(for: link.file), options: .atomic)
        }
    }

    /// Called once at process start. Links imported from a new Share request
    /// are untouched until their recipient picker has actually been shown.
    static func discardPresented(in container: URL) {
        let manager = FileManager.default
        let directory = container.appendingPathComponent("SharedLinks", isDirectory: true)
        let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for marker in files where marker.lastPathComponent.hasPrefix(presentedPrefix) {
            let id = String(marker.lastPathComponent.dropFirst(presentedPrefix.count))
            guard UUID(uuidString: id) != nil else { continue }
            let file = directory.appendingPathComponent(id)
            do {
                if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
                try manager.removeItem(at: marker)
            } catch {
                // Keep the marker for another launch if removing the link failed.
            }
        }
    }

    static func remove(_ link: SharedLink) throws {
        let manager = FileManager.default
        do {
            try manager.removeItem(at: link.file)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Already discarded.
        }
        try? manager.removeItem(at: presentationMarker(for: link.file))
    }
}
