import SwiftUI

/// The Settings window (Nexus → Settings…, ⌘,).
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var choosingFolder = false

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
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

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
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Text("Devices are found on Wi-Fi, Ethernet, and mesh networks such as Tailscale.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("Network")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                _ = url.startAccessingSecurityScopedResource()
                model.chooseSaveDirectory(url)
            }
        }
    }

    private var nameChanged: Bool {
        let draft = model.nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !draft.isEmpty && draft != model.deviceName
    }
}
