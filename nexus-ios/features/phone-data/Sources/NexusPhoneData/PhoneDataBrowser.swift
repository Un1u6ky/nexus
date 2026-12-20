import Combine
import SwiftUI
import UIKit

/// The desktop-side phone data browser. The source remains responsible for its permissions.
struct TabletPhoneDataView: View {
    private enum Kind: String, CaseIterable {
        case photos = "Photos"
        case contacts = "Contacts"
        case calendar = "Calendar"

        var feature: String {
            switch self {
            case .photos: FeatureName.photos
            case .contacts: FeatureName.contacts
            case .calendar: FeatureName.calendar
            }
        }
    }

    var phones: (String) -> [FeaturePeer]
    @Binding var selection: UUID?
    var replies: AnyPublisher<(peer: UUID, feature: String, json: String), Never>
    var send: (String, UUID) -> Bool

    @State private var kind = Kind.photos
    @State private var request: String?
    @State private var start = 0
    @State private var total = 0
    @State private var received: Set<String> = []
    @State private var loading = false
    @State private var status: String?
    @State private var photos: [PhotoItem] = []
    @State private var contacts: [ContactItem] = []
    @State private var events: [CalendarEvent] = []
    @State private var thumbs: [String: UIImage] = [:]
    @State private var thumbRequests: [String: String] = [:]
    @State private var selectedPhotos: Set<String> = []
    @State private var search = ""
    private let limit = 40

    private struct Source: Equatable {
        let peer: UUID?
        let kind: Kind
    }

    private var peers: [FeaturePeer] { phones(kind.feature) }
    private var peer: UUID? {
        if let selection { return peers.first { $0.id == selection }?.id }
        return peers.first?.id
    }

