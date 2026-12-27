import AppKit
import NexusCore
import SwiftUI

public struct CallRecord: Codable, Identifiable, Equatable {
    public let id: String
    public let number: String
    public let name: String?
    public let direction: PhoneDirection
    public let missed: Bool
    public let time: Int64
    public let duration: Int
    public let sim: String?

    public init(id: String, number: String, name: String?, direction: PhoneDirection, missed: Bool, time: Int64, duration: Int, sim: String?) {
        self.id = id
        self.number = number
        self.name = name
        self.direction = direction
        self.missed = missed
        self.time = time
        self.duration = duration
        self.sim = sim
    }
}

public struct LiveCall: Decodable, Equatable {
    public enum State: String, Decodable { case idle, ringing, dialing, active, held, ended }
    public let callId: String
    public let state: State
    public let direction: PhoneDirection
    public let number: String
    public let name: String?
    public let app: String?
    public let since: Int64
    public let actions: [String]

    public init(callId: String, state: State, direction: PhoneDirection, number: String, name: String?, app: String?, since: Int64, actions: [String]) {
        self.callId = callId
        self.state = state
        self.direction = direction
        self.number = number
        self.name = name
        self.app = app
        self.since = since
        self.actions = actions
    }

    /// Whether the phone listed this action and the call is in a state that takes it.
    public func can(_ action: String) -> Bool {
        guard actions.contains(action) else { return false }
        switch action {
        case "answer", "decline": return state == .ringing
        case "hold": return state == .active
        case "resume": return state == .held
        case "mute", "keypad": return state == .active || state == .held
        case "end": return state == .active || state == .held || state == .dialing
        default: return false
        }
    }
}

private struct CallRequest: Encodable {
    let feature = FeatureName.calls
    let kind: String
    var requestId: String?
    var callId: String?
    var action: String?
    var value: String?
    var cursor: String?
    var limit: Int?
}

private struct CallCache: Codable {
    var local = [CallRecord]()
    var history = [CallRecord]()
}

@MainActor
public final class CallsModel: ObservableObject {
    public static let showCallWindowKey = "showCallWindow"

    public let channel: PhoneChannel
    let phone: String
    @Published public private(set) var live: LiveCall?
    @Published public private(set) var status: String?
    @Published public private(set) var historyStatus: String?
    @Published private var cache: CallCache
    @Published public private(set) var cursor: String?
    @Published public private(set) var loadingHistory = false
    @Published public private(set) var muted = false
    private var window: NSPanel?
    private var notificationID: String?
    private var pendingCommands: [String: (action: String, value: String?)] = [:]

    public var history: [CallRecord] { cache.history }
    public var recent: [CallRecord] { cache.local }
    public var hasLocalHistory: Bool { !cache.local.isEmpty || !cache.history.isEmpty }

    public init(channel: PhoneChannel, phone: String) {
        self.channel = channel
        self.phone = phone
        cache = channel.load(CallCache.self) ?? CallCache()
        channel.timeout = { [weak self] id, kind in
            let text = String(localized: "The phone did not respond.")
            if kind == "history" {
                self?.historyStatus = text
                self?.loadingHistory = false
            } else if kind == "command" {
                self?.pendingCommands.removeValue(forKey: id)
                self?.status = text
            } else {
                self?.status = text
            }
        }
    }

    public func start() {
        guard channel.extended else { return }
        requestState()
        load()
    }

    public func stop() {
        setLive(nil)
        pendingCommands.removeAll()
        channel.stop()
    }

    public func requestState() {
        guard channel.extended else { return }
        if !channel.request(CallRequest(kind: "state-request"), id: "state", kind: "state"), channel.send != nil {
            status = String(localized: "Could not reach the phone.")
        }
    }

    public func load(cursor: String? = nil) {
        guard channel.extended else { return }
        channel.cancel("history")
        let id = UUID().uuidString
        let request = CallRequest(kind: "history-request", requestId: id, cursor: cursor, limit: 100)
        if cursor == nil { self.cursor = nil }
        if channel.request(request, id: id, kind: "history") {
            historyStatus = nil
            loadingHistory = true
        } else {
            loadingHistory = false
            historyStatus = String(localized: "Could not reach the phone.")
        }
    }

