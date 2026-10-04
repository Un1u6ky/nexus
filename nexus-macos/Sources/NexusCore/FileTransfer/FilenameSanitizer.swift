import Foundation

public enum FilenameSanitizer {
    private static let reserved: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    public static func sanitize(_ raw: String) -> String? {
        if raw.contains("/") || raw.contains("\\") || raw.contains(":") || raw.contains("\0") {
            return nil
        }
        if raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return nil
        }
        var name = trimmed
        while name.hasSuffix(".") || name.hasSuffix(" ") {
            name.removeLast()
        }
        if name.isEmpty || name == "." || name == ".." || name.utf8.count > 255 {
            return nil
        }
        let stem = (name as NSString).deletingPathExtension
        if reserved.contains(stem.uppercased()) {
            return nil
        }
        return name
    }

    public static func destination(directory: URL, filename: String) throws -> URL {
        guard let safe = sanitize(filename) else {
            throw NearbyError.invalidFilename
        }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        var candidate = root.appendingPathComponent(safe, isDirectory: false)
        if FileManager.default.fileExists(atPath: candidate.path) {
            let stem = (safe as NSString).deletingPathExtension
            let ext = (safe as NSString).pathExtension
            var index = 2
            while true {
                let next = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
                candidate = root.appendingPathComponent(next, isDirectory: false)
                if !FileManager.default.fileExists(atPath: candidate.path) { break }
                index += 1
                if index > 10_000 { throw NearbyError.fileSystem("Could not choose a filename") }
            }
        }
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard resolved.path.hasPrefix(prefix) else {
            throw NearbyError.invalidFilename
        }
        return resolved
    }
}
