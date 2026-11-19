import Darwin
import Foundation

public struct DesktopPeer: Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: UInt16
    /// "display" when the computer offers itself for a virtual display. Empty for a shared screen.
    public var mode: String

    public init(id: UUID, name: String, host: String, port: UInt16, mode: String = "") {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.mode = mode
    }
}

public struct DesktopRequest: Identifiable, Equatable {
    public let id = UUID()
    public var name: String
}

final class DesktopBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    var includeSelf = false
    var selfID: UUID?
    /// Turns a rotating announced id into a trusted computer's id.
    var resolve: ((UUID) -> UUID)?
    var onPeers: (([DesktopPeer]) -> Void)?
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var peers: [String: (peer: DesktopPeer, wave: Int)] = [:]
    private var wave = 0
    private var refreshing = false
    private var timer: Timer?
    private var drop: DispatchWorkItem?

    func start() {
        timer?.invalidate()
        browser.delegate = self
        browser.searchForServices(ofType: "_nexusrd._udp.", inDomain: "local.")
        // The next browse starts after resolve is allowed to finish, so this refresh does not cancel that drop.
        timer = Timer.scheduledTimer(withTimeInterval: 6, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func refresh() {
        wave += 1
        let current = wave
        refreshing = true
        browser.stop()
        services.removeAll()
        browser.delegate = self
        browser.searchForServices(ofType: "_nexusrd._udp.", inDomain: "local.")
        drop?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.wave == current else { return }
            let count = self.peers.count
            self.refreshing = false
            self.peers = self.peers.filter { $0.value.wave == current }
            if self.peers.count != count { self.publish() }
        }
        drop = work
        // resolve(withTimeout:) is 5 seconds. Dropping sooner removes a host that is still answering.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        drop?.cancel()
        browser.stop()
        services.removeAll()
        peers.removeAll()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        services.append(service)
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let tracked = services.contains { $0 === service }
        services.removeAll { $0 === service }
        // A restart of the browse reports the previous services as removed. Only a service from the current browse drops a host.
        if refreshing || !tracked { return }
        peers[service.name] = nil
        publish()
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let data = sender.addresses?.compactMap(ipv4).first else { return }
        let record = sender.txtRecordData().map { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
        let idText = record["id"].flatMap { String(data: $0, encoding: .utf8) }
        let seen = idText.flatMap(UUID.init(uuidString:)) ?? UUID()
        let id = resolve?(seen) ?? seen
        if !includeSelf, id == selfID { return }
        let name = record["name"].flatMap { String(data: $0, encoding: .utf8) } ?? sender.name
        let mode = record["mode"].flatMap { String(data: $0, encoding: .utf8) } ?? ""
        peers[sender.name] = (DesktopPeer(id: id, name: name, host: data.host, port: data.port, mode: mode), wave)
        publish()
    }

    private func publish() {
        let found = peers.values.map(\.peer).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        DispatchQueue.main.async { [weak self] in self?.onPeers?(found) }
    }
}

private func ipv4(_ data: Data) -> (host: String, port: UInt16)? {
    let address = data.withUnsafeBytes { raw -> sockaddr_in? in
        guard let base = raw.baseAddress, raw.count >= MemoryLayout<sockaddr_in>.size else { return nil }
        let pointer = base.assumingMemoryBound(to: sockaddr.self)
        guard pointer.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
        return raw.load(as: sockaddr_in.self)
    }
    guard let address else { return nil }
    return (DesktopSocket.host(address), UInt16(bigEndian: address.sin_port))
}

final class DesktopAdvertiser: NSObject, NetServiceDelegate {
    private var service: NetService?
    private var pending: (name: String, id: UUID, port: Int, mode: String)?
    private var token = 0
    private var attempts = 0
    private var retry: DispatchWorkItem?

    func publish(name: String, id: UUID, port: Int, mode: String = "") {
        token += 1
        attempts = 0
        pending = (name, id, port, mode)
        retry?.cancel()
        let current = token
        if service != nil {
            service?.stop()
            return
        }
        begin(current)
    }

    /// Announces the same service under a new rotating id.
    func rotate(id: UUID) {
        guard let pending, pending.id != id else { return }
        publish(name: pending.name, id: id, port: pending.port, mode: pending.mode)
    }

    func stop() {
        token += 1
        pending = nil
        attempts = 0
        retry?.cancel()
        service?.stop()
    }

    private func begin(_ current: Int) {
        guard current == token, let pending else { return }
        let service = NetService(domain: "local.", type: "_nexusrd._udp.", name: pending.name, port: Int32(pending.port))
        var record: [String: Data] = [
            "id": Data(pending.id.uuidString.utf8),
            "name": Data(pending.name.utf8),
        ]
        if !pending.mode.isEmpty {
            record["mode"] = Data(pending.mode.utf8)
        }
        service.setTXTRecord(NetService.data(fromTXTRecord: record))
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        service.publish()
        self.service = service
    }

    func netServiceDidPublish(_ sender: NetService) {
        attempts = 0
    }

    func netServiceDidStop(_ sender: NetService) {
        guard service === sender else { return }
        service = nil
        begin(token)
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        guard service === sender else { return }
        service = nil
        attempts += 1
        guard attempts < 4, pending != nil else { return }
        let current = token
        let work = DispatchWorkItem { [weak self] in self?.begin(current) }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }
}
