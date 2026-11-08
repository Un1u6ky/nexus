import Contacts
import Foundation

/// Answers a trusted computer that reads this iPhone's contacts, while Nexus is open and Contacts is
/// turned on under Settings › Share from this iPhone.
@MainActor
final class ContactSharing {
    private let store = CNContactStore()
    var reply: ((String, UUID) -> Void)?

    static var authorized: Bool {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if #available(iOS 18.0, *), status == .limited { return true }
        return status == .authorized
    }

    static func requestAccess() async -> Bool {
        (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    nonisolated static func label(_ raw: String?) -> String {
        guard let raw else { return "" }
        return CNLabeledValue<NSString>.localizedString(forLabel: raw)
    }

    nonisolated static func item(_ contact: CNContact) -> ContactItem {
        let name = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        return ContactItem(
            id: contact.identifier,
            name: name.isEmpty ? (contact.organizationName.isEmpty ? String(localized: "No name") : contact.organizationName) : name,
            org: contact.organizationName.isEmpty ? nil : contact.organizationName,
            phones: contact.phoneNumbers.map { Labelled(label: label($0.label), value: $0.value.stringValue) }.filter { !$0.value.isEmpty },
            emails: contact.emailAddresses.map { Labelled(label: label($0.label), value: $0.value as String) }.filter { !$0.value.isEmpty }
        )
    }

    func handle(_ json: String, from peer: UUID, enabled: Bool) {
        guard let request = FeatureWire.decode(ListRequest.self, json) else { return }
        guard enabled else { return fail("disabled", request.requestId, peer) }
        guard Self.authorized else { return fail("denied", request.requestId, peer) }
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        let fetch = CNContactFetchRequest(keysToFetch: keys)
        fetch.sortOrder = .userDefault
        let store = self.store
        Task.detached { [weak self] in
            var all: [ContactItem] = []
            try? store.enumerateContacts(with: fetch) { contact, _ in
                all.append(ContactSharing.item(contact))
            }
            await self?.send(all, for: request, to: peer)
        }
    }

    private func send(_ all: [ContactItem], for request: ListRequest, to peer: UUID) {
        let start = min(request.offset, all.count)
        let slice = Array(all[start..<min(start + request.limit, all.count)])
        var offset = start
        for page in FeaturePaging.pages(slice) {
            let answer = ContactItems(requestId: request.requestId, total: all.count, offset: offset, items: page)
            offset += page.count
            if let json = FeatureWire.encode(answer) { reply?(json, peer) }
        }
    }

    private func fail(_ reason: String, _ requestId: String, _ peer: UUID) {
        if let json = FeatureWire.encode(FeatureError(feature: FeatureName.contacts, requestId: requestId, reason: reason)) { reply?(json, peer) }
    }
}
