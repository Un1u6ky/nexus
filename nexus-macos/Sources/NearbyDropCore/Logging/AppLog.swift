import Foundation
import os

public enum LogCategory: String, Sendable, CaseIterable {
    case discovery = "DISCOVERY"
    case pairing = "PAIRING"
    case transport = "TRANSPORT"
    case transfer = "TRANSFER"
    case error = "ERROR"
}

public final class AppLog: @unchecked Sendable {
    public static let shared = AppLog()

    public var isVerbose = false
    public var onAppend: (@Sendable (String) -> Void)?

    private let lock = NSLock()
    private var lines: [String] = []
    private let limit = 400
    private let loggers: [LogCategory: Logger] = {
        var map: [LogCategory: Logger] = [:]
        for category in LogCategory.allCases {
            map[category] = Logger(subsystem: "local.nearbydrop", category: category.rawValue)
        }
        return map
    }()

    public func log(_ category: LogCategory, _ message: String, verbose: Bool = false) {
        if verbose && !isVerbose { return }
        let line = "[\(category.rawValue)] \(message)"
        lock.lock()
        lines.append(line)
        if lines.count > limit {
            lines.removeFirst(lines.count - limit)
        }
        let handler = onAppend
        lock.unlock()
        loggers[category]?.info("\(line, privacy: .public)")
        handler?(line)
    }

    public func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

func ndLog(_ category: LogCategory, _ message: String, verbose: Bool = false) {
    AppLog.shared.log(category, message, verbose: verbose)
}
