import Foundation
import NexusCore
import SwiftUI

public enum MessageDraft {
    /// Recipients from a comma or semicolon separated field: phone numbers and email addresses.
    public static func recipients(_ field: String) -> [String] {
        field.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .compactMap { item in
                if item.contains("@") { return item.count <= 128 ? item : nil }
                return CallDial.clean(item)
            }
    }

    /// The recipients and text from an sms: link, as other apps pass it.
    public static func parse(sms url: URL) -> MessageCompose? {
        guard url.scheme?.lowercased() == "sms" else { return nil }
        let raw = url.absoluteString.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = raw.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let people = recipients(String(parts.first ?? "").removingPercentEncoding ?? "")
        var body = ""
        if parts.count > 1, let query = URLComponents(string: "x:?" + parts[1])?.queryItems {
            body = query.first { $0.name == "body" }?.value ?? ""
        }
        guard !people.isEmpty || !body.isEmpty else { return nil }
        return MessageCompose(recipients: people, body: body)
    }
}

@MainActor
public final class MessagesModel: ObservableObject {
    @Published public var to = ""
    @Published public var body = ""
    @Published public var status: String?

    public init() {}

    public func fill(_ compose: MessageCompose) {
        to = compose.recipients.joined(separator: ", ")
        body = compose.body
    }
}

/// Writes a message that opens ready to send in the phone's Messages app. The person taps Send there.
public struct MessagesSection: View {
    var phone: FeaturePeer?
    @ObservedObject var model: MessagesModel
    var compose: (MessageCompose, FeaturePeer) -> Void

    public init(phone: FeaturePeer?, model: MessagesModel, compose: @escaping (MessageCompose, FeaturePeer) -> Void) {
        self.phone = phone
        self.model = model
        self.compose = compose
    }

    public var body: some View {
        Section {
            TextField("To", text: $model.to, prompt: Text("Number or email, comma between several"))
            TextField("Message", text: $model.body, axis: .vertical)
                .lineLimit(2...6)
            HStack {
                if let status = model.status {
                    Text(status).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Write on Phone", systemImage: "message.fill") {
                    guard let phone else { return }
                    let message = MessageCompose(recipients: MessageDraft.recipients(model.to), body: model.body)
                    compose(message, phone)
                    model.status = String(localized: "\(phone.name) opens the message. Tap Send on the phone.")
                    model.body = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(phone == nil || (MessageDraft.recipients(model.to).isEmpty && model.body.isEmpty))
            }
        } header: {
            Text("Message from the phone")
        } footer: {
            Text("The phone opens the message ready to send and you tap Send: Nexus sends no SMS by itself, and on an iPhone no app can read SMS and iMessage.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
