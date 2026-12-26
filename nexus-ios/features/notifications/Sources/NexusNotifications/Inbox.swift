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
    var replyable = false

    var isNotification: Bool {
        if case .notification = kind { return true }
        return false
    }

    var code: String? {
        guard case .notification(_, let title, let body) = kind else { return nil }
        return OneTimeCode.find(in: title + " " + body)
    }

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
    @Published var bluetoothConnected = false
    @Published var showBanners = UserDefaults.standard.object(forKey: "Nexus.notificationBanners") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showBanners, forKey: "Nexus.notificationBanners") }
    }
    @Published var copyCodes = UserDefaults.standard.object(forKey: "Nexus.copyCodes") as? Bool ?? true {
        didSet { UserDefaults.standard.set(copyCodes, forKey: "Nexus.copyCodes") }
    }

    /// How many items nobody looked at yet. The Devices tab shows it.
    var unread: Int { items.filter(\.unread).count }
    var unreadFromComputers: Int { items.filter { !$0.isNotification && $0.unread }.count }

    func items(from peer: UUID) -> [InboxItem] {
        items.filter { $0.peerId == peer }
    }

    func unread(from peer: UUID) -> Int {
        items.filter { $0.peerId == peer && $0.unread }.count
    }

    func add(_ item: InboxItem) {
        if let remote = item.remoteId {
            items.removeAll { $0.remoteId == remote && $0.peerId == item.peerId }
        }
        items.insert(item, at: 0)
        if items.count > 100 { items.removeLast(items.count - 100) }
    }

    /// Android may reuse an id for successive chat messages. Keep distinct received texts and only
    /// offer the reply action for the latest one. An identical repeat must not overwrite the clipboard again.
    @discardableResult
    func addNotification(_ item: InboxItem) -> Bool {
        guard let remote = item.remoteId else { return false }
        if let index = items.firstIndex(where: { $0.remoteId == remote && $0.peerId == item.peerId && $0.kind == item.kind }) {
            let newest = items.firstIndex { $0.remoteId == remote && $0.peerId == item.peerId }
            if index == newest { items[index].replyable = item.replyable }
            return false
        }
        for index in items.indices where items[index].remoteId == remote && items[index].peerId == item.peerId {
            items[index].replyable = false
        }
        items.insert(item, at: 0)
        if items.count > 100 { items.removeLast(items.count - 100) }
        return true
    }

    func dismissNotification(remoteId: String, from peer: UUID) {
        for index in items.indices where items[index].remoteId == remoteId && items[index].peerId == peer {
            items[index].replyable = false
            LocalAlerts.shared.remove(items[index].id)
        }
    }

    func dismiss(remoteId: String, from peer: UUID? = nil) {
        items.removeAll { $0.remoteId == remoteId && (peer == nil || $0.peerId == peer) }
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

    /// The bell opened: everything is looked at.
    func seenAll() {
        guard items.contains(where: \.unread) else { return }
        for index in items.indices { items[index].unread = false }
    }

    func seenFromComputers() {
        for index in items.indices where !items[index].isNotification && items[index].unread {
            items[index].unread = false
        }
    }

    func clearFromComputers() {
        items.removeAll { !$0.isNotification }
    }

    func seenNotifications() {
        for index in items.indices where items[index].isNotification && items[index].unread {
            items[index].unread = false
        }
    }

    func clearNotifications() {
        items.removeAll(where: \.isNotification)
    }

    func clearAll() {
        items.removeAll()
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
    private var deferredFocus: (UInt64, Bool)?
    var onFocus: ((UInt64, Bool) -> Void)? {
        didSet {
            if let onFocus, let (since, on) = deferredFocus {
                deferredFocus = nil
                onFocus(since, on)
            }
        }
    }

    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    func focusRequest(_ state: QuietState?) {
        let center = UNUserNotificationCenter.current()
        let key = "nexus.focus"
        center.removePendingNotificationRequests(withIdentifiers: [key])
        center.removeDeliveredNotifications(withIdentifiers: [key])
        guard let state else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Focus")
        content.body = state.on ? String(localized: "Tap to turn on Do Not Disturb in Shortcuts.") : String(localized: "Tap to turn off Do Not Disturb in Shortcuts.")
        content.userInfo = ["focusSince": String(state.since), "focusOn": state.on]
        center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
    }

    func prepare() {
        let center = UNUserNotificationCenter.current()
        let copy = UNNotificationAction(identifier: "nexus.copyCode", title: String(localized: "Copy Code"), options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: "nexus.code", actions: [copy], intentIdentifiers: [])])
        requestPermission()
    }

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(_ item: InboxItem, subtitle: String, code: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = item.title
        content.subtitle = subtitle
        content.body = item.detail
        content.sound = .default
        content.userInfo = ["inbox": item.id.uuidString]
        if let code {
            content.title = String(localized: "Code \(code)")
            content.categoryIdentifier = "nexus.code"
            content.userInfo["code"] = code
        }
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

    // The async delegate's generated completion can run on a cooperative worker.
    // UIKit updates the scene snapshot synchronously from this completion on iOS 27.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        finishResponse(completionHandler) { [weak self] in
            self?.open(response.notification.request.content.userInfo, action: response.actionIdentifier)
        }
    }

    func finishResponse(_ completion: @escaping @Sendable () -> Void, then action: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            completion()
            // Let UIKit finish the notification transition before opening another app.
            DispatchQueue.main.async { action() }
        }
    }

    @MainActor
    private func open(_ info: [AnyHashable: Any], action: String) {
        guard action != UNNotificationDismissActionIdentifier else { return }
        if let raw = info["focusSince"] as? String, let since = UInt64(raw), let on = info["focusOn"] as? Bool {
            if let onFocus { onFocus(since, on) }
            else { deferredFocus = (since, on) }
            return
        }
        if action == "nexus.copyCode", let code = info["code"] as? String {
            PasteboardAccess.copyCode(code)
            return
        }
        if let raw = info["link"] as? String, let link = URL(string: raw) {
            onOpenLink?(link)
            return
        }
        guard let raw = info["inbox"] as? String, let id = UUID(uuidString: raw) else { return }
        onOpen?(id)
    }
}

