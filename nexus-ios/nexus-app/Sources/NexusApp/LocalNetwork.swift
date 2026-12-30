import Darwin
import Foundation
import Network

/// iOS resets a plain listening socket from the LAN. Peers connect here, and the
/// bytes are handed to the core on localhost, where the accept still works.
final class LanBridge {
    var onReady: ((UInt16) -> Void)?

    private let localPort: UInt16
    private let directPeer: ((Data) -> Bool)?
    private var listener: NWListener?
    private var links: [ObjectIdentifier: LanLink] = [:]
    private var enabled = true
    private var lastFailure = Date.distantPast

    init(localPort: UInt16, directPeer: ((Data) -> Bool)? = nil) {
        self.localPort = localPort
        self.directPeer = directPeer
    }

    func start() {
        enabled = true
        openListener()
    }

    /// iOS drops the listening socket while the app is suspended and leaves the
    /// listener object in place. `start` would then keep the dead socket.
    func restart() {
        replaceListener()
        start()
    }

    func suspend() {
        enabled = false
        replaceListener()
    }

    private func openListener() {
        guard listener == nil, localPort != 0, let local = NWEndpoint.Port(rawValue: localPort) else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if directPeer != nil { parameters.requiredInterfaceType = .wifi }
        guard let listener = try? NWListener(using: parameters) else { return }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard let port = self.listener?.port?.rawValue, port != 0 else { return }
                self.onReady?(port)
            case .failed:
                guard self.enabled, Date().timeIntervalSince(self.lastFailure) > 2 else { return }
                self.lastFailure = Date()
                self.listener = nil
                self.openListener()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] incoming in
            self?.take(incoming, local: local)
        }
        listener.start(queue: .main)
    }

    private func replaceListener() {
        let old = listener
        listener = nil
        old?.stateUpdateHandler = nil
        old?.newConnectionHandler = nil
        old?.cancel()
        for link in links.values {
            link.stop()
        }
        links.removeAll()
    }

    private func take(_ incoming: NWConnection, local: NWEndpoint.Port) {
        if let directPeer {
            guard case let .hostPort(.ipv4(address), _) = incoming.endpoint, directPeer(address.rawValue) else {
                incoming.cancel()
                return
            }
        }
        let outgoing = NWConnection(host: "127.0.0.1", port: local, using: .tcp)
        let link = LanLink(incoming: incoming, outgoing: outgoing)
        let key = ObjectIdentifier(link)
        links[key] = link
        link.onDone = { [weak self] in
            DispatchQueue.main.async {
                self?.links[key] = nil
            }
        }
        link.start()
    }
}

/// DNS-SD callbacks stay off the main thread. A resume otherwise replays every peer there.
private let bonjourQueue = DispatchQueue(label: "nexus.bonjour")

/// System Bonjour. The core's own multicast socket does not receive announcements on iOS.
final class LanBrowser {
    var onPeer: ((UUID, String, String, String, String, UInt16) -> Void)?

    private let selfId: UUID
    private var browseService: DNSServiceRef?
    private var browseSource: DispatchSourceRead?
    private var names: Set<BonjourName> = []
    private var queries: [BonjourName: PeerResolve] = [:]
    private var resolved: [BonjourName: (UUID, String, String, String, String, UInt16)] = [:]
    private var timer: DispatchSourceTimer?
    private var monitor: NWPathMonitor?
    private var path: NWPath?
    private var networkKey: [String]?
    private var ticks = 0

    init(selfId: UUID) {
        self.selfId = selfId
    }

    func start() {
        bonjourQueue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    /// The browse socket dies across suspend. A later `start` used to return
    /// while `browseService` still pointed at that socket.
    func restart() {
        bonjourQueue.async { [weak self] in
            self?.stopOnQueue()
            self?.startOnQueue()
        }
    }

    func stop() {
        bonjourQueue.async { [self] in
            stopOnQueue()
        }
    }

    private func stopOnQueue() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
        ticks = 0
        monitor?.pathUpdateHandler = nil
        monitor?.cancel()
        monitor = nil
        path = nil
        networkKey = nil
        clearBrowseOnQueue()
    }