    public func loadMore() {
        guard channel.extended, let cursor else { return }
        load(cursor: cursor)
    }

    public func clear() {
        channel.cancel("history")
        cache = CallCache()
        cursor = nil
        historyStatus = nil
        loadingHistory = false
        channel.save(cache)
    }

    private func remember(_ item: CallRecord) {
        cache.local.removeAll { $0.id == item.id }
        cache.local.insert(item, at: 0)
        cache.local = Array(cache.local.prefix(30))
        channel.save(cache)
    }

    @discardableResult
    public func dial(_ number: String, name: String? = nil) -> Bool {
        guard let clean = CallDial.clean(number) else {
            status = String(localized: "That is not a phone number.")
            return false
        }
        guard channel.send != nil else {
            status = String(localized: "Could not reach the phone.")
            return false
        }
        let id = UUID().uuidString
        var dial = CallDial(number: clean, name: name)
        if channel.extended {
            dial.requestId = id
            guard channel.request(dial, id: id, kind: "dial") else {
                status = String(localized: "Could not reach the phone.")
                return false
            }
            status = String(localized: "Waiting for the phone…")
        } else {
            guard channel.sendNow(dial) else {
                status = String(localized: "Could not reach the phone.")
                return false
            }
            status = String(localized: "\(phone) shows the call. Tap Call on the phone.")
        }
        remember(CallRecord(id: id, number: clean, name: name, direction: .outgoing, missed: false,
                            time: Int64(Date().timeIntervalSince1970 * 1000), duration: 0, sim: nil))
        return true
    }

    @discardableResult
    public func command(_ action: String, value: String? = nil, callId: String) -> Bool {
        guard channel.extended, channel.send != nil, let live, live.callId == callId, live.can(action),
              ["answer", "decline", "end", "mute", "hold", "resume", "keypad"].contains(action) else { return false }
        switch action {
        case "keypad":
            guard let value, value.count == 1, "0123456789*#ABCD".contains(value) else { return false }
        case "mute":
            guard value == "true" || value == "false" else { return false }
        default:
            guard value == nil else { return false }
        }
        let id = UUID().uuidString
        let request = CallRequest(kind: "command", requestId: id, callId: callId, action: action, value: value)
        guard channel.request(request, id: id, kind: "command") else {
            status = String(localized: "Could not reach the phone.")
            return false
        }
        pendingCommands[id] = (action, value)
        status = String(localized: "Waiting for the phone…")
        return true
    }

    @discardableResult
    public func toggleMute(callId: String) -> Bool {
        command("mute", value: muted ? "false" : "true", callId: callId)
    }