/// What computers sent to this iPhone, from the bell at the top of every tab.
struct InboxView: View {
    @ObservedObject var store: InboxStore
    var act: (InboxItem) -> Void
    var reply: ((InboxItem, String) -> Bool)? = nil
    var notificationsOnly = false
    var computersOnly = false
    var hasNotificationPhones = false
    var isVisible = true
    @State private var replying: InboxItem?
    @State private var replyText = ""
    @State private var replyFailed = false

    private var items: [InboxItem] {
        if notificationsOnly { return store.items.filter(\.isNotification) }
        if computersOnly { return store.items.filter { !$0.isNotification } }
        return store.items
    }

    var body: some View {
        List {
            if notificationsOnly {
                Section {
                    Toggle("Show notifications from other devices", isOn: $store.showBanners)
                        .onChange(of: store.showBanners) { _, on in if on { LocalAlerts.shared.requestPermission() } }
                    LabeledContent("Bluetooth notifications") {
                        Text(store.bluetoothConnected ? LocalizedStringKey("Connected") :
                             hasNotificationPhones ? LocalizedStringKey("Not connected") :
                             LocalizedStringKey("No Android phones available"))
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(store.bluetoothConnected ? Color.green : Color.secondary)
                    }
                    Toggle(isOn: $store.copyCodes) {
                        Text("Copy codes at once")
                        Text("Codes expire from the clipboard after two minutes.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Notifications from an Android phone show here and as a banner.")
                }
            }
            if items.isEmpty {
                Section {
                    Label("No notifications yet.", systemImage: "tray")
                        .foregroundStyle(.secondary)
                } header: {
                    if notificationsOnly { Text("Received") }
                }
            } else {
                Section {
                    ForEach(items) { item in
                        if notificationsOnly {
                            notificationRow(item)
                                .swipeActions { Button("Delete", role: .destructive) { store.remove(item.id) } }
                        } else {
                            Button {
                                if item.replyable, reply != nil {
                                    replyText = ""
                                    replying = item
                                } else {
                                    act(item)
                                }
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
                                        Text(verbatim: item.peerName + " · " + item.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Spacer(minLength: 0)
                                    if item.replyable, reply != nil {
                                        Text("Reply")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.tint)
                                    } else if let action = actionTitle(item) {
                                        Text(action)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                            .swipeActions {
                                Button("Delete", role: .destructive) { store.remove(item.id) }
                                if item.replyable, reply != nil {
                                    Button("Reply") {
                                        replyText = ""
                                        replying = item
                                    }
                                    .tint(.accentColor)
                                }
                            }
                            .contextMenu {
                                if item.replyable, reply != nil {
                                    Button("Reply", systemImage: "arrowshape.turn.up.left") {
                                        replyText = ""
                                        replying = item
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    if notificationsOnly { Text("Received") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") {
                        if notificationsOnly { store.clearNotifications() }
                        else if computersOnly { store.clearFromComputers() }
                        else { store.clearAll() }
                    }
                }
            }
        }
        .alert("Reply", isPresented: Binding(get: { replying != nil }, set: { if !$0 { replying = nil } }), presenting: replying) { item in
            TextField("Message", text: $replyText)
            Button("Send") {
                if reply?(item, replyText) != true { replyFailed = true }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("The phone is not on this network.", isPresented: $replyFailed) {
            Button("Done", role: .cancel) {}
        }
        .onAppear { markSeen() }
        .onChange(of: isVisible) { _, _ in markSeen() }
        .onChange(of: items.count) { _, _ in markSeen() }
    }

    private func notificationRow(_ item: InboxItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            TileIcon(symbol: item.symbol, color: item.color)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).fontWeight(.medium)
                if !item.detail.isEmpty { Text(item.detail).font(.subheadline) }
                Text(verbatim: item.peerName + " · " + item.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 8) {
                if let code = item.code {
                    Button("Copy \(code)") { PasteboardAccess.copyCode(code) }
                }
                if item.replyable, reply != nil {
                    Button("Reply") {
                        replyText = ""
                        replying = item
                    }
                }
            }
            .buttonStyle(.borderless)
        }
    }

    private func markSeen() {
        guard isVisible else { return }
        if notificationsOnly { store.seenNotifications() }
        else if computersOnly { store.seenFromComputers() }
        else { store.seenAll() }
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
