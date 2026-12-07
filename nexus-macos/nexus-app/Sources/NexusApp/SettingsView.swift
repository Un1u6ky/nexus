import AppKit
import NexusAppUpdate
import NexusCore
import NexusDeviceControl
import NexusFFI
import NexusFileTransfer
import NexusRemoteAudio
import NexusRemoteCamera
import NexusRemoteDesktop
import NexusUninstall
import NexusVirtualDisplay
import SwiftUI

/// The Settings page of the main window: the last row of the sidebar, also Nexus → Settings… (⌘,).
struct SettingsView: View {
    @ObservedObject var model: AppModel
    let desktop: DesktopController
    let virtualDisplay: VirtualDisplayController
    @State private var choosingFolder = false
    @State private var showingLog = false
    @State private var customizingPages = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $model.nameDraft)
                    .onSubmit { model.renameDevice(model.nameDraft) }
                HStack {
                    Spacer()
                    Button("Save name") { model.renameDevice(model.nameDraft) }
                        .disabled(!nameChanged)
                }
            } header: {
                Text("This Mac")
            } footer: {
                Text("Other devices see this Mac under this name.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                if let note = model.launchAtLoginNote {
                    Text(note)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("General")
            } footer: {
                Text("Nexus opens in the menu bar when you sign in to this Mac.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Button("Customize Nexus…", systemImage: "slider.horizontal.3") {
                    customizingPages = true
                }
            }

            LanguageSection()

            Section {
                LabeledContent("Save folder") {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.tint)
                        Text(model.saveDirectory.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .help(model.saveDirectory.path)
                }
                HStack {
                    Spacer()
                    Button("Choose…") { choosingFolder = true }
                }
            } header: {
                Text("Files")
            } footer: {
                Text("Incoming files are saved here.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            AwayLockSection(hub: model.features, phones: model.trusted.filter { $0.state == .trusted && ($0.platform == .ios || $0.platform == .android) })

            RemoteControlSections(model: model.features.remote, phones: model.features.peers(FeatureName.deviceControl, phonesOnly: true))

            DriversSection(model: model)

            FeedbackSection()

            AboutSection()

            UpdateSection(version: Self.version) { [model, desktop] in model.updateWouldInterrupt || desktop.sharing }

            Section("Log") {
                HStack {
                    Text("Events from discovery, pairing, and transfers.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Show Log") { showingLog = true }
                }
            }

            UninstallSection(model: model, desktop: desktop, virtualDisplay: virtualDisplay)
        }
        .formStyle(.grouped)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                _ = url.startAccessingSecurityScopedResource()
                model.chooseSaveDirectory(url)
            }
        }
        .sheet(isPresented: $showingLog) {
            LogSheet(model: model)
        }
        .sheet(isPresented: $customizingPages) {
            PageCustomizationView(model: model)
        }
    }

    /// The app's version as Finder shows it, with the build number when it differs.
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? ""
        return build.isEmpty || build == short ? short : "\(short) (\(build))"
    }

    private var nameChanged: Bool {
        let draft = model.nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !draft.isEmpty && draft != model.deviceName
    }
}

/// Settings › Lock when away: the Mac locks when the chosen phone leaves, as Dynamic Lock does on Windows.
private struct AwayLockSection: View {
    @ObservedObject var hub: FeatureHub
    var phones: [TrustedDeviceRecord]

    private var chosen: UUID? {
        phones.first { $0.deviceId == hub.awayPhone }?.deviceId ?? phones.first?.deviceId
    }

    /// The phone's signal while it is heard, and how long it has been quiet once it is not.
    @ViewBuilder
    private var signal: some View {
        if let quiet = hub.awayQuiet, quiet >= 3 {
            Text("Not heard for \(quiet) s")
        } else if let level = hub.awaySignal {
            Text(verbatim: "\(Int(level.rounded())) dBm")
        } else {
            Text("Not heard yet")
        }
    }

