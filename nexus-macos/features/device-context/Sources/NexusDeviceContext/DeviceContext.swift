import Darwin
import NexusBattery
import NexusCore
import SwiftUI

public struct DeviceDetails: Equatable {
    public var model: String
    public var system: String
    public var percent: Int?
    public var state: String
    public var updated: Date

    public init(model: String, system: String, percent: Int?, state: String, updated: Date) {
        self.model = model
        self.system = system
        self.percent = percent
        self.state = state
        self.updated = updated
    }

    /// An iPad reports its system as iPadOS; the wire platform stays iOS.
    public var isIPad: Bool {
        system.lowercased().hasPrefix("ipados")
    }
}

/// Route and last measured latency for a device's page, mapped from the core's quality snapshot.
public struct DeviceConnectionInfo: Equatable, Sendable {
    public var route: Int32
    public var direct: Bool
    public var rttMs: Int32
    public var resumes: Int32

    public init(route: Int32, direct: Bool, rttMs: Int32, resumes: Int32) {
        self.route = route
        self.direct = direct
        self.rttMs = rttMs
        self.resumes = resumes
    }

    public var summary: String {
        let link: String
        if direct || route == 6 {
            link = String(localized: "Nexus Direct")
        } else if route == 1 {
            link = String(localized: "LAN")
        } else {
            link = String(localized: "Not connected")
        }
        guard rttMs >= 0 else { return link }
        return "\(link) · \(String(localized: "\(Int(rttMs)) ms"))"
    }
}

public enum DeviceDetailStore {
    private struct Record: Codable {
        var id: UUID
        var model: String
        var system: String
        var percent: Int?
        var state: String
        var updated: TimeInterval
    }

    public static func read(from url: URL) -> [UUID: DeviceDetails] {
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([Record].self, from: data) else { return [:] }
        var details: [UUID: DeviceDetails] = [:]
        for record in records {
            details[record.id] = DeviceDetails(
                model: record.model,
                system: record.system,
                percent: record.percent,
                state: record.state,
                updated: Date(timeIntervalSince1970: record.updated)
            )
        }
        return details
    }

