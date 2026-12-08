import Foundation

/// A batch is offered to the app only after every attachment has been copied.
enum SharedVideos {
    static func stage(in container: URL) throws -> URL {
        let batch = container.appendingPathComponent("SharedVideos", isDirectory: true)
            .appendingPathComponent(".\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        return batch
    }

    static func publish(_ batch: URL) throws {
        let ready = batch.deletingLastPathComponent()
            .appendingPathComponent(String(batch.lastPathComponent.dropFirst()), isDirectory: true)
        try FileManager.default.moveItem(at: batch, to: ready)
    }

    static func takePending(
        in container: URL,
        recovering: Bool = false,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) -> [URL] {
        let manager = FileManager.default
        let pending = container.appendingPathComponent("SharedVideos", isDirectory: true)
        let destination = temporaryDirectory.appendingPathComponent("nexus-shared-videos", isDirectory: true)
        let recovered = recovering ? contents(of: destination) : []
        let claimed = contents(of: pending).compactMap { batch -> URL? in
            // Hidden batch directories are still being copied by the share extension.
            guard UUID(uuidString: batch.lastPathComponent) != nil else { return nil }
            let claimed = destination.appendingPathComponent(batch.lastPathComponent, isDirectory: true)
            do {
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                try manager.moveItem(at: batch, to: claimed)
                return claimed
            } catch {
                return nil
            }
        }
        return (recovered + claimed).flatMap(contents).flatMap(contents)
    }

    private static func contents(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    static func remove(_ file: URL) {
        let manager = FileManager.default
        let item = file.deletingLastPathComponent()
        let batch = item.deletingLastPathComponent()
        try? manager.removeItem(at: item)
        if (try? manager.contentsOfDirectory(atPath: batch.path).isEmpty) == true {
            try? manager.removeItem(at: batch)
        }
    }
}