    var body: some View {
        Section {
            Toggle("Lock this Mac when my phone goes away", isOn: Binding(
                get: { hub.lockWhenAway },
                set: { on in
                    if on, hub.awayPhone == nil { hub.awayPhone = chosen }
                    hub.lockWhenAway = on
                }
            ))
            .disabled(phones.isEmpty)
            if hub.lockWhenAway {
                Picker("Phone", selection: Binding(get: { chosen }, set: { hub.awayPhone = $0 })) {
                    ForEach(phones) { Text($0.deviceName).tag(Optional($0.deviceId)) }
                }
                LabeledContent("Signal") {
                    signal
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } header: {
            Text("Lock when away")
        } footer: {
            Text("This Mac follows the phone's Bluetooth signal. When the phone is gone or far for about half a minute and nobody has used the Mac for 30 seconds, the Mac locks. Nexus must stay open on the phone, in the background is fine: after it is swiped away, the Mac counts the phone as gone.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The language of Nexus on this Mac: the system's, English, or Russian. macOS reads it when an app starts,
/// so a change takes effect after a restart.
private struct LanguageSection: View {
    enum Choice: String, CaseIterable, Identifiable {
        case system, en, ru
        var id: String { rawValue }
    }

    @State private var choice = LanguageSection.current
    /// The language this run of Nexus started in. It is read once: the view is rebuilt after every change.
    private static let started = LanguageSection.current
    private var started: Choice { Self.started }

    static var current: Choice {
        let stored = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String]
        switch stored?.first?.prefix(2) {
        case "en": return .en
        case "ru": return .ru
        default: return .system
        }
    }

    var body: some View {
        Section {
            Picker("Language", selection: $choice) {
                Text("System").tag(Choice.system)
                Text(verbatim: "English").tag(Choice.en)
                Text(verbatim: "Русский").tag(Choice.ru)
            }
            .onChange(of: choice) { _, value in
                if value == .system {
                    UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                } else {
                    UserDefaults.standard.set([value.rawValue], forKey: "AppleLanguages")
                }
            }
            if choice != started {
                HStack {
                    Text("Language changes after Nexus restarts.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restart Nexus", action: Self.restart)
                }
            }
        } header: {
            Text("Language")
        }
    }

    static func restart() {
        let path = Bundle.main.bundlePath
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? relaunch.run()
        NSApp.terminate(nil)
    }
}

/// Settings › About: the two donation pages, opened in the browser. The version and updates are UpdateSection, the
/// card right under it.
private struct AboutSection: View {
    static let boostyURL = URL(string: "https://boosty.to/un1u6ky/donate")!
    static let tributeURL = URL(string: "https://web.tribute.tg/d/UwQ")!
    @State private var failed: URL?

    var body: some View {
        Section {
            LabeledContent("Support Nexus") {
                HStack {
                    Button { open(Self.boostyURL) } label: { Text(verbatim: "Boosty") }
                        .buttonStyle(.borderedProminent)
                    Button { open(Self.tributeURL) } label: { Text(verbatim: "Tribute") }
                }
            }
            if let failed {
                Text("Couldn't open the page. The link is \(failed.absoluteString)")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Text("About")
        } footer: {
            Text("Nexus is free. If it helps you, you can support its development.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func open(_ url: URL) {
        failed = NSWorkspace.shared.open(url) ? nil : url
    }
}

/// Settings › Feedback: the address for bugs and ideas, a button that starts a mail to it, and one that copies it.
private struct FeedbackSection: View {
    static let address = "nexus_app_feedback@proton.me"
    @State private var copied = false

    private static var mail: URL? {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = address
        parts.queryItems = [
            URLQueryItem(name: "subject", value: "Nexus feedback (Mac)"),
            URLQueryItem(name: "body", value: "\n\n—\nNexus \(version), macOS \(os)"),
        ]
        return parts.url
    }

    var body: some View {
        Section {
            LabeledContent("Email") {
                Text(verbatim: Self.address)
                    .textSelection(.enabled)
            }
            HStack {
                if copied {
                    Text("Address copied")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Copy address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.address, forType: .string)
                    copied = true
                }
                Button("Write an email") {
                    if let url = Self.mail { NSWorkspace.shared.open(url) }
                }
            }
        } header: {
            Text("Feedback")
        } footer: {
            Text("Found a bug or have an idea? Write to us. Say which devices you use and what happened.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Settings › Log: the event log in a sheet, with the Verbose switch.
private struct LogSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Log")
                .font(.title2.bold())
                .padding(.horizontal, 12)
            DebugLogView(verbose: Binding(get: { model.verboseLogs }, set: { model.setVerbose($0) }), logs: model.logs)
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 16)
        .frame(width: 640, height: 480)
    }
}

/// Settings › Drivers and plug-ins: Nexus Microphone for every app, and Nexus Camera for OBS.
private struct DriversSection: View {
    @ObservedObject var model: AppModel
    @State private var obs = ObsPlugin.currentStatus()
    @State private var obsError: String?
    @State private var obsDone = false

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    if model.installingMicrophoneDriver {
                        ProgressView().controlSize(.small)
                    }
                    switch model.microphoneDriver {
                    case .current:
                        Label("Installed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .notBundled:
                        Text("Not in this build")
                            .foregroundStyle(.secondary)
                    case .missing, .outdated:
                        Button(model.microphoneDriver == .missing ? LocalizedStringKey("Install") : LocalizedStringKey("Update"), action: model.installMicrophoneDriver)
                            .disabled(model.installingMicrophoneDriver)
                    }
                }
            } label: {
                Text(verbatim: "Nexus Microphone")
                Text("The phone's microphone as an input for other apps. macOS asks for an administrator password once.")
            }
            if let error = model.microphoneDriverError {
                Text(error).foregroundStyle(.red)
            }
            LabeledContent {
                HStack(spacing: 8) {
                    switch obs {
                    case .installed:
                        Label("Installed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .notBundled:
                        Text("Not in this build")
                            .foregroundStyle(.secondary)
                    case .notInstalled, .outdated:
                        Button(obs == .notInstalled ? LocalizedStringKey("Install") : LocalizedStringKey("Update"), action: installObs)
                    }
                }
            } label: {
                Text("OBS plug-in")
                Text(ObsPlugin.obsInstalled
                    ? String(localized: "The phone camera as the Nexus Camera source in OBS.")
                    : String(localized: "The phone camera as the Nexus Camera source in OBS. OBS is not installed on this Mac yet."))
            }
            if obsDone {
                Text("Quit OBS and open it again: Nexus Camera shows up after a restart.")
                    .foregroundStyle(.secondary)
            }
            if let obsError {
                Text(obsError).foregroundStyle(.red)
            }
        } header: {
            Text("Drivers and plug-ins")
        }
        .onAppear {
            model.microphoneDriver = MicrophoneDriver.currentStatus()
            obs = ObsPlugin.currentStatus()
        }
    }

    private func installObs() {
        do {
            try ObsPlugin.install()
            obsError = nil
            obsDone = true
        } catch {
            obsError = String(localized: "The OBS plug-in could not be installed.")
        }
        obs = ObsPlugin.currentStatus()
    }
}

/// Settings › Uninstall Nexus, the last section: removes what Nexus put on this Mac and moves Nexus.app to the Trash.
private struct UninstallSection: View {
    @ObservedObject var model: AppModel
    let desktop: DesktopController
    let virtualDisplay: VirtualDisplayController
    @State private var confirming = false

    var body: some View {
        Section {
            HStack {
                Text("Removes Nexus Microphone, the OBS plug-in, launch at login, the data, and the app from this Mac.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Uninstall Nexus…", role: .destructive) { confirming = true }
                    .tint(.red)
            }
        } header: {
            Text("Uninstall Nexus")
        }
        .sheet(isPresented: $confirming) {
            UninstallSheet(model: model, desktop: desktop, virtualDisplay: virtualDisplay)
        }
    }
}

private struct UninstallSheet: View {
    @ObservedObject var model: AppModel
    let desktop: DesktopController
    let virtualDisplay: VirtualDisplayController
    @Environment(\.dismiss) private var dismiss
    @State private var forgetIdentity = true
    @State private var running = false
    @State private var outcome: Uninstall.Outcome?
    @State private var probe = Uninstall.Probe.current()

    private var items: [Uninstall.Item] { Uninstall.present(probe, forgetIdentity: forgetIdentity) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Uninstall Nexus")
                .font(.title2.bold())
            if let outcome {
                result(outcome)
            } else {
                confirmation
            }
        }
        .padding(24)
        .frame(width: 480)
        .interactiveDismissDisabled(running)
    }

    @ViewBuilder
    private var confirmation: some View {
        Text("These are removed from this Mac:")
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items, id: \.kind) { item in
                Label(String(localized: String.LocalizationValue(item.title)), systemImage: "minus.circle")
            }
        }
        Toggle(isOn: $forgetIdentity) {
            Text("Also remove the device key and the list of trusted devices")
            Text("Other devices will have to be paired with this Mac again.")
        }
        .disabled(running)
        if items.contains(where: { $0.kind == .microphone }) {
            Text("Sound in all apps stops for a second while Nexus Microphone is removed.")
                .foregroundStyle(.orange)
        }
        if items.contains(where: \.needsAdministrator) || !FileManager.default.isWritableFile(atPath: probe.app.path) {
            Text("macOS asks for the administrator password once.")
                .foregroundStyle(.secondary)
        }
        HStack {
            if running {
                ProgressView().controlSize(.small)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(running)
            Button("Uninstall", role: .destructive, action: start)
                .keyboardShortcut(.defaultAction)
                .tint(.red)
                .disabled(running)
        }
    }

    @ViewBuilder
    private func result(_ outcome: Uninstall.Outcome) -> some View {
        if outcome.administratorRefused {
            Text("macOS did not allow the part that needs an administrator.")
        }
        if !outcome.left.isEmpty {
            Text("These stay on this Mac:")
            VStack(alignment: .leading, spacing: 4) {
                ForEach(outcome.left, id: \.kind) { item in
                    Label(String(localized: String.LocalizationValue(item.title)), systemImage: "exclamationmark.circle")
                }
            }
        }
        if outcome.left.contains(where: { $0.kind == .microphoneCleanup }) {
            Text("Nexus asks for the password again a minute after it is gone, to remove Nexus Microphone.")
                .foregroundStyle(.secondary)
        }
        if outcome.identityError != nil {
            Text("The device key could not be removed.")
                .foregroundStyle(.red)
        }
        if outcome.appRemoved {
            Text("Nexus.app is in the Trash.")
        }
        HStack {
            Spacer()
            Button("Quit Nexus", action: quit)
                .keyboardShortcut(.defaultAction)
        }
    }

    /// AppKit does not quit while a sheet is attached to a window, so the sheet goes first.
    private func quit() {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }

    private func start() {
        running = true
        desktop.stopSharing()
        virtualDisplay.stop()
        let data = model.stopForUninstall()
        let options = Uninstall.Options(
            forgetIdentity: forgetIdentity,
            administratorPrompt: String(localized: "Nexus wants to remove Nexus Microphone and its other parts from this Mac.")
        )
        let probe = probe
        Task {
            let done = await Task.detached(priority: .userInitiated) {
                Uninstall.perform(options, probe: probe) { NexusClient.forgetIdentity(dataDirectory: data) }
            }.value
            running = false
            if done.appRemoved, done.left.isEmpty, done.identityError == nil {
                quit()
            } else {
                outcome = done
            }
        }
    }
}
