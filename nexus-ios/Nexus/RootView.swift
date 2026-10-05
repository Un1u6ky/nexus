import SwiftUI

enum NexusSection: String, CaseIterable, Identifiable {
    case fileTransfer = "File transfer"
    case remoteDesktop = "Remote desktop"
    case nearby = "Nearby"
    case trusted = "Trusted"
    case log = "Log"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .fileTransfer: "arrow.left.arrow.right"
        case .remoteDesktop: "display"
        case .nearby: "dot.radiowaves.left.and.right"
        case .trusted: "checkmark.shield"
        case .log: "list.bullet.rectangle"
        }
    }

    var detail: String {
        switch self {
        case .fileTransfer:
            "Computers on this network will show up here. Sending files is not connected yet."
        case .remoteDesktop:
            "A shared screen will show up here. Remote desktop is not connected yet."
        case .nearby:
            "Nearby Nexus devices will show up here."
        case .trusted:
            "Trusted devices will show up here."
        case .log:
            "Connection messages will show up here."
        }
    }
}

struct RootView: View {
    @State private var menuOpen = false
    @State private var settingsOpen = false
    @State private var section = NexusSection.fileTransfer

    var body: some View {
        ZStack(alignment: .leading) {
            NavigationStack {
                ContentUnavailableView(section.rawValue, systemImage: section.symbol, description: Text(section.detail))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.22)) { menuOpen = true }
                            } label: {
                                Image(systemName: "line.3.horizontal")
                            }
                            .accessibilityLabel("Menu")
                        }
                        ToolbarItem(placement: .principal) {
                            Text("Nexus")
                                .font(.headline)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                settingsOpen = true
                            } label: {
                                Image(systemName: "gearshape")
                            }
                            .accessibilityLabel("Settings")
                        }
                    }
            }

            if menuOpen {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.22)) { menuOpen = false }
                    }
                    .transition(.opacity)
            }

            if menuOpen {
                MenuDrawer(section: $section) {
                    withAnimation(.easeInOut(duration: 0.22)) { menuOpen = false }
                }
                .frame(width: 300)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Color(.systemBackground))
                .ignoresSafeArea()
                .transition(.move(edge: .leading))
            }
        }
        .sheet(isPresented: $settingsOpen) {
            SettingsStub()
        }
    }
}

private struct MenuDrawer: View {
    @Binding var section: NexusSection
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nexus")
                .font(.title2.bold())
                .padding(.horizontal, 20)
                .padding(.top, 64)
                .padding(.bottom, 12)
            ForEach(NexusSection.allCases) { item in
                Button {
                    section = item
                    close()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.symbol)
                            .frame(width: 24)
                        Text(item.rawValue)
                        Spacer()
                    }
                    .foregroundStyle(section == item ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(section == item ? Color.accentColor.opacity(0.14) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }
}

private struct SettingsStub: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = "iPhone"
    @State private var relay = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("This iPhone") {
                    TextField("Name", text: $name)
                }
                Section {
                    TextField("192.168.1.2:7878", text: $relay)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Relay")
                } footer: {
                    Text("These fields are placeholders. Nexus on iPhone does not connect yet.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
