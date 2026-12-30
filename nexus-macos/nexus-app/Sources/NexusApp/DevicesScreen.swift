import NexusCore
import NexusFeatureMenu
import NexusDeviceContext
import NexusFileTransfer
import SwiftUI

/// Devices: this Mac, your confirmed devices with their battery, Add device (the devices waiting on this
/// network), and the blocked ones. A device opens its own page.
struct DevicesScreen: View {
    var localName: String
    var local: DeviceDetails
    var devices: [NearbyDevice]
    var trusted: [TrustedDeviceRecord]
    var details: [UUID: DeviceDetails]
    var statusMessage: String?
    var trusting: UUID?
    var findPlayingHere: Bool
    /// What each trusted device last said about itself: Active, Idle, Locked, In background.
    var presenceLabels: [UUID: String] = [:]
    var trust: (UUID) -> Void
    var removeTrusted: (UUID) -> Void
    var open: (UUID) -> Void
    var stopFindHere: () -> Void

    @State private var adding = false
    @State private var showingBlocked = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let statusMessage {
                    Label(statusMessage, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                if findPlayingHere {
                    DeviceBox {
                        HStack {
                            Label("This Mac is playing a sound.", systemImage: "speaker.wave.3.fill")
                                .symbolEffect(.variableColor.iterative, isActive: true)
                            Spacer()
                            Button("Stop", action: stopFindHere)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
                thisMac
                Text("My devices")
                    .font(.headline)
                    .padding(.top, 8)
                if confirmed.isEmpty {
                    Text("Your confirmed devices show up here. Add one below.")
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10)], spacing: 10) {
                        ForEach(confirmed) { record in
                            Button { open(record.deviceId) } label: { card(record) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                addDevice
                    .padding(.top, 8)
                blocked
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .onAppear { if !waiting.isEmpty { adding = true } }
        .onChange(of: waiting.count) { old, new in if new > old { adding = true } }
    }

    private var waiting: [NearbyDevice] { devices.filter { $0.trust == .unknown } }
    private var confirmed: [TrustedDeviceRecord] { trusted.filter { $0.state == .trusted } }
    private var blockedRecords: [TrustedDeviceRecord] { trusted.filter { $0.state == .blocked } }

    private func isTablet(_ record: TrustedDeviceRecord) -> Bool {
        devices.first { $0.deviceId == record.deviceId }?.isTablet == true
            || (record.platform == .ios && details[record.deviceId]?.isIPad == true)
    }

    private func isTablet(_ device: NearbyDevice) -> Bool {
        device.isTablet || (device.platform == .ios && details[device.deviceId]?.isIPad == true)
    }

    private var thisMac: some View {
        DeviceBox {
            HStack(spacing: 12) {
                DeviceTileIcon(platform: .macos, size: 44, online: nil)
                VStack(alignment: .leading, spacing: 3) {
                    Text("This Mac").font(.headline)
                    Text(verbatim: "\(localName) · \(local.model) · \(local.system)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                DeviceBattery(details: local, platform: .macos)
            }
        }
    }

    private func card(_ record: TrustedDeviceRecord) -> some View {
        let device = devices.first { $0.deviceId == record.deviceId }
        return DeviceBox {
            HStack(spacing: 12) {
                DeviceTileIcon(platform: record.platform, size: 44, online: nil, isTablet: isTablet(record))
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.deviceName)
                        .font(.headline)
                        .lineLimit(1)
                    DeviceStatusLabel(device: device, presence: nil)
                        .font(.callout)
                }
                Spacer(minLength: 4)
                DeviceBattery(details: details[record.deviceId], platform: record.platform, compact: true)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
    }

    /// Add device: show the current discovery routes before confirmation.
    private var addDevice: some View {
        DeviceBox(padding: 0) {
            VStack(spacing: 0) {
                DisclosureRow(title: String(localized: "Add device"), symbol: "plus.circle.fill", count: waiting.count, open: $adding)
                if adding {
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.title3)
                                .foregroundStyle(.green)
                                .waitingEffect()
                            Text("Looking for devices on the local network and via Bluetooth…")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(waiting) { device in
                            HStack(spacing: 12) {
                                DeviceTileIcon(platform: device.platform, size: 30, online: device.online, pending: true, isTablet: isTablet(device))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.deviceName).fontWeight(.medium)
                                    let platform = device.platform == .ios && isTablet(device) ? "iPadOS" : device.platform.label
                                    let links = device.online ? DeviceLink.links(device.transports) : []
                                    Text(verbatim: ([platform] + links).joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if device.canConfirm {
                                    Button(trusting == device.deviceId ? String(localized: "Waiting…") : String(localized: "Confirm")) {
                                        trust(device.deviceId)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(trusting != nil)
                                }
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: adding)
    }

    private var blocked: some View {
        DeviceBox(padding: 0) {
            VStack(spacing: 0) {
                DisclosureRow(title: String(localized: "Blocked"), symbol: "hand.raised.fill", count: blockedRecords.count, open: $showingBlocked)
                if showingBlocked {
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        if blockedRecords.isEmpty {
                            Text("Blocked devices stay off the other pages.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(blockedRecords) { record in
                            HStack(spacing: 12) {
                                DeviceTileIcon(platform: record.platform, size: 30, online: nil, isTablet: isTablet(record))
                                Text(record.deviceName.isEmpty ? String(localized: "Blocked device") : record.deviceName)
                                Spacer()
                                Button("Unblock") { removeTrusted(record.deviceId) }
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: showingBlocked)
    }
}

/// One device's own page: what it is, its battery, what this Mac can do with it, and what it may do here.
struct DeviceDetailScreen: View {
    var record: TrustedDeviceRecord
    var device: NearbyDevice?
    var details: DeviceDetails?
    var presence: String?
    @ObservedObject var hub: FeatureHub
    let pageVisibility: PageVisibility
    var back: () -> Void
    /// This Mac is ringing the device now. The model clears it after 20 seconds or when the device answers.
    var ringing: Bool
    var play: () -> Void
    var stopSound: () -> Void
    var connectDirect: () -> Void
    var connecting: UUID?
    var statusMessage: String?
    var quality: DeviceConnectionInfo?
    var measureConnection: () async -> DeviceConnectionInfo?
    var openArea: (AppArea) -> Void
    var remove: () -> Void
    var block: () -> Void

    @State private var confirmingBlock = false
    @State private var checkingConnection = false
    @State private var connectionError = false

    private var online: Bool { device?.online ?? false }
    private var phone: Bool { record.platform == .ios || record.platform == .android }
    private var web: Bool { record.platform == .web }
    private var id: UUID { record.deviceId }
    private var isTablet: Bool {
        device?.isTablet == true || (record.platform == .ios && details?.isIPad == true)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Button(action: back) {
                    Label("Devices", systemImage: "chevron.left")
                }
                .buttonStyle(.link)

                HStack(alignment: .center, spacing: 16) {
                    DeviceTileIcon(platform: record.platform, size: 64, online: nil, isTablet: isTablet)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.deviceName)
                            .font(.title.bold())
                        Text(subtitle)
                            .foregroundStyle(.secondary)
                        DeviceStatusLabel(device: device, presence: presence)
                    }
                    Spacer(minLength: 8)
                    DeviceBattery(details: details, platform: record.platform)
                }

                if device?.canTryDirect == true {
                    HStack(spacing: 10) {
                        Button(action: connectDirect) {
                            Label("Nexus Direct", systemImage: "wifi")
                        }
                        .disabled(connecting != nil)
                        if connecting == id {
                            ProgressView().controlSize(.small)
                        }
                        if let statusMessage, connecting == nil || connecting == id {
                            Text(statusMessage)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack(spacing: 10) {
                    if !web {
                        ActionTile(title: ringing ? String(localized: "Stop") : String(localized: "Find"), symbol: ringing ? "stop.fill" : "speaker.wave.2.fill", enabled: online) {
                            if ringing { stopSound() } else { play() }
                        }
                    }
                    if pageVisibility.shows(.fileTransfer) {
                        ActionTile(title: String(localized: "Files"), symbol: "square.and.arrow.up", enabled: device?.canSendFiles ?? false) { openArea(.fileTransfer) }
                    }
                    if phone {
                        if pageVisibility.shows(.mediaStreaming) {
                            ActionTile(title: String(localized: "Sound"), symbol: "speaker.wave.2.fill", enabled: online) { openArea(.mediaStreaming) }
                        }
                        if pageVisibility.shows(.remoteCamera) {
                            ActionTile(title: String(localized: "Camera"), symbol: "camera", enabled: online) { openArea(.remoteCamera) }
                        }
                        if pageVisibility.shows(.remoteAudio) {
                            ActionTile(title: String(localized: "Microphone"), symbol: "mic", enabled: online) { openArea(.remoteAudio) }
                        }
                    } else if !web {
                        if pageVisibility.shows(.remoteDesktop) {
                            ActionTile(title: String(localized: "Screen"), symbol: "display", enabled: online) { openArea(.remoteDesktop) }
                        }
                        if pageVisibility.shows(.sharedPointer) {
                            ActionTile(title: String(localized: "Pointer"), symbol: "cursorarrow", enabled: online) { openArea(.sharedPointer) }
                        }
                    }
                }

                if !web {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Connection")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                        DeviceBox {
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(quality?.summary ?? String(localized: "Not connected"))
                                    if let quality, quality.resumes > 0 {
                                        Text("Resumed transfers: \(Int(quality.resumes))")
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                    }
                                    if connectionError {
                                        Text("Could not measure the connection.")
                                            .font(.callout)
                                            .foregroundStyle(.red)
                                    }
                                }
                                Spacer(minLength: 8)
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
                                        if result == nil { connectionError = true }
                                    }
                                }
                                .disabled(!online || checkingConnection)
                            }
                        }
                    }
                }

                if !web {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Permissions")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    DeviceBox(padding: 0) {
                        VStack(spacing: 0) {
                            permissionRow(.clipboard, String(localized: "Shared clipboard"), nil)
                            if phone {
                                Divider().padding(.leading, 14)
                                permissionRow(.remote, String(localized: "Remote: control this Mac"), String(localized: "Lock, sleep, volume, tracks, phone mouse and keyboard"))
                                if record.platform == .android {
                                    Divider().padding(.leading, 14)
                                    permissionRow(.calls, String(localized: "Calls"), String(localized: "Show and control calls from this phone."))
                                    Divider().padding(.leading, 14)
                                    permissionRow(.messages, String(localized: "Messages"), String(localized: "Read and send messages through this phone."))
                                }
                            }
                            if !phone {
                                Divider().padding(.leading, 14)
                                permissionRow(.pointer, String(localized: "Shared pointer"), String(localized: "The pointer and keyboard go to this computer and come from it"))
                                Divider().padding(.leading, 14)
                                permissionRow(.links, String(localized: "Open links from this device"), String(localized: "Off, its links go to the clipboard"))
                            }
                            if record.platform == .android {
                                Divider().padding(.leading, 14)
                                permissionRow(.notifications, String(localized: "Notifications on this Mac"), nil)
                            }
                        }
                    }
                }
                }

                HStack {
                    Spacer()
                    Button("Remove", action: remove)
                        .controlSize(.large)
                    Button {
                        confirmingBlock = true
                    } label: {
                        Text("Block").foregroundStyle(.red)
                    }
                    .controlSize(.large)
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .confirmationDialog("Block \(record.deviceName)?", isPresented: $confirmingBlock) {
            Button("Block", role: .destructive, action: block)
        } message: {
            Text("It disappears from every page and cannot connect again until you unblock it.")
        }
    }

    private var subtitle: String {
        let name = record.platform == .ios && isTablet ? "iPadOS" : record.platform.label
        guard let details else { return name }
        let parts = [details.model, details.system].filter { !$0.isEmpty }
        return parts.isEmpty ? name : parts.joined(separator: " · ")
    }

    private func permissionRow(_ kind: DevicePermissions.Kind, _ title: String, _ detail: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle(title, isOn: Binding(get: { hub.permissions.allows(kind, id) }, set: { hub.permissions.set(kind, id, allowed: $0) }))
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// "● Online · LAN · BLE · Active" or "● Offline": the state under a device's name.
struct DeviceStatusLabel: View {
    var device: NearbyDevice?
    var presence: String?

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(online ? Color.green : Color.secondary.opacity(0.6))
                .frame(width: 7, height: 7)
            Text(text)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var online: Bool { device?.online ?? false }

    private var text: String {
        guard online, let device else { return String(localized: "Offline") }
        var parts = [String(localized: "Online")]
        parts.append(contentsOf: DeviceLink.links(device.transports))
        if let presence, !presence.isEmpty { parts.append(presence) }
        return parts.joined(separator: " · ")
    }
}

/// The battery as a short bar and a percentage, or "On power" for a computer without one.
struct DeviceBattery: View {
    var details: DeviceDetails?
    var platform: DevicePlatform
    /// A shorter bar, for a card that also has to fit the device's name.
    var compact = false

    var body: some View {
        if let details, details.state == "none" || (details.percent == nil && platform != .ios && platform != .android) {
            Label("On power", systemImage: "powerplug")
                .labelStyle(compact ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
                .help("On power")
                .foregroundStyle(.secondary)
        } else if let percent = details?.percent {
            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(tint(percent, charging: details?.state == "charging"))
                        .frame(width: barWidth * CGFloat(min(max(percent, 0), 100)) / 100)
                }
                .frame(width: barWidth, height: 6)
                Text(verbatim: "\(percent)%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var barWidth: CGFloat { compact ? 28 : 56 }

    private func tint(_ percent: Int, charging: Bool) -> Color {
        if charging || percent > 40 { return .green }
        return percent > 20 ? .orange : .red
    }
}

/// A rounded box like a grouped form row, for the cards on the Devices page.
private struct DeviceBox<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: () -> Content

    init(padding: CGFloat = 14, @ViewBuilder content: @escaping () -> Content) {
        self.padding = padding
        self.content = content
    }

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// A row that opens and closes the part under it, with a count on the right.
private struct DisclosureRow: View {
    let title: String
    let symbol: String
    let count: Int
    @Binding var open: Bool

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(.tint)
                Text(title)
                Spacer()
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The device's mark on a tinted tile, with a green or grey dot when its state is known.
struct DeviceTileIcon: View {
    let platform: DevicePlatform
    let size: CGFloat
    let online: Bool?
    /// A device that waits for confirmation: its dot is orange, not green.
    var pending = false
    var isTablet = false

    var body: some View {
        PlatformMark(platform, isTablet: isTablet)
            .frame(width: size * 0.5, height: size * 0.5)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size / 4.5, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if let online {
                    StatusDot(online: online, pending: pending)
                        .offset(x: 3, y: 3)
                }
            }
    }

    private var color: Color {
        switch platform {
        case .macos: return .gray
        case .windows: return .blue
        case .linux: return .orange
        case .ios: return .indigo
        case .android: return .green
        case .web: return .teal
        }
    }
}

/// One action on a device's page: an icon over a short name.
private struct ActionTile: View {
    let title: String
    let symbol: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(height: 26)
                Text(title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}

/// Lets one view switch between label styles.
struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView

    init<Style: LabelStyle>(_ style: Style) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View {
        make(configuration)
    }
}
