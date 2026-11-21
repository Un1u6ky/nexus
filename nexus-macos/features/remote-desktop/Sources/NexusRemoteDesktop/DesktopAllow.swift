import Foundation

/// The viewers the person once let in, by device id only. An address says nothing about who sits there, and a
/// device that is removed or blocked is forgotten.
final class DesktopAllow {
    private let lock = NSLock()
    private var ids: Set<UUID> = []
    private let url: URL

    init(url: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support")
        self.url = url ?? support.appendingPathComponent("Nexus/desktop-allow.txt")
        load()
    }

    func known(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ids.contains(id)
    }

    func remember(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if ids.insert(id).inserted {
            save()
        }
    }

    /// Forgets every id that is not in `trusted`.
    func keep(_ trusted: Set<UUID>) {
        lock.lock()
        defer { lock.unlock() }
        let next = ids.intersection(trusted)
        if next != ids {
            ids = next
            save()
        }
    }

    private func load() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var dropped = false
        for line in text.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("id "), let id = UUID(uuidString: String(text.dropFirst(3))) {
                ids.insert(id)
            } else if !text.isEmpty {
                // "ip" lines of older builds let any device at that address in. They are not read and are dropped.
                dropped = true
            }
        }
        if dropped {
            save()
        }
    }

    private func save() {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lines = ids.map { "id \($0.uuidString.lowercased())" }.sorted()
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
