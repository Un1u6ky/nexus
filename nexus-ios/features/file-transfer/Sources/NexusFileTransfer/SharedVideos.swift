import Darwin
import Foundation

/// A batch is offered to the app only after every attachment has been copied.
enum SharedVideos {
    /// Held while the share extension is choosing a recipient or sending. If iOS
    /// ends that process, the app can recover the completely imported files.
    final class Lease {
        private let descriptor: Int32

        fileprivate init(_ descriptor: Int32) { self.descriptor = descriptor }
        deinit { close(descriptor) }
    }

    static func prepareForSending(_ batch: URL) throws -> Lease {
        let lock = batch.appendingPathComponent(".sending")
        let descriptor = open(lock.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw CocoaError(.fileWriteUnknown)
        }
        let lease = Lease(descriptor)
        // Publish this marker only after the entire batch is copied and locked.
        try Data().write(to: batch.appendingPathComponent(".ready"), options: .atomic)
        return lease
    }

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
        let recovered = recovering ? contents(of: destination).filter { batch in
            guard UUID(uuidString: batch.lastPathComponent) != nil else { return false }
            // A previous process already offered this batch if its marker was removed.
            // Older claimed batches have no marker either and must not reopen their picker.
            guard manager.fileExists(atPath: presentationMarker(in: batch).path) else {
                try? manager.removeItem(at: batch)
                return false
            }
            return true
        } : []
        let claimed = contents(of: pending).compactMap { batch -> URL? in
            let name = batch.lastPathComponent
            let hidden = name.hasPrefix(".")
            let id = hidden ? String(name.dropFirst()) : name
            guard UUID(uuidString: id) != nil else { return nil }
            // Only recover hidden batches once the extension finished importing every item.
            if hidden && !manager.fileExists(atPath: batch.appendingPathComponent(".ready").path) { return nil }
            let lock = batch.appendingPathComponent(".sending")
            let descriptor = open(lock.path, O_RDWR)
            if descriptor >= 0 && flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                close(descriptor)
                return nil
            }
            if descriptor < 0 && manager.fileExists(atPath: lock.path) { return nil }
            defer { if descriptor >= 0 { close(descriptor) } }
            let claimed = destination.appendingPathComponent(id, isDirectory: true)
            do {
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                // Mark the batch before claiming it, so even a background launch
                // that ends before the picker appears can safely recover it.
                try Data().write(to: presentationMarker(in: batch), options: .atomic)
                try manager.moveItem(at: batch, to: claimed)
                return claimed
            } catch {
                return nil
            }
        }
        return (recovered + claimed).flatMap(files)
    }

    private static func presentationMarker(in batch: URL) -> URL {
        batch.appendingPathComponent(".awaiting-presentation")
    }

    static func markPresented(_ files: Set<URL>) {
        let batches = Set(files.map { $0.deletingLastPathComponent().deletingLastPathComponent() })
        for batch in batches {
            try? FileManager.default.removeItem(at: presentationMarker(in: batch))
        }
    }

    static func files(in batch: URL) -> [URL] {
        contents(of: batch).flatMap(contents)
    }

    /// The extension writes completed transfers independently of the app's own history.
    static func recordSent(_ record: TransferRecord, in container: URL) throws {
        let directory = container.appendingPathComponent("SharedVideoReceipts", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(
            to: directory.appendingPathComponent(record.id.uuidString), options: .atomic
        )
    }

    static func sentRecords(in container: URL) -> [(file: URL, record: TransferRecord)] {
        let directory = container.appendingPathComponent("SharedVideoReceipts", isDirectory: true)
        return contents(of: directory).compactMap { file in
            guard let id = UUID(uuidString: file.lastPathComponent),
                  let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(TransferRecord.self, from: data),
                  record.id == id else { return nil }
            return (file, record)
        }
    }

    private static func contents(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    static func discard(_ file: URL) throws {
        let manager = FileManager.default
        let item = file.deletingLastPathComponent()
        let batch = item.deletingLastPathComponent()
        do {
            try manager.removeItem(at: item)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // It was already removed, for example after cancelling the same request twice.
        }
        if files(in: batch).isEmpty {
            try? manager.removeItem(at: batch)
        }
    }

    static func remove(_ file: URL) {
        try? discard(file)
    }
}
