import CNexus
import Foundation

public enum NexusTrust: String, Sendable, Equatable {
    case unknown
    case trusted
    case blocked
}

public struct NexusConnectionQuality: Equatable, Sendable {
    public var route: NexusClient.DirectPlan
    public var direct: Bool
    public var lan: Bool
    public var bluetooth: Bool
    public var online: Bool
    public var session: Bool
    public var rttMs: Int32
    public var resumes: Int32
    public var resumeFailures: Int32
}

public struct NexusDevice: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var platform: String
    public var host: String
    public var port: UInt16
    public var fingerprint: String
    public var capabilities: [String]
    public var trust: NexusTrust
    public var online: Bool
    public var bluetooth: Bool
    public var lan: Bool

    public init(id: UUID, name: String, platform: String, host: String, port: UInt16, fingerprint: String, capabilities: [String], trust: NexusTrust, online: Bool, bluetooth: Bool = false, lan: Bool = false) {
        self.id = id
        self.name = name
        self.platform = platform
        self.host = host
        self.port = port
        self.fingerprint = fingerprint
        self.capabilities = capabilities
        self.trust = trust
        self.online = online
        self.bluetooth = bluetooth
        self.lan = lan
    }
}

public enum NearbySource: Int32, Sendable {
    case lan = 1
    case bluetooth = 2
}

public enum NexusTransferState: String, Sendable, Equatable {
    case requested
    case transferring
    case completed
    case failed
    case cancelled
}

public struct NexusTransfer: Equatable, Sendable {
    public var id: UUID
    public var peerID: UUID
    public var peerName: String
    public var fileName: String
    public var bytesDone: UInt64
    public var bytesTotal: UInt64
    public var speedBytesPerSecond: UInt64
    public var etaMilliseconds: Int64
    public var state: NexusTransferState
}

public enum NexusEventModel: Sendable, Equatable {
    case deviceFound(UUID, String, String)
    case deviceLost(UUID)
    /// Another device asks to pair: its id, name, platform, key fingerprint, and the code both screens show.
    case pairingRequested(UUID, String, String, String, String)
    /// This device asked to pair: the other device, its name, platform, and the code to compare with its screen.
    case pairingCode(UUID, String, String, String)
    case pairingCompleted(UUID)
    /// A pairing ended without trust. Hide the code.
    case pairingRejected(UUID)
    case trustChanged(UUID, String)
    case transferRequested(UUID, UUID, String, UInt64)
    case transferProgress(NexusTransfer)
    /// The transfer, its seal, and where a received transfer was saved (empty for a sent one).
    case transferCompleted(UUID, String, [String])
    case transferFailed(UUID, String)
    case transferCancelled(UUID)
    case error(String)
    case clipboard(UUID, String)
    case clipboardImage(UUID, String)
    /// Files dragged over with Shared pointer are stored: the device, the drag, and the dragged items.
    case dragFiles(UUID, UUID, [String])
    /// A Find device packet came over the LAN. Open it like one from Bluetooth.
    case find(UUID, Data)
    case deviceStatusRequested(UUID)
    case deviceStatus(UUID, String, String, String, UInt64)
    /// A feature message from a trusted device: the device, the feature, and its JSON (protocol.md).
    case feature(UUID, String, String)
    /// A browser asked for the screen: start, stop, keyframe, quality, or stats (JSON).
    case webScreen(String)
    /// A browser sent validated remote input (JSON).
    case webInput(String)
    /// A browser asked to accept or stop its camera/microphone as this computer's source (JSON).
    case webMedia(String)
    /// A browser asked to start or stop the computer's sound ("start" or "stop").
    case webSound(String)
    case other
}

public enum NexusError: Error, Equatable, Sendable {
    case notImplemented
    case unsupported
    case permissionRequired(String)
    case invalidArgument(String)
    case io(String)
    case protocolError(String)

    /// The other device is closed or off the network: worth a log line, not a red error during background sync.
    public var isUnreachable: Bool {
        switch self {
        case .io(let message), .invalidArgument(let message):
            return networkMessage(message.lowercased()) != nil || message.lowercased().contains("not on this network")
        default:
            return false
        }
    }

    public var userMessage: String {
        switch self {
        case .notImplemented:
            return String(localized: "This feature is not available yet.")
        case .unsupported:
            return String(localized: "This device cannot do that.")
        case .permissionRequired:
            return String(localized: "macOS permission is required.")
        case .invalidArgument(let message):
            return sanitized(message, fallback: String(localized: "That request was not valid."))
        case .io(let message):
            return sanitized(message, fallback: String(localized: "The transfer could not be completed."))
        case .protocolError:
            return String(localized: "The other device stopped the transfer.")
        }
    }
}

private func sanitized(_ message: String, fallback: String) -> String {
    var message = message
    let prefix = "invalid argument: "
    if message.lowercased().hasPrefix(prefix) {
        message.removeFirst(prefix.count)
    }
    let lower = message.lowercased()
    if lower.contains("panic") || lower.contains("rust") || message.contains("/") {
        return fallback
    }
    if let network = networkMessage(lower) {
        return network
    }
    // The core writes English. A message the Russian table knows is shown in Russian; any other stays as it is.
    return message.isEmpty ? fallback : String(localized: String.LocalizationValue(message))
}

