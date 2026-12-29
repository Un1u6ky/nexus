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
        if route == 1 {
            link = String(localized: "LAN")
        } else if direct || route == 6 {
            link = String(localized: "Nexus Direct")
        } else {
            link = String(localized: "Not connected")
        }
        guard rttMs >= 0 else { return link }
        return "\(link) · \(String(localized: "\(Int(rttMs)) ms"))"
    }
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
    /// A Linux computer reports its distribution as the system, for example "Ubuntu 24.04.3 LTS".
    static func isLinux(system: String) -> Bool {
        let text = system.lowercased()
        let names = ["linux", "ubuntu", "debian", "fedora", "manjaro", "opensuse", "suse", "centos", "red hat", "rhel", "pop!_os", "elementary", "kali", "gentoo", "nixos", "zorin", "endeavouros"]
        return !text.contains("android") && names.contains { text.contains($0) }
    }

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
                Text(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("Model, system, and battery of this iPad and of paired devices nearby.") : LocalizedStringKey("Model, system, and battery of this iPhone and of paired devices nearby."))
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
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Color(.systemGroupedBackground))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func waitingCard(_ name: String, _ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.headline)
            Text(message).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// A confirmed device's own page, opened from its row on Devices: what it is, its battery, Find, and Remove and Block.
/// The window passes the platform mark, the line under the name, and what each button does.
struct DeviceDetailPage<Mark: View, Actions: View, Permissions: View>: View {
    var name: String
    /// "Mac · LAN · BLE · Online", as in the row.
    var status: String
    var online: Bool
    var shares: Bool
    var details: DeviceDetails?
    @ViewBuilder var mark: () -> Mark
    /// This iPhone is ringing the device now.
    var ringing: Bool
    var play: () -> Void
    var stopSound: () -> Void
    var remove: () -> Void
    var block: () -> Void
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var permissions: () -> Permissions
    var loadConnection: () async -> DeviceConnectionInfo? = { nil }
    var measureConnection: () async -> DeviceConnectionInfo? = { nil }
    var embedded = false

    @Environment(\.dismiss) private var dismiss
    @State private var confirmingBlock = false
    @State private var shownConnection: DeviceConnectionInfo?
    @State private var checkingConnection = false
    @State private var connectionError = false

