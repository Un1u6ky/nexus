import AppIntents
import SwiftUI
import UIKit

/// A link or text that went to or came from a computer.
struct HandoffRecord: Identifiable, Equatable, Codable {
    var id = UUID()
    var peerName: String
    var incoming: Bool
    var shown: String
    var date = Date()
}

/// The last links and texts that went to or came from a computer, newest first: five, as on the Mac, Windows,
/// and Android. They are kept so the list is still there the next time Nexus opens.
enum HandoffHistory {
    static let limit = 5
    static let key = "Nexus.handoffHistory"

    static func adding(_ record: HandoffRecord, to history: [HandoffRecord]) -> [HandoffRecord] {
        Array(([record] + history).prefix(limit))
    }

    static func encode(_ history: [HandoffRecord]) -> Data? {
        try? JSONEncoder().encode(Array(history.prefix(limit)))
    }

    static func decode(_ data: Data?) -> [HandoffRecord] {
        guard let data, let saved = try? JSONDecoder().decode([HandoffRecord].self, from: data) else { return [] }
        return Array(saved.prefix(limit))
    }
}

enum HandoffDraft {
    /// The message for what the person typed or pasted: a link when it is one, plain text otherwise.
    static func message(for typed: String) -> HandoffOpen? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = HandoffOpen.link(from: trimmed) {
            return HandoffOpen(url: url.absoluteString)
        }
        return HandoffOpen(text: String(trimmed.prefix(60_000)))
    }
}

/// The Links part of the Share tab: open a link on a computer, or put text on its clipboard.
struct LinksView: View {
    var computers: [FeaturePeer]
    var history: [HandoffRecord]
    var delete: (UUID) -> Void
    var clear: () -> Void
    var send: (HandoffOpen, FeaturePeer) -> Void
    @State private var draft = ""
    @State private var target: UUID?

    private var chosen: FeaturePeer? { computers.first { $0.id == target } ?? computers.first }

    var body: some View {
        List {
            Section {
                if computers.isEmpty {
                    Label("No trusted computer takes links yet.", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Computer", selection: Binding(get: { chosen?.id }, set: { target = $0 })) {
                        ForEach(computers) { Text($0.name).tag(Optional($0.id)) }
                    }
                    TextField("Link or text", text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Button("Paste", systemImage: "doc.on.clipboard") {
                            if let text = UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string { draft = text }
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        Button("Open on Computer", systemImage: "arrow.up.forward.app") {
                            guard let peer = chosen, let message = HandoffDraft.message(for: draft) else { return }
                            send(message, peer)
                            draft = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(HandoffDraft.message(for: draft) == nil)
                    }
                }
            } header: {
                Text("Continue on a computer")
            } footer: {
                Text("A link opens in the computer's browser. Other text lands on its clipboard. In Shortcuts, the Open on Computer action does the same from the Share sheet.")
            }
            Section {
                if history.isEmpty {
                    Text("Nothing sent or received yet.").foregroundStyle(.secondary)
                }
                ForEach(history) { item in
                    HStack {
                        Image(systemName: item.incoming ? "arrow.down.left" : "arrow.up.right")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.shown).lineLimit(2)
                            Group {
                                if item.incoming {
                                    Text("From \(item.peerName)")
                                } else {
                                    Text("To \(item.peerName)")
                                }
                                Text(item.date.formatted(date: .abbreviated, time: .shortened))
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { delete(item.id) }
                    }
                    .contextMenu {
                        if let link = HandoffOpen.link(from: item.shown) {
                            Button("Open", systemImage: "safari") { UIApplication.shared.open(link) }
                        }
                        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.shown }
                        Button(role: .destructive) { delete(item.id) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer()
                    if !history.isEmpty {
                        Button("Clear all", role: .destructive, action: clear)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// The bridge from a Shortcuts action into the running app.
@MainActor
enum HandoffIntentBridge {
    static var send: ((String) -> String)?
}

/// Shortcuts: "Open on Computer". It brings Nexus to the screen, because the network is only open there.
struct OpenOnComputerIntent: AppIntent {
    static var title: LocalizedStringResource = "Open on Computer"
    static var description = IntentDescription("Opens a link on a trusted computer, or puts text on its clipboard.")
    static var openAppWhenRun = true

    @Parameter(title: "Link or text")
    var content: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Nexus may still be starting when the action opens it.
        for _ in 0..<40 where HandoffIntentBridge.send == nil {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let answer = HandoffIntentBridge.send?(content) ?? String(localized: "Nexus is not running.")
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }
}

struct NexusShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenOnComputerIntent(), phrases: ["Open on computer with \(.applicationName)"], shortTitle: "Open on Computer", systemImageName: "arrow.up.forward.app")
    }
}
