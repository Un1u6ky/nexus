import Darwin
import SwiftUI
import UIKit

struct DeviceDetails: Equatable {
    var model: String
    var system: String
    var percent: Int?
    var state: String
    var updated: Date
}

enum DeviceDetailStore {
    private struct Record: Codable {
        var id: UUID
        var model: String
        var system: String
        var percent: Int?
        var state: String
        var updated: TimeInterval
    }

    static func read(from url: URL) -> [UUID: DeviceDetails] {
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

    static func write(_ details: [UUID: DeviceDetails], to url: URL) {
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

enum DeviceCardChoice: Equatable {
    case details
    case waiting
    case withheld
}

func deviceCardChoice(capabilities: [String], hasSavedDetails: Bool) -> DeviceCardChoice {
    if hasSavedDetails { return .details }
    if capabilities.contains("device-context") || capabilities.isEmpty || capabilities == ["file-transfer"] {
        return .waiting
    }
    return .withheld
}

struct DeviceDetailRow: Identifiable, Equatable {
    var id: UUID
    var name: String
    var shares: Bool
    var details: DeviceDetails?
}

enum DeviceFacts {
    static func current() -> (model: String, system: String, percent: Int?, state: String) {
        let battery = PhoneBattery.read()
        return (present(machine()), "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)", battery.percent, battery.state)
    }

    static func details() -> DeviceDetails {
        let facts = current()
        return DeviceDetails(model: facts.model, system: facts.system, percent: facts.percent, state: facts.state, updated: Date())
    }

    static func present(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = catalog[trimmed] { return known }
        return trimmed
    }

    static func productCode(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 5, !text.contains(where: \.isWhitespace), text.contains(where: \.isNumber) else { return false }
        return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func machine() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let model = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return model.isEmpty ? UIDevice.current.localizedModel : model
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

struct DeviceScreen: View {
    var localName: String
    var local: DeviceDetails
    var peers: [DeviceDetailRow]
    var caption: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Model, system, and battery of this iPhone and of trusted devices nearby.")
                    .foregroundStyle(.secondary)
                DeviceCard(name: localName, caption: caption, details: local)
                if peers.isEmpty {
                    Text("No trusted device is nearby.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(peers) { peer in
                        if peer.shares, let details = peer.details {
                            DeviceCard(name: peer.name, caption: nil, details: details)
                        } else if peer.shares {
                            waitingCard(peer.name, "Waiting for details.")
                        } else {
                            waitingCard(peer.name, "This device does not share its details.")
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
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
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct DeviceCard: View {
    var name: String
    var caption: String?
    var details: DeviceDetails

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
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
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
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

    private var symbol: String {
        let text = (details.model + " " + details.system).lowercased()
        if text.contains("android") { return "smartphone" }
        if text.contains("iphone") || text.contains("ios") { return "iphone" }
        if text.contains("ipad") { return "ipad" }
        if text.contains("macbook") { return "laptopcomputer" }
        return "desktopcomputer"
    }
}