/// Socket errors in words a person can act on. The other app is closed, or the device is off the network.
public func networkMessage(_ lower: String) -> String? {
    if lower.contains("connection refused") || lower.contains("os error 61") || lower.contains("os error 111") || lower.contains("os error 10061") {
        return String(localized: "The other device is not answering. Open Nexus on it and try again.")
    }
    if lower.contains("timed out") || lower.contains("os error 60") || lower.contains("os error 110") || lower == "timeout" {
        return String(localized: "The other device did not answer in time.")
    }
    if lower.contains("host is down") || lower.contains("no route to host") || lower.contains("network is unreachable") || lower.contains("os error 64") || lower.contains("os error 65") || lower.contains("os error 51") {
        return String(localized: "The other device is not on this network.")
    }
    if lower.contains("connection reset") || lower.contains("broken pipe") || lower.contains("os error 54") || lower.contains("os error 32") {
        return String(localized: "The connection to the other device dropped.")
    }
    return nil
}

public enum NexusMediaEvent: Sendable {
    case opened(device: UUID?, video: Bool, audio: Bool, maxWidth: UInt32, maxHeight: UInt32, maxFps: UInt32)
    case ready(width: UInt32, height: UInt32, fps: UInt32, sampleRate: UInt32, channels: UInt32)
    case video(timestampUs: UInt64, keyframe: Bool, bytes: Data)
    case audio(timestampUs: UInt64, bytes: Data)
    case stopped(reason: String)
    /// The core dropped stale video from this Mac's own capture and wants the next frame to be a keyframe.
    case keyframeWanted
    /// Media streaming: a computer started playing its sound here, then its PCM blocks, then the end.
    case streamOpened(device: UUID?, sampleRate: UInt32, channels: UInt32)
    case streamAudio(timestampUs: UInt64, bytes: Data)
    case streamStopped(reason: String)
}

/// Where the core's callback threads hand their events: the handlers and how to call them, apart from the
/// client. The client itself used to be handed over unretained. When its last owner let go, `deinit` waited for
/// those threads while one of them could be retaining the client that was already being destroyed; and a thread
/// that held the last reference would run `deinit` on itself and wait for itself. The callback threads now touch
/// only this object, which the core holds retained until the callbacks are cleared.
private final class Deliveries: @unchecked Sendable {
    private let lock = NSLock()
    private var onEvent: (@Sendable (NexusEventModel) -> Void)?
    private var onMedia: (@Sendable (NexusMediaEvent) -> Void)?
    private var onMain = true

    var deliverOnMain: Bool {
        get { locked { onMain } }
        set { locked { onMain = newValue } }
    }

    var eventHandler: (@Sendable (NexusEventModel) -> Void)? {
        get { locked { onEvent } }
        set { locked { onEvent = newValue } }
    }

    var mediaHandler: (@Sendable (NexusMediaEvent) -> Void)? {
        get { locked { onMedia } }
        set { locked { onMedia = newValue } }
    }

    func event(_ event: NexusEventModel) {
        let (handler, main) = locked { (onEvent, onMain) }
        deliver(handler, event, onMain: main)
    }

    func media(_ event: NexusMediaEvent) {
        let (handler, main) = locked { (onMedia, onMain) }
        deliver(handler, event, onMain: main)
    }

    private func deliver<Value: Sendable>(_ handler: (@Sendable (Value) -> Void)?, _ value: Value, onMain: Bool) {
        guard let handler else { return }
        if onMain {
            DispatchQueue.main.async {
                handler(value)
            }
        } else {
            handler(value)
        }
    }

    private func locked<Result>(_ body: () -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class WebPolicyBox: @unchecked Sendable {
    let allows: @Sendable (Int32, UUID) -> Bool

    init(_ allows: @escaping @Sendable (Int32, UUID) -> Bool) {
        self.allows = allows
    }
}

private let webPolicyCallback: @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<NexusUuid>?) -> Int32 = { context, kind, device in
    guard let context, let device else { return 0 }
    let box = Unmanaged<WebPolicyBox>.fromOpaque(context).takeUnretainedValue()
    return box.allows(kind, UUID(uuid: device.pointee.bytes)) ? 1 : 0
}

public final class NexusClient: @unchecked Sendable {
    private var core: OpaquePointer?
    private let deliveries = Deliveries()
    /// The core's retain on `deliveries` while the callbacks are installed.
    private var installed: Unmanaged<Deliveries>?
    private var webPolicy: Unmanaged<WebPolicyBox>?
    public var deliverOnMain: Bool {
        get { deliveries.deliverOnMain }
        set { deliveries.deliverOnMain = newValue }
    }
    public var onEvent: (@Sendable (NexusEventModel) -> Void)? {
        get { deliveries.eventHandler }
        set { deliveries.eventHandler = newValue }
    }
    public var onMedia: (@Sendable (NexusMediaEvent) -> Void)? {
        get { deliveries.mediaHandler }
        set { deliveries.mediaHandler = newValue }
    }

    public init(
        dataDirectory: URL,
        deviceName: String,
        saveDirectory: URL,
        autoAcceptPairing: Bool = false,
        autoAcceptFiles: Bool = false,
        loopbackOnly: Bool = false
    ) throws {
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        let created = dataDirectory.path.withCString { data in
            deviceName.withCString { name in
                saveDirectory.path.withCString { save in
                    nexus_core_create(data, name, save, autoAcceptPairing ? 1 : 0, autoAcceptFiles ? 1 : 0, loopbackOnly ? 1 : 0)
                }
            }
        }
        guard let created else { throw NexusError.io(String(localized: "Nexus could not open its data.")) }
        core = created
    }