    private func clearBrowseOnQueue() {
        browseSource?.setEventHandler {}
        browseSource?.cancel()
        browseSource = nil
        if let browseService {
            DNSServiceRefDeallocate(browseService)
        }
        browseService = nil
        for query in queries.values {
            query.onDone = nil
            query.close()
        }
        queries.removeAll()
        names.removeAll()
        resolved.removeAll()
    }

    private func startOnQueue() {
        guard browseService == nil else { return }
        if timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: bonjourQueue)
            timer.schedule(deadline: .now() + 2, repeating: 2)
            timer.setEventHandler { [weak self] in
                self?.tick()
            }
            timer.resume()
            self.timer = timer
        }
        if monitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                self?.pathChanged(path)
            }
            monitor.start(queue: bonjourQueue)
            self.monitor = monitor
        }
        openBrowse()
    }

    private func openBrowse() {
        guard browseService == nil else { return }
        var service: DNSServiceRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = DNSServiceBrowse(&service, 0, 0, "_nexus._tcp", nil, { _, flags, interfaceIndex, errorCode, name, regtype, domain, context in
            guard errorCode == kDNSServiceErr_NoError, let context, let name, let regtype, let domain else { return }
            let browser = Unmanaged<LanBrowser>.fromOpaque(context).takeUnretainedValue()
            let added = (flags & DNSServiceFlags(kDNSServiceFlagsAdd)) != 0
            browser.note(
                added: added,
                interfaceIndex: interfaceIndex,
                name: String(cString: name),
                type: String(cString: regtype),
                domain: String(cString: domain)
            )
        }, context)
        guard error == kDNSServiceErr_NoError, let service else { return }
        browseService = service
        browseSource = watch(service)
    }

    /// Wi-Fi off or a change to another network drops every LAN sighting at once: a Bonjour browse
    /// result from the old interface does not always get a remove callback and would otherwise be
    /// re-emitted every two seconds forever, keeping a stale LAN route alive next to Bluetooth.
    private func pathChanged(_ path: NWPath) {
        self.path = path
        updateNetwork(path)
    }

    private func updateNetwork(_ path: NWPath) {
        let interfaces = path.availableInterfaces.map(\.name)
        var addresses: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&head) == 0, let head {
            defer { freeifaddrs(head) }
            var cursor: UnsafeMutablePointer<ifaddrs>? = head
            while let entry = cursor {
                let info = entry.pointee
                cursor = info.ifa_next
                let name = String(cString: info.ifa_name)
                guard interfaces.contains(name), let address = ipv4Text(info.ifa_addr) else { continue }
                addresses.append("\(name):\(address)/\(ipv4Text(info.ifa_netmask) ?? "")")
            }
        }
        let key = [String(describing: path.status)] + interfaces.sorted() + addresses.sorted()
        guard networkKey != key else { return }
        networkKey = key
        clearBrowseOnQueue()
        if path.status == .satisfied { openBrowse() }
    }

    private func note(added: Bool, interfaceIndex: UInt32, name: String, type: String, domain: String) {
        let sight = BonjourName(name: name, type: type, domain: domain, interfaceIndex: interfaceIndex)
        if !added {
            names.remove(sight)
            resolved[sight] = nil
            if let query = queries.removeValue(forKey: sight) {
                query.onDone = nil
                query.close()
            }
            return
        }
        names.insert(sight)
        resolve(sight)
    }

    private func tick() {
        // A switch between Wi-Fi networks can leave the available interface names unchanged.
        if let path { updateNetwork(path) }
        ticks += 1
        reemit()
        if ticks % 8 == 1 {
            refresh()
        }
    }

    /// A Bonjour answer is not repeated. The device list forgets a peer a few
    /// seconds after the last report, so keep handing the last answer across.
    private func reemit() {
        for (sight, peer) in resolved where names.contains(sight) {
            onPeer?(peer.0, peer.1, peer.2, peer.3, peer.4, peer.5)
        }
    }

    private func refresh() {
        for sight in names {
            resolve(sight)
        }
    }

    private func resolve(_ sight: BonjourName) {
        guard queries[sight] == nil else { return }
        let query = PeerResolve(sight: sight)
        queries[sight] = query
        query.onDone = { [weak self] query in
            self?.finish(query)
        }
        query.start()
        bonjourQueue.asyncAfter(deadline: .now() + 5) { [weak self, weak query] in
            guard let self, let query, self.queries[sight] === query else { return }
            query.onDone = nil
            self.queries[sight] = nil
            query.close()
            self.resolved[sight] = nil
        }
    }

    private func finish(_ query: PeerResolve) {
        queries[query.sight] = nil
        bonjourQueue.async {
            query.close()
        }
        guard query.port != 0, !query.hosts.isEmpty, let id = UUID(uuidString: query.deviceId), id != selfId else {
            resolved[query.sight] = nil
            return
        }
        let peer = (id, query.displayName, query.platform, query.fingerprint, query.hosts.joined(separator: ","), query.port)
        resolved[query.sight] = peer
        onPeer?(peer.0, peer.1, peer.2, peer.3, peer.4, peer.5)
    }

    private func watch(_ service: DNSServiceRef) -> DispatchSourceRead? {
        let fd = DNSServiceRefSockFD(service)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: bonjourQueue)
        source.setEventHandler {
            DNSServiceProcessResult(service)
        }
        source.resume()
        return source
    }
}

