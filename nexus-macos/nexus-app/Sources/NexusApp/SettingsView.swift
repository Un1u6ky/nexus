import AppKit
import NexusAppUpdate
import NexusCore
import NexusDeviceControl
import NexusFFI
import NexusFileTransfer
import NexusRemoteAudio
import NexusRemoteCamera
import NexusRemoteDesktop
import NexusQuietMode
import NexusUninstall
import NexusVirtualDisplay
import SwiftUI

/// The Settings page of the main window: the last row of the sidebar, also Nexus → Settings… (⌘,).
struct SettingsView: View {
    @ObservedObject var model: AppModel
    let desktop: DesktopController
    let virtualDisplay: VirtualDisplayController
    @StateObject private var update = UpdateState(version: SettingsView.version)
    @State private var page: Page?
    @State private var editingName = false
    @FocusState private var nameFocused: Bool
    @State private var choosingFolder = false
    @State private var showingLog = false

    private enum Page {
        case windowSections, remote, awayLock, drivers, about

        var title: LocalizedStringKey {
            switch self {
            case .windowSections: "Sections in the Nexus window"
            case .remote: "Phone remote"
            case .awayLock: "Lock when away"
            case .drivers: "Drivers and plug-ins"
            case .about: "About"
            }
        }

        var icon: String {
            switch self {
            case .windowSections: "sidebar.left"
            case .remote: "iphone"
            case .awayLock: "lock"
            case .drivers: "puzzlepiece.extension"
            case .about: "info.circle"
            }
        }
    }

    private var trustedPhones: [TrustedDeviceRecord] {
        model.trusted.filter { $0.state == .trusted && ($0.platform == .ios || $0.platform == .android) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let page {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        self.page = nil
                    } label: {
                        Label("Back to Settings", systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)

                    Text(page.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 4)
            }

            Form {
                switch page {
                case nil:
                    overview
                case .windowSections:
                    PageCustomizationView(model: model)
                case .remote:
                    RemoteControlSections(
                        model: model.features.remote,
                        phones: model.features.peers(FeatureName.deviceControl, phonesOnly: true)
                    )
                case .awayLock:
                    AwayLockSection(hub: model.features, phones: trustedPhones)
                case .drivers:
                    DriversSection(model: model)
                case .about:
                    about
                }
            }
            .formStyle(.grouped)
            .id(page)
        }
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
    }

