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

    /// The one-time code in the text, when the message carries one.
    public var code: String? { OneTimeCode.find(in: body) }
}

/// Shows the banner while Nexus is in front too, and copies the code when its button is pressed.
private final class BannerDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let codeCategory = "nexus.code"
    static let copyAction = "nexus.code.copy"

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.identifier.hasPrefix("nexus.remote.") ? [.banner, .list, .sound] : [])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if let code = response.notification.request.content.userInfo["code"] as? String {
            DispatchQueue.main.async { NotificationsModel.copy(code) }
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
    @Published public var status: String?
    private let bannerDelegate = BannerDelegate()

    public init() {
        showBanners = UserDefaults.standard.object(forKey: "Nexus.notificationBanners") as? Bool ?? true
        guard let center else { return }
        center.delegate = bannerDelegate
        let copy = UNNotificationAction(identifier: BannerDelegate.copyAction, title: String(localized: "Copy Code"))
        center.setNotificationCategories([
            UNNotificationCategory(identifier: BannerDelegate.codeCategory, actions: [copy], intentIdentifiers: []),
        ])
    }

    public nonisolated static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The system center exists only inside an app bundle. A bare `swift run` has none.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    public func askPermission() {
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    public func receive(_ json: String, from name: String) {
        guard let envelope = FeatureWire.envelope(json) else { return }
        if envelope.kind == "dismiss", let dismiss = FeatureWire.decode(NotificationDismiss.self, json) {
            received.removeAll { $0.id == dismiss.id }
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
            date: Date(timeIntervalSince1970: TimeInterval(post.time))
        )
        received.removeAll { $0.id == item.id }
        received.insert(item, at: 0)
        if received.count > 100 { received.removeLast(received.count - 100) }
        // The code is ready to paste before the banner is read.
        let code = item.code
        if let code { Self.copy(code) }
        guard showBanners, let center else { return }
        let content = UNMutableNotificationContent()
        content.title = code.map { String(localized: "Code \($0)") } ?? item.title
        let source = item.app.isEmpty ? name : "\(item.app) · \(name)"
        content.subtitle = code == nil ? source : "\(item.title) · \(source)"
        content.body = item.body
        content.sound = .default
        if let code {
            content.categoryIdentifier = BannerDelegate.codeCategory
            content.userInfo = ["code": code]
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

public struct NotificationsScreen: View {
    @ObservedObject var model: NotificationsModel

    public init(model: NotificationsModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section {
                Toggle("Show notifications from other devices", isOn: $model.showBanners)
                    .onChange(of: model.showBanners) { _, on in if on { model.askPermission() } }
            } footer: {
                Text("Notifications that a phone shares show here and as a banner. A code from a text message is copied at once, ready to paste. An Android phone can share the notifications of its apps. An iPhone shares none: iOS gives no app the notifications of other apps.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                if model.received.isEmpty {
                    Text("No notifications yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.received) { item in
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
                        if let code = item.code {
                            Spacer()
                            Button("Copy \(code)") { NotificationsModel.copy(code) }
                        }
                    }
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
}