    public func receive(_ json: String) {
        guard channel.send != nil, let env = FeatureWire.envelope(json), env.feature == FeatureName.calls else { return }
        if let id = env.requestId, let kind = channel.kind(id) {
            guard let reply = FeatureWire.decode(PhoneReply.self, json) else { return }
            switch env.kind {
            case "error":
                channel.finish(id)
                pendingCommands.removeValue(forKey: id)
                if kind == "history" {
                    historyStatus = reply.failure
                    loadingHistory = false
                } else {
                    status = reply.failure
                }
            case "result" where channel.extended && (kind == "dial" || kind == "command"):
                channel.finish(id)
                guard let ok = reply.ok else {
                    pendingCommands.removeValue(forKey: id)
                    status = String(localized: "The phone sent an invalid reply.")
                    return
                }
                if kind == "command" {
                    let command = pendingCommands.removeValue(forKey: id)
                    if ok, command?.action == "mute" {
                        muted = command?.value == "true"
                    }
                    status = ok ? String(localized: "Command accepted.") : reply.failure
                } else {
                    status = ok ? String(localized: "Opened on the phone.") : reply.failure
                }
            case "history" where channel.extended && kind == "history":
                guard let page = FeatureWire.decode(PhonePage<CallRecord>.self, json),
                      page.items.count <= PhoneRules.maxPage, page.items.allSatisfy(Self.valid) else {
                    channel.finish(id)
                    loadingHistory = false
                    historyStatus = String(localized: "The phone sent an invalid reply.")
                    return
                }
                channel.finish(id)
                applyHistory(page)
            default:
                break
            }
            return
        }
        if env.kind == "error", channel.extended, let reply = FeatureWire.decode(PhoneReply.self, json) {
            channel.finish("state")
            status = reply.failure
            return
        }
        guard channel.extended else { return }
        switch env.kind {
        case "changed":
            guard let change = FeatureWire.decode(PhoneReply.self, json) else { return }
            if change.scope == "history" {
                load()
            } else if change.scope == "calls" {
                requestState()
            }
        case "state", "ringing", "ended":
            guard let call = FeatureWire.decode(LiveCall.self, json), Self.valid(call) else { return }
            if env.kind == "ringing" && call.state != .ringing { return }
            if env.kind == "ended" && call.state != .ended { return }
            channel.finish("state")
            if call.state == .ended, let live, live.callId != call.callId { return }
            if call.state == .ended || call.state == .idle {
                setLive(nil)
            } else {
                setLive(call)
            }
        default:
            break
        }
    }

    /// Old notification posts have no call metadata or action IDs. Never infer controls from text.
    public func notification(_ json: String) {
        guard !channel.extended, let env = FeatureWire.envelope(json) else { return }
        if env.kind == "dismiss", let item = FeatureWire.decode(NotificationDismiss.self, json) {
            if item.id == notificationID { setLive(nil) }
            return
        }
        guard env.kind == "post", let post = FeatureWire.decode(NotificationPost.self, json),
              post.reply != true, post.time < UInt64(Int64.max / 1000) else { return }
        let time = Int64(post.time) * 1000
        switch post.body.lowercased() {
        case "missed call", "пропущенный вызов", "пропущенный звонок":
            if notificationID == post.id { setLive(nil) }
            let number = CallDial.clean(post.title) == post.title ? post.title : ""
            remember(CallRecord(id: post.id, number: number, name: post.title, direction: .incoming,
                                missed: true, time: time, duration: 0, sim: nil))
        case "incoming call", "входящий вызов", "входящий звонок", "ongoing call", "текущий вызов":
            notificationID = post.id
            let active = ["ongoing call", "текущий вызов"].contains(post.body.lowercased())
            setLive(LiveCall(callId: post.id, state: active ? .active : .ringing, direction: .incoming,
                             number: "", name: post.title, app: post.app, since: time, actions: []))
        default:
            break
        }
    }

    public func dropNotification() {
        if notificationID != nil { setLive(nil) }
    }

    private func applyHistory(_ page: PhonePage<CallRecord>) {
        let requested = cursor
        let fresh = requested == nil || page.reset == true
        var rows = fresh ? [] : cache.history
        var seen = Set(rows.map(\.id))
        for item in page.items where seen.insert(item.id).inserted {
            rows.append(item)
        }
        if rows.count > 500 { rows = Array(rows.prefix(500)) }
        cache.history = rows
        if rows.count < 500, !page.items.isEmpty, let next = page.cursor, next != requested {
            cursor = next
        } else {
            cursor = nil
        }
        loadingHistory = false
        historyStatus = nil
        channel.save(cache)
    }

    private static func valid(_ item: CallRecord) -> Bool {
        PhoneRules.identifier(item.id)
            && (item.number.isEmpty || PhoneRules.phoneNumber(item.number))
            && (item.name.map { PhoneRules.short($0, 256) } ?? true)
            && PhoneRules.timestamp(item.time)
            && item.duration >= 0
            && (item.sim.map { PhoneRules.short($0, 256) } ?? true)
    }