    private var source: Source { Source(peer: peer, kind: kind) }
    private var count: Int {
        switch kind {
        case .photos: photos.count
        case .contacts: contacts.count
        case .calendar: events.count
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Phone data", selection: $kind) {
                ForEach(Kind.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            List {
                Section("Phone") {
                    Picker("Phone", selection: Binding(get: { peer }, set: { selection = $0 })) {
                        if peer == nil { Text("Not connected").tag(nil as UUID?) }
                        ForEach(peers) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button("Refresh", systemImage: "arrow.clockwise") { reload() }
                        .disabled(peer == nil || loading)
                    if loading { ProgressView() }
                    if let status { Text(status).foregroundStyle(.secondary) }
                }
                if peer == nil {
                    Section { Text("No trusted phone is nearby.").foregroundStyle(.secondary) }
                } else {
                    switch kind {
                    case .photos: photoRows
                    case .contacts: contactRows
                    case .calendar: calendarRows
                    }
                    if kind != .calendar && count < total {
                        Button("Load more") { load(offset: count) }
                            .disabled(loading)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { reload() }
        }
        .task(id: source) { reload() }
        .task(id: request) {
            guard let id = request else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, request == id, loading else { return }
            request = nil
            loading = false
            status = String(localized: "The phone did not answer. Open Nexus on the phone and keep it on screen.")
        }
        .onReceive(replies) { receive($0) }
    }

    private var photoRows: some View {
        Section {
            if photos.isEmpty && !loading { Text("The phone has no photos to show.").foregroundStyle(.secondary) }
            if !photos.isEmpty {
                Button("Download", systemImage: "arrow.down.circle") { download() }
                    .disabled(selectedPhotos.isEmpty)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 180), spacing: 8)], spacing: 8) {
                    ForEach(photos) { photo in
                        Button {
                            if selectedPhotos.contains(photo.id) { selectedPhotos.remove(photo.id) }
                            else { selectedPhotos.insert(photo.id) }
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                RoundedRectangle(cornerRadius: 10).fill(.quaternary)
                                    .overlay {
                                        if let thumb = thumbs[photo.id] {
                                            Image(uiImage: thumb).resizable().scaledToFill()
                                        } else {
                                            Image(systemName: photo.kind == "video" ? "video" : "photo")
                                                .font(.title2).foregroundStyle(.secondary)
                                        }
                                    }
                                    .aspectRatio(1, contentMode: .fit)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                Image(systemName: selectedPhotos.contains(photo.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                    .foregroundStyle(.white)
                                    .shadow(radius: 2)
                                    .padding(6)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(photo.kind == "video" ? "Video" : "Photo"))
                        .accessibilityAddTraits(selectedPhotos.contains(photo.id) ? .isSelected : [])
                        .onAppear { askThumbnail(photo.id) }
                    }
                }
            }
        } header: { Text("Photos") }
    }

    private var contactRows: some View {
        Section("Contacts") {
            TextField("Search", text: $search)
            if contacts.isEmpty && !loading { Text("No contacts yet").foregroundStyle(.secondary) }
            ForEach(contacts.filter {
                search.isEmpty || ([ $0.name, $0.org ?? "" ] + $0.phones.map(\.value) + $0.emails.map(\.value))
                    .joined(separator: " ").localizedCaseInsensitiveContains(search)
            }) { contact in
                VStack(alignment: .leading, spacing: 6) {
                    Text(contact.name).font(.headline)
                    if let org = contact.org { Text(org).foregroundStyle(.secondary) }
                    ForEach(contact.phones, id: \.self) { phone in
                        HStack {
                            Text(phone.value).textSelection(.enabled)
                            Spacer()
                            if let number = CallDial.clean(phone.value) {
                                Button("Call", systemImage: "phone") {
                                    guard let peer, let json = FeatureWire.encode(CallDial(number: number, name: contact.name)) else { return }
                                    status = send(json, peer) ? String(localized: "Call request sent to the phone.") : String(localized: "The phone is not available for this action.")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    ForEach(contact.emails, id: \.self) { email in
                        Text(email.value).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var calendarRows: some View {
        Section("Calendar") {
            if events.isEmpty && !loading { Text("No events").foregroundStyle(.secondary) }
            ForEach(events.sorted { $0.start < $1.start }) { event in
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.title.isEmpty ? String(localized: "Untitled") : event.title).font(.headline)
                    Text(Date(timeIntervalSince1970: TimeInterval(event.start)).formatted(date: .abbreviated, time: event.allDay ? .omitted : .shortened))
                        .foregroundStyle(.secondary)
                    if event.allDay { Text("All day").font(.caption) }
                    if let location = event.location { Label(location, systemImage: "mappin") }
                    if let calendar = event.calendar { Text(calendar).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func reload() {
        request = nil
        loading = false
        total = 0
        photos = []
        contacts = []
        events = []
        thumbs = [:]
        thumbRequests = [:]
        selectedPhotos = []
        status = nil
        load(offset: 0)
    }

    private func load(offset: Int) {
        guard let peer else { return }
        let id = FeatureWire.requestId()
        let json: String?
        if kind == .calendar {
            json = FeatureWire.encode(CalendarRequest(requestId: id, from: Calendar.current.startOfDay(for: Date()), days: 14))
        } else {
            json = FeatureWire.encode(ListRequest(feature: kind.feature, requestId: id, offset: offset, limit: limit))
        }
        start = offset
        received = []
        request = id
        status = nil
        loading = true
        guard let json, send(json, peer) else {
            loading = false
            request = nil
            status = String(localized: "The phone is not available for this action.")
            return
        }
    }

    private func receive(_ reply: (peer: UUID, feature: String, json: String)) {
        guard reply.peer == peer, reply.feature == kind.feature,
              let envelope = FeatureWire.envelope(reply.json) else { return }
        if envelope.kind == "thumb", kind == .photos,
           let thumb = FeatureWire.decode(PhotoThumb.self, reply.json),
           thumbRequests[thumb.id] == thumb.requestId,
           let bytes = Data(base64Encoded: thumb.jpeg), let image = UIImage(data: bytes) {
            thumbs[thumb.id] = image
            thumbRequests[thumb.id] = nil
            return
        }
        guard envelope.requestId == request, request != nil else { return }
        if envelope.kind == "error" {
            request = nil
            loading = false
            let reason = FeatureWire.decode(FeatureError.self, reply.json)?.reason
            if reason == "disabled" || reason == "denied" {
                status = String(localized: "Allow access to this data in Nexus on the phone.")
            } else {
                status = reason.map { String(localized: String.LocalizationValue($0)) }
            }
            return
        }
        switch kind {
        case .photos:
            guard let page = FeatureWire.decode(PhotoItems.self, reply.json), page.offset >= start else { return }
            total = page.total
            append(page.items, to: &photos)
        case .contacts:
            guard let page = FeatureWire.decode(ContactItems.self, reply.json), page.offset >= start else { return }
            total = page.total
            append(page.items, to: &contacts)
        case .calendar:
            guard let page = FeatureWire.decode(CalendarItems.self, reply.json) else { return }
            total = page.total ?? page.items.count
            append(page.items, to: &events)
        }
        let expected = kind == .calendar ? total : min(limit, max(0, total - start))
        if received.count >= expected {
            request = nil
            loading = false
        }
    }

    private func append<Item: Identifiable>(_ items: [Item], to destination: inout [Item]) where Item.ID == String {
        var known = Set(destination.map(\.id))
        for item in items {
            received.insert(item.id)
            if known.insert(item.id).inserted { destination.append(item) }
        }
    }

    private func askThumbnail(_ id: String) {
        guard let peer, thumbs[id] == nil, thumbRequests[id] == nil else { return }
        let message = PhotoIdsRequest(kind: "thumbs", ids: [id])
        guard let json = FeatureWire.encode(message), send(json, peer) else { return }
        thumbRequests[id] = message.requestId
    }

    private func download() {
        guard let peer else { return }
        let ids = photos.map(\.id).filter(selectedPhotos.contains)
        for index in stride(from: 0, to: ids.count, by: 60) {
            let chunk = Array(ids[index..<min(index + 60, ids.count)])
            guard let json = FeatureWire.encode(PhotoIdsRequest(kind: "fetch", ids: chunk)), send(json, peer) else {
                status = String(localized: "The phone is not available for this action.")
                return
            }
        }
        status = String(localized: "Asked for \(ids.count) item(s). They arrive in the save folder.")
        selectedPhotos = []
    }
}
