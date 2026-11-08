import Foundation
import NexusCore
import SwiftUI
import UserNotifications

/// A notification that came from another device.
public struct ReceivedNotification: Identifiable, Equatable {
    public var id: String
    public var peerName: String
    public var app: String
    public var title: String
    public var body: String
    public var date: Date
}

@MainActor
public final class NotificationsModel: ObservableObject {
    @Published public private(set) var received: [ReceivedNotification] = []
    @Published public var showBanners: Bool {
        didSet { UserDefaults.standard.set(showBanners, forKey: "Nexus.notificationBanners") }
    }
    @Published public var status: String?

    public init() {
        showBanners = UserDefaults.standard.object(forKey: "Nexus.notificationBanners") as? Bool ?? true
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
        guard showBanners, let center else { return }
        let content = UNMutableNotificationContent()
        content.title = item.title
        content.subtitle = item.app.isEmpty ? name : "\(item.app) · \(name)"
        content.body = item.body
        content.sound = .default
        center.add(UNNotificationRequest(identifier: "nexus.remote.\(item.id)", content: content, trigger: nil))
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
                Text("Notifications that a phone shares show here and as a banner. An Android phone can share the notifications of its apps. An iPhone shares none: iOS gives no app the notifications of other apps.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                if model.received.isEmpty {
                    Text("No notifications yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.received) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).fontWeight(.medium)
                        if !item.body.isEmpty {
                            Text(item.body)
                        }
                        Text("\(item.app.isEmpty ? "" : item.app + " · ")\(item.peerName) · \(item.date.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