    private static func valid(_ call: LiveCall) -> Bool {
        let actions = ["answer", "decline", "end", "hold", "resume", "mute", "keypad"]
        return PhoneRules.identifier(call.callId)
            && (call.number.isEmpty || PhoneRules.phoneNumber(call.number))
            && (call.name.map { PhoneRules.short($0, 256) } ?? true)
            && (call.app.map { PhoneRules.short($0, 256) } ?? true)
            && PhoneRules.timestamp(call.since)
            && call.actions.count <= actions.count
            && call.actions.allSatisfy { actions.contains($0) }
    }

    private func setLive(_ next: LiveCall?) {
        let previous = live
        let callChanged = previous?.callId != next?.callId
        if callChanged {
            channel.cancel("command")
            pendingCommands.removeAll()
            muted = false
        }
        live = next
        if callChanged || next == nil {
            window?.orderOut(nil)
            window?.contentView = nil
            window = nil
        }
        if next == nil { notificationID = nil }
        if previous?.state == .ringing && next?.state != .ringing { channel.banner?(nil) }
        guard let next, next.state == .ringing else { return }
        let arriving = previous?.callId != next.callId || previous?.state != .ringing
        guard arriving else { return }
        if channel.extended { channel.banner?(String(localized: "Incoming call")) }
        guard UserDefaults.standard.object(forKey: Self.showCallWindowKey) as? Bool ?? true else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 320),
                            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = phone
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: CallCard(model: self).padding().frame(width: 380))
        if let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(
                x: max(visible.minX, visible.maxX - size.width - 16),
                y: max(visible.minY, visible.minY + (visible.height - size.height) / 2)
            ))
        } else {
            panel.center()
        }
        panel.orderFrontRegardless()
        window = panel
    }

    /// Whether the separate incoming-call window is on screen. Used by tests and the app.
    public var callWindowOpen: Bool { window?.isVisible == true }
}

/// The caller, state, timer and only the controls the phone listed for this call.
public struct CallCard: View {
    @ObservedObject var model: CallsModel
    var showsStatus = true
    @State private var showKeypad = false

    public init(model: CallsModel, showsStatus: Bool = true) {
        self.model = model
        self.showsStatus = showsStatus
    }

