import AppKit
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import NexusFFI
import SwiftUI

/// A crisp QR code for the bootstrap address. Core Image draws the same address the core puts in its SVG.
public enum WebQRCode {
    public static func image(for text: String) -> NSImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, floor(200 / max(output.extent.width, output.extent.height)))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// Settings › Nexus Web. It lives inside the Settings form, so it returns sections rather than a window.
public struct WebSettingsView: View {
    @ObservedObject var model: WebModel
    @State private var now = Date()
    @State private var revoking: NexusWebBrowser?

    public init(model: WebModel) {
        self.model = model
    }

    public var body: some View {
        Group {
        Section {
            Toggle("Allow web browsers on this network", isOn: Binding(get: { model.isOn }, set: model.setEnabled))
                .disabled(model.busy)
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red)
            }
        } header: {
            Text("Nexus Web")
        } footer: {
            Text("Nexus Web is off by default. A browser pairs with a one-time code and receives only the permissions you grant below. No account, cloud, or internet connection is used.")
        }

        if model.isOn {
            Section("Connect a browser") {
                LabeledContent("Address") {
                    HStack {
                        Text(model.status.url)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Copy") { copy(model.status.url) }
                    }
                }
                if model.status.urls.count > 1 {
                    DisclosureGroup("Other addresses") {
                        ForEach(Array(model.status.urls.dropFirst()), id: \.self) { url in
                            HStack {
                                Text(url)
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("Copy") { copy(url) }
                            }
                        }
                    }
                }
                LabeledContent("Setup address") {
                    HStack {
                        Text(model.status.bootstrapUrl)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Copy") { copy(model.status.bootstrapUrl) }
                    }
                }
                LabeledContent("Pairing code") {
                    HStack(spacing: 12) {
                        Text(model.status.pairingCode)
                            .font(.title3.monospacedDigit())
                            .textSelection(.enabled)
                        Button("New code", action: model.rotateCode)
                    }
                }
                Text(codeNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let qr = WebQRCode.image(for: model.status.bootstrapUrl) {
                    HStack(alignment: .center, spacing: 16) {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 140, height: 140)
                            .accessibilityLabel(Text("QR code for the setup address"))
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Scan with a phone or another computer on this network.")
                            Text("Open the setup address once to install this computer's certificate, then open the HTTPS address and enter the pairing code.")
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                    .padding(.vertical, 4)
                }
                DisclosureGroup("Certificate fingerprint") {
                    Text(model.status.certificateFingerprint)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }

            if let activity = model.status.activity, activity.screen || activity.input || activity.camera || activity.microphone || activity.sound {
                Section("Browser activity") {
                    if activity.screen {
                        LabeledContent("Screen") {
                            Text("On · \(model.status.activity?.screenFps ?? 0) fps")
                        }
                    }
                    if activity.input {
                        LabeledContent("Remote control", value: String(localized: "On"))
                    }
                    if activity.camera {
                        LabeledContent("Camera", value: String(localized: "In use by a browser"))
                    }
                    if activity.microphone {
                        LabeledContent("Microphone", value: String(localized: "In use by a browser"))
                    }
                    if activity.sound {
                        LabeledContent("Computer sound", value: String(localized: "Playing in a browser"))
                    }
                    if activity.camera || activity.microphone || activity.sound {
                        Button("Stop", action: model.stopBrowserMedia)
                    }
                }
            }

            Section("Paired browsers") {
                if model.status.browsers.isEmpty {
                    Text("No browsers are paired yet. Turn Nexus Web on and enter the pairing code in a browser.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.status.browsers) { browser in
                        browserRow(browser)
                    }
                }
            }
        }
        }
        .task {
            while !Task.isCancelled {
                now = Date()
                if model.isOn {
                    // Pairing, browser connections, and the consumed one-time code change on the core at once.
                    model.refresh()
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .confirmationDialog(
            "Revoke this browser?",
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            presenting: revoking
        ) { browser in
            Button("Revoke", role: .destructive) {
                model.revoke(browser.deviceId)
                revoking = nil
            }
            Button("Cancel", role: .cancel) { revoking = nil }
        } message: { browser in
            Text("\(browser.name) will lose its saved trust and have to pair again.")
        }
    }

    private var codeNote: String {
        let remaining = max(0, Int(model.status.pairingCodeExpiry.timeIntervalSince(now)))
        if remaining == 0 {
            return String(localized: "The pairing code is being renewed.")
        }
        let time = "\(remaining / 60):\(String(format: "%02d", remaining % 60))"
        return String(localized: "The code expires in \(time) and can be used once.")
    }

    @ViewBuilder
    private func browserRow(_ browser: NexusWebBrowser) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle()
                    .fill(browser.connected ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
                Text(browser.name).font(.headline)
                Spacer()
                if browser.activeSessions > 0 {
                    Button("Disconnect") { model.disconnect(browser.deviceId) }
                }
                Button("Revoke", role: .destructive) { revoking = browser }
            }
            Text(browser.connected ? "Connected" : "Disconnected")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(NexusWebPermissions.Name.allCases, id: \.self) { name in
                Toggle(LocalizedStringKey(name.title), isOn: Binding(
                    get: { name.allows(browser.permissions) },
                    set: { model.setPermission(name, browser: browser.deviceId, allowed: $0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 6)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
