import Foundation

enum DesktopLog {
    private static let gate = NSLock()
    private static var queued = 0
    private static let limit = 4096
    private static let queue = DispatchQueue(label: "nexus.desktop.log")
    private static var handle: FileHandle?
    private static let file = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("desktop.log")

    static func write(role: String, event: String, _ rest: String) {
        gate.lock()
        if queued >= limit {
            gate.unlock()
            return
        }
        queued += 1
        gate.unlock()
        let line = "\(stamp()) \(role) \(event) \(rest)\n"
        queue.async {
            append(line)
            gate.lock()
            queued -= 1
            gate.unlock()
        }
    }

    private static func append(_ line: String) {
        if handle == nil {
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil)
            }
            handle = try? FileHandle(forWritingTo: file)
            handle?.seekToEndOfFile()
        }
        guard let data = line.data(using: .utf8) else { return }
        handle?.write(data)
    }

    private static func stamp() -> String {
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        let sec = (ms / 1000) % 60
        let min = (ms / 60_000) % 60
        let hour = (ms / 3_600_000) % 24
        return String(format: "%02d:%02d:%02d.%03d", hour, min, sec, ms % 1000)
    }
}
