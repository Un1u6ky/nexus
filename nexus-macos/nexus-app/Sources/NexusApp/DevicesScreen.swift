import NexusCore
import SwiftUI

struct DevicesScreen: View {
    var devices: [NearbyDevice]
    var trusted: [TrustedDeviceRecord]
    var statusMessage: String?
    var trusting: UUID?
    var trust: (UUID) -> Void
    var removeTrusted: (UUID) -> Void
    var blockTrusted: (UUID) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Confirm a device here before using it from the other pages.")
                    .foregroundStyle(.secondary)
                if let statusMessage {
                    Text(statusMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                sectionTitle("Waiting")
                waiting
                sectionTitle("Confirmed")
                confirmed
                sectionTitle("Blocked")
                blocked
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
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

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 12) {
            if waitingDevices.isEmpty {
                Text("Devices on this network that still need confirmation show up here.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(waitingDevices) { device in
                    HStack(alignment: .center, spacing: 14) {
                        platformMark(device.platform)
                            .frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.deviceName)
                                .font(.headline)
                            Text(presence(device))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if device.canSendFiles {
                            Button(trusting == device.deviceId ? "Waiting" : "Confirm") {
                                trust(device.deviceId)
                            }
                            .disabled(trusting != nil)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }

    private var confirmed: some View {
        VStack(alignment: .leading, spacing: 12) {
            if confirmedRecords.isEmpty {
                Text("Confirmed devices can be used from the other pages.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(confirmedRecords) { record in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(record.deviceName)
                            .font(.headline)
                        Text(record.platform.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Button("Remove") { removeTrusted(record.deviceId) }
                            Button("Block") { blockTrusted(record.deviceId) }
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }

    private var blocked: some View {
        VStack(alignment: .leading, spacing: 12) {
            if blockedRecords.isEmpty {
                Text("Blocked devices stay off the other pages.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(blockedRecords) { record in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(record.deviceName.isEmpty ? "Blocked device" : record.deviceName)
                            .font(.headline)
                        Text(record.platform.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Unblock") { removeTrusted(record.deviceId) }
                            .buttonStyle(.borderless)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.title3.bold())
    }

    private func presence(_ device: NearbyDevice) -> String {
        let link: String
        if device.transports.contains(.localNetwork) {
            link = "On the local network"
        } else if device.transports.contains(.bluetooth) {
            link = "Nearby via Bluetooth"
        } else {
            link = "Nearby"
        }
        let state = device.online ? "Online" : "Offline"
        return "\(device.platform.label) · \(link) · \(state)"
    }
}

@ViewBuilder
private func platformMark(_ platform: DevicePlatform) -> some View {
    if let symbol = platform.symbol {
        Image(systemName: symbol)
    } else {
        Image(systemName: "desktopcomputer")
    }
}
