import AppKit
import Foundation
import NexusCore
import SwiftUI
@preconcurrency import UserNotifications

/// A notification that came from another device.
public struct ReceivedNotification: Identifiable, Equatable {
    public var id: String
    public var peerName: String
    public var app: String
    public var title: String
    public var body: String
    public var date: Date
    /// The device it came from, to send a reply back.
    public var peerId: UUID?
    /// The phone's app takes a typed answer to it.
    public var canReply = false
    /// This entry in the list. A chat posts each new message under the same `id`, and each stays in the list.
    public var entry = UUID()

    /// The one-time code in the text, when the message carries one.
    public var code: String? { OneTimeCode.find(in: body) }
}

/// Shows the banner while Nexus is in front too, copies the code when its button is pressed, and sends
/// what is typed into Reply back to the phone.
private final class BannerDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let codeCategory = "nexus.code"
    static let replyCategory = "nexus.reply"
    static let codeReplyCategory = "nexus.code.reply"
    static let copyAction = "nexus.code.copy"
    static let replyAction = "nexus.reply.send"
    weak var model: NotificationsModel?

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.identifier.hasPrefix("nexus.remote.") ? [.banner, .list, .sound] : [])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if response.actionIdentifier == Self.replyAction, let typed = response as? UNTextInputNotificationResponse {
            let text = typed.userText
            if let id = info["id"] as? String, let peer = (info["peer"] as? String).flatMap(UUID.init(uuidString:)) {
                Task { @MainActor [weak model] in model?.reply(id: id, peer: peer, text: text) }
            }
        } else if let code = info["code"] as? String, response.actionIdentifier != UNNotificationDismissActionIdentifier {
            Task { @MainActor in NotificationsModel.copy(code) }
        }
        completionHandler()
    }
}

@MainActor
public final class NotificationsModel: ObservableObject {
    @Published public private(set) var received: [ReceivedNotification] = []
    @Published public var showBanners: Bool {
        didSet { UserDefaults.standard.set(showBanners, forKey: "Nexus.notificationBanners") }
    }
    /// A one-time code goes to the pasteboard as soon as its notification comes.
    @Published public var copyCodes: Bool {
        didSet { UserDefaults.standard.set(copyCodes, forKey: "Nexus.copyCodes") }
    }
    @Published public var status: String?
    /// Sends a feature message to a device. The app sets it.
    public var send: ((String, UUID) -> Void)?
    private let bannerDelegate = BannerDelegate()

    public init() {
        showBanners = UserDefaults.standard.object(forKey: "Nexus.notificationBanners") as? Bool ?? true
        copyCodes = UserDefaults.standard.object(forKey: "Nexus.copyCodes") as? Bool ?? true
        bannerDelegate.model = self
        guard let center else { return }
        center.delegate = bannerDelegate
        let copy = UNNotificationAction(identifier: BannerDelegate.copyAction, title: String(localized: "Copy Code"))
        let reply = UNTextInputNotificationAction(
            identifier: BannerDelegate.replyAction,
            title: String(localized: "Reply"),
            options: [],
            textInputButtonTitle: String(localized: "Send"),
            textInputPlaceholder: String(localized: "Message")
        )
        center.setNotificationCategories([
            UNNotificationCategory(identifier: BannerDelegate.codeCategory, actions: [copy], intentIdentifiers: []),
            UNNotificationCategory(identifier: BannerDelegate.replyCategory, actions: [reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: BannerDelegate.codeReplyCategory, actions: [copy, reply], intentIdentifiers: []),
        ])
    }

    /// Sends the text as an answer to the phone's notification. The phone hands it to the app.
    public func reply(id: String, peer: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let json = FeatureWire.encode(NotificationReply(id: id, text: trimmed)) else { return }
        send?(json, peer)
        let sent = String(localized: "Reply sent.")
        status = sent
        // The line only confirms the send, so it goes away by itself.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self?.status == sent { self?.status = nil }
        }
    }

    public func reply(to item: ReceivedNotification, text: String) {
        guard let peer = item.peerId else { return }
        reply(id: item.id, peer: peer, text: text)
    }

    /// A code the person copied: it stays on the pasteboard, kept out of the history and clipboard sync.
    public static func copy(_ code: String) {
        CodePasteboard.shared.copy(code, putBackLater: false)
    }

