import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// Something a computer handed to this iPhone: a notification, a call to place, a message to write, or text.
/// A link is not here: it opens at once and is listed under Share › Links.
struct InboxItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case notification(app: String, title: String, body: String)
        case call(number: String, name: String?)
        case message(MessageCompose)
        case text(String)
    }

    var id = UUID()
    var remoteId: String?
    /// The device that sent it. Its history on the Devices tab shows the items with this id.
    var peerId: UUID?
    var peerName: String
    var kind: Kind
    var date = Date()
    var done = false
    /// False once the history of its device was opened.
    var unread = true

    var symbol: String {
        switch kind {
        case .notification: return "bell.fill"
        case .call: return "phone.fill"
        case .message: return "message.fill"
        case .text: return "doc.on.clipboard.fill"
        }
    }

    var color: Color {
        switch kind {
        case .notification: return .red
        case .call, .message: return .green
        case .text: return .teal
        }
    }

    var title: String {
        switch kind {
        case .notification(let app, let title, _): return app.isEmpty || app == "Nexus" ? title : "\(app): \(title)"
        case .call(let number, let name): return String(localized: "Call \(name ?? number)")
        case .message(let compose): return compose.recipients.isEmpty ? String(localized: "Write a message") : "Message \(compose.recipients.joined(separator: ", "))"
        case .text: return String(localized: "Text on the clipboard")
        }
    }

    var detail: String {
        switch kind {
        case .notification(_, _, let body): return body
        case .call(let number, let name): return name == nil ? "" : number
        case .message(let compose): return compose.body
        case .text(let text): return text
        }
    }
}

/// What computers sent here, kept per device: the history of a device on the Devices tab.
/// Items that need a tap stay until they are done.
@MainActor
final class InboxStore: ObservableObject {
    @Published private(set) var items: [InboxItem] = []

    /// How many items nobody looked at yet. The Devices tab shows it.
    var unread: Int { items.filter(\.unread).count }

    func items(from peer: UUID) -> [InboxItem] {
        items.filter { $0.peerId == peer }
    }

    func unread(from peer: UUID) -> Int {
        items.filter { $0.peerId == peer && $0.unread }.count
    }

    func add(_ item: InboxItem) {
        if let remote = item.remoteId {
            items.removeAll { $0.remoteId == remote }
        }
        items.insert(item, at: 0)
        if items.count > 100 { items.removeLast(items.count - 100) }
    }

    func dismiss(remoteId: String) {
        items.removeAll { $0.remoteId == remoteId }
    }

    func markDone(_ id: UUID) {
        if let index = items.firstIndex(where: { $0.id == id }) { items[index].done = true }
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func clear(from peer: UUID) {
        items.removeAll { $0.peerId == peer }
    }

    func seen(from peer: UUID) {
        guard items.contains(where: { $0.peerId == peer && $0.unread }) else { return }
        for index in items.indices where items[index].peerId == peer {
            items[index].unread = false
        }
    }

    func item(_ id: UUID) -> InboxItem? {
        items.first { $0.id == id }
    }
}

/// Local notifications for what arrives while Nexus is in the background, and the tap that comes back.
final class LocalAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LocalAlerts()
    /// The inbox item a tapped notification belongs to.
    var onOpen: ((UUID) -> Void)?
    /// The link a tapped notification carries. A link is not kept in the history of its device.
    var onOpenLink: ((URL) -> Void)?

    func prepare() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(_ item: InboxItem, subtitle: String) {
        let content = UNMutableNotificationContent()
        content.title = item.title
        content.subtitle = subtitle
        content.body = item.detail
        content.sound = .default
        content.userInfo = ["inbox": item.id.uuidString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil))
    }

    /// A link that arrived while Nexus was off the screen. The tap opens it.
    func post(link: URL, subtitle: String) {
        let content = UNMutableNotificationContent()
        content.title = link.host ?? link.absoluteString
        content.subtitle = subtitle
        content.body = link.absoluteString
        content.sound = .default
        content.userInfo = ["link": link.absoluteString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func remove(_ id: UUID) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id.uuidString])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let raw = info["link"] as? String, let link = URL(string: raw) {
            await MainActor.run { onOpenLink?(link) }
            return
        }
        guard let raw = info["inbox"] as? String, let id = UUID(uuidString: raw) else { return }
        await MainActor.run { onOpen?(id) }
    }
}

/// The history of one device: what it sent to this iPhone.
struct InboxView: View {
    @ObservedObject var store: InboxStore
    var peer: UUID
    var act: (InboxItem) -> Void

    private var items: [InboxItem] { store.items(from: peer) }

    var body: some View {
        List {
            if items.isEmpty {
                Section {
                    Label("Nothing from this device yet.", systemImage: "tray")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("A computer can send a notification, a number to call, or a message to write. A call or a message waits here for your tap: iOS lets no app call or send by itself. Links are under Share › Links.")
                }
            } else {
                Section {
                    ForEach(items) { item in
                        Button {
                            act(item)
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                TileIcon(symbol: item.symbol, color: item.done ? .gray : item.color)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .fontWeight(.medium)
                                        .foregroundStyle(.primary)
                                    if !item.detail.isEmpty {
                                        Text(item.detail)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                    }
                                    Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer(minLength: 0)
                                if let action = actionTitle(item) {
                                    Text(action)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { store.remove(item.id) }
                        }
                    }
                } footer: {
                    Text("Tap a call or a message to open it. Swipe left to delete.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") { store.clear(from: peer) }
                }
            }
        }
        .onAppear { store.seen(from: peer) }
        .onChange(of: items.count) { _, _ in store.seen(from: peer) }
    }

    private func actionTitle(_ item: InboxItem) -> String? {
        switch item.kind {
        case .call: return String(localized: "Call")
        case .message: return String(localized: "Write")
        case .text: return String(localized: "Copy")
        case .notification: return nil
        }
    }
}
