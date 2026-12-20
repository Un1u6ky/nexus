import Foundation
import UIKit
import SwiftUI

/// A call a computer asked this iPhone to place. iOS shows its own Call prompt for a tel: link, so the
/// person always taps Call: no app can place a call by itself.
enum PhoneDial {
    static func url(for number: String) -> URL? {
        guard let clean = CallDial.clean(number) else { return nil }
        let digits = clean.filter { $0.isNumber || "+*#,;".contains($0) }
        guard !digits.isEmpty else { return nil }
        let escaped = digits.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "+,;"))) ?? digits
        return URL(string: "tel:" + escaped)
    }

    @MainActor
    static func call(_ number: String) -> Bool {
        guard let url = url(for: number), UIApplication.shared.canOpenURL(url) else { return false }
        UIApplication.shared.open(url)
        return true
    }
}

struct TabletDialRecord: Identifiable {
    let id = UUID()
    var dial: CallDial
    var phone: String
    var date = Date()
}

@MainActor
final class TabletCallsHistory: ObservableObject {
    @Published private(set) var recent: [TabletDialRecord] = []

    func record(_ dial: CallDial, on phone: String) {
        recent.insert(TabletDialRecord(dial: dial, phone: phone), at: 0)
        if recent.count > 30 { recent.removeLast(recent.count - 30) }
    }
}

/// Asks a trusted phone to place calls or show its message composer. The phone confirms each action.
struct TabletCallsView: View {
    var phones: [FeaturePeer]
    @Binding var selection: UUID?
    var callPeers: Set<UUID>
    var messagePeers: Set<UUID>
    @ObservedObject var history: TabletCallsHistory
    var call: (UUID, CallDial) -> Bool
    var message: (UUID, MessageCompose) -> Bool
    @State private var number = ""
    @State private var recipients = ""
    @State private var bodyText = ""
    @State private var status: String?

    private var peer: FeaturePeer? {
        phones.first { $0.id == selection } ?? phones.first
    }

    var body: some View {
        List {
            if phones.isEmpty {
                Label("No trusted phones online", systemImage: "iphone.slash")
                    .foregroundStyle(.secondary)
            } else {
                Section("Phone") {
                    Picker("Phone", selection: Binding(get: { peer?.id }, set: { selection = $0; status = nil })) {
                        ForEach(phones) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                Section {
                    TextField("Phone number", text: $number)
                        .keyboardType(.phonePad)
                    Button("Call", systemImage: "phone.fill") {
                        guard let peer, let clean = CallDial.clean(number) else { return }
                        makeCall(CallDial(number: clean), to: peer.id)
                    }
                    .disabled((peer.map { !callPeers.contains($0.id) } ?? true) || CallDial.clean(number) == nil)
                    ForEach(history.recent) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.dial.name ?? item.dial.number)
                                Text(item.phone + " · " + item.date.formatted(date: .omitted, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Call Again") {
                                if let peer { makeCall(item.dial, to: peer.id) }
                            }
                            .buttonStyle(.borderless)
                            .disabled(peer.map { !callPeers.contains($0.id) } ?? true)
                        }
                    }
                } header: {
                    Text("Call from the phone")
                } footer: {
                    Text("The call starts once you tap Call on the phone.")
                }
                Section {
                    TextField("To", text: $recipients, prompt: Text("Number or email, comma between several"))
                    TextField("Message", text: $bodyText, axis: .vertical)
                        .lineLimit(3...8)
                    Button("Write on Phone", systemImage: "message.fill") {
                        guard let peer else { return }
                        let draft = MessageCompose(recipients: TabletMessageDraft.recipients(recipients), body: bodyText)
                        status = message(peer.id, draft) ? String(localized: "Message request sent to the phone.") : String(localized: "The phone is not available for this action.")
                    }
                    .disabled((peer.map { !messagePeers.contains($0.id) } ?? true)
                              || (TabletMessageDraft.recipients(recipients).isEmpty && bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                } header: {
                    Text("Message from the phone")
                } footer: {
                    Text("The message opens on the phone. Tap Send there.")
                }
                if let status { Section { Text(status).foregroundStyle(.secondary) } }
            }
        }
        .listStyle(.insetGrouped)
        .onChange(of: peer?.id) { _, _ in status = nil }
    }

    private func makeCall(_ dial: CallDial, to id: UUID) {
        status = call(id, dial) ? String(localized: "Call request sent to the phone.") : String(localized: "The phone is not available for this action.")
    }
}

enum TabletMessageDraft {
    static func recipients(_ field: String) -> [String] {
        field.split { $0 == "," || $0 == ";" || $0 == "\n" }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .compactMap { item in
                if item.contains("@") { return item.count <= 128 ? item : nil }
                return CallDial.clean(item)
            }
    }
}
