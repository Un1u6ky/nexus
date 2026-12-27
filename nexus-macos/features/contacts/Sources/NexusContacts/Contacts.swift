import Foundation
import NexusCore
import SwiftUI

public enum ContactSearch {
    /// Digits only, for matching a caller number written in any format.
    public static func digits(_ value: String) -> String {
        value.filter(\.isNumber)
    }

    /// Calls may arrive with a country code or without one. Compare the full digit string first, then the last
    /// seven or more digits so a local number still finds a contact stored with its country code.
    public static func samePhone(_ first: String, _ second: String) -> Bool {
        let a = digits(first), b = digits(second)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let count = min(a.count, b.count)
        if count >= 10 { return a.suffix(10) == b.suffix(10) }
        return count >= 7 && a.suffix(count) == b.suffix(count)
    }

    /// The contact name for a caller number, preferring an exact digit match.
    public static func name(forPhone phone: String, in items: [ContactItem]) -> String? {
        let target = digits(phone)
        guard !target.isEmpty else { return nil }
        let exact = items.first { item in item.phones.contains { digits($0.value) == target } }
        let item = exact ?? items.first { item in item.phones.contains { samePhone(phone, $0.value) } }
        guard let item else { return nil }
        let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        if let org = item.org?.trimmingCharacters(in: .whitespacesAndNewlines), !org.isEmpty { return org }
        return nil
    }

    /// Contacts whose name, company, number, or email contains every word of the query.
    public static func filter(_ items: [ContactItem], _ query: String) -> [ContactItem] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            let haystack = ([item.name, item.org ?? ""] + item.phones.map(\.value) + item.emails.map(\.value)).joined(separator: " ").lowercased()
            let digits = haystack.filter(\.isNumber)
            return words.allSatisfy { word in
                haystack.contains(word) || (word.allSatisfy(\.isNumber) && digits.contains(word))
            }
        }
    }
}

/// Reads the contacts of a trusted phone, page by page, and keeps a copy on disk for when the phone is away.
@MainActor
public final class ContactsBrowserModel: ObservableObject {
    @Published public var phone: UUID?
    @Published public private(set) var items: [ContactItem] = []
    @Published public private(set) var updated: Date?
    @Published public var status: String?
    @Published public private(set) var loading = false
    public var send: ((String, UUID) -> Void)?
    private var request: String?
    private var incoming: [ContactItem] = []
    private var cacheFile: URL?

    public init() {}

    public func setCache(_ directory: URL) {
        cacheFile = directory.appendingPathComponent("phone-contacts.json")
        if let cacheFile, let data = try? Data(contentsOf: cacheFile), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            phone = saved.phone
            items = saved.items
            updated = saved.updated
        }
    }

    public func load(from phone: UUID) {
        // Another phone's list must not stay on screen as if it were this one's.
        if self.phone != phone {
            items = []
            updated = nil
            status = nil
        }
        self.phone = phone
        incoming = []
        ask(offset: 0)
    }

    /// The contact's name for a caller number, if the phone has shared it.
    public func name(forPhone phone: String) -> String? {
        ContactSearch.name(forPhone: phone, in: items)
    }

    private func ask(offset: Int) {
        guard let phone else { return }
        let message = ListRequest(feature: FeatureName.contacts, offset: offset, limit: 200)
        request = message.requestId
        loading = true
        if let json = FeatureWire.encode(message) { send?(json, phone) }
        let id = message.requestId
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.request == id, self.loading else { return }
            self.loading = false
            self.status = String(localized: "The phone did not answer. Open Nexus on the phone and keep it on screen.")
        }
    }

    public func receive(_ json: String, from id: UUID) {
        guard id == phone, let envelope = FeatureWire.envelope(json) else { return }
        if envelope.kind == "error" {
            loading = false
            status = FeatureWire.decode(FeatureError.self, json).map { Self.explain($0.reason) }
            return
        }
        guard envelope.kind == "items", let page = FeatureWire.decode(ContactItems.self, json), page.requestId == request else { return }
        incoming.append(contentsOf: page.items)
        let next = page.offset + page.items.count
        if next < page.total && !page.items.isEmpty {
            ask(offset: next)
            return
        }
        loading = false
        items = incoming.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        updated = Date()
        status = items.isEmpty ? String(localized: "The phone has no contacts to show.") : nil
        save()
    }

    private func save() {
        guard let cacheFile, let phone else { return }
        if let data = try? JSONEncoder().encode(Saved(phone: phone, items: items, updated: updated ?? Date())) {
            try? data.write(to: cacheFile, options: [.atomic])
        }
    }

    nonisolated public static func explain(_ reason: String) -> String {
        switch reason {
        case "disabled": return String(localized: "Contacts are not shared on the phone. Turn on Contacts in Nexus on the phone, under Settings › Share from this phone.")
        case "denied": return String(localized: "The phone has no access to Contacts. Allow it on an iPhone in Settings › Nexus › Contacts, on Android in Settings › Apps › Nexus › Permissions.")
        default: return reason
        }
    }

    private struct Saved: Codable {
        var phone: UUID
        var items: [ContactItem]
        var updated: Date
    }
}

