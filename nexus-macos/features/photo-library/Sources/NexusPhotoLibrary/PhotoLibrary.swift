import AppKit
import NexusCore
import SwiftUI

/// Browses the photo library of a trusted phone while Nexus is open there. Thumbnails come as
/// feature messages; Download asks the phone to send the originals as an ordinary file transfer.
@MainActor
public final class PhotoBrowserModel: ObservableObject {
    @Published public var phone: UUID?
    @Published public private(set) var items: [PhotoItem] = []
    @Published public private(set) var total = 0
    @Published public private(set) var thumbs: [String: NSImage] = [:]
    @Published public var selection: Set<String> = []
    @Published public var status: String?
    @Published public private(set) var loading = false
    public var send: ((String, UUID) -> Void)?
    /// Called when Download asked for files, so the app takes the transfer that follows without a prompt.
    public var expectFiles: ((UUID, Int) -> Void)?
    private var listRequest: String?
    private var asked: Set<String> = []
    private var pendingThumbs: [String] = []
    private static let page = 120

    public init() {}

    public func open(_ phone: UUID) {
        guard self.phone != phone || items.isEmpty else { return }
        self.phone = phone
        items = []
        thumbs = [:]
        asked = []
        selection = []
        total = 0
        status = nil
        loadMore()
    }

    public func reload() {
        guard let phone else { return }
        items = []
        thumbs = [:]
        asked = []
        self.phone = nil
        open(phone)
    }

    public func loadMore() {
        guard let phone, !loading, items.isEmpty || items.count < total else { return }
        let request = ListRequest(feature: FeatureName.photos, offset: items.count, limit: Self.page)
        listRequest = request.requestId
        loading = true
        if let json = FeatureWire.encode(request) { send?(json, phone) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.listRequest == request.requestId, self.loading else { return }
            self.loading = false
            self.status = String(localized: "The phone did not answer. Open Nexus on the phone and keep it on screen.")
        }
    }

    /// Asks for the thumbnails of photos that came into view, a few at a time.
    public func want(_ id: String) {
        guard let phone, thumbs[id] == nil, !asked.contains(id) else { return }
        asked.insert(id)
        pendingThumbs.append(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, !self.pendingThumbs.isEmpty else { return }
            let batch = Array(self.pendingThumbs.prefix(24))
            self.pendingThumbs.removeFirst(batch.count)
            if let json = FeatureWire.encode(PhotoIdsRequest(kind: "thumbs", ids: batch)) { self.send?(json, phone) }
        }
    }

    public func download() {
        guard let phone, !selection.isEmpty else { return }
        let ids = items.map(\.id).filter { selection.contains($0) }
        for chunk in stride(from: 0, to: ids.count, by: 60).map({ Array(ids[$0..<min($0 + 60, ids.count)]) }) {
            if let json = FeatureWire.encode(PhotoIdsRequest(kind: "fetch", ids: chunk)) { send?(json, phone) }
        }
        expectFiles?(phone, ids.count)
        status = String(localized: "Asked for \(ids.count) item(s). They arrive in the save folder.")
        selection = []
    }

    public func receive(_ json: String, from id: UUID) {
        guard id == phone, let envelope = FeatureWire.envelope(json) else { return }
        switch envelope.kind {
        case "items":
            guard let page = FeatureWire.decode(PhotoItems.self, json), page.requestId == listRequest else { return }
            loading = false
            total = page.total
            let known = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { !known.contains($0.id) })
            status = items.isEmpty ? String(localized: "The phone has no photos to show.") : nil
        case "thumb":
            guard let thumb = FeatureWire.decode(PhotoThumb.self, json), let data = Data(base64Encoded: thumb.jpeg), let image = NSImage(data: data) else { return }
            thumbs[thumb.id] = image
        case "error":
            loading = false
            status = FeatureWire.decode(FeatureError.self, json).map { PhotoBrowserModel.explain($0.reason) }
        default:
            break
        }
    }

    nonisolated public static func explain(_ reason: String) -> String {
        switch reason {
        case "disabled": return String(localized: "Photos are not shared on the phone. Turn on Photos in Nexus on the phone, under Settings › Share from this phone.")
        case "denied": return String(localized: "The phone has no access to Photos. Allow it on an iPhone in Settings › Nexus › Photos, on Android in Settings › Apps › Nexus › Permissions.")
        default: return reason
        }
    }
}

public struct PhotoBrowserScreen: View {
    var phones: [FeaturePeer]
    @ObservedObject var model: PhotoBrowserModel
    private let columns = [GridItem(.adaptive(minimum: 110, maximum: 160), spacing: 6)]

    public init(phones: [FeaturePeer], model: PhotoBrowserModel) {
        self.phones = phones
        self.model = model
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
                    Picker("Phone", selection: Binding(get: { model.phone ?? phones.first?.id }, set: { if let id = $0 { model.open(id) } })) {
                        ForEach(phones) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .frame(maxWidth: 260)
                    .disabled(phones.isEmpty)
                }
                Spacer()
                if model.loading { ProgressView().controlSize(.small) }
                Text(model.selection.isEmpty ? String(localized: "\(model.items.count) of \(model.total)") : String(localized: "\(model.selection.count) selected"))
                    .foregroundStyle(.secondary)
                Button("Reload", systemImage: "arrow.clockwise", action: model.reload)
                    .disabled(model.phone == nil)
                Button("Download", systemImage: "square.and.arrow.down", action: model.download)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.selection.isEmpty)
            }
            .padding(12)
            Divider()
            if phones.isEmpty {
                ContentUnavailableView("No phone nearby", systemImage: "iphone.slash", description: Text("Open Nexus on a trusted iPhone or Android phone to see its photos here."))
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(model.items) { item in
                            tile(item)
                                .onAppear {
                                    model.want(item.id)
                                    if item.id == model.items.last?.id { model.loadMore() }
                                }
                        }
                    }
                    .padding(8)
                }
            }
        }
        .onAppear {
            if model.phone == nil, let first = phones.first { model.open(first.id) }
        }
    }

    private func tile(_ item: PhotoItem) -> some View {
        let picked = model.selection.contains(item.id)
        return ZStack(alignment: .bottomTrailing) {
            Group {
                if let image = model.thumbs[item.id] {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 110, maxHeight: 110)
            .clipped()
            if item.kind == "video", let duration = item.duration {
                Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption2.monospacedDigit())
                    .padding(3)
                    .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(.white)
                    .padding(4)
            }
            if picked {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white, .blue)
                    .padding(4)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(picked ? Color.accentColor : .clear, lineWidth: 3))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture {
            if picked { model.selection.remove(item.id) } else { model.selection.insert(item.id) }
        }
        .help(Date(timeIntervalSince1970: TimeInterval(item.created)).formatted())
    }
}
