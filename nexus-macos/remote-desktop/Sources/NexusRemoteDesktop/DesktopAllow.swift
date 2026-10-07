import Foundation

final class DesktopAllow {
    private let lock = NSLock()
    private var ids: Set<UUID> = []
    private var addresses: Set<String> = []
    private let url: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support")
        url = support.appendingPathComponent("Nexus/desktop-allow.txt")
        load()
    }

    func known(_ id: UUID?, host: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let id, ids.contains(id) {
            return true
        }
        return !host.isEmpty && addresses.contains(host)
    }

    func remember(_ id: UUID?, host: String) {
        lock.lock()
        defer { lock.unlock() }
        var changed = false
        if !host.isEmpty, addresses.insert(host).inserted {
            changed = true
        }
        if let id, ids.insert(id).inserted {
            changed = true
        }
        if changed {
            save()
        }
    }

    private func load() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for line in text.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("id "), let id = UUID(uuidString: String(text.dropFirst(3))) {
                ids.insert(id)
            } else if text.hasPrefix("ip ") {
                let host = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if !host.isEmpty {
                    addresses.insert(host)
                }
            }
        }
    }

    private func save() {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var lines: [String] = []
        for id in ids {
            lines.append("id \(id.uuidString.lowercased())")
        }
        for host in addresses {
            lines.append("ip \(host)")
        }
        try? lines.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