    var body: some View {
        Group {
            if embedded {
                detailList
            } else {
                detailList
                    .navigationTitle(name)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .confirmationDialog(Text("Block \(name)?"), isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                block()
                if !embedded { dismiss() }
            }
        } message: {
            Text("It disappears from every tab and cannot connect again until you unblock it.")
        }
    }

    private var detailList: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    mark()
                        .frame(width: 40, height: 40)
                        .foregroundStyle(.tint)
                        .frame(width: 76, height: 76)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    Text(name)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let details {
                        // A short line, centred under the name: the battery, then when it was read.
                        HStack(spacing: 6) {
                            if details.state == "none" {
                                Image(systemName: "powerplug.fill")
                                Text("No battery")
                            } else {
                                Image(systemName: BatteryLook.icon(percent: details.percent, state: details.state))
                                    .foregroundStyle(BatteryLook.tint(percent: details.percent, state: details.state))
                                Text(verbatim: PhoneBattery.line(percent: details.percent, state: details.state))
                                    .monospacedDigit()
                            }
                            Text(verbatim: "·")
                            Text("Updated \(PhoneBattery.stamp(details.updated))")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }

            Section {
                FindSoundButton(online: online, ringing: ringing, play: play, stop: stopSound)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } header: {
                Text("Find device")
            } footer: {
                Text(online ? LocalizedStringKey("Plays a sound on this device so you can find it.") : LocalizedStringKey("The device has to be online to play a sound."))
            }

            actions()

            Section {
                HStack(spacing: 12) {
                    Text(shownConnection?.summary ?? String(localized: "Not connected"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if checkingConnection {
                        ProgressView().controlSize(.small)
                    }
                    Button("Check connection") {
                        guard !checkingConnection else { return }
                        checkingConnection = true
                        connectionError = false
                        Task {
                            let result = await measureConnection()
                            checkingConnection = false
                            if let result {
                                shownConnection = result
                            } else {
                                connectionError = true
                            }
                        }
                    }
                    .disabled(!online || checkingConnection)
                }
                if let shownConnection, shownConnection.resumes > 0 {
                    Text("Resumed transfers: \(Int(shownConnection.resumes))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if connectionError {
                    Text("Could not measure the connection.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Connection")
            }

            Section("Permissions") {
                permissions()
            }

            Section {
                if let details {
                    LabeledContent("Model", value: modelLine(details))
                    LabeledContent("Operating system", value: details.system)
                    LabeledContent("Battery", value: details.state == "none" ? String(localized: "No battery") : PhoneBattery.line(percent: details.percent, state: details.state))
                    LabeledContent("Updated", value: PhoneBattery.stamp(details.updated))
                } else if !online {
                    Text("Details show up when the device is online.")
                        .foregroundStyle(.secondary)
                } else if shares {
                    Label("Waiting for details.", systemImage: "hourglass")
                        .foregroundStyle(.secondary)
                } else {
                    Text("This device does not share its details.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("About this device")
            }

            Section {
                Button("Remove") {
                    remove()
                    if !embedded { dismiss() }
                }
                Button("Block", role: .destructive) { confirmingBlock = true }
            } footer: {
                Text("Remove forgets the confirmation: the device can ask again. Block keeps it off every tab until you unblock it.")
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .task {
            while !Task.isCancelled {
                if let next = await loadConnection() {
                    shownConnection = next
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func modelLine(_ details: DeviceDetails) -> String {
        let model = details.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? name : model
    }
}

/// This iPhone at the top of Devices: its model and system, with its battery.
struct ThisPhoneRow: View {
    var name: String
    var details: DeviceDetails

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .fontWeight(.medium)
                Text(verbatim: [details.model, details.system].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            BatteryBadge(percent: details.percent, state: details.state)
        }
        .padding(.vertical, 2)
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
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
        if text.contains("iphone") || text.contains("ios") { return "iphone" }
        if text.contains("ipad") { return "ipad" }
        if text.contains("macbook") { return "laptopcomputer" }
        return "desktopcomputer"
    }
}

/// The Linux computer mark: a monitor with a penguin. SF Symbols has no Linux icon.
struct LinuxComputerMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: point(19.62, 22.07, in: rect))
        path.addLine(to: point(20.46, 22.07, in: rect))
        path.addLine(to: point(21.23, 21.79, in: rect))
        path.addLine(to: point(21.89, 21.15, in: rect))
        path.addLine(to: point(22.28, 20.23, in: rect))
        path.addLine(to: point(22.28, 7.21, in: rect))
        path.addLine(to: point(22.02, 6.51, in: rect))
        path.addLine(to: point(21.54, 5.89, in: rect))
        path.addLine(to: point(21.12, 5.59, in: rect))
        path.addLine(to: point(20.62, 5.40, in: rect))
        path.addLine(to: point(14.73, 5.37, in: rect))
        path.addLine(to: point(14.73, 3.90, in: rect))
        path.addLine(to: point(15.00, 3.87, in: rect))
        path.addLine(to: point(15.31, 3.65, in: rect))
        path.addLine(to: point(15.58, 3.07, in: rect))
        path.addLine(to: point(15.45, 2.36, in: rect))
        path.addLine(to: point(15.21, 2.09, in: rect))
        path.addLine(to: point(14.86, 1.93, in: rect))
        path.addLine(to: point(8.98, 1.96, in: rect))
        path.addLine(to: point(8.53, 2.36, in: rect))
        path.addLine(to: point(8.40, 3.07, in: rect))
        path.addLine(to: point(8.69, 3.68, in: rect))
        path.addLine(to: point(9.24, 3.90, in: rect))
        path.addLine(to: point(9.24, 5.37, in: rect))
        path.addLine(to: point(3.51, 5.37, in: rect))
        path.addLine(to: point(2.69, 5.68, in: rect))
        path.addLine(to: point(2.09, 6.29, in: rect))
        path.addLine(to: point(1.74, 7.00, in: rect))
        path.addLine(to: point(1.64, 7.58, in: rect))
        path.addLine(to: point(1.64, 19.86, in: rect))
        path.addLine(to: point(1.72, 20.32, in: rect))
        path.addLine(to: point(2.06, 21.12, in: rect))
        path.addLine(to: point(2.43, 21.54, in: rect))
        path.addLine(to: point(2.90, 21.88, in: rect))
        path.addLine(to: point(3.51, 22.07, in: rect))
        path.addLine(to: point(19.59, 22.07, in: rect))
        path.closeSubpath()
        path.move(to: point(14.36, 16.33, in: rect))
        path.addLine(to: point(14.63, 15.35, in: rect))
        path.addLine(to: point(14.68, 13.23, in: rect))
        path.addLine(to: point(14.89, 11.36, in: rect))
        path.addLine(to: point(15.10, 10.56, in: rect))
        path.addLine(to: point(15.52, 9.82, in: rect))
        path.addLine(to: point(13.76, 9.82, in: rect))
        path.addLine(to: point(13.25, 11.26, in: rect))
        path.addLine(to: point(13.52, 11.82, in: rect))
        path.addLine(to: point(13.60, 12.31, in: rect))
        path.addLine(to: point(13.41, 12.86, in: rect))
        path.addLine(to: point(13.10, 13.14, in: rect))
        path.addLine(to: point(13.23, 13.72, in: rect))
        path.addLine(to: point(13.20, 14.30, in: rect))
        path.addLine(to: point(13.04, 14.73, in: rect))
        path.addLine(to: point(12.51, 15.16, in: rect))
        path.addLine(to: point(12.09, 15.16, in: rect))
        path.addLine(to: point(11.78, 15.01, in: rect))
        path.addLine(to: point(11.46, 14.52, in: rect))
        path.addLine(to: point(11.38, 13.96, in: rect))
        path.addLine(to: point(10.64, 13.96, in: rect))
        path.addLine(to: point(10.46, 14.70, in: rect))
        path.addLine(to: point(9.98, 15.07, in: rect))
        path.addLine(to: point(9.61, 15.04, in: rect))
        path.addLine(to: point(9.29, 14.76, in: rect))
        path.addLine(to: point(9.14, 14.03, in: rect))
        path.addLine(to: point(9.24, 13.50, in: rect))
        path.addLine(to: point(9.50, 12.98, in: rect))
        path.addLine(to: point(9.19, 12.52, in: rect))
        path.addLine(to: point(9.14, 11.94, in: rect))
        path.addLine(to: point(9.50, 11.20, in: rect))
        path.addLine(to: point(9.50, 10.43, in: rect))
        path.addLine(to: point(9.29, 9.82, in: rect))
        path.addLine(to: point(8.45, 9.82, in: rect))
        path.addLine(to: point(8.77, 10.22, in: rect))
        path.addLine(to: point(8.92, 10.86, in: rect))
        path.addLine(to: point(8.92, 11.91, in: rect))
        path.addLine(to: point(8.69, 14.15, in: rect))
        path.addLine(to: point(8.77, 15.44, in: rect))
        path.addLine(to: point(9.16, 16.73, in: rect))
        path.addLine(to: point(9.72, 17.49, in: rect))
        path.addLine(to: point(10.30, 17.89, in: rect))
        path.addLine(to: point(10.98, 18.11, in: rect))
        path.addLine(to: point(11.88, 18.14, in: rect))
        path.addLine(to: point(12.59, 18.02, in: rect))
        path.addLine(to: point(13.15, 17.80, in: rect))
        path.addLine(to: point(13.70, 17.40, in: rect))
        path.addLine(to: point(14.13, 16.88, in: rect))
        path.addLine(to: point(14.36, 16.36, in: rect))
        path.closeSubpath()
        path.move(to: point(10.67, 11.29, in: rect))
        path.addLine(to: point(10.98, 11.20, in: rect))
        path.addLine(to: point(11.41, 11.26, in: rect))
        path.addLine(to: point(11.91, 11.54, in: rect))
        path.addLine(to: point(12.65, 12.21, in: rect))
        path.addLine(to: point(11.85, 11.79, in: rect))
        path.addLine(to: point(11.17, 11.57, in: rect))
        path.addLine(to: point(10.64, 11.63, in: rect))
        path.addLine(to: point(9.90, 12.00, in: rect))
        path.addLine(to: point(10.22, 11.60, in: rect))
        path.addLine(to: point(10.67, 11.32, in: rect))
        path.closeSubpath()
        path.move(to: point(3.33, 10.99, in: rect))
        path.addLine(to: point(3.33, 7.70, in: rect))
        path.addLine(to: point(3.64, 7.34, in: rect))
        path.addLine(to: point(20.33, 7.34, in: rect))
        path.addLine(to: point(20.65, 7.70, in: rect))
        path.addLine(to: point(20.65, 19.73, in: rect))
        path.addLine(to: point(20.33, 20.10, in: rect))
        path.addLine(to: point(3.56, 20.07, in: rect))
        path.addLine(to: point(3.33, 19.73, in: rect))
        path.addLine(to: point(3.33, 11.02, in: rect))
        path.closeSubpath()
        path.move(to: point(11.78, 13.69, in: rect))
        path.addLine(to: point(11.85, 14.06, in: rect))
        path.addLine(to: point(12.09, 14.24, in: rect))
        path.addLine(to: point(12.38, 14.18, in: rect))
        path.addLine(to: point(12.57, 13.90, in: rect))
        path.addLine(to: point(12.54, 13.29, in: rect))
        path.addLine(to: point(12.28, 12.95, in: rect))
        path.addLine(to: point(12.78, 12.77, in: rect))
        path.addLine(to: point(13.04, 12.34, in: rect))
        path.addLine(to: point(12.96, 12.03, in: rect))
        path.addLine(to: point(12.62, 11.66, in: rect))
        path.addLine(to: point(11.56, 10.86, in: rect))
        path.addLine(to: point(10.96, 10.71, in: rect))
        path.addLine(to: point(10.43, 11.02, in: rect))
        path.addLine(to: point(9.77, 11.75, in: rect))
        path.addLine(to: point(9.66, 12.00, in: rect))
        path.addLine(to: point(9.72, 12.46, in: rect))
        path.addLine(to: point(10.19, 12.92, in: rect))
        path.addLine(to: point(9.74, 13.53, in: rect))
        path.addLine(to: point(9.74, 13.90, in: rect))
        path.addLine(to: point(9.93, 14.21, in: rect))
        path.addLine(to: point(10.17, 14.24, in: rect))
        path.addLine(to: point(10.40, 14.09, in: rect))
        path.addLine(to: point(10.51, 13.23, in: rect))
        path.addLine(to: point(10.88, 13.41, in: rect))
        path.addLine(to: point(11.25, 13.41, in: rect))
        path.addLine(to: point(11.85, 13.17, in: rect))
        path.addLine(to: point(11.78, 13.66, in: rect))
        path.closeSubpath()
        return path
    }

    private func point(_ x: CGFloat, _ y: CGFloat, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + x / 24 * rect.width, y: rect.minY + (24 - y) / 24 * rect.height)
    }
}
