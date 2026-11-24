import Foundation
import NexusCore
import SwiftUI

/// A number this Mac asked a phone to call.
public struct DialRecord: Identifiable, Equatable {
    public var id = UUID()
    public var number: String
    public var name: String?
    public var phone: String
    public var date = Date()
}

@MainActor
public final class CallsModel: ObservableObject {
    @Published public private(set) var recent: [DialRecord] = []
    @Published public var status: String?

    public init() {}

    public func dialed(_ dial: CallDial, on phone: String) {
        recent.insert(DialRecord(number: dial.number, name: dial.name, phone: phone), at: 0)
        if recent.count > 30 { recent.removeLast(recent.count - 30) }
        status = String(localized: "\(phone) shows the call. Tap Call on the phone.")
    }
}

/// The dial field and recent numbers. The phone shows its own Call prompt, so nothing is dialled without a tap there.
public struct CallsSection: View {
    var phones: [FeaturePeer]
    @ObservedObject var model: CallsModel
    @Binding var phone: UUID?
    var dial: (CallDial, FeaturePeer) -> Void
    @State private var number = ""

    public init(phones: [FeaturePeer], model: CallsModel, phone: Binding<UUID?>, dial: @escaping (CallDial, FeaturePeer) -> Void) {
        self.phones = phones
        self.model = model
        _phone = phone
        self.dial = dial
    }

    private var chosen: FeaturePeer? { phones.first { $0.id == phone } ?? phones.first }

    public var body: some View {
        Section {
            if phones.isEmpty {
                Label("No trusted phone is nearby.", systemImage: "iphone.slash")
                    .foregroundStyle(.secondary)
            } else {
                if phones.count > 1 {
                    Picker("Phone", selection: Binding(get: { chosen?.id }, set: { phone = $0 })) {
                        ForEach(phones) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                HStack {
                    TextField("Phone number", text: $number)
                        .onSubmit(call)
                    Button("Call", systemImage: "phone.fill", action: call)
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .disabled(CallDial.clean(number) == nil)
                }
                if let status = model.status {
                    Text(status)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.recent) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.name ?? item.number)
                            Text("\(item.name == nil ? "" : item.number + " · ")\(item.phone) · \(item.date.formatted(date: .omitted, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Call Again") {
                            guard let peer = chosen else { return }
                            dial(CallDial(number: item.number, name: item.name), peer)
                        }
                    }
                }
            }
        } header: {
            Text("Call from the phone")
        } footer: {
            Text("The phone shows its own Call prompt or dialer and you tap Call there: Nexus places no call by itself, and iOS lets no app do it. Phone numbers clicked in other apps can open Nexus too: make Nexus the app for tel: links.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func call() {
        guard let peer = chosen, let clean = CallDial.clean(number) else { return }
        dial(CallDial(number: clean), peer)
        number = ""
    }
}
