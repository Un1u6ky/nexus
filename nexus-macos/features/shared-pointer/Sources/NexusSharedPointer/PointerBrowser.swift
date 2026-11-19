import Darwin
import Foundation

struct PointerService: Equatable {
    var id: UUID
    var host: String
}

final class PointerBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    var selfID: UUID?
    /// Turns a rotating announced id into a trusted device's id.
    var resolve: ((UUID) -> UUID)?
    var onPeers: (([PointerService]) -> Void)?
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var peers: [String: (service: PointerService, wave: Int)] = [:]
    private var wave = 0
    private var refreshing = false
    private var timer: Timer?
    private var drop: DispatchWorkItem?

    func start() {
        timer?.invalidate()
        wave += 1
        browser.delegate = self
        browser.searchForServices(ofType: "_nexusptr._udp.", inDomain: "local.")
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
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
        browser.searchForServices(ofType: "_nexusptr._udp.", inDomain: "local.")
        drop?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.wave == current else { return }
            let count = self.peers.count
            self.refreshing = false
            self.peers = self.peers.filter { $0.value.wave == current }
            if self.peers.count != count { self.publish() }
        }
        drop = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        drop?.cancel()
        browser.stop()
        services.removeAll()
        peers.removeAll()
        publish()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        services.append(service)
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services.removeAll { $0 === service }
        guard !refreshing else { return }
        peers[service.name] = nil
        publish()
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.addresses?.compactMap(pointerIPv4).first, host.port != 0 else { return }
        let record = sender.txtRecordData().map { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
        guard let idText = record["id"].flatMap({ String(data: $0, encoding: .utf8) }), let seen = UUID(uuidString: idText) else { return }
        let id = resolve?(seen) ?? seen
        if id == selfID { return }
        peers[sender.name] = (PointerService(id: id, host: host.host), wave)
        publish()
    }

    private func publish() {
        let found = peers.values.map(\.service).sorted { $0.host < $1.host }
        onPeers?(found)
    }
}

private func pointerIPv4(_ data: Data) -> (host: String, port: UInt16)? {
    guard let address = data.withUnsafeBytes({ raw -> sockaddr_in? in
        guard let base = raw.baseAddress, raw.count >= MemoryLayout<sockaddr_in>.size else { return nil }
        let pointer = base.assumingMemoryBound(to: sockaddr.self)
        guard pointer.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
        return raw.load(as: sockaddr_in.self)
    }) else { return nil }
    var copy = address.sin_addr
    var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    guard inet_ntop(AF_INET, &copy, &host, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
    let text = String(cString: host)
    guard !text.isEmpty, text != "0.0.0.0" else { return nil }
    return (text, UInt16(bigEndian: address.sin_port))
}