    deinit {
        shutdown()
    }

    public func start() throws {
        installCallback()
        var port: UInt16 = 0
        try check(nexus_core_start(core, &port))
    }

    public var listeningPort: UInt16 {
        nexus_core_listening_port(core)
    }

    public func stop() {
        guard let core else { return }
        var result = nexus_core_stop(core)
        releaseMessage(&result)
    }

    /// Settings › Uninstall Nexus: removes the device key from the keychain, identity.json, and the trust list.
    /// Shut down every client on `dataDirectory` first. Returns the core's English sentence on failure.
    public static func forgetIdentity(dataDirectory: URL) -> String? {
        let result = nexus_forget_identity(dataDirectory.path)
        let text = result.message.map { String(cString: $0) } ?? ""
        if let message = result.message {
            nexus_string_free(message)
        }
        return result.status == NEXUS_OK ? nil : (text.isEmpty ? "The device key could not be removed." : text)
    }

    public func shutdown() {
        guard let core else { return }
        self.core = nil
        var stopped = nexus_core_stop(core)
        releaseMessage(&stopped)
        // Clearing a callback waits for its thread, so nothing uses `deliveries` from there after this.
        nexus_set_event_callback(core, nil, nil)
        nexus_set_media_callback(core, nil, nil)
        nexus_web_set_policy(core, nil, nil)
        installed?.release()
        installed = nil
        nexus_core_destroy(core)
        webPolicy?.release()
        webPolicy = nil
    }

    /// Installs the app's clipboard policy for Nexus Web. The closure may run on a core thread.
    public func webSetPolicy(_ allows: (@Sendable (Int32, UUID) -> Bool)?) {
        guard let core else { return }
        nexus_web_set_policy(core, nil, nil)
        webPolicy?.release()
        webPolicy = nil
        guard let allows else { return }
        let box = WebPolicyBox(allows)
        let pointer = Unmanaged.passRetained(box)
        webPolicy = pointer
        nexus_web_set_policy(core, webPolicyCallback, pointer.toOpaque())
    }

    public func devicePublicKey() throws -> Data {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not read this Mac.")) }
        var bytes = [UInt8](repeating: 0, count: 65)
        let result = bytes.withUnsafeMutableBufferPointer { buffer in
            nexus_device_public_key(core, buffer.baseAddress)
        }
        try check(result)
        return Data(bytes)
    }

    /// The key of one screen or pointer session with a trusted device. The core refuses a blocked or removed one.
    public func udpKey(_ id: UUID, context: Data) throws -> Data {
        guard let core, !context.isEmpty else { throw NexusError.io(String(localized: "Nexus could not read this Mac.")) }
        var device = NexusUuid(bytes: id.uuid)
        var output = [UInt8](repeating: 0, count: 32)
        try context.withUnsafeBytes { raw in
            try output.withUnsafeMutableBufferPointer { buffer in
                try check(nexus_udp_key(core, &device, raw.bindMemory(to: UInt8.self).baseAddress, context.count, buffer.baseAddress))
            }
        }
        return Data(output)
    }

