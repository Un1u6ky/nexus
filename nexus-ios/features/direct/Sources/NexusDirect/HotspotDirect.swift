import Foundation
import NetworkExtension
import Darwin

struct DirectNetworkPrompt: Identifiable {
    let id: UUID
    let name: String
    let previouslyJoined: Bool
    let checkNetwork: Bool
    let deadline: Date
}

/// The BLE exchange and UI state run on main. Only the blocking TLS open runs off main.
public final class HotspotDirect {
    static let enabled = Bundle.main.object(forInfoDictionaryKey: "NexusHotspotEnabled") as? String == "YES"
    private let core: NexusClient
    let radio: DirectClient
    private var target: UUID?
    private var connected: UUID?
    private var connectedHost: [UInt8]?
    private var attempt: UUID?
    private var network: String?
    private var originalNetwork: (address: [UInt8], mask: [UInt8])?
    private var settings: (prompt: DirectNetworkPrompt, password: String, host: [UInt8])?
    var awaitingSettings: Bool { settings != nil }
    var showNetwork: (DirectNetworkPrompt?) -> Void = { _ in }
    private var generation = UUID()
    var busy: () -> Bool = { true }
    var changed: (UUID?, String?) -> Void = { _, _ in }

    init(core: NexusClient) {
        self.core = core
        radio = DirectClient(core: core)
        radio.canJoin = { [weak self] id, manual in
            guard let self, manual, !self.busy(), self.network == nil,
                  self.target == nil || self.target == id else { return false }
            return true
        }
        radio.approve = { [weak self] id, manual in
            guard let self, self.radio.canJoin?(id, manual) == true else { return false }
            self.wait(for: id)
            return true
        }
        radio.join = { [weak self] key, credentials, host in
            self?.join(key, credentials, host)
        }
        radio.failed = { [weak self] in
            guard let self else { return }
            guard self.target != nil, self.network == nil else { return }
            self.fail()
        }
        radio.canPair = { [weak self] in
            guard let self else { return false }
            return self.target == nil && self.network == nil
        }
    }

    func request(_ id: UUID, windows: Bool, bluetooth: BluetoothNearby?) {
        guard target == nil else { return }
        guard !busy() else {
            changed(nil, String(localized: "Finish the active session before changing Wi-Fi."))
            return
        }
        wait(for: id)
        let token = generation
        bluetooth?.requestDirect(DirectRequest(core: core, peer: id, apple: false), windows: windows) { [weak self] ok in
            if !ok, self?.generation == token { self?.fail() }
        }
    }