    public var body: some View {
        if let call = model.live {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: callerTitle(call))
                            .font(.headline)
                            .lineLimit(1)
                        if let detail = callerDetail(call) {
                            Text(verbatim: detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(stateText(call))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if call.state == .active || call.state == .held || call.state == .dialing {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                Text(verbatim: timerText(call, now: context.date))
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if let app = call.app, !app.isEmpty {
                    Text("From \(app)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !controls(call).isEmpty {
                    HStack(spacing: 8) {
                        if call.can("answer") {
                            Button("Accept", systemImage: "phone.fill") {
                                model.command("answer", callId: call.callId)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                        }
                        if call.can("decline") {
                            Button("Decline", systemImage: "phone.down.fill") {
                                model.command("decline", callId: call.callId)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        }
                        if call.can("end") {
                            Button("End", systemImage: "phone.down.fill") {
                                model.command("end", callId: call.callId)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        }
                        if call.can("mute") {
                            Button(model.muted ? "Unmute" : "Mute", systemImage: model.muted ? "mic.slash.fill" : "mic.fill") {
                                model.toggleMute(callId: call.callId)
                            }
                        }
                        if call.can("hold") {
                            Button("Hold", systemImage: "pause.fill") {
                                model.command("hold", callId: call.callId)
                            }
                        }
                        if call.can("resume") {
                            Button("Resume", systemImage: "play.fill") {
                                model.command("resume", callId: call.callId)
                            }
                        }
                        if call.can("keypad") {
                            Button("Keypad", systemImage: "circle.grid.3x3.fill") {
                                showKeypad.toggle()
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if showKeypad && call.can("keypad") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"], id: \.self) { key in
                            Button(key) {
                                model.command("keypad", value: key, callId: call.callId)
                            }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxWidth: 220)
                }
                if showsStatus, let status = model.status {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .onChange(of: call.callId) { _, _ in showKeypad = false }
        }
    }

    private func controls(_ call: LiveCall) -> [String] {
        ["answer", "decline", "end", "hold", "resume", "mute", "keypad"].filter(call.can)
    }

    private func callerTitle(_ call: LiveCall) -> String {
        if let name = call.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        if !call.number.isEmpty { return call.number }
        return String(localized: "Unknown caller")
    }

    private func callerDetail(_ call: LiveCall) -> String? {
        guard let name = call.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              !call.number.isEmpty, name != call.number else { return nil }
        return call.number
    }

    private func stateText(_ call: LiveCall) -> LocalizedStringKey {
        switch call.state {
        case .ringing: return call.direction == .incoming ? "Incoming call" : "Calling…"
        case .dialing: return "Calling…"
        case .active: return "Call active"
        case .held: return "Call on hold"
        case .idle, .ended: return "No call"
        }
    }

    private func timerText(_ call: LiveCall, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince1970 - Double(call.since) / 1000))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%d:%02d", minutes, remainder)
    }
}

/// Calls from the chosen phone: the live call, dialing, and the local call history.
public struct CallsSection: View {
    @ObservedObject var model: CallsModel
    @State private var number = ""
    @State private var historyCollapsed = true

    public init(model: CallsModel) {
        self.model = model
    }

    private var rows: [CallRecord] {
        model.channel.extended ? model.history : model.recent
    }

    public var body: some View {
        if model.live != nil {
            Section("Current call") {
                CallCard(model: model)
            }
        }
        Section {
            HStack {
                TextField("Phone number", text: $number)
                    .onSubmit(call)
                Button("Call", systemImage: "phone.fill", action: call)
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(CallDial.clean(number) == nil)
            }
            if model.live == nil, let status = model.status {
                Text(status)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Call from the phone")
        } footer: {
            Text("The call starts once you tap Call on the phone.")
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        Section {
            if !historyCollapsed {
                if model.channel.extended && model.loadingHistory && rows.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                } else if rows.isEmpty && model.channel.extended && model.historyStatus == nil {
                    Text("No calls yet.")
                        .foregroundStyle(.secondary)
                } else if rows.isEmpty && !model.channel.extended {
                    Text("No calls yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { item in
                    row(item)
                }
                if model.channel.extended, let status = model.historyStatus {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
                if model.channel.extended, model.cursor != nil, !model.loadingHistory {
                    Button("Load more") {
                        model.loadMore()
                    }
                }
            }
        } header: {
            HStack {
                Text("Call history")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                Button(historyCollapsed ? "Expand" : "Collapse") {
                    historyCollapsed.toggle()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                if model.hasLocalHistory {
                    Button("Clear history", role: .destructive) {
                        model.clear()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
        }
    }

    private func row(_ item: CallRecord) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: title(item))
                        .fontWeight(item.missed ? .semibold : .regular)
                        .foregroundStyle(item.missed ? .red : .primary)
                        .lineLimit(1)
                    if item.missed {
                        Text("Missed")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Text(verbatim: detail(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Call Again") {
                model.dial(item.number, name: item.name)
            }
            .disabled(CallDial.clean(item.number) == nil)
        }
    }

    private func title(_ item: CallRecord) -> String {
        if let name = item.name, !name.isEmpty { return name }
        if !item.number.isEmpty { return item.number }
        return String(localized: "Unknown caller")
    }

    private func detail(_ item: CallRecord) -> String {
        let date = Date(timeIntervalSince1970: Double(item.time) / 1000)
        var parts: [String] = []
        if let name = item.name, !name.isEmpty, !item.number.isEmpty, name != item.number {
            parts.append(item.number)
        }
        parts.append(date.formatted(date: .abbreviated, time: .shortened))
        if item.duration > 0 {
            let seconds = item.duration
            let hours = seconds / 3600
            let minutes = (seconds % 3600) / 60
            let remainder = seconds % 60
            parts.append(hours > 0
                ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
                : String(format: "%d:%02d", minutes, remainder))
        }
        if let sim = item.sim, !sim.isEmpty { parts.append(sim) }
        return parts.joined(separator: " · ")
    }

    private func call() {
        if model.dial(number) {
            number = ""
        }
    }
}