    static func bytes(hex: String) -> Data {
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex, let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) {
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return Data() }
            data.append(byte)
            index = next
        }
        return data
    }

    public func sealFind(play: Bool) throws -> Data {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not read this Mac.")) }
        var bytes = [UInt8](repeating: 0, count: Int(NEXUS_FIND_PACKET))
        let result = bytes.withUnsafeMutableBufferPointer { buffer in
            nexus_find_seal(core, play ? 1 : 0, buffer.baseAddress, buffer.count)
        }
        try check(result)
        return Data(bytes)
    }

    /// Sends a sealed Find device packet over the LAN session. Bluetooth sends the same packet on its own.
    public func sendFind(_ packet: Data, to peer: UUID) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not read this Mac.")) }
        var id = NexusUuid(bytes: peer.uuid)
        let result = packet.withUnsafeBytes { raw in
            nexus_find_send(core, &id, raw.bindMemory(to: UInt8.self).baseAddress, packet.count)
        }
        try check(result)
    }

    public func openFind(_ packet: Data) throws -> Bool {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not read this Mac.")) }
        var play: Int32 = 0
        let result = packet.withUnsafeBytes { raw in
            nexus_find_open(core, raw.bindMemory(to: UInt8.self).baseAddress, packet.count, &play)
        }
        try check(result)
        return play != 0
    }

    /// Opens a Find packet and gives the trusted device that sealed it as well.
    public func openFindFrom(_ packet: Data) throws -> (play: Bool, sender: UUID) {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not read this Mac.")) }
        var play: Int32 = 0
        var sender = NexusUuid()
        let result = packet.withUnsafeBytes { raw in
            nexus_find_open_from(core, raw.bindMemory(to: UInt8.self).baseAddress, packet.count, &play, &sender)
        }
        try check(result)
        return (play != 0, UUID(uuid: sender.bytes))
    }

    public func identity() throws -> (id: UUID, name: String, fingerprint: String) {
        var text: UnsafeMutablePointer<CChar>?
        try check(nexus_identity_text(core, &text))
        let value = take(text)
        let parts = value.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let id = UUID(uuidString: parts[0]) else {
            throw NexusError.io(String(localized: "Nexus could not read this Mac."))
        }
        return (id, parts[1], parts[2])
    }

    public func devices() throws -> [NexusDevice] {
        var list = NexusPeerList(items: nil, count: 0)
        try check(nexus_discover(core, &list))
        defer { nexus_peer_list_free(list) }
        guard let items = list.items else { return [] }
        return (0..<list.count).map { index in
            let peer = items[index]
            return NexusDevice(
                id: UUID(uuid: peer.device_id.bytes),
                name: copy(peer.name),
                platform: copy(peer.platform),
                host: copy(peer.host),
                port: peer.port,
                fingerprint: copy(peer.fingerprint),
                capabilities: copy(peer.capabilities).split(separator: ",").map { String($0) }.filter { !$0.isEmpty },
                trust: trust(peer.trust),
                online: peer.online != 0,
                bluetooth: peer.bluetooth != 0,
                lan: peer.lan != 0
            )
        }
    }

    public func trusted() throws -> [(id: UUID, name: String, fingerprint: String, state: NexusTrust, platform: String)] {
        var text: UnsafeMutablePointer<CChar>?
        try check(nexus_trusted_text(core, &text))
        let value = take(text)
        if value.isEmpty { return [] }
        return value.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 4, let id = UUID(uuidString: parts[0]) else { return nil }
            let platform = parts.count >= 5 ? parts[4] : ""
            return (id, parts[1], parts[2], NexusTrust(rawValue: parts[3]) ?? .unknown, platform)
        }
    }

    public func noteNearby(id: UUID, name: String, platform: String, fingerprint: String) throws {
        try noteNearbyAt(id: id, name: name, platform: platform, fingerprint: fingerprint, hosts: "", listenPort: 0, source: .bluetooth)
    }

    public func noteNearbyAt(id: UUID, name: String, platform: String, fingerprint: String, hosts: String, listenPort: UInt16, source: NearbySource) throws {
        var device = NexusUuid(bytes: id.uuid)
        try name.withCString { name in
            try platform.withCString { platform in
                try fingerprint.withCString { fingerprint in
                    try hosts.withCString { hosts in
                        try check(nexus_note_nearby_at(core, &device, name, platform, fingerprint, hosts, listenPort, source.rawValue))
                    }
                }
            }
        }
    }

    /// The rotating id to announce instead of the device id. It changes every 15 minutes and with the
    /// network, so ask again before each announcement.
    public func presenceID() -> UUID? {
        var out = NexusUuid(bytes: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        guard (try? check(nexus_presence_id(core, &out))) != nil else { return nil }
        return UUID(uuid: out.bytes)
    }

    /// The trusted device behind an announced id. Anyone else's id comes back unchanged.
    public func resolvePresence(_ id: UUID) -> UUID {
        var seen = NexusUuid(bytes: id.uuid)
        var out = NexusUuid(bytes: id.uuid)
        guard (try? check(nexus_resolve_presence(core, &seen, &out))) != nil else { return id }
        return UUID(uuid: out.bytes)
    }

    public func presenceRefreshCandidate() -> UUID? {
        var seen = NexusUuid()
        guard (try? check(nexus_presence_refresh_candidate(core, &seen))) != nil else { return nil }
        let id = UUID(uuid: seen.bytes)
        return id == UUID(uuid: NexusUuid().bytes) ? nil : id
    }

    public func beginDirectPair(_ id: UUID, outgoing: Bool, refresh: Bool = false) throws -> UUID {
        var seen = NexusUuid(bytes: id.uuid)
        var attempt = NexusUuid()
        let mode: Int32 = (refresh ? 2 : 0) + (outgoing ? 1 : 0)
        try check(nexus_direct_pair_begin(core, &seen, mode, &attempt))
        return UUID(uuid: attempt.bytes)
    }

    public func pairDirect(_ id: UUID, input: Data, limit: Int = 19) throws -> (Data, UUID?) {
        var attempt = NexusUuid(bytes: id.uuid)
        var peer = NexusUuid()
        var output = [UInt8](repeating: 0, count: min(128, max(19, limit)))
        var count = 0
        try input.withUnsafeBytes {
            try check(nexus_direct_pair_io_limited(core, &attempt, $0.bindMemory(to: UInt8.self).baseAddress, input.count, &output, output.count, &count, &peer))
        }
        let done = UUID(uuid: peer.bytes)
        return (Data(output.prefix(count)), done == UUID(uuid: NexusUuid().bytes) ? nil : done)
    }

    public func openDirect(_ id: UUID, local: [UInt8], host: [UInt8]) throws -> UUID {
        guard local.count == 4, host.count == 4 else { throw URLError(.badURL) }
        var attempt = NexusUuid(bytes: id.uuid)
        var peer = NexusUuid()
        try check(nexus_direct_open(core, &attempt, local, host, &peer))
        return UUID(uuid: peer.bytes)
    }

    public enum DirectPlan: Int32, Sendable { case unavailable, lan, apple, host, join, joinWindows, connected }

    public func directPlan(_ id: UUID) -> DirectPlan {
        var peer = NexusUuid(bytes: id.uuid)
        return DirectPlan(rawValue: nexus_direct_plan(core, &peer)) ?? .unavailable
    }

    public func pollDirect(_ id: UUID, busy: Bool) -> Bool {
        var peer = NexusUuid(bytes: id.uuid)
        return nexus_direct_poll(core, &peer, busy ? 1 : 0) == 1
    }

    public func directActive(_ id: UUID) -> Bool {
        var peer = NexusUuid(bytes: id.uuid)
        return nexus_direct_active(core, &peer) == 1
    }

    /// Route, open connections and measured round-trip for one device. Never blocks.
    public func quality(_ id: UUID) -> NexusConnectionQuality? {
        var peer = NexusUuid(bytes: id.uuid)
        var raw = NexusQuality()
        guard (try? check(nexus_quality(core, &peer, &raw))) != nil else { return nil }
        return Self.connectionQuality(raw)
    }

    /// Connects the session if needed and sends a ping. Blocks; call off the UI thread.
    public func measureQuality(_ id: UUID) throws -> NexusConnectionQuality {
        var peer = NexusUuid(bytes: id.uuid)
        var raw = NexusQuality()
        try check(nexus_quality_measure(core, &peer, &raw))
        return Self.connectionQuality(raw)
    }

    private static func connectionQuality(_ raw: NexusQuality) -> NexusConnectionQuality {
        NexusConnectionQuality(
            route: DirectPlan(rawValue: raw.route) ?? .unavailable,
            direct: raw.direct != 0,
            lan: raw.lan != 0,
            bluetooth: raw.bluetooth != 0,
            online: raw.online != 0,
            session: raw.session != 0,
            rttMs: raw.rtt_ms,
            resumes: raw.resumes,
            resumeFailures: raw.resume_failures
        )
    }

    public func closeDirect(_ id: UUID) {
        var peer = NexusUuid(bytes: id.uuid)
        nexus_direct_close(core, &peer)
    }

    public func beginDirectHost(_ id: UUID) throws -> (UUID, Data) {
        var peer = NexusUuid(bytes: id.uuid)
        var attempt = NexusUuid()
        var packet = [UInt8](repeating: 0, count: 17)
        try check(nexus_direct_begin(core, &peer, 1, &attempt, &packet))
        return (UUID(uuid: attempt.bytes), Data(packet))
    }

    public func beginDirectClient(_ id: UUID) throws -> UUID {
        var peer = NexusUuid(bytes: id.uuid)
        var attempt = NexusUuid()
        var packet = [UInt8](repeating: 0, count: 17)
        try check(nexus_direct_begin(core, &peer, 0, &attempt, &packet))
        return UUID(uuid: attempt.bytes)
    }

    public func directStep(_ id: UUID, packet: Data) throws -> Data {
        var attempt = NexusUuid(bytes: id.uuid)
        var reply = [UInt8](repeating: 0, count: 17)
        try packet.withUnsafeBytes {
            try check(nexus_direct_step(core, &attempt, $0.bindMemory(to: UInt8.self).baseAddress, packet.count, &reply))
        }
        return reply[0] == 0 ? Data() : Data(reply)
    }

    public func directCredentials(_ id: UUID) throws -> (ssid: String, password: String) {
        var attempt = NexusUuid(bytes: id.uuid)
        var ssid = [UInt8](repeating: 0, count: 33)
        var password = [UInt8](repeating: 0, count: 33)
        defer {
            ssid.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
            password.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) }
        }
        try check(nexus_direct_credentials(core, &attempt, &ssid, &password))
        return (String(decoding: ssid.prefix { $0 != 0 }, as: UTF8.self), String(decoding: password.prefix(32), as: UTF8.self))
    }

    public func cancelDirect(_ id: UUID) {
        var attempt = NexusUuid(bytes: id.uuid)
        nexus_direct_cancel(core, &attempt)
    }

    public func connectDevice(_ id: UUID) throws -> UUID {
        var device = NexusUuid(bytes: id.uuid)
        var peer = NexusUuid(bytes: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        try check(nexus_connect_device(core, &device, &peer))
        return UUID(uuid: peer.bytes)
    }

    public func connect(host: String, port: UInt16) throws -> UUID {
        var id = NexusUuid(bytes: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        try host.withCString { host in
            try check(nexus_connect(core, host, port, &id))
        }
        return UUID(uuid: id.bytes)
    }

    public func setCapabilities(_ names: String) throws {
        try names.withCString { names in
            try check(nexus_set_capabilities(core, names))
        }
    }

    public func sendClipboard(_ text: String, to peer: UUID) throws {
        var id = NexusUuid(bytes: peer.uuid)
        try text.withCString { text in
            try check(nexus_send_clipboard(core, &id, text))
        }
    }

    public func requestDeviceStatus(from peer: UUID) throws {
        var id = NexusUuid(bytes: peer.uuid)
        try check(nexus_request_device_status(core, &id))
    }

    public func replyDeviceStatus(to peer: UUID, model: String, system: String, percent: Int?, state: String) throws {
        var id = NexusUuid(bytes: peer.uuid)
        let percent = Int32(percent ?? -1)
        try model.withCString { model in
            try system.withCString { system in
                try state.withCString { state in
                    try check(nexus_reply_device_status(core, &id, model, system, percent, state))
                }
            }
        }
    }

    public func sendClipboardImage(_ data: Data, to peer: UUID) throws {
        var id = NexusUuid(bytes: peer.uuid)
        try data.withUnsafeBytes { raw in
            let pointer = raw.bindMemory(to: UInt8.self).baseAddress
            try check(nexus_send_clipboard_image(core, &id, pointer, data.count))
        }
    }

    public func sendFile(path: String, to peer: UUID) throws -> String {
        var id = NexusUuid(bytes: peer.uuid)
        var sha: UnsafeMutablePointer<CChar>?
        try path.withCString { path in
            try check(nexus_send_file(core, &id, path, &sha))
        }
        return take(sha)
    }

    /// Sends what was dragged across the screen edge with Shared pointer, in one transfer.
    public func sendDrag(paths: [String], drag: UUID, to peer: UUID) throws {
        var id = NexusUuid(bytes: peer.uuid)
        var dragId = NexusUuid(bytes: drag.uuid)
        let strings = paths.map { strdup($0) }
        defer { strings.forEach { free($0) } }
        let pointers: [UnsafePointer<CChar>?] = strings.map { UnsafePointer($0) }
        try pointers.withUnsafeBufferPointer { buffer in
            try check(nexus_send_drag(core, &id, &dragId, buffer.baseAddress, buffer.count))
        }
    }

    public func cancelTransfer() {
        nexus_cancel(core)
    }

    public func cancelTransfer(_ id: UUID) {
        var transfer = NexusUuid(bytes: id.uuid)
        nexus_cancel_transfer(core, &transfer)
    }

    public func decidePairing(device: UUID, accept: Bool) throws {
        var id = NexusUuid(bytes: device.uuid)
        try check(nexus_decide_pairing(core, &id, accept ? 1 : 0))
    }

    public func decideTransfer(id: UUID, accept: Bool) throws {
        var transfer = NexusUuid(bytes: id.uuid)
        try check(nexus_decide_transfer(core, &transfer, accept ? 1 : 0))
    }

    public func rename(_ name: String) throws {
        try name.withCString { name in
            try check(nexus_rename(core, name))
        }
    }

    public func setSaveDirectory(_ url: URL) throws {
        try url.path.withCString { path in
            try check(nexus_set_save_dir(core, path))
        }
    }

    public func removeTrust(_ id: UUID) throws {
        var device = NexusUuid(bytes: id.uuid)
        try check(nexus_remove_trust(core, &device))
    }

    public func block(_ id: UUID) throws {
        var device = NexusUuid(bytes: id.uuid)
        try check(nexus_block(core, &device))
    }

    public func callFeature(_ name: String) throws {
        try name.withCString { name in
            try check(nexus_call_feature(core, name))
        }
    }

    public func openMedia(host: String, port: UInt16, video: Bool, audio: Bool, maxWidth: UInt16, maxHeight: UInt16, maxFps: UInt16) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus is not running.")) }
        try host.withCString { host in
            try check(nexus_media_open(core, host, port, video ? 1 : 0, audio ? 1 : 0, maxWidth, maxHeight, maxFps))
        }
    }

    public func mediaReady(width: UInt16, height: UInt16, fps: UInt16, sampleRate: UInt32, channels: UInt16) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus is not running.")) }
        try check(nexus_media_ready(core, width, height, fps, sampleRate, channels))
    }

    public func sendMedia(video: Bool, flags: UInt16, timestampUs: UInt64, bytes: Data) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus is not running.")) }
        let result = bytes.withUnsafeBytes { raw in
            nexus_media_send(core, video ? 1 : 0, flags, timestampUs, raw.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        try check(result)
    }

    /// Sends one feature message (JSON, see protocol.md). The core checks the schema and the peer.
    public func sendFeature(_ json: String, to peer: UUID) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus is not running.")) }
        var id = NexusUuid(bytes: peer.uuid)
        try json.withCString { json in
            try check(nexus_send_feature(core, &id, json))
        }
    }

    /// Media streaming: play this device's sound on a phone. PCM Int16, interleaved.
    public func openStream(host: String, port: UInt16, sampleRate: UInt32, channels: UInt16) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus is not running.")) }
        try host.withCString { host in
            try check(nexus_stream_open(core, host, port, sampleRate, channels))
        }
    }

    public func sendStream(timestampUs: UInt64, bytes: Data) throws {
        guard let core, !bytes.isEmpty else { return }
        let result = bytes.withUnsafeBytes { raw in
            nexus_stream_send(core, timestampUs, raw.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        try check(result)
    }

    public func stopStream() {
        guard let core else { return }
        nexus_stream_stop(core)
    }

    public func stopMedia() {
        guard let core else { return }
        nexus_media_stop(core)
    }

    private func installCallback() {
        guard let core else { return }
        let retained = Unmanaged.passRetained(deliveries)
        let user = retained.toOpaque()
        nexus_set_event_callback(core, { event, user in
            guard let event, let user else { return }
            Unmanaged<Deliveries>.fromOpaque(user).takeUnretainedValue().event(NexusClient.copyEvent(event.pointee))
        }, user)
        nexus_set_media_callback(core, { event, user in
            guard let event, let user else { return }
            Unmanaged<Deliveries>.fromOpaque(user).takeUnretainedValue().media(NexusClient.copyMedia(event.pointee))
        }, user)
        // Installing the new callbacks waited for the old threads, so the earlier retain can go.
        installed?.release()
        installed = retained
    }

    private static func mediaDevice(from bytes: Data) -> UUID? {
        guard bytes.count == MemoryLayout<uuid_t>.size else { return nil }
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    private static func copyMedia(_ event: NexusMediaC) -> NexusMediaEvent {
        let bytes = event.len == 0 || event.bytes == nil ? Data() : Data(bytes: event.bytes, count: event.len)
        switch event.kind {
        case NEXUS_MEDIA_OPENED:
            return .opened(
                device: mediaDevice(from: bytes),
                video: event.flags & 1 != 0,
                audio: event.flags & 2 != 0,
                maxWidth: event.width,
                maxHeight: event.height,
                maxFps: event.fps
            )
        case NEXUS_MEDIA_KEYFRAME:
            return .keyframeWanted
        case NEXUS_MEDIA_READY:
            return .ready(
                width: event.width,
                height: event.height,
                fps: event.fps,
                sampleRate: event.sample_rate,
                channels: event.channels
            )
        case NEXUS_MEDIA_VIDEO:
            return .video(timestampUs: event.timestamp_us, keyframe: event.flags & 1 != 0, bytes: bytes)
        case NEXUS_MEDIA_AUDIO:
            return .audio(timestampUs: event.timestamp_us, bytes: bytes)
        case NEXUS_MEDIA_STREAM_OPENED:
            return .streamOpened(device: mediaDevice(from: bytes), sampleRate: event.sample_rate, channels: event.channels)
        case NEXUS_MEDIA_STREAM_AUDIO:
            return .streamAudio(timestampUs: event.timestamp_us, bytes: bytes)
        case NEXUS_MEDIA_STREAM_STOPPED:
            return .streamStopped(reason: String(data: bytes, encoding: .utf8) ?? "")
        default:
            let reason = String(data: bytes, encoding: .utf8) ?? ""
            return .stopped(reason: reason)
        }
    }

    private static func copyEvent(_ event: NexusEvent) -> NexusEventModel {
        let device = UUID(uuid: event.device_id.bytes)
        let transfer = UUID(uuid: event.transfer_id.bytes)
        let name = copy(event.name)
        let platform = copy(event.platform)
        let fingerprint = copy(event.fingerprint)
        let sha = copy(event.sha256)
        let message = copy(event.message)
        switch event.kind {
        case NEXUS_EVENT_DEVICE_FOUND:
            return .deviceFound(device, name, platform)
        case NEXUS_EVENT_DEVICE_LOST:
            return .deviceLost(device)
        case NEXUS_EVENT_PAIRING_REQUESTED:
            return .pairingRequested(device, name, platform, fingerprint, message)
        case NEXUS_EVENT_PAIRING_CODE:
            return .pairingCode(device, name, platform, message)
        case NEXUS_EVENT_PAIRING_COMPLETED:
            return .pairingCompleted(device)
        case NEXUS_EVENT_PAIRING_REJECTED:
            return .pairingRejected(device)
        case NEXUS_EVENT_TRUST_CHANGED:
            return .trustChanged(device, message)
        case NEXUS_EVENT_TRANSFER_REQUESTED:
            return .transferRequested(device, transfer, name, event.bytes_total)
        case NEXUS_EVENT_TRANSFER_PROGRESS, NEXUS_EVENT_OTHER:
            if event.kind == NEXUS_EVENT_TRANSFER_PROGRESS {
                return .transferProgress(NexusTransfer(
                    id: transfer,
                    peerID: device,
                    peerName: "",
                    fileName: name,
                    bytesDone: event.bytes_done,
                    bytesTotal: event.bytes_total,
                    speedBytesPerSecond: event.speed_bytes_per_second,
                    etaMilliseconds: event.eta_ms,
                    state: .transferring
                ))
            }
            return .other
        case NEXUS_EVENT_TRANSFER_COMPLETED:
            return .transferCompleted(transfer, sha, message.split(separator: "\n").map(String.init))
        case NEXUS_EVENT_TRANSFER_FAILED:
            return .transferFailed(transfer, sanitized(message, fallback: String(localized: "The transfer failed.")))
        case NEXUS_EVENT_TRANSFER_CANCELLED:
            return .transferCancelled(transfer)
        case NEXUS_EVENT_CLIPBOARD:
            return .clipboard(device, message)
        case NEXUS_EVENT_CLIPBOARD_IMAGE:
            return .clipboardImage(device, message)
        case NEXUS_EVENT_FIND:
            return .find(device, Self.bytes(hex: message))
        case NEXUS_EVENT_DRAG_FILES:
            return .dragFiles(device, transfer, message.split(separator: "\n").map(String.init))
        case NEXUS_EVENT_DEVICE_STATUS_REQUEST:
            return .deviceStatusRequested(device)
        case NEXUS_EVENT_DEVICE_STATUS:
            let percent = event.battery_percent < 0 ? UInt64.max : UInt64(event.battery_percent)
            return .deviceStatus(device, copy(event.model), copy(event.system_name), copy(event.battery_state), percent)
        case NEXUS_EVENT_FEATURE:
            return .feature(device, name, message)
        case NEXUS_EVENT_WEB_SCREEN:
            return .webScreen(message)
        case NEXUS_EVENT_WEB_INPUT:
            return .webInput(message)
        case NEXUS_EVENT_WEB_MEDIA:
            return .webMedia(message)
        case NEXUS_EVENT_WEB_SOUND:
            return .webSound(message)
        case NEXUS_EVENT_ERROR:
            return .error(sanitized(message, fallback: String(localized: "Something went wrong.")))
        default:
            return .other
        }
    }

    /// The local Nexus Web server: off by default, started only when the person turns it on.
    public func webStatus() -> NexusWebStatus? {
        guard let core, let pointer = nexus_web_status(core) else { return nil }
        defer { nexus_string_free(pointer) }
        return try? JSONDecoder().decode(NexusWebStatus.self, from: Data(String(cString: pointer).utf8))
    }

    /// Starts the server. Ports 0 keep the saved or default port; the choice is saved by the core.
    public func webStart(httpsPort: UInt16 = 0, bootstrapPort: UInt16 = 0, advertise: Bool = true) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        try check(nexus_web_start(core, httpsPort, bootstrapPort, advertise ? 1 : 0))
    }

    /// Starts Nexus Web only when the person left it on before quitting.
    public func webAutostart() throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        try check(nexus_web_autostart(core))
    }

    public func webStop() throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        try check(nexus_web_stop(core))
    }

    public func webRotateCode() -> NexusWebStatus? {
        guard let core, let pointer = nexus_web_rotate_code(core) else { return nil }
        defer { nexus_string_free(pointer) }
        return try? JSONDecoder().decode(NexusWebStatus.self, from: Data(String(cString: pointer).utf8))
    }

    public func webSetPermission(_ id: UUID, name: String, allowed: Bool) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        var device = NexusUuid(bytes: id.uuid)
        try check(nexus_web_set_permission(core, &device, name, allowed ? 1 : 0))
    }

    public func webDisconnect(_ id: UUID) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        var device = NexusUuid(bytes: id.uuid)
        try check(nexus_web_disconnect(core, &device))
    }

    public func webRevoke(_ id: UUID) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        var device = NexusUuid(bytes: id.uuid)
        try check(nexus_web_revoke(core, &device))
    }

    /// Stops the browser camera/microphone source and browser sound from the native Nexus Web panel.
    public func webStopBrowserMedia() throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        try check(nexus_web_stop_browser_media(core))
    }

    /// Sends one compressed H.264 Annex-B screen frame to Nexus Web browser viewers.
    public func webScreenFrame(data: Data, timestampUs: UInt64, keyframe: Bool, width: UInt16, height: UInt16, fps: UInt16) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        guard !data.isEmpty else { throw NexusError.invalidArgument("The screen frame is empty.") }
        let result = data.withUnsafeBytes { raw in
            nexus_web_screen_frame(core, raw.bindMemory(to: UInt8.self).baseAddress, data.count, timestampUs, keyframe ? 1 : 0, width, height, fps)
        }
        try check(result)
    }

    /// One PCM block of the browser microphone: Int16 mono 48 kHz.
    public func webMicrophone(timestampUs: UInt64, data: Data) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        guard !data.isEmpty else { throw NexusError.invalidArgument("The microphone block is empty.") }
        let result = data.withUnsafeBytes { raw in
            nexus_web_microphone(core, timestampUs, raw.bindMemory(to: UInt8.self).baseAddress, data.count)
        }
        try check(result)
    }

    /// One compressed H.264 Annex-B frame of the browser camera.
    public func webCameraFrame(data: Data, timestampUs: UInt64, keyframe: Bool, width: UInt16, height: UInt16) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        guard !data.isEmpty else { throw NexusError.invalidArgument("The camera frame is empty.") }
        let result = data.withUnsafeBytes { raw in
            nexus_web_camera_frame(core, timestampUs, keyframe ? 1 : 0, width, height, raw.bindMemory(to: UInt8.self).baseAddress, data.count)
        }
        try check(result)
    }

    /// One block of this computer's sound: Int16 stereo 48 kHz, for browsers listening to it.
    public func webSoundAudio(timestampUs: UInt64, data: Data) throws {
        guard let core else { throw NexusError.io(String(localized: "Nexus could not start.")) }
        guard !data.isEmpty else { throw NexusError.invalidArgument("The sound block is empty.") }
        let result = data.withUnsafeBytes { raw in
            nexus_web_sound_audio(core, timestampUs, raw.bindMemory(to: UInt8.self).baseAddress, data.count)
        }
        try check(result)
    }

    /// Tells connected browsers why the screen or remote control could not start.
    public func webReportError(code: String, message: String) throws {
        guard let core else { return }
        try code.withCString { codePointer in
            try message.withCString { messagePointer in
                try check(nexus_web_report_error(core, codePointer, messagePointer))
            }
        }
    }

    private func check(_ result: NexusResult) throws {
        var result = result
        if result.status == NEXUS_OK {
            releaseMessage(&result)
            return
        }
        let text = result.message.map { String(cString: $0) } ?? ""
        releaseMessage(&result)
        switch result.status {
        case NEXUS_NOT_IMPLEMENTED:
            throw NexusError.notImplemented
        case NEXUS_UNSUPPORTED:
            throw NexusError.unsupported
        case NEXUS_PERMISSION_REQUIRED:
            throw NexusError.permissionRequired(text)
        case NEXUS_INVALID_ARGUMENT:
            throw NexusError.invalidArgument(text)
        case NEXUS_PROTOCOL:
            throw NexusError.protocolError(text)
        default:
            throw NexusError.io(text)
        }
    }

    private func releaseMessage(_ result: inout NexusResult) {
        if let message = result.message {
            nexus_string_free(message)
            result.message = nil
        }
    }
}

private func copy(_ pointer: UnsafePointer<CChar>?) -> String {
    guard let pointer else { return "" }
    return String(cString: pointer)
}

private func copy(_ pointer: UnsafeMutablePointer<CChar>?) -> String {
    guard let pointer else { return "" }
    return String(cString: pointer)
}

private func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String {
    guard let pointer else { return "" }
    let value = String(cString: pointer)
    nexus_string_free(pointer)
    return value
}

private func trust(_ code: Int32) -> NexusTrust {
    switch code {
    case 1: return .trusted
    case 2: return .blocked
    default: return .unknown
    }
}
