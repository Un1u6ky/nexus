import Foundation
import NexusCore
import SwiftUI

public enum MessageDraft {
    /// Recipients from a comma or semicolon separated field: phone numbers and email addresses.
    public static func recipients(_ field: String) -> [String] {
        field.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .compactMap { item in
                if item.contains("@") { return item.utf8.count <= 128 ? item : nil }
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

public struct SmsThread: Codable, Identifiable, Equatable {
    public var id: String { threadId }
    public let threadId: String
    public let address: String
    public let name: String?
    public let body: String
    public let time: Int64
    public let unread: Int

    public init(threadId: String, address: String, name: String?, body: String, time: Int64, unread: Int) {
        self.threadId = threadId
        self.address = address
        self.name = name
        self.body = body
        self.time = time
        self.unread = unread
    }
}

public struct SmsMessage: Codable, Identifiable, Equatable {
    public var id: String { messageId }
    public let messageId: String
    public let address: String
    public let body: String
    public let time: Int64
    public let direction: PhoneDirection
    public let state: String?

    public init(messageId: String, address: String, body: String, time: Int64, direction: PhoneDirection, state: String?) {
        self.messageId = messageId
        self.address = address
        self.body = body
        self.time = time
        self.direction = direction
        self.state = state
    }
}

public struct OutgoingMessage: Codable, Equatable, Identifiable {
    public var id: String { message.messageId }
    public let threadId: String?
    public var message: SmsMessage

    public init(threadId: String?, message: SmsMessage) {
        self.threadId = threadId
        self.message = message
    }
}

private struct IncomingSms: Decodable {
    let threadId: String
    let message: SmsMessage
}

private struct MessageRequest: Encodable {
    let feature = FeatureName.messages
    let kind: String
    var requestId: String?
    var cursor: String?
    var before: String?
    var threadId: String?
    var limit: Int?
    var recipients: [String]?
    var body: String?

    init(kind: String, requestId: String? = nil, cursor: String? = nil, before: String? = nil,
         threadId: String? = nil, limit: Int? = nil, recipients: [String]? = nil, body: String? = nil) {
        self.kind = kind
        self.requestId = requestId
        self.cursor = cursor
        self.before = before
        self.threadId = threadId
        self.limit = limit
        self.recipients = recipients
        self.body = body
    }
}

private struct MessageCache: Codable {
    var threads: [SmsThread] = []
    var conversations: [String: [SmsMessage]] = [:]
    var outbox: [OutgoingMessage] = []
    var drafts: [MessageCompose] = []
}

@MainActor
public final class MessagesModel: ObservableObject {
    public let channel: PhoneChannel
    let phone: String
    @Published private var cache: MessageCache
    @Published public var to = ""
    @Published public var body = ""
    @Published public private(set) var status: String?
    @Published public private(set) var syncStatus: String?
    @Published public private(set) var selected: SmsThread?
    @Published public private(set) var threadsCursor: String?
    @Published public private(set) var before: String?
    @Published public private(set) var available = false
    @Published public private(set) var loadingThreads = false
    @Published public private(set) var loadingThread = false
    public var onIncoming: ((SmsThread, SmsMessage) -> Void)?
    private var threadsRequestCursor: String?
    private var threadRequestBefore: String?

    public var threads: [SmsThread] { cache.threads }
    public var outbox: [OutgoingMessage] { cache.outbox }
    public var drafts: [MessageCompose] { cache.drafts }
    public var hasLocalData: Bool {
        !cache.threads.isEmpty || !cache.conversations.isEmpty || !cache.outbox.isEmpty || !cache.drafts.isEmpty
    }
    /// Messages sent to a number that had no thread yet, shown under the new-message form until the phone adds its thread.
    public var looseOutbox: [OutgoingMessage] {
        cache.outbox.filter { $0.threadId == nil }
    }
    public var unreadTotal: Int {
        cache.threads.reduce(0) { $0 + max(0, $1.unread) }
    }

    /// The messages of the selected thread, with this Mac's just-sent SMS in time order.
    public var conversation: [SmsMessage] {
        let stored = selected.flatMap { cache.conversations[$0.threadId] } ?? []
        let pending = cache.outbox.filter { item in
            guard let selected else { return item.threadId == nil }
            return item.threadId == selected.threadId
                || (item.threadId == nil && item.message.address == selected.address)
        }.map(\.message)
        var seen = Set<String>()
        var rows: [SmsMessage] = []
        for item in pending + stored where seen.insert(item.messageId).inserted {
            rows.append(item)
        }
        return rows.sorted {
            $0.time == $1.time ? $0.messageId < $1.messageId : $0.time < $1.time
        }
    }

    public init(channel: PhoneChannel, phone: String) {
        self.channel = channel
        self.phone = phone
        var loaded = channel.load(MessageCache.self) ?? MessageCache()
        var recovered = false
        for index in loaded.outbox.indices where loaded.outbox[index].message.state == "sending" {
            let item = loaded.outbox[index]
            let message = item.message
            loaded.outbox[index] = OutgoingMessage(
                threadId: item.threadId,
                message: SmsMessage(messageId: message.messageId, address: message.address, body: message.body,
                                    time: message.time, direction: message.direction, state: "unknown")
            )
            recovered = true
        }
        cache = loaded
        if recovered { channel.save(loaded) }
        channel.timeout = { [weak self] id, kind in
            let text = String(localized: "The phone did not respond.")
            switch kind {
            case "threads":
                self?.loadingThreads = false
                self?.syncStatus = text
            case "thread":
                self?.loadingThread = false
                self?.syncStatus = text
            case "send":
                _ = self?.setState(id, "unknown")
                self?.status = text
            default:
                self?.status = text
            }
        }
    }

    public func start() {
        guard channel.extended else { return }
        loadThreads()
    }

    public func stop() {
        onIncoming = nil
        loadingThreads = false
        loadingThread = false
        channel.stop()
    }

    public func fill(_ compose: MessageCompose) {
        select(nil)
        to = compose.recipients.joined(separator: ", ")
        body = compose.body
    }

    public func loadThreads(more: Bool = false) {
        guard channel.extended, channel.send != nil else { return }
        if more && threadsCursor == nil { return }
        channel.cancel("threads")
        let requested = more ? threadsCursor : nil
        let id = UUID().uuidString
        let request = MessageRequest(kind: "threads-request", requestId: id, cursor: requested, limit: 50)
        threadsRequestCursor = requested
        if channel.request(request, id: id, kind: "threads") {
            loadingThreads = true
            syncStatus = nil
        } else {
            loadingThreads = false
            syncStatus = String(localized: "Could not reach the phone.")
        }
    }

    public func loadMoreThreads() {
        loadThreads(more: true)
    }

    public func select(_ thread: SmsThread?) {
        select(thread, reload: false)
    }

    private func select(_ thread: SmsThread?, reload: Bool) {
        if !reload, thread?.threadId == selected?.threadId { return }
        channel.cancel("thread")
        loadingThread = false
        if thread?.threadId != selected?.threadId {
            to = thread?.address ?? ""
            body = ""
            before = nil
        } else if reload {
            before = nil
        }
        selected = thread
        guard thread != nil else {
            before = nil
            return
        }
        requestThread(more: false)
    }

    private func requestThread(more: Bool) {
        guard channel.extended, channel.send != nil, let thread = selected else { return }
        let requested = more ? before : nil
        channel.cancel("thread")
        threadRequestBefore = requested
        before = requested
        let id = UUID().uuidString
        let request = MessageRequest(kind: "thread-request", requestId: id, before: requested,
                                     threadId: thread.threadId, limit: 50)
        if channel.request(request, id: id, kind: "thread") {
            loadingThread = true
        } else {
            loadingThread = false
            syncStatus = String(localized: "Could not reach the phone.")
        }
    }

    public func loadMoreThread() {
        guard before != nil, !loadingThread else { return }
        requestThread(more: true)
    }

    /// SMS sent directly through the phone to one phone number.
    public nonisolated static func canSend(address: String, body: String) -> Bool {
        guard !address.isEmpty, address.utf8.count <= 64,
              address.allSatisfy({ $0.isASCII && ($0.isNumber || " +-().".contains($0)) }),
              address.contains(where: { $0.isASCII && $0.isNumber }),
              CallDial.clean(address) == address,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              body.utf8.count <= 4096 else { return false }
        return true
    }

    @discardableResult
    public func send(address: String, body: String) -> Bool {
        guard channel.extended, channel.send != nil, available,
              Self.canSend(address: address, body: body) else { return false }
        let selectedThread = selected?.address == address ? selected : nil
        let thread = selectedThread ?? cache.threads.first { $0.address == address }
        let threadId = thread?.threadId
        let requestId = UUID().uuidString
        let message = SmsMessage(
            messageId: requestId,
            address: address,
            body: body,
            time: Int64(Date().timeIntervalSince1970 * 1000),
            direction: .outgoing,
            state: "sending"
        )
        cache.outbox.append(OutgoingMessage(threadId: threadId, message: message))
        if cache.outbox.count > 500 { cache.outbox = Array(cache.outbox.suffix(500)) }
        self.body = ""
        status = nil
        saveCache()
        let request = MessageRequest(kind: "send", requestId: requestId, threadId: threadId,
                                     recipients: [address], body: body)
        if !channel.request(request, id: requestId, kind: "send") {
            _ = setState(requestId, "failed")
            status = String(localized: "Could not reach the phone.")
            return false
        }
        if selected == nil, let thread {
            select(thread)
        }
        return true
    }

    @discardableResult
    public func sendNew() -> Bool {
        send(address: to, body: body)
    }

    @discardableResult
    public func sendInThread() -> Bool {
        guard let selected else { return sendNew() }
        return send(address: selected.address, body: body)
    }

    /// Opens the phone's own message composer. On iPhone and old Android Nexus this is the only send path.
    @discardableResult
    public func writeOnPhone() -> Bool {
        guard channel.send != nil else {
            status = String(localized: "Could not reach the phone.")
            return false
        }
        let recipients = MessageDraft.recipients(to)
        let text = Self.fit(body, bytes: 4096)
        guard !recipients.isEmpty || !text.isEmpty else { return false }
        var compose = MessageCompose(recipients: recipients, body: text)
        let id = UUID().uuidString
        cache.drafts.removeAll { $0.recipients == recipients && $0.body == text }
        cache.drafts.insert(compose, at: 0)
        cache.drafts = Array(cache.drafts.prefix(30))
        if channel.extended {
            compose.requestId = id
            cache.drafts[0] = compose
            saveCache()
            guard channel.request(compose, id: id, kind: "compose") else {
                status = String(localized: "Could not reach the phone.")
                return false
            }
            status = String(localized: "Waiting for the phone…")
        } else {
            saveCache()
            guard channel.sendNow(compose) else {
                status = String(localized: "Could not reach the phone.")
                return false
            }
            status = String(localized: "\(phone) opens the message. Tap Send on the phone.")
        }
        body = ""
        return true
    }

    public func clear() {
        channel.cancel("threads")
        channel.cancel("thread")
        channel.cancel("send")
        channel.cancel("compose")
        cache = MessageCache()
        selected = nil
        threadsCursor = nil
        before = nil
        available = false
        loadingThreads = false
        loadingThread = false
        threadsRequestCursor = nil
        threadRequestBefore = nil
        syncStatus = nil
        status = nil
        channel.save(cache)
    }

    private func saveCache() {
        channel.save(cache)
    }

    @discardableResult
    private func setState(_ id: String, _ state: String) -> Bool {
        guard let index = cache.outbox.firstIndex(where: { $0.message.messageId == id }) else { return false }
        let old = cache.outbox[index].message.state
        let allowed: Bool
        switch old {
        case "delivered", "failed":
            allowed = false
        case "sent":
            allowed = state == "delivered" || state == "failed"
        default:
            allowed = old != state
        }
        guard allowed else { return false }
        let item = cache.outbox[index]
        let message = item.message
        cache.outbox[index] = OutgoingMessage(
            threadId: item.threadId,
            message: SmsMessage(messageId: message.messageId, address: message.address, body: message.body,
                                time: message.time, direction: message.direction, state: state)
        )
        saveCache()
        return true
    }

    public func receive(_ json: String) {
        guard channel.send != nil, let env = FeatureWire.envelope(json), env.feature == FeatureName.messages else { return }
        switch env.kind {
        case "changed":
            guard channel.extended, let change = FeatureWire.decode(PhoneReply.self, json),
                  change.scope == "threads" else { return }
            loadThreads()
            if let thread = selected {
                select(thread, reload: true)
            }
        case "incoming":
            handleIncoming(json)
        case "threads":
            handleThreads(env: env, json: json)
        case "thread":
            handleThread(env: env, json: json)
        case "error":
            handleError(env: env, json: json)
        case "result", "status":
            handleDelivery(env: env, json: json)
        default:
            break
        }
    }

    private func handleIncoming(_ json: String) {
        guard channel.extended, let data = json.data(using: .utf8),
              let incoming = try? JSONDecoder().decode(IncomingSms.self, from: data),
              PhoneRules.identifier(incoming.threadId),
              incoming.message.direction == .incoming,
              Self.valid(incoming.message) else { return }
        let message = incoming.message
        let threadId = incoming.threadId
        if cache.conversations[threadId]?.contains(where: { $0.messageId == message.messageId }) == true {
            return
        }
        var rows = cache.conversations[threadId] ?? []
        rows.append(message)
        if rows.count > 4000 { rows = Array(rows.suffix(4000)) }
        cache.conversations[threadId] = rows
        let old = cache.threads.first { $0.threadId == threadId }
        cache.threads.removeAll { $0.threadId == threadId }
        let thread = SmsThread(
            threadId: threadId,
            address: message.address,
            name: old?.name,
            body: message.body,
            time: message.time,
            unread: (old?.unread ?? 0) + 1
        )
        cache.threads.insert(thread, at: 0)
        if cache.threads.count > 2000 { cache.threads = Array(cache.threads.prefix(2000)) }
        saveCache()
        onIncoming?(thread, message)
    }

    private func handleThreads(env: FeatureEnvelope, json: String) {
        guard channel.extended, let id = env.requestId, channel.kind(id) == "threads" else { return }
        guard let page = FeatureWire.decode(PhonePage<SmsThread>.self, json),
              page.items.count <= PhoneRules.maxPage,
              page.items.allSatisfy(Self.valid) else {
            channel.finish(id)
            loadingThreads = false
            syncStatus = String(localized: "The phone sent an invalid reply.")
            return
        }
        channel.finish(id)
        let requested = threadsRequestCursor
        if requested == nil { cache.threads = [] }
        var seen = Set(cache.threads.map(\.threadId))
        for thread in page.items where seen.insert(thread.threadId).inserted {
            cache.threads.append(thread)
        }
        cache.threads.sort {
            $0.time == $1.time ? $0.threadId > $1.threadId : $0.time > $1.time
        }
        if cache.threads.count > 2000 { cache.threads = Array(cache.threads.prefix(2000)) }
        if !page.items.isEmpty, cache.threads.count < 2000, let next = page.cursor, next != requested {
            threadsCursor = next
        } else {
            threadsCursor = nil
        }
        loadingThreads = false
        available = true
        syncStatus = nil
        saveCache()
    }

    private func handleThread(env: FeatureEnvelope, json: String) {
        guard channel.extended, let id = env.requestId, channel.kind(id) == "thread",
              let selected else { return }
        guard let page = FeatureWire.decode(PhonePage<SmsMessage>.self, json),
              page.threadId == selected.threadId,
              page.items.count <= PhoneRules.maxPage,
              page.items.allSatisfy(Self.valid) else {
            channel.finish(id)
            loadingThread = false
            syncStatus = String(localized: "The phone sent an invalid reply.")
            return
        }
        channel.finish(id)
        let requested = threadRequestBefore
        var rows = requested == nil ? [] : (cache.conversations[selected.threadId] ?? [])
        var seen = Set(rows.map(\.messageId))
        for item in page.items where seen.insert(item.messageId).inserted {
            rows.append(item)
        }
        rows.sort {
            $0.time == $1.time ? $0.messageId < $1.messageId : $0.time < $1.time
        }
        if rows.count > 4000 { rows = Array(rows.suffix(4000)) }
        cache.conversations[selected.threadId] = rows
        if !page.items.isEmpty, rows.count < 4000, let next = page.cursor, next != requested {
            before = next
        } else {
            before = nil
        }
        loadingThread = false
        syncStatus = nil
        saveCache()
    }

    private func handleError(env: FeatureEnvelope, json: String) {
        guard let reply = FeatureWire.decode(PhoneReply.self, json) else { return }
        let failure = reply.failure
        guard let id = env.requestId, let kind = channel.finish(id) else {
            status = failure
            return
        }
        switch kind {
        case "threads":
            loadingThreads = false
            syncStatus = failure
            available = false
        case "thread":
            loadingThread = false
            syncStatus = failure
        case "send":
            _ = setState(id, "failed")
            status = failure
        default:
            status = failure
        }
    }

    private func handleDelivery(env: FeatureEnvelope, json: String) {
        guard channel.extended, let reply = FeatureWire.decode(PhoneReply.self, json) else { return }
        if let state = reply.state, ["sent", "delivered", "failed"].contains(state) {
            let messageId = reply.messageId ?? (env.kind == "status" ? env.requestId : nil)
            if let messageId, setState(messageId, state) {
                if let pending = env.requestId, channel.kind(pending) == "send" { channel.finish(pending) }
                if channel.kind(messageId) == "send" { channel.finish(messageId) }
                status = state == "failed" ? reply.failure : nil
                return
            }
        }
        guard env.kind == "result", let ok = reply.ok, let id = env.requestId, let kind = channel.kind(id) else { return }
        channel.finish(id)
        switch kind {
        case "send":
            if ok {
                _ = setState(id, "sent")
                status = nil
            } else {
                _ = setState(id, "failed")
                status = reply.failure
            }
        case "compose":
            status = ok ? String(localized: "Opened on the phone.") : reply.failure
        default:
            break
        }
    }

    private static func valid(_ item: SmsMessage) -> Bool {
        PhoneRules.identifier(item.messageId)
            && PhoneRules.identifier(item.address)
            && PhoneRules.short(item.body, 4096)
            && PhoneRules.timestamp(item.time)
            && (item.state == nil || ["sent", "delivered", "failed"].contains(item.state!))
    }

    private static func valid(_ item: SmsThread) -> Bool {
        PhoneRules.identifier(item.threadId)
            && PhoneRules.identifier(item.address)
            && (item.name.map { PhoneRules.short($0, 256) } ?? true)
            && PhoneRules.short(item.body, 4096)
            && PhoneRules.timestamp(item.time)
            && item.unread >= 0 && item.unread <= Int(Int32.max)
    }

    /// Cuts text at a UTF-8 byte boundary, for the schema's byte limit.
    private static func fit(_ text: String, bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var total = 0
        var result = ""
        for character in text {
            let size = String(character).utf8.count
            if total + size > bytes { break }
            result.append(character)
            total += size
        }
        return result
    }
}

/// Reads SMS threads and sends SMS through an Android phone, or opens the phone's own composer.
public struct MessagesSection: View {
    @ObservedObject var model: MessagesModel
    @State private var newMessage = false
    @State private var messagesCollapsed = true

    public init(model: MessagesModel) {
        self.model = model
    }

    @ViewBuilder
    public var body: some View {
        if model.channel.extended {
            extended
        } else {
            legacy
        }
    }

    private func collapseButton() -> some View {
        Button(messagesCollapsed ? "Expand" : "Collapse") {
            messagesCollapsed.toggle()
        }
        .buttonStyle(.borderless)
        .font(.caption)
    }

    @ViewBuilder
    private var extended: some View {
        if let thread = model.selected {
            Section {
                if !messagesCollapsed {
                    Button {
                        model.select(nil)
                    } label: {
                        Label("All threads", systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: thread.name?.isEmpty == false ? thread.name! : thread.address)
                            .font(.headline)
                            .lineLimit(1)
                        if let name = thread.name, !name.isEmpty, name != thread.address {
                            Text(verbatim: thread.address)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    if model.loadingThread { ProgressView().controlSize(.small) }
                    if model.conversation.isEmpty && !model.loadingThread {
                        Text("No messages yet")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.conversation) { message in
                        MessageBubble(message: message)
                    }
                    if model.before != nil, !model.loadingThread {
                        Button("Load older messages") {
                            model.loadMoreThread()
                        }
                    }
                    if let status = model.syncStatus {
                        Text(status)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            } header: {
                HStack {
                    Text("Messages")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    collapseButton()
                }
            }
            if !messagesCollapsed {
                Section {
                    tryComposer(address: thread.address)
                } header: {
                    Text("Message")
                }
            }
        } else {
            Section {
                if !messagesCollapsed {
                    if let status = model.syncStatus {
                        Text(status)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                    if model.threads.isEmpty {
                        if model.loadingThreads {
                            ProgressView()
                                .controlSize(.small)
                        } else if model.syncStatus == nil {
                            Text("No messages yet")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(model.threads) { thread in
                        Button {
                            model.select(thread)
                        } label: {
                            threadRow(thread)
                        }
                        .buttonStyle(.plain)
                    }
                    if model.threadsCursor != nil, !model.loadingThreads {
                        Button("Load more") {
                            model.loadMoreThreads()
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Messages")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    if model.loadingThreads { ProgressView().controlSize(.small) }
                    collapseButton()
                    Button("Refresh") {
                        model.loadThreads()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    if model.hasLocalData {
                        Button("Clear local copy", role: .destructive) {
                            model.clear()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            } footer: {
                if !messagesCollapsed {
                    Text("Nexus only reads and sends SMS through your phone. Sent messages may not appear in the phone's messaging app, and Nexus does not mark them read or delete them on the phone.")
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !messagesCollapsed {
                Section {
                    DisclosureGroup("New message", isExpanded: $newMessage) {
                        TextField("To", text: $model.to, prompt: Text("Phone number"))
                        tryComposer(address: model.to, newAddressField: false)
                        ForEach(model.looseOutbox.filter { item in
                            (model.to.isEmpty || item.message.address == model.to)
                                && !model.threads.contains { $0.address == item.message.address }
                        }) { item in
                            MessageBubble(message: item.message)
                        }
                    }
                }
                .onAppear { if !model.to.isEmpty { newMessage = true } }
                .onChange(of: model.to) { _, value in
                    if !value.isEmpty { newMessage = true }
                }
            }
        }
    }

    @ViewBuilder
    private func tryComposer(address: String, newAddressField: Bool = false) -> some View {
        TextField("Message", text: $model.body, axis: .vertical)
            .lineLimit(1...4)
        if let status = model.status {
            Text(status)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        HStack {
            Spacer()
            Button("Open on Phone") {
                model.writeOnPhone()
            }
            .disabled(model.channel.send == nil
                || (MessageDraft.recipients(model.to).isEmpty && model.body.isEmpty))
            Button("Send") {
                if model.selected != nil {
                    model.sendInThread()
                } else {
                    model.sendNew()
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.available || !MessagesModel.canSend(address: address, body: model.body))
        }
        if !newAddressField && model.selected == nil {
            Text("For SMS directly, enter one phone number. Use Open on Phone for several recipients or email.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var legacy: some View {
        Section {
            if !messagesCollapsed {
                TextField("To", text: $model.to, prompt: Text("Number or email, comma between several"))
                TextField("Message", text: $model.body, axis: .vertical)
                    .lineLimit(2...6)
                HStack {
                    if let status = model.status {
                        Text(status).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Write on Phone", systemImage: "message.fill") {
                        model.writeOnPhone()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.channel.send == nil || (MessageDraft.recipients(model.to).isEmpty && model.body.isEmpty))
                }
            }
        } header: {
            HStack {
                Text("Message from the phone")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                collapseButton()
            }
        } footer: {
            if !messagesCollapsed {
                Text("The message opens on the phone. Tap Send there.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func threadRow(_ thread: SmsThread) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: thread.name?.isEmpty == false ? thread.name! : thread.address)
                    .fontWeight(thread.unread > 0 ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: dateText(thread.time))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if thread.unread > 0 {
                    Text(verbatim: "\(thread.unread)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor, in: Capsule())
                }
            }
            if let name = thread.name, !name.isEmpty, name != thread.address {
                Text(verbatim: thread.address)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(verbatim: thread.body)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func dateText(_ milliseconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        return date.formatted(date: .numeric, time: .shortened)
    }
}

private struct MessageBubble: View {
    let message: SmsMessage

    var body: some View {
        HStack {
            if message.direction == .outgoing { Spacer(minLength: 36) }
            VStack(alignment: message.direction == .outgoing ? .trailing : .leading, spacing: 2) {
                Text(verbatim: message.body)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        message.direction == .outgoing ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                HStack(spacing: 4) {
                    Text(verbatim: timeText(message.time))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let state = message.state, let label = delivery(state) {
                        Text(label)
                            .font(.caption2)
                            .foregroundStyle(deliveryColor(state))
                    }
                }
            }
            if message.direction == .incoming { Spacer(minLength: 36) }
        }
    }

    private func timeText(_ milliseconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        return date.formatted(date: .omitted, time: .shortened)
    }

    private func delivery(_ state: String) -> LocalizedStringKey? {
        switch state {
        case "sending": return "Sending…"
        case "sent": return "Sent"
        case "delivered": return "Delivered"
        case "failed": return "Not delivered"
        case "unknown": return "No confirmation"
        default: return nil
        }
    }

    private func deliveryColor(_ state: String) -> Color {
        switch state {
        case "delivered": return .green
        case "failed": return .red
        default: return .secondary
        }
    }
}