private struct BonjourName: Hashable {
    var name: String
    var type: String
    var domain: String
    var interfaceIndex: UInt32
}

private final class PeerResolve {
    let sight: BonjourName
    var onDone: ((PeerResolve) -> Void)?
    var deviceId = ""
    var displayName = ""
    var platform = ""
    var fingerprint = ""
    var port: UInt16 = 0
    var hosts: [String] = []

    private var resolveService: DNSServiceRef?
    private var resolveSource: DispatchSourceRead?
    private var addressService: DNSServiceRef?
    private var addressSource: DispatchSourceRead?
    private var addressStarted = false
    private var finished = false

    init(sight: BonjourName) {
        self.sight = sight
    }

    func start() {
        var service: DNSServiceRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = sight.name.withCString { name in
            sight.type.withCString { type in
                sight.domain.withCString { domain in
                    DNSServiceResolve(&service, 0, sight.interfaceIndex, name, type, domain, { _, _, _, errorCode, _, hosttarget, port, txtLen, txt, context in
                        guard let context else { return }
                        let query = Unmanaged<PeerResolve>.fromOpaque(context).takeUnretainedValue()
                        guard errorCode == kDNSServiceErr_NoError, let hosttarget else {
                            query.complete()
                            return
                        }
                        query.apply(host: String(cString: hosttarget), port: UInt16(bigEndian: port), txt: txt, length: Int(txtLen))
                    }, context)
                }
            }
        }
        guard error == kDNSServiceErr_NoError, let service else {
            complete()
            return
        }
        resolveService = service
        resolveSource = watch(service)
    }

    func close() {
        cancel(&resolveSource, &resolveService)
        cancel(&addressSource, &addressService)
    }

    private func apply(host: String, port: UInt16, txt: UnsafePointer<UInt8>?, length: Int) {
        guard !addressStarted else { return }
        addressStarted = true
        let pairs = txtPairs(txt, length)
        deviceId = pairs["id"] ?? ""
        displayName = pairs["name"].flatMap { $0.isEmpty ? nil : $0 } ?? sight.name
        platform = pairs["platform"] ?? ""
        fingerprint = pairs["fp"] ?? ""
        self.port = port
        var service: DNSServiceRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = host.withCString { host in
            DNSServiceGetAddrInfo(&service, 0, sight.interfaceIndex, DNSServiceProtocol(kDNSServiceProtocol_IPv4), host, { _, flags, _, errorCode, _, address, _, context in
                guard let context else { return }
                let query = Unmanaged<PeerResolve>.fromOpaque(context).takeUnretainedValue()
                if errorCode == kDNSServiceErr_NoError, flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0,
                   let text = ipv4Text(address), !query.hosts.contains(text) {
                    query.hosts.append(text)
                }
                if flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 {
                    query.complete()
                }
            }, context)
        }
        guard error == kDNSServiceErr_NoError, let service else {
            complete()
            return
        }
        addressService = service
        addressSource = watch(service)
    }

    private func complete() {
        guard !finished else { return }
        finished = true
        onDone?(self)
    }

    private func watch(_ service: DNSServiceRef) -> DispatchSourceRead? {
        let fd = DNSServiceRefSockFD(service)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: bonjourQueue)
        source.setEventHandler {
            DNSServiceProcessResult(service)
        }
        source.resume()
        return source
    }

    private func cancel(_ source: inout DispatchSourceRead?, _ service: inout DNSServiceRef?) {
        source?.cancel()
        source = nil
        if let service {
            DNSServiceRefDeallocate(service)
        }
        service = nil
    }
}