    public static func write(_ details: [UUID: DeviceDetails], to url: URL) {
        let records = details.map { id, item in
            Record(
                id: id,
                model: item.model,
                system: item.system,
                percent: item.percent,
                state: item.state,
                updated: item.updated.timeIntervalSince1970
            )
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

public enum DeviceCardChoice: Equatable {
    case details
    case waiting
    case withheld
}

/// A saved card stays on screen. An empty list, or the file-transfer placeholder from Bluetooth, still means the real list is unknown.
public func deviceCardChoice(capabilities: [String], hasSavedDetails: Bool) -> DeviceCardChoice {
    if hasSavedDetails { return .details }
    if capabilities.contains("device-context") || capabilities.isEmpty || capabilities == ["file-transfer"] {
        return .waiting
    }
    return .withheld
}

public struct DeviceDetailRow: Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var shares: Bool
    public var details: DeviceDetails?

    public init(id: UUID, name: String, shares: Bool, details: DeviceDetails?) {
        self.id = id
        self.name = name
        self.shares = shares
        self.details = details
    }
}

public enum DeviceFacts {
    /// A Linux computer reports its distribution as the system, for example "Ubuntu 24.04.3 LTS".
    public static func isLinux(system: String) -> Bool {
        let text = system.lowercased()
        let names = ["linux", "ubuntu", "debian", "fedora", "manjaro", "opensuse", "suse", "centos", "red hat", "rhel", "pop!_os", "elementary", "kali", "gentoo", "nixos", "zorin", "endeavouros"]
        return !text.contains("android") && names.contains { text.contains($0) }
    }

    public static func current() -> (model: String, system: String, percent: Int?, state: String) {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let system = "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        let battery = MacBattery.read()
        return (macModel(), system, battery.percent, battery.state)
    }

    public static func details() -> DeviceDetails {
        let facts = current()
        return DeviceDetails(model: facts.model, system: facts.system, percent: facts.percent, state: facts.state, updated: Date())
    }

    public static func present(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = catalog[trimmed] { return known }
        return trimmed
    }

    /// A store code such as 23030RAC7Y, not the name on the box.
    public static func productCode(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 5, !text.contains(where: \.isWhitespace), text.contains(where: \.isNumber) else { return false }
        return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static var cachedMac: String?

    private static func macModel() -> String {
        if let cachedMac { return cachedMac }
        let family = present(hardwareID())
        let name: String
        if let chip = chipName(), !family.localizedCaseInsensitiveContains(chip) {
            name = "\(family) · \(chip)"
        } else {
            name = family
        }
        cachedMac = name
        return name
    }

    private static func chipName() -> String? {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return nil }
        let brand = String(cString: bytes).replacingOccurrences(of: "Apple ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return brand.isEmpty ? nil : brand
    }

    private static func hardwareID() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 1 else { return "Mac" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "Mac" }
        let model = String(cString: bytes)
        return model.isEmpty ? "Mac" : model
    }

    private static let catalog: [String: String] = loadCatalog()

    private struct SystemType {
        var identifier: String
        var description: String?
        var parents: [String]
        var codes: [String]
    }

    private static func loadCatalog() -> [String: String] {
        let root = URL(fileURLWithPath: "/System/Library/CoreServices/CoreTypes.bundle", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [:] }
        var types: [String: SystemType] = [:]
        for case let url as URL in enumerator {
            guard url.pathExtension == "plist" else { continue }
            guard let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let declarations = plist["UTExportedTypeDeclarations"] as? [[String: Any]] else { continue }
            for item in declarations {
                guard let identifier = item["UTTypeIdentifier"] as? String else { continue }
                let tags = item["UTTypeTagSpecification"] as? [String: Any]
                types[identifier] = SystemType(
                    identifier: identifier,
                    description: item["UTTypeDescription"] as? String,
                    parents: stringList(item["UTTypeConformsTo"]),
                    codes: modelCodes(tags?["com.apple.device-model-code"])
                )
            }
        }
        var names: [String: String] = [:]
        for code in Set(types.values.flatMap(\.codes)) {
            guard let name = marketingName(for: code, types: types) else { continue }
            let normalized = name == "Mac Mini" ? "Mac mini" : name
            if let existing = names[code], existing.count >= normalized.count { continue }
            names[code] = normalized
        }
        return names
    }

    private static func marketingName(for code: String, types: [String: SystemType]) -> String? {
        let starts = types.values.filter { $0.codes.contains(code) }
        let direct = starts.compactMap { type -> String? in
            let description = type.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return description.isEmpty ? nil : description
        }
        if let best = direct.max(by: { $0.count < $1.count }) { return best }
        var queue = Array(starts)
        var seen = Set<String>()
        var index = 0
        while index < queue.count {
            let type = queue[index]
            index += 1
            if !seen.insert(type.identifier).inserted { continue }
            let description = type.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !description.isEmpty { return description }
            for parent in type.parents {
                if let next = types[parent] { queue.append(next) }
            }
        }
        return nil
    }

    private static func stringList(_ value: Any?) -> [String] {
        if let one = value as? String { return [one] }
        if let many = value as? [String] { return many }
        if let many = value as? [Any] { return many.compactMap { $0 as? String } }
        return []
    }

    private static func modelCodes(_ value: Any?) -> [String] {
        stringList(value).compactMap { item in
            let code = String(item.split(separator: "@", maxSplits: 1).first ?? "")
            return code.contains(",") ? code : nil
        }
    }
}

public struct DeviceScreen: View {
    public var localName: String
    public var local: DeviceDetails
    public var peers: [DeviceDetailRow]
    public var caption: String

    public init(localName: String, local: DeviceDetails, peers: [DeviceDetailRow], caption: String) {
        self.localName = localName
        self.local = local
        self.peers = peers
        self.caption = caption
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Model, system, and battery of this Mac and of paired devices nearby.")
                    .foregroundStyle(.secondary)
                DeviceCard(name: localName, caption: caption, details: local)
                if peers.isEmpty {
                    Text("No paired device is nearby.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(peers) { peer in
                        if peer.shares, let details = peer.details {
                            DeviceCard(name: peer.name, caption: nil, details: details)
                        } else if peer.shares {
                            waitingCard(peer.name, String(localized: "Waiting for details."))
                        } else {
                            waitingCard(peer.name, String(localized: "This device does not share its details."))
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func waitingCard(_ name: String, _ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.headline)
            Text(message).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct DeviceCard: View {
    var name: String
    var caption: String?
    var details: DeviceDetails

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                icon
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.headline)
                    if !captionLine.isEmpty {
                        Text(captionLine)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text(details.system)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            BatteryMeter(percent: details.percent, state: details.state, updated: details.updated)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var headline: String {
        let model = details.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if DeviceFacts.productCode(model), !name.isEmpty, !DeviceFacts.productCode(name) { return name }
        if !model.isEmpty { return model }
        return name
    }

    private var captionLine: String {
        if let caption, !caption.isEmpty, caption != headline { return caption }
        if !name.isEmpty, name != headline, name != details.model { return name }
        if !details.model.isEmpty, details.model != headline, !DeviceFacts.productCode(details.model) { return details.model }
        return ""
    }

    @ViewBuilder
    private var icon: some View {
        if DeviceFacts.isLinux(system: details.system) {
            LinuxComputerMark()
                .fill(style: FillStyle(eoFill: true))
                .frame(width: 24, height: 24)
                .accessibilityLabel("Linux")
        } else {
            Image(systemName: symbol)
                .font(.title2)
        }
    }

    private var symbol: String {
        let text = (details.model + " " + details.system).lowercased()
        if text.contains("android") { return "smartphone" }
        if text.contains("ipad") { return "ipad" }
        if text.contains("iphone") || text.contains("ios") { return "iphone" }
        if text.contains("macbook") { return "laptopcomputer" }
        return "desktopcomputer"
    }
}
