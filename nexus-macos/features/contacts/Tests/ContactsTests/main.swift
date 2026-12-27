import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusContacts

let anna = ContactItem(id: "1", name: "Anna de Vries", org: "Nexus", phones: [Labelled(label: "mobile", value: "+31 6 1234 5678")], emails: [])
let bob = ContactItem(id: "2", name: "Bob", org: nil, phones: [], emails: [Labelled(label: "work", value: "bob@example.com")])
check(ContactSearch.filter([anna, bob], "anna") == [anna], "a name finds its contact")
check(ContactSearch.filter([anna, bob], "612345") == [anna], "digits find a number written with spaces")
check(ContactSearch.filter([anna, bob], "example") == [bob], "an email finds its contact")
check(ContactSearch.filter([anna, bob], "") == [anna, bob], "no query shows everyone")
check(ContactSearch.name(forPhone: "+31 6 1234 5678", in: [anna, bob]) == "Anna de Vries", "an exact number finds the contact name")
check(ContactSearch.name(forPhone: "612 345 678", in: [anna, bob]) == "Anna de Vries", "a local number without country code finds the contact name")
check(ContactSearch.samePhone("+7 960 523-91-91", "89605239191"), "a country code written as 8 matches +7")
check(!ContactSearch.samePhone("123456", "623456"), "short numbers are not matched by suffix")
check(ContactSearch.name(forPhone: "+31 6 0000 0000", in: [anna, bob]) == nil, "an unknown number has no contact name")
let many = (0..<500).map { ContactItem(id: "\($0)", name: String(repeating: "n", count: 200), org: nil, phones: [], emails: []) }
let pages = FeaturePaging.pages(many)
check(pages.allSatisfy { (FeatureWire.encode(ContactItems(requestId: "r", total: 500, offset: 0, items: $0))?.utf8.count ?? 0) < 64 * 1024 }, "every page fits one frame")
check(pages.reduce(0) { $0 + $1.count } == 500, "paging keeps every contact")
print("contacts tests passed")
