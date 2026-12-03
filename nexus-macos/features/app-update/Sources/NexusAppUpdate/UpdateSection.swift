import AppKit
import SwiftUI

/// Settings › About: Check for updates and Update. Nexus goes to the internet only from these two buttons.
/// `wouldInterrupt` is true while a transfer, the shared screen, or the phone camera or microphone runs: Update
/// asks first, since Nexus quits to be replaced.
public struct UpdateSection: View {
    private let version: String
    private let wouldInterrupt: () -> Bool
    @StateObject private var state: UpdateState

    public init(version: String, wouldInterrupt: @escaping () -> Bool) {
        self.version = version
        self.wouldInterrupt = wouldInterrupt
        _state = StateObject(wrappedValue: UpdateState(version: version))
    }

    public var body: some View {
        Section {
            LabeledContent {
                HStack {
                    if let offer = state.offer, offer.available, !offer.manual {
                        Button("Update") {
                            if wouldInterrupt() { state.asking = true } else { state.install() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(state.busy)
                    }
                    Button("Check for updates") { state.check() }
                        .disabled(state.busy)
                }
            } label: {
                Text("Version \(version)")
                    .textSelection(.enabled)
            }
            if let progress = state.progress {
                ProgressView(value: progress)
            }
            if let status = state.status {
                Text(status)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let offer = state.offer, offer.available, !offer.notes.isEmpty {
                Text(verbatim: offer.notes)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } footer: {
            Text("Nexus goes to the internet only when you press Check for updates or Update.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("Update now?", isPresented: $state.asking) {
            Button("Update") { state.install() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nexus restarts to update. Transfers, screen sharing, and the phone camera and microphone stop.")
        }
    }
}

@MainActor
final class UpdateState: ObservableObject {
    @Published var offer: UpdateOffer?
    @Published var status: String?
    @Published var progress: Double?
    @Published var busy = false
    @Published var asking = false
    private let updater: AppUpdater

    init(version: String) {
        let short = version.split(separator: " ").first.map(String.init) ?? version
        updater = AppUpdater(currentVersion: short)
    }

    func check() {
        busy = true
        offer = nil
        status = String(localized: "Checking for updates…")
        Task {
            do {
                let found = try await updater.check()
                offer = found
                if !found.available {
                    status = String(localized: "You have the latest version.")
                } else if found.manual {
                    status = String(localized: "Version \(found.version) is out. Install it by hand from \(found.releaseURL.absoluteString)")
                } else {
                    status = String(localized: "Version \(found.version) is available.")
                }
            } catch {
                status = Self.words(error)
            }
            busy = false
        }
    }

    func install() {
        guard let found = offer, found.file != nil else { return }
        busy = true
        progress = 0
        status = String(localized: "Downloading Nexus \(found.version)…")
        let updater = updater
        Task {
            do {
                let dmg = try await updater.download(found) { value in
                    Task { @MainActor [weak self] in self?.progress = value }
                }
                status = String(localized: "Installing the update. Nexus will start again.")
                let staged = try await Task.detached { try updater.prepare(dmg: dmg) }.value
                try updater.install(staged: staged)
                NSApp.terminate(nil)
            } catch {
                status = Self.words(error)
                progress = nil
                busy = false
            }
        }
    }

    private static func words(_ error: Error) -> String {
        let message = (error as? UpdateError)?.message ?? UpdateError.badList.message
        return Bundle.main.localizedString(forKey: message, value: message, table: nil)
    }
}