public struct ContactsScreen: View {
    var phones: [FeaturePeer]
    @ObservedObject var model: ContactsBrowserModel
    var call: ((String, String) -> Void)?
    var message: ((String) -> Void)?
    @State private var query = ""

    public init(phones: [FeaturePeer], model: ContactsBrowserModel, call: ((String, String) -> Void)?, message: ((String) -> Void)?) {
        self.phones = phones
        self.model = model
        self.call = call
        self.message = message
    }

    public var body: some View {
        page
            // The header stays at the top even when the page below it is empty.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .bottom) {
                if let status = model.status {
                    WaitingNote(text: status)
                }
            }
            .animation(.smooth, value: model.status)
    }

    private var page: some View {
        VStack(spacing: 0) {
            HStack {
                if phones.count > 1 {
                    Picker("Phone", selection: Binding(get: { model.phone ?? phones.first?.id }, set: { if let id = $0 { model.load(from: id) } })) {
                        ForEach(phones) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .frame(maxWidth: 260)
                    .disabled(phones.isEmpty)
                }
                Spacer()
                if model.loading { ProgressView().controlSize(.small) }
                if let updated = model.updated {
                    Text("\(model.items.count) contacts · \(updated.formatted(.relative(presentation: .named)))")
                        .foregroundStyle(.secondary)
                }
                Button("Refresh", systemImage: "arrow.clockwise") {
                    if let id = model.phone ?? phones.first?.id { model.load(from: id) }
                }
                .disabled(phones.isEmpty || model.loading)
            }
            .padding(12)
            List(ContactSearch.filter(model.items, query)) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).fontWeight(.medium)
                    if let org = item.org, !org.isEmpty {
                        Text(org).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(item.phones, id: \.self) { phone in
                        HStack {
                            Text(phone.label.isEmpty ? "phone" : phone.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 70, alignment: .leading)
                            Text(phone.value).textSelection(.enabled)
                            Spacer()
                            if let call {
                                Button("Call", systemImage: "phone.fill") { call(phone.value, item.name) }
                                    .labelStyle(.iconOnly)
                                    .help("Call from the phone")
                            }
                            if let message {
                                Button("Message", systemImage: "message.fill") { message(phone.value) }
                                    .labelStyle(.iconOnly)
                                    .help("Write a message on the phone")
                            }
                        }
                    }
                    ForEach(item.emails, id: \.self) { email in
                        HStack {
                            Text(email.label.isEmpty ? "email" : email.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 70, alignment: .leading)
                            Text(email.value).textSelection(.enabled)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .searchable(text: $query, prompt: String(localized: "Name, number, or email"))
            .overlay {
                if model.items.isEmpty && !model.loading {
                    ContentUnavailableView("No contacts yet", systemImage: "person.crop.rectangle.stack", description: Text("Open Nexus on a trusted iPhone or Android phone, turn on Contacts in its Settings, then press Refresh."))
                }
            }
        }
    }
}
