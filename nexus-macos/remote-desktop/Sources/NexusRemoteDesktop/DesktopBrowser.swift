import Darwin
import Foundation

public struct DesktopPeer: Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: UInt16
}

public struct DesktopRequest: Identifiable, Equatable {
    public let id = UUID()
    public var name: String
}

final class DesktopBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    var includeSelf = false
    var selfID: UUID?
    var onPeers: (([DesktopPeer]) -> Void)?
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var peers: [String: DesktopPeer] = [:]

    func start() {
        browser.delegate = self
        browser.searchForServices(ofType: "_nexusrd._udp.", inDomain: "local.")
    }

    func stop() {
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
        services.removeAll { $0 === service }
        peers[service.name] = nil
        publish()
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let data = sender.addresses?.compactMap(ipv4).first else { return }
        let record = sender.txtRecordData().map { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
        let idText = record["id"].flatMap { String(data: $0, encoding: .utf8) }
        let id = idText.flatMap(UUID.init(uuidString:)) ?? UUID()
        if !includeSelf, id == selfID { return }
        let name = record["name"].flatMap { String(data: $0, encoding: .utf8) } ?? sender.name
        peers[sender.name] = DesktopPeer(id: id, name: name, host: data.host, port: data.port)
        publish()
    }

    private func publish() {
        let found = peers.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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

    func publish(name: String, id: UUID, port: Int) {
        let service = NetService(domain: "local.", type: "_nexusrd._udp.", name: name, port: Int32(port))
        let record: [String: Data] = [
            "id": Data(id.uuidString.utf8),
            "name": Data(name.utf8),
        ]
        service.setTXTRecord(NetService.data(fromTXTRecord: record))
        service.delegate = self
        service.publish()
        self.service = service
    }

    func stop() {
        service?.stop()
        service = nil
    }
}
