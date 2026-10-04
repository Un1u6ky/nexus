import Foundation

public enum TrustState: String, Codable, Sendable, Equatable {
    case unknown
    case trusted
    case blocked
}

public struct TrustedDeviceRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { deviceId }
    public var deviceId: UUID
    public var deviceName: String
    public var platform: DevicePlatform
    public var publicKeyFingerprint: Data
    public var certificateFingerprint: Data
    public var state: TrustState
    public var updatedAt: Date

    public init(
        deviceId: UUID,
        deviceName: String,
        platform: DevicePlatform,
        publicKeyFingerprint: Data,
        certificateFingerprint: Data,
        state: TrustState,
        updatedAt: Date = Date()
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.publicKeyFingerprint = publicKeyFingerprint
        self.certificateFingerprint = certificateFingerprint
        self.state = state
        self.updatedAt = updatedAt
    }
}

public final class PairingStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var records: [UUID: TrustedDeviceRecord] = [:]

    public init(fileURL: URL) {
        self.fileURL = fileURL
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? decoder.decode([TrustedDeviceRecord].self, from: data) {
            for record in decoded where record.state == .trusted || record.state == .blocked {
                records[record.deviceId] = record
            }
        }
    }

    public func all() -> [TrustedDeviceRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records.values.sorted { $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending }
    }

    public func evaluate(deviceId: UUID, publicKeyFingerprint: Data) -> TrustState {
        lock.lock()
        defer { lock.unlock() }
        guard let record = records[deviceId] else { return .unknown }
        guard constantTimeEqual(record.publicKeyFingerprint, publicKeyFingerprint) else { return .unknown }
        return record.state
    }

    public func trust(_ record: TrustedDeviceRecord) {
        var stored = record
        stored.state = .trusted
        stored.updatedAt = Date()
        upsert(stored)
        ndLog(.pairing, "Device trusted")
    }

    public func block(
        deviceId: UUID,
        deviceName: String,
        platform: DevicePlatform,
        publicKeyFingerprint: Data,
        certificateFingerprint: Data
    ) {
        let record = TrustedDeviceRecord(
            deviceId: deviceId,
            deviceName: deviceName,
            platform: platform,
            publicKeyFingerprint: publicKeyFingerprint,
            certificateFingerprint: certificateFingerprint,
            state: .blocked
        )
        upsert(record)
        ndLog(.pairing, "Device blocked")
    }

    public func remove(deviceId: UUID) {
        lock.lock()
        records.removeValue(forKey: deviceId)
        let snapshot = Array(records.values)
        lock.unlock()
        persist(snapshot)
    }

    private func upsert(_ record: TrustedDeviceRecord) {
        lock.lock()
        records[record.deviceId] = record
        let snapshot = Array(records.values)
        lock.unlock()
        persist(snapshot)
    }

    private func persist(_ snapshot: [TrustedDeviceRecord]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: [.atomic])
    }
}
