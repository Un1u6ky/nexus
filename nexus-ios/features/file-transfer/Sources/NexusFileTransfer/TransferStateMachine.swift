import Foundation

public enum TransferPhase: String, Codable, Equatable, Sendable {
    case idle
    case requested
    case waitingForAcceptance
    case accepted
    case transferring
    case verifying
    case completed
    case rejected
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .rejected, .failed, .cancelled:
            return true
        default:
            return false
        }
    }

    /// A transfer that moves bytes now. Nexus asks iOS for a little more time off screen while one runs; one that
    /// still waits for a tap on Accept does not need it.
    public var keepsAppAwake: Bool {
        switch self {
        case .requested, .accepted, .transferring, .verifying:
            return true
        default:
            return false
        }
    }
}

public enum TransferDirection: String, Codable, Sendable {
    case outgoing
    case incoming
}

public struct TransferSnapshot: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var peerName: String
    public var direction: TransferDirection
    public var fileName: String
    public var bytesDone: Int64
    public var bytesTotal: Int64
    public var phase: TransferPhase
    public var speedBytesPerSecond: Double
    public var etaSeconds: Double?
    public var statusText: String
    /// Where a received transfer was saved: the top-level files and folders.
    public var savedPaths: [String] = []

    public init(
        id: UUID,
        peerName: String,
        direction: TransferDirection,
        fileName: String,
        bytesDone: Int64,
        bytesTotal: Int64,
        phase: TransferPhase,
        speedBytesPerSecond: Double,
        etaSeconds: Double?,
        statusText: String
    ) {
        self.id = id
        self.peerName = peerName
        self.direction = direction
        self.fileName = fileName
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.phase = phase
        self.speedBytesPerSecond = speedBytesPerSecond
        self.etaSeconds = etaSeconds
        self.statusText = statusText
    }

    /// A finished incoming transfer can be shown in Files.
    public var canReveal: Bool {
        direction == .incoming && phase == .completed && !savedPaths.isEmpty
    }

    public var fraction: Double {
        guard bytesTotal > 0 else { return phase == .completed ? 1 : 0 }
        return min(1, Double(bytesDone) / Double(bytesTotal))
    }
}

/// One finished transfer for Recent transfers: what went from which device to which, and when.
public struct TransferRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var file: String
    public var from: String
    public var to: String
    public var date: Date
    public var incoming: Bool

    public init(id: UUID, file: String, from: String, to: String, date: Date, incoming: Bool) {
        self.id = id
        self.file = file
        self.from = from
        self.to = to
        self.date = date
        self.incoming = incoming
    }

    /// The other device: where a received file came from, or where a sent one went.
    public var peer: String { incoming ? from : to }
}

/// What a file is by its extension, for the tile in front of a recent transfer.
public enum FileKind: Equatable, Sendable {
    case pdf, image, video, audio, archive, document, app, code, other

    public init(fileName: String) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": self = .pdf
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "dng", "raw": self = .image
        case "mp4", "mov", "m4v", "mkv", "webm", "avi", "3gp": self = .video
        case "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus": self = .audio
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz": self = .archive
        case "doc", "docx", "txt", "rtf", "odt", "pages", "xls", "xlsx", "csv", "ppt", "pptx", "key", "md": self = .document
        case "ipa", "apk", "aab", "dmg", "pkg", "exe", "msi", "msix", "appimage", "deb", "rpm", "app": self = .app
        case "xml", "json", "html", "htm", "css", "js", "ts", "swift", "kt", "java", "py", "sh", "rs", "c", "cpp", "h", "hpp", "cs", "go", "yml", "yaml", "toml", "plist", "log": self = .code
        default: self = .other
        }
    }
}

/// Recent transfers: newest first, at most 25, kept between launches.
public enum TransferHistory {
    public static let limit = 25
    /// How many the Files page shows before All.
    public static let shown = 3
    static let key = "Nexus.recentTransfers"

    public static func add(_ records: [TransferRecord], _ record: TransferRecord) -> [TransferRecord] {
        Array(([record] + records.filter { $0.id != record.id }).prefix(limit))
    }

    public static func load(_ defaults: UserDefaults = .standard) -> [TransferRecord] {
        guard let data = defaults.data(forKey: key), let records = try? JSONDecoder().decode([TransferRecord].self, from: data) else { return [] }
        return Array(records.prefix(limit))
    }

    public static func save(_ records: [TransferRecord], _ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: key) }
    }
}