/// System mDNS on Wi-Fi. The process socket follows an exit node, so Windows
/// on the same subnet never sees that announcement and has no port to dial.
final class LanAdvertiser {
    private var service: DNSServiceRef?
    private var source: DispatchSourceRead?
    /// The rotating id from the core. The announcement never carries the device id or the key fingerprint.
    var presence: (() -> UUID?)?
    private var id = UUID()
    private var name = ""
    private var port: UInt16 = 0
    private var rotation: DispatchSourceTimer?

    func publish(name: String, port: UInt16) {
        bonjourQueue.async { [weak self] in
            guard let self, port != 0 else { return }
            if let next = self.presence?() {
                self.id = next
            }
            self.name = name
            self.port = port
            self.register()
            self.watchRotation()
        }
    }

    /// The core draws a new id every 15 minutes and on another network. Announce it once it changes.
    private func watchRotation() {
        guard rotation == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: bonjourQueue)
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler { [weak self] in
            guard let self, self.port != 0, self.service != nil, let next = self.presence?(), next != self.id else { return }
            self.id = next
            self.register()
        }
        timer.resume()
        rotation = timer
    }

    func stop() {
        bonjourQueue.async { [weak self] in
            guard let self else { return }
            self.source?.cancel()
            self.source = nil
            if let service = self.service {
                DNSServiceRefDeallocate(service)
            }
            self.service = nil
        }
    }

    func rename(_ name: String) {
        bonjourQueue.async { [weak self] in
            guard let self, self.port != 0, !name.isEmpty else { return }
            self.name = name
            self.register()
        }
    }

    private func register() {
        source?.cancel()
        source = nil
        if let service {
            DNSServiceRefDeallocate(service)
        }
        service = nil
        let record = txtRecord([
            ("id", id.uuidString.lowercased()),
            ("name", name),
            ("caps", "file-transfer,clipboard"),
            ("platform", "ios"),
        ])
        var created: DNSServiceRef?
        let index = if_nametoindex("en0")
        let instance = id.uuidString.lowercased()
        let error = record.withUnsafeBytes { raw in
            instance.withCString { instance in
                DNSServiceRegister(
                    &created,
                    0,
                    index,
                    instance,
                    "_nexus._tcp",
                    "local.",
                    nil,
                    port.bigEndian,
                    UInt16(record.count),
                    raw.baseAddress,
                    nil,
                    nil
                )
            }
        }
        guard error == kDNSServiceErr_NoError, let created else { return }
        service = created
        let fd = DNSServiceRefSockFD(created)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: bonjourQueue)
        source.setEventHandler { [weak self] in
            guard let service = self?.service else { return }
            DNSServiceProcessResult(service)
        }
        source.resume()
        self.source = source
    }
}

private func txtRecord(_ pairs: [(String, String)]) -> Data {
    var data = Data()
    for (key, value) in pairs {
        let item = Array("\(key)=\(value)".utf8)
        guard !item.isEmpty, item.count <= 255 else { continue }
        data.append(UInt8(item.count))
        data.append(contentsOf: item)
    }
    return data
}

private func txtPairs(_ record: UnsafePointer<UInt8>?, _ length: Int) -> [String: String] {
    guard let record, length > 0 else { return [:] }
    var pairs: [String: String] = [:]
    var index = 0
    while index < length {
        let size = Int(record[index])
        index += 1
        guard size > 0, index + size <= length else { break }
        let bytes = Data(bytes: record + index, count: size)
        index += size
        guard let text = String(data: bytes, encoding: .utf8) else { continue }
        let parts = text.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2 {
            pairs[parts[0]] = parts[1]
        }
    }
    return pairs
}

private func ipv4Text(_ address: UnsafePointer<sockaddr>?) -> String? {
    guard let address, address.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
    var ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    guard inet_ntop(AF_INET, &ip, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
    let text = String(cString: buffer)
    if text.isEmpty || text == "0.0.0.0" || text == "127.0.0.1" || text.hasPrefix("169.254.") {
        return nil
    }
    return text
}