    /// The system center exists only inside an app bundle. A bare `swift run` has none.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    public func askPermission() {
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// A local banner from Nexus itself, such as an incoming call or text message.
    public func showLocalBanner(title: String, body: String, id: String) {
        guard showBanners, !title.isEmpty, let center else { return }
        center.removeDeliveredNotifications(withIdentifiers: [id])
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { center.add(request) }
        }
    }

    public func removeLocalBanner(id: String) {
        center?.removeDeliveredNotifications(withIdentifiers: [id])
    }

    public func receive(_ json: String, from name: String, id peer: UUID? = nil) {
        guard let envelope = FeatureWire.envelope(json) else { return }
        if envelope.kind == "error", let error = FeatureWire.decode(FeatureError.self, json) {
            // The phone could not pass a reply on; its reason is English and is shown translated.
            status = String(localized: String.LocalizationValue(error.reason))
            return
        }
        if envelope.kind == "dismiss", let dismiss = FeatureWire.decode(NotificationDismiss.self, json) {
            // The list keeps it until Clear; it can no longer be answered, and its banner goes.
            for index in received.indices where received[index].id == dismiss.id && received[index].peerId == peer {
                received[index].canReply = false
            }
            center?.removeDeliveredNotifications(withIdentifiers: ["nexus.remote.\(dismiss.id)"])
            return
        }
        guard let post = FeatureWire.decode(NotificationPost.self, json) else { return }
        let item = ReceivedNotification(
            id: post.id,
            peerName: name,
            app: post.app,
            title: post.title,
            body: post.body,
            date: Date(timeIntervalSince1970: TimeInterval(post.time)),
            peerId: peer,
            canReply: post.reply == true && peer != nil
        )
        // A chat posts each new message under the same id: each stays in the list, and only the newest can be
        // answered. The same text posted again only updates its entry, without a second banner.
        let repeated = received.firstIndex { $0.id == item.id && $0.peerId == item.peerId && $0.title == item.title && $0.body == item.body }
        if let repeated {
            var updated = item
            updated.entry = received[repeated].entry
            received.remove(at: repeated)
            received.insert(updated, at: 0)
        } else {
            received.insert(item, at: 0)
        }
        for index in received.indices.dropFirst() where received[index].id == item.id && received[index].peerId == item.peerId {
            received[index].canReply = false
        }
        if received.count > 100 { received.removeLast(received.count - 100) }
        if repeated != nil { return }
        // The code is ready to paste before the banner is read.
        let code = item.code
        if let code, copyCodes { CodePasteboard.shared.copy(code, putBackLater: true) }
        guard showBanners, let center else { return }
        let content = UNMutableNotificationContent()
        content.title = code.map { String(localized: "Code \($0)") } ?? item.title
        let source = item.app.isEmpty ? name : "\(item.app) · \(name)"
        content.subtitle = code == nil ? source : "\(item.title) · \(source)"
        content.body = item.body
        content.sound = .default
        var info: [String: String] = ["id": item.id]
        if let peer = item.peerId { info["peer"] = peer.uuidString }
        if let code { info["code"] = code }
        content.userInfo = info
        switch (code != nil, item.canReply) {
        case (true, true): content.categoryIdentifier = BannerDelegate.codeReplyCategory
        case (true, false): content.categoryIdentifier = BannerDelegate.codeCategory
        case (false, true): content.categoryIdentifier = BannerDelegate.replyCategory
        case (false, false): break
        }
        let request = UNNotificationRequest(identifier: "nexus.remote.\(item.id)", content: content, trigger: nil)
        // The first notification can arrive before the Notifications page was ever opened, so permission is asked here too.
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { center.add(request) }
        }
    }

    public func clear() {
        received.removeAll()
        center?.removeAllDeliveredNotifications()
    }
}

public struct NotificationsScreen<Top: View>: View {
    @ObservedObject var model: NotificationsModel
    private let top: Top
    @State private var replying: UUID?
    @State private var draft = ""

    public init(model: NotificationsModel, @ViewBuilder top: () -> Top) {
        self.model = model
        self.top = top()
    }

    public var body: some View {
        Form {
            top
            Section {
                Toggle("Show notifications from other devices", isOn: $model.showBanners)
                    .onChange(of: model.showBanners) { _, on in if on { model.askPermission() } }
                Toggle(isOn: $model.copyCodes) {
                    Text("Copy codes at once")
                    Text("Two minutes later the clipboard goes back.")
                }
            } footer: {
                Text("Notifications from an Android phone show here and as a banner.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                if model.received.isEmpty {
                    Text("No notifications yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.received, id: \.entry) { item in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).fontWeight(.medium)
                            if !item.body.isEmpty {
                                Text(item.body)
                            }
                            Text("\(item.app.isEmpty ? "" : item.app + " · ")\(item.peerName) · \(item.date.formatted(date: .omitted, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let code = item.code {
                            Button("Copy \(code)") { NotificationsModel.copy(code) }
                        }
                        if item.canReply, replying != item.entry {
                            Button("Reply") {
                                replying = item.entry
                                draft = ""
                            }
                        }
                    }
                    if replying == item.entry {
                        HStack {
                            TextField("Message", text: $draft)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { sendReply(item) }
                            Button("Send") { sendReply(item) }
                                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Cancel") { replying = nil }
                        }
                    }
                }
                if let status = model.status {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("Received")
                    Spacer()
                    if !model.received.isEmpty {
                        Button("Clear", action: model.clear)
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if model.showBanners { model.askPermission() } }
    }

    private func sendReply(_ item: ReceivedNotification) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.reply(to: item, text: text)
        replying = nil
        draft = ""
    }
}

public extension NotificationsScreen where Top == EmptyView {
    init(model: NotificationsModel) {
        self.init(model: model) { EmptyView() }
    }
}
