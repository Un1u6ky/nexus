import AppKit
import NexusCore
import SwiftUI

/// One link or piece of text that went to or came from another device.
public struct HandoffItem: Identifiable, Equatable, Codable {
    public var id = UUID()
    public var peerName: String
    public var incoming: Bool
    public var url: String?
    public var text: String?
    public var date = Date()

    public init(peerName: String, incoming: Bool, url: String?, text: String?, date: Date = Date()) {
        self.peerName = peerName
        self.incoming = incoming
        self.url = url
        self.text = text
        self.date = date
    }

    public var shown: String { url ?? text ?? "" }
}

/// The last links and texts that went to or came from another device, newest first: five, as on Windows,
/// the iPhone, and Android. They are kept so the list is still there the next time Nexus opens.
public enum HandoffHistory {
    public static let limit = 5
    public static let key = "Nexus.handoffHistory"

    public static func adding(_ item: HandoffItem, to history: [HandoffItem]) -> [HandoffItem] {
        Array(([item] + history).prefix(limit))
    }

    public static func encode(_ history: [HandoffItem]) -> Data? {
        try? JSONEncoder().encode(Array(history.prefix(limit)))
    }

    public static func decode(_ data: Data?) -> [HandoffItem] {
        guard let data, let saved = try? JSONDecoder().decode([HandoffItem].self, from: data) else { return [] }
        return Array(saved.prefix(limit))
    }
}

/// What to do with a handoff that arrived on this Mac.
public enum HandoffAction: Equatable {
    case open(URL)
    case copy(String)
    case ignore
}

public enum HandoffRule {
    /// A link opens in its app when the person allows it, any other text goes to the clipboard.
    public static func action(for message: HandoffOpen, openLinks: Bool) -> HandoffAction {
        if let raw = message.url, let url = URL(string: raw), let scheme = url.scheme?.lowercased(), HandoffOpen.schemes.contains(scheme) {
            return openLinks ? .open(url) : .copy(raw)
        }
        if let text = message.text, !text.isEmpty {
            return .copy(text)
        }
        return .ignore
    }

    /// The message for what the person typed: a link when it is one, plain text otherwise.
    public static func message(for typed: String) -> HandoffOpen? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = HandoffOpen.link(from: trimmed) {
            return HandoffOpen(url: url.absoluteString)
        }
        return HandoffOpen(text: String(trimmed.prefix(60_000)))
    }
}

@MainActor
public final class HandoffModel: ObservableObject {
    @Published public private(set) var history: [HandoffItem] = []
    @Published public var openLinks: Bool {
        didSet { UserDefaults.standard.set(openLinks, forKey: "Nexus.handoffOpenLinks") }
    }
    @Published public var status: String?

    public init() {
        openLinks = UserDefaults.standard.object(forKey: "Nexus.handoffOpenLinks") as? Bool ?? true
        history = HandoffHistory.decode(UserDefaults.standard.data(forKey: HandoffHistory.key))
    }