    private func wait(for id: UUID) {
        if target == nil { originalNetwork = Self.wifiNetwork() }
        target = id
        radio.requested = id
        changed(id, nil)
        generation = UUID()
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 55) { [weak self] in
            guard let self, self.generation == token, self.connected == nil, Self.enabled || self.network == nil else { return }
            self.fail()
        }
    }

    private func join(_ key: UUID, _ credentials: DirectClient.Credentials, _ host: [UInt8]) {
        guard let target, !busy(), network == nil, host.count == 4,
              let peer = try? core.devices().first(where: { $0.id == target }),
              peer.trust == .trusted, !peer.lan else {
            core.cancelDirect(key)
            fail()
            return
        }
        network = credentials.ssid
        attempt = key
        let token = generation
        if !Self.enabled {
            let known = UserDefaults.standard.bool(forKey: Self.joinedKey(target))
            let prompt = DirectNetworkPrompt(id: token, name: credentials.ssid, previouslyJoined: known,
                                             checkNetwork: originalNetwork.map { Self.sameSubnet($0.address, $0.mask, host) } ?? false,
                                             deadline: Date().addingTimeInterval(75))
            settings = (prompt, credentials.password, host)
            // Leave time for system Auto-Join on a previously verified pair.
            if known && !prompt.checkNetwork {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.settings?.prompt.id == token else { return }
                    self.poll()
                    if self.settings?.prompt.id == token { self.showNetwork(prompt) }
                }
            } else {
                showNetwork(prompt)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 75) { [weak self] in
                guard let self, self.settings?.prompt.id == token else { return }
                self.fail(String(localized: "Timed out waiting for Wi-Fi. Select the Nexus network and return to the app."))
            }
            poll()
            return
        }
        let configuration = NEHotspotConfiguration(ssid: credentials.ssid, passphrase: credentials.password, isWEP: false)
        configuration.joinOnce = true
        NEHotspotConfigurationManager.shared.apply(configuration) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.generation == token else {
                    NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: configuration.ssid)
                    return
                }
                if let error = error as NSError?, error.code != NEHotspotConfigurationError.alreadyAssociated.rawValue {
                    if error.code == NEHotspotConfigurationError.userDenied.rawValue { self.stop() }
                    else { self.fail(String(localized: "Could not join the temporary Wi-Fi network.")) }
                    return
                }
                self.open(key, host, token, deadline: Date().addingTimeInterval(12))
            }
        }
    }

    private func open(_ key: UUID, _ host: [UInt8], _ token: UUID, deadline: Date) {
        guard generation == token else { return }
        guard let local = Self.wifiNetwork(host)?.address else {
            guard Date() < deadline else { fail(String(localized: "The temporary network did not assign an IP address.")); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.open(key, host, token, deadline: deadline)
            }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self, core] in
            let peer = try? core.openDirect(key, local: local, host: host)
            DispatchQueue.main.async {
                guard let self, self.generation == token else {
                    if let peer { core.closeDirect(peer) }
                    return
                }
                guard let peer, peer == self.target else {
                    self.fail(String(localized: "Wi-Fi connected, but the secure session could not be established."))
                    return
                }
                self.attempt = nil
                if !Self.enabled { UserDefaults.standard.set(true, forKey: Self.joinedKey(peer)) }
                self.connected = peer
                self.connectedHost = host
                self.changed(peer, nil)
            }
        }
    }

    private static func joinedKey(_ peer: UUID) -> String {
        "Nexus.Direct.joined." + peer.uuidString
    }

    func acceptsMedia(from address: Data) -> Bool {
        guard let connected, let connectedHost, Data(connectedHost) == address else { return false }
        return core.directActive(connected)
    }

    public static func sameSubnet(_ local: [UInt8], _ mask: [UInt8], _ host: [UInt8]) -> Bool {
        guard local.count == 4, mask.count == 4, host.count == 4, local != host else { return false }
        func isPrivate(_ ip: [UInt8]) -> Bool {
            ip[0] == 10 || (ip[0] == 172 && (16...31).contains(ip[1])) || (ip[0] == 192 && ip[1] == 168)
        }
        return isPrivate(local) && isPrivate(host) && mask.contains(where: { $0 != 0 }) &&
            local.indices.allSatisfy { (local[$0] & mask[$0]) == (host[$0] & mask[$0]) }
    }

    private static func wifiNetwork(_ host: [UInt8]? = nil) -> (address: [UInt8], mask: [UInt8])? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return nil }
        defer { freeifaddrs(list) }
        func bytes(_ pointer: UnsafeMutablePointer<sockaddr>) -> [UInt8] {
            pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
            }
        }
        var current: UnsafeMutablePointer<ifaddrs>? = list
        while let item = current?.pointee {
            current = item.ifa_next
            guard String(cString: item.ifa_name) == "en0", let ip = item.ifa_addr, ip.pointee.sa_family == AF_INET,
                  let mask = item.ifa_netmask else { continue }
            let local = bytes(ip)
            if let host, !sameSubnet(local, bytes(mask), host) { continue }
            return (local, bytes(mask))
        }
        return nil
    }

    @MainActor
    func copyPassword(_ id: UUID) -> Bool {
        guard let settings, settings.prompt.id == id, settings.prompt.deadline > Date() else { return false }
        PasteboardAccess.copyCode(settings.password)
        return true
    }

    // Unrelated hotspots often use the same subnet. In a free build there is
    // no SSID entitlement. Preserve the one-shot grant until the address changes
    // or the user confirms a switch that happened to keep the same address.
    public static func readyToOpen(original: [UInt8]?, matching: [UInt8]?, confirmed: Bool) -> Bool {
        guard let matching else { return false }
        return matching != original || confirmed
    }

    func poll(confirmedNetwork: UUID? = nil) {
        if let settings, let attempt {
            guard settings.prompt.deadline > Date() else {
                fail(String(localized: "Timed out waiting for Wi-Fi. Select the Nexus network and return to the app."))
                return
            }
            guard !busy(), Self.readyToOpen(original: originalNetwork?.address, matching: Self.wifiNetwork(settings.host)?.address,
                                            confirmed: confirmedNetwork == settings.prompt.id) else { return }
            self.settings = nil
            showNetwork(nil)
            open(attempt, settings.host, generation, deadline: settings.prompt.deadline)
            return
        }
        guard let connected else { return }
        let alive = core.pollDirect(connected, busy: busy())
        if !alive {
            stop()
        }
    }

    private func fail(_ message: String = String(localized: "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.")) {
        stop()
        changed(nil, message)
    }

    func stop() {
        generation = UUID()
        radio.reset()
        radio.requested = nil
        if let attempt { core.cancelDirect(attempt) }
        if let connected { core.closeDirect(connected) }
        settings = nil
        showNetwork(nil)
        if Self.enabled, let network { NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: network) }
        network = nil
        originalNetwork = nil
        connected = nil
        connectedHost = nil
        target = nil
        attempt = nil
        changed(nil, nil)
    }
}
