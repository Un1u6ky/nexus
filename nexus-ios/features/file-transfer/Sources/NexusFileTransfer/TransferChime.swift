import AVFoundation
import Foundation
import UniformTypeIdentifiers
import UIKit

enum TransferCue: String, CaseIterable {
    case sending
    case sent
    case receiving
    case received

    var hertz: Double {
        switch self {
        case .sending: return 523
        case .sent: return 659
        case .receiving: return 392
        case .received: return 330
        }
    }

    var taps: Int {
        switch self {
        case .sending, .receiving: return 1
        case .sent, .received: return 2
        }
    }

    static func samples(_ cue: TransferCue) -> [Float] {
        let rate = 48_000.0
        let gap = 0.15
        let count = Int((0.24 + gap * Double(max(cue.taps - 1, 0))) * rate)
        var output = [Float](repeating: 0, count: count)
        let length = Int(0.24 * rate)
        for tap in 0..<cue.taps {
            let begin = Int(Double(tap) * gap * rate)
            let level: Float = tap == 0 ? 0.92 : 0.62
            for index in 0..<length {
                let time = Double(index) / rate
                let body = exp(-time * 16)
                let click = exp(-time * 46)
                let sample = sin(2 * Double.pi * cue.hertz * time) * body + sin(2 * Double.pi * cue.hertz * 2.5 * time) * click * 0.28
                let slot = begin + index
                if slot < output.count {
                    output[slot] += Float(sample) * level
                }
            }
        }
        return output
    }

    static func accepts(previous: Date?, now: Date) -> Bool {
        guard let previous else { return true }
        return now.timeIntervalSince(previous) >= 0.35
    }
}

enum TransferChime {
    private static var players: [AVAudioPlayer] = []
    private static var last: [TransferCue: Date] = [:]

    static func sending() { play(.sending) }
    static func sent() { play(.sent) }
    static func receiving() { play(.receiving) }
    static func received() { play(.received) }

    private static func play(_ cue: TransferCue) {
        let now = Date()
        guard TransferCue.accepts(previous: last[cue], now: now) else { return }
        last[cue] = now
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(.playback, options: [.mixWithOthers])
            try? session.setActive(true)
        }
        guard let bubble = try? AVAudioPlayer(data: wav(cue)) else { return }
        bubble.volume = 1
        players.removeAll { !$0.isPlaying }
        players.append(bubble)
        bubble.play()
    }

    private static func wav(_ cue: TransferCue) -> Data {
        let samples = TransferCue.samples(cue)
        var data = Data()
        data.append(contentsOf: [UInt8]("RIFF".utf8))
        data.append(uint32(UInt32(36 + samples.count * 2)))
        data.append(contentsOf: [UInt8]("WAVEfmt ".utf8))
        data.append(uint32(16))
        data.append(uint16(1))
        data.append(uint16(1))
        data.append(uint32(48_000))
        data.append(uint32(96_000))
        data.append(uint16(2))
        data.append(uint16(16))
        data.append(contentsOf: [UInt8]("data".utf8))
        data.append(uint32(UInt32(samples.count * 2)))
        for sample in samples {
            let clamped = max(-1, min(1, sample))
            data.append(uint16(UInt16(bitPattern: Int16(clamped * 30_000))))
        }
        return data
    }

    private static func uint16(_ value: UInt16) -> Data {
        var little = value.littleEndian
        return Data(bytes: &little, count: 2)
    }

    private static func uint32(_ value: UInt32) -> Data {
        var little = value.littleEndian
        return Data(bytes: &little, count: 4)
    }
}

enum TransferProgressText {
    static func eta(_ seconds: Double) -> String {
        if seconds < 60 { return String(localized: "\(Int(seconds.rounded())) s left") }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return String(localized: "\(minutes) min left") }
        return String(localized: "\(minutes / 60) h \(minutes % 60) min left")
    }
}

enum PhotoStaging {
    static func keep(_ source: URL) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-photos", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = source.pathExtension
        let stem = source.deletingPathExtension().lastPathComponent
        let base = stem.isEmpty ? "Photo" : stem
        var destination = directory.appendingPathComponent(ext.isEmpty ? base : "\(base).\(ext)")
        if FileManager.default.fileExists(atPath: destination.path) {
            let suffix = String(UUID().uuidString.prefix(4))
            destination = directory.appendingPathComponent(ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)")
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }
}


/// Keep input files under separate directories: two iPad windows may send files with the same name.
enum SendFileStaging {
    private static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("nexus-send", isDirectory: true)
    }

    static func owns(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        return parent.deletingLastPathComponent().path == root.standardizedFileURL.path
            && UUID(uuidString: parent.lastPathComponent) != nil
    }

    static func keep(_ source: URL) throws -> URL {
        if owns(source) { return source }
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try manager.copyItem(at: source, to: destination)
            return destination
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    static func keep(_ data: Data, named name: String) throws -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = directory.appendingPathComponent(name)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try data.write(to: destination)
            return destination
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    static func remove(_ url: URL) {
        guard owns(url) else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

/// Photos advertises its concrete image or movie type; Files may offer a file URL instead.
/// Start loading while the drop is active and keep the temporary representation before the callback returns.
enum DroppedFileImporter {
    static func contentType(for provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        return types.first { $0.conforms(to: .movie) || $0.conforms(to: .image) }
            ?? types.first { $0.conforms(to: .fileURL) }
            ?? types.first { $0.conforms(to: .item) }
    }

    static func canLoad(_ provider: NSItemProvider) -> Bool {
        contentType(for: provider) != nil || provider.canLoadObject(ofClass: UIImage.self)
    }

    static func load(_ provider: NSItemProvider, completion: @escaping (URL?) -> Void) {
        guard let type = contentType(for: provider) else {
            loadImageObject(provider, completion: completion)
            return
        }
        if type.conforms(to: .fileURL) {
            provider.loadItem(forTypeIdentifier: type.identifier) { item, _ in
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                completion(url.flatMap { try? stage($0) })
            }
        } else {
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                if let url, let staged = try? stage(url) {
                    completion(staged)
                } else if type.conforms(to: .image), let ext = type.preferredFilenameExtension {
                    provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                        if let data, let staged = try? SendFileStaging.keep(data, named: imageName(provider, ext: ext)) {
                            completion(staged)
                        } else {
                            loadImageObject(provider, completion: completion)
                        }
                    }
                } else {
                    loadImageObject(provider, completion: completion)
                }
            }
        }
    }

    private static func loadImageObject(_ provider: NSItemProvider, completion: @escaping (URL?) -> Void) {
        guard provider.canLoadObject(ofClass: UIImage.self) else { completion(nil); return }
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            let data = (object as? UIImage)?.pngData()
            completion(data.flatMap { try? SendFileStaging.keep($0, named: imageName(provider, ext: "png")) })
        }
    }

    private static func imageName(_ provider: NSItemProvider, ext: String) -> String {
        let name = (provider.suggestedName ?? "Photo") as NSString
        let stem = (name.lastPathComponent as NSString).deletingPathExtension
        return (stem.isEmpty ? "Photo" : stem) + "." + ext
    }

    static func stage(_ url: URL) throws -> URL {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try SendFileStaging.keep(url)
    }
}