    /// `linksAllowed` is the sender's own switch on its device page: off, its links go to the clipboard too.
    public func receive(_ json: String, from name: String, linksAllowed: Bool = true) {
        guard let message = FeatureWire.decode(HandoffOpen.self, json) else { return }
        remember(HandoffItem(peerName: name, incoming: true, url: message.url, text: message.text))
        switch HandoffRule.action(for: message, openLinks: openLinks && linksAllowed) {
        case .open(let url):
            NSWorkspace.shared.open(url)
        case .copy(let text):
            Self.copy(text)
        case .ignore:
            break
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func sent(_ message: HandoffOpen, to name: String) {
        remember(HandoffItem(peerName: name, incoming: false, url: message.url, text: message.text))
    }

    private func remember(_ item: HandoffItem) {
        saveHistory(HandoffHistory.adding(item, to: history))
    }

    public func delete(_ id: UUID) {
        saveHistory(history.filter { $0.id != id })
    }

    public func clearHistory() {
        saveHistory([])
    }

    private func saveHistory(_ next: [HandoffItem]) {
        history = next
        UserDefaults.standard.set(HandoffHistory.encode(history), forKey: HandoffHistory.key)
    }

    /// The address of the front tab in Safari or Chrome. macOS asks once before Nexus may read it.
    public static func browserTab() -> String? {
        let browsers = [
            ("com.apple.Safari", "tell application \"Safari\" to return URL of front document"),
            ("com.google.Chrome", "tell application \"Google Chrome\" to return URL of active tab of front window"),
            ("company.thebrowser.Browser", "tell application \"Arc\" to return URL of active tab of front window"),
            ("com.microsoft.edgemac", "tell application \"Microsoft Edge\" to return URL of active tab of front window"),
        ]
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for (bundle, source) in browsers where running.contains(bundle) {
            var error: NSDictionary?
            if let value = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue, !value.isEmpty {
                return value
            }
        }
        return nil
    }
}

public struct HandoffScreen: View {
    var peers: [FeaturePeer]
    @ObservedObject var model: HandoffModel
    var send: (HandoffOpen, FeaturePeer) -> Void
    @State private var draft = ""
    @State private var target: UUID?

    public init(peers: [FeaturePeer], model: HandoffModel, send: @escaping (HandoffOpen, FeaturePeer) -> Void) {
        self.peers = peers
        self.model = model
        self.send = send
    }

    private var chosen: FeaturePeer? {
        peers.first { $0.id == target } ?? peers.first
    }

    public var body: some View {
        Form {
            Section {
                if peers.isEmpty {
                    Label("No trusted device takes links yet.", systemImage: "antenna.radiowaves.left.and.right.slash")
                        .foregroundStyle(.secondary)
                } else {
                    if peers.count > 1 {
                        Picker("Device", selection: Binding(get: { chosen?.id }, set: { target = $0 })) {
                            ForEach(peers) { peer in
                                Text(peer.name).tag(Optional(peer.id))
                            }
                        }
                    }
                    TextField("Link or text", text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .onSubmit(sendDraft)
                    HStack {
                        Button("Send Browser Tab", systemImage: "safari") {
                            if let tab = HandoffModel.browserTab() {
                                draft = tab
                                sendDraft()
                            } else {
                                model.status = String(localized: "Open a page in Safari or Chrome first. macOS asks once before Nexus may read it.")
                            }
                        }
                        Spacer()
                        Button("Open on Device", systemImage: "arrow.up.forward.app", action: sendDraft)
                            .buttonStyle(.borderedProminent)
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            } header: {
                Text("Continue on another device")
            } footer: {
                Text("A link opens on the other device. Other text goes to its clipboard.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let status = model.status {
                Section {
                    Label(status, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Open links right away", isOn: $model.openLinks)
            } footer: {
                Text("When this is off, a link from another device goes to the clipboard instead.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                if model.history.isEmpty {
                    Text("Nothing sent or received yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.history) { item in
                    HStack {
                        Image(systemName: item.incoming ? "arrow.down.left" : "arrow.up.right")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.shown)
                                .lineLimit(2)
                                .textSelection(.enabled)
                            Text("\(item.incoming ? "From" : "To") \(item.peerName) · \(item.date.formatted(date: .omitted, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let url = HandoffOpen.link(from: item.shown) {
                            Button("Open") { NSWorkspace.shared.open(url) }
                                .buttonStyle(.borderless)
                        }
                        Button("Copy") { HandoffModel.copy(item.shown) }
                            .buttonStyle(.borderless)
                        Button(role: .destructive) { model.delete(item.id) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer()
                    if !model.history.isEmpty {
                        Button("Clear all", role: .destructive, action: model.clearHistory)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func sendDraft() {
        guard let peer = chosen, let message = HandoffRule.message(for: draft) else { return }
        send(message, peer)
        model.sent(message, to: peer.name)
        model.status = nil
        draft = ""
    }
}