    @ViewBuilder
    private var overview: some View {
        Section("General") {
            if editingName {
                HStack {
                    TextField("Mac name", text: $model.nameDraft)
                        .focused($nameFocused)
                        .onAppear { nameFocused = true }
                        .onSubmit(saveName)
                    Button("Cancel") { editingName = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Save name", action: saveName)
                        .disabled(!nameChanged)
                }
            } else {
                LabeledContent("Mac name") {
                    HStack {
                        Text(model.deviceName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Button("Edit…") {
                            model.nameDraft = model.deviceName
                            editingName = true
                        }
                    }
                }
            }

            Toggle("Launch at login", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            if let note = model.launchAtLoginNote {
                Text(note).foregroundStyle(.red)
            }

            LanguageSettings()

            LabeledContent("Incoming files folder") {
                HStack {
                    Text(model.saveDirectory.lastPathComponent)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.saveDirectory.path)
                    Button("Choose…") { choosingFolder = true }
                }
            }
        }

        Section {
            settingsLink(.windowSections)
            settingsLink(.remote) {
                RemoteControlSummary(model: model.features.remote)
            }
            settingsLink(.awayLock) {
                AwayLockSummary(hub: model.features, phones: trustedPhones)
            }
            settingsLink(.drivers)
            QuietModeSettings(quiet: model.features.quiet)
        }

        Section {
            settingsLink(.about)
        }
    }

    @ViewBuilder
    private var about: some View {
        UpdateSection(state: update) { [model, desktop] in model.updateWouldInterrupt || desktop.sharing }
        FeedbackSection()
        AboutSection()

        Section("Maintenance") {
            Button("Show Log") { showingLog = true }
        }

        UninstallSection(model: model, desktop: desktop, virtualDisplay: virtualDisplay)
    }

    private func settingsLink(_ destination: Page) -> some View {
        settingsLink(destination) { EmptyView() }
    }

    private func settingsLink<Summary: View>(_ destination: Page, @ViewBuilder summary: () -> Summary) -> some View {
        Button {
            editingName = false
            page = destination
        } label: {
            HStack(spacing: 10) {
                Label(destination.title, systemImage: destination.icon)
                    .labelStyle(.titleAndIcon)
                Spacer()
                summary()
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func saveName() {
        guard nameChanged else { return }
        let name = model.nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        model.renameDevice(name)
        if model.deviceName == name {
            editingName = false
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

private struct RemoteControlSummary: View {
    @ObservedObject var model: RemoteControlModel

    var body: some View {
        Text(model.allowed ? LocalizedStringKey("On") : LocalizedStringKey("Off"))
    }
}

private struct AwayLockSummary: View {
    @ObservedObject var hub: FeatureHub
    var phones: [TrustedDeviceRecord]

    var body: some View {
        if hub.lockWhenAway {
            if let phone = phones.first(where: { $0.deviceId == hub.awayPhone }) {
                Text(phone.deviceName)
            } else {
                Text("On")
            }
        } else {
            Text("Off")
        }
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
                    if on { hub.awayPhone = chosen }
                    hub.lockWhenAway = on
                }
            ))
            .disabled(phones.isEmpty && !hub.lockWhenAway)
            if hub.lockWhenAway && !phones.isEmpty {
                Picker("Phone", selection: Binding(get: { chosen }, set: { hub.awayPhone = $0 })) {
                    ForEach(phones) { Text($0.deviceName).tag(Optional($0.deviceId)) }
                }
                DisclosureGroup("Bluetooth signal") {
                    signal
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } footer: {
            if phones.isEmpty {
                Text("Pair a phone with this Mac to use Lock when away.")
                    .foregroundStyle(.secondary)
            } else if hub.lockWhenAway {
                Text("Nexus can run in the background. If you quit it on the phone, this Mac treats the phone as away.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The language of Nexus on this Mac: the system's, English, or Russian. macOS reads it when an app starts,
/// so a change takes effect after a restart.
private struct LanguageSettings: View {
    enum Choice: String, CaseIterable, Identifiable {
        case system, en, ru
        var id: String { rawValue }
    }

    @State private var choice = LanguageSettings.current
    /// The language this run of Nexus started in. It is read once: the view is rebuilt after every change.
    private static let started = LanguageSettings.current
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

/// Settings › About: the two donation pages, opened in the browser.
private struct AboutSection: View {
    static let boostyURL = URL(string: "https://boosty.to/un1u6ky/donate")!
    static let tributeURL = URL(string: "https://web.tribute.tg/d/UwQ")!
    @State private var failed: URL?

    var body: some View {
        Section {
            LabeledContent("Support Nexus") {
                HStack {
                    Button { open(Self.boostyURL) } label: { Text(verbatim: "Boosty") }
                    Button { open(Self.tributeURL) } label: { Text(verbatim: "Tribute") }
                }
            }
            if let failed {
                Text("Couldn't open the page. The link is \(failed.absoluteString)")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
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
        }
    }
}

/// Settings › About › Log: the event log in a sheet, with the Verbose switch.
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
                if model.microphoneDriver == .missing || model.microphoneDriver == .outdated {
                    Text("The phone's microphone as an input for other apps. macOS asks for an administrator password once.")
                } else {
                    Text("The phone's microphone as an input for other apps.")
                }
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

/// Settings › About › Uninstall Nexus: removes what Nexus put on this Mac and moves Nexus.app to the Trash.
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

private struct QuietModeSettings: View {
    @ObservedObject var quiet: QuietMode

    var body: some View {
        Toggle("Share Do Not Disturb", isOn: Binding(get: { quiet.enabled }, set: quiet.setEnabled))
        if quiet.enabled {
            switch quiet.setupStatus {
            case .checking:
                ProgressView("Checking Focus shortcuts…")
            case .preparing:
                ProgressView("Preparing Focus shortcuts…")
            case .confirming:
                Text("Confirm Add Shortcut in Shortcuts. Nexus will open the next command automatically.")
                    .foregroundStyle(.secondary)
            case .missing:
                Text("Nexus prepares the required Focus shortcuts. Confirm the imports once in Shortcuts.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Set up Focus automatically", action: quiet.setupShortcuts)
            case .failed:
                Text("Could not prepare Focus shortcuts. Check your internet connection and try again.")
                    .foregroundStyle(.red)
                Button("Set up Focus automatically", action: quiet.setupShortcuts)
            case .ready:
                if quiet.applyFailed {
                    Text("Could not change Focus. Check your shortcuts.").foregroundStyle(.red)
                    Button("Set up Focus automatically", action: quiet.setupShortcuts)
                }
                if let current = quiet.current {
                    Toggle("Do not disturb", isOn: Binding(get: { current }, set: quiet.setLocal))
                        .disabled(quiet.busy)
                } else if !quiet.busy && !quiet.applyFailed {
                    Text("Could not read Focus status. Check your shortcuts.").foregroundStyle(.red)
                    Button("Set up Focus automatically", action: quiet.setupShortcuts)
                }
            }
        }
    }
}
