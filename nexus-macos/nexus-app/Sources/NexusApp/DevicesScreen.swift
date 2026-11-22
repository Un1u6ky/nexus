import NexusCore
import NexusFileTransfer
import SwiftUI

struct DevicesScreen: View {
    var devices: [NearbyDevice]
    var trusted: [TrustedDeviceRecord]
    var statusMessage: String?
    var trusting: UUID?
    var trust: (UUID) -> Void
    var removeTrusted: (UUID) -> Void
    var blockTrusted: (UUID) -> Void
    /// What each trusted device last said about itself: Active, Idle, Locked, In background.
    var presenceLabels: [UUID: String] = [:]

    var body: some View {
        Form {
            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                if waitingDevices.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.title2)
                            .foregroundStyle(.green)
                            .symbolEffect(.variableColor.iterative.reversing)
                        Text("Looking for new devices on this network…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(waitingDevices) { device in
                        DeviceLine(platform: device.platform, name: device.deviceName, detail: presence(device), online: device.online) {
                            if device.canSendFiles {
                                Button(trusting == device.deviceId ? String(localized: "Waiting…") : String(localized: "Confirm")) {
                                    trust(device.deviceId)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(trusting != nil)
                            }
                        }
                    }
                }
            } header: {
                Text("Waiting")
            } footer: {
                Text("Confirm a device here before using it from the other pages.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("Confirmed") {
                if confirmedRecords.isEmpty {
                    Text("Confirmed devices can be used from the other pages.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(confirmedRecords) { record in
                        DeviceLine(platform: record.platform, name: record.deviceName, detail: confirmedDetail(record), online: isOnline(record.deviceId)) {
                            Menu {
                                Button("Remove") { removeTrusted(record.deviceId) }
                                Button("Block", role: .destructive) { blockTrusted(record.deviceId) }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Remove or block")
                        }
                    }
                }
            }

            Section("Blocked") {
                if blockedRecords.isEmpty {
                    Text("Blocked devices stay off the other pages.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(blockedRecords) { record in
                        DeviceLine(platform: record.platform, name: record.deviceName.isEmpty ? String(localized: "Blocked device") : record.deviceName, detail: record.platform.label, online: nil) {
                            Button("Unblock") { removeTrusted(record.deviceId) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var waitingDevices: [NearbyDevice] {
        devices.filter { $0.trust == .unknown }
    }

    private var confirmedRecords: [TrustedDeviceRecord] {
        trusted.filter { $0.state == .trusted }
    }

    private var blockedRecords: [TrustedDeviceRecord] {
        trusted.filter { $0.state == .blocked }
    }

    private func isOnline(_ id: UUID) -> Bool {
        devices.contains { $0.deviceId == id && $0.online }
    }

    /// Platform, how the device is reached right now (LAN, BLE), and its presence, as on Windows and Android.
    private func confirmedDetail(_ record: TrustedDeviceRecord) -> String {
        let device = devices.first { $0.deviceId == record.deviceId }
        var parts = [record.platform.label]
        parts.append(contentsOf: DeviceLink.links(device?.transports ?? []))
        if isOnline(record.deviceId) {
            if let label = presenceLabels[record.deviceId] { parts.append(label) }
        } else if device?.transports.isEmpty ?? true {
            parts.append(String(localized: "Offline"))
        }
        return parts.joined(separator: " · ")
    }

    private func presence(_ device: NearbyDevice) -> String {
        let link: String
        if device.transports.contains(.localNetwork) {
            link = String(localized: "On the local network")
        } else if device.transports.contains(.bluetooth) {
            link = String(localized: "Nearby via Bluetooth")
        } else {
            link = String(localized: "Nearby")
        }
        let state = device.online ? String(localized: "Online") : String(localized: "Offline")
        return "\(device.platform.label) · \(link) · \(state)"
    }
}

/// One device in the Confirm devices list: icon, name, a short line, and its buttons.
private struct DeviceLine<Actions: View>: View {
    let platform: DevicePlatform
    let name: String
    let detail: String
    let online: Bool?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            PlatformMark(platform)
                .frame(width: 22, height: 22)
                .foregroundStyle(.tint)
                .overlay(alignment: .bottomTrailing) {
                    if let online {
                        StatusDot(online: online)
                            .offset(x: 3, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .fontWeight(.medium)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            actions()
        }
        .padding(.vertical, 2)
    }
}
