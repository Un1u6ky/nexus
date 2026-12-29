import AppKit
import CoreWLAN
import CoreLocation
import Foundation
import NexusFFI

/// A saved network name is used only for the duration of the association.
/// Never read the old password or pass a Direct password on a command line.
private final class WiFiLease {
    enum Failure: Error {
        case scan, missing, changed, association, address

        var message: String {
            switch self {
            case .scan: return String(localized: "Could not scan for Wi-Fi networks. Check Location Services.")
            case .missing: return String(localized: "The temporary Wi-Fi network did not appear. Keep both devices nearby and try again.")
            case .changed: return String(localized: "Wi-Fi changed during setup. Try connecting again.")
            case .association: return String(localized: "Could not join the temporary Wi-Fi network.")
            case .address: return String(localized: "The temporary network did not assign an IP address.")
            }
        }
    }

    let wifi: CWInterface
    let name: String
    let previous: String?
    private var joined: String?
    private var local: [UInt8]?

    static func address(_ name: String, matching host: [UInt8]? = nil) -> [UInt8]? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return nil }
        defer { freeifaddrs(list) }
        var current: UnsafeMutablePointer<ifaddrs>? = list
        while let item = current?.pointee {
            current = item.ifa_next
            guard String(cString: item.ifa_name) == name, let address = item.ifa_addr,
                  address.pointee.sa_family == AF_INET else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
            }
            if let host {
                guard host.count == 4, ip != host, let netmask = item.ifa_netmask else { continue }
                let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
                }
                guard mask.contains(where: { $0 != 0 }),
                      ip.indices.allSatisfy({ (ip[$0] & mask[$0]) == (host[$0] & mask[$0]) }) else { continue }
            }
            return ip
        }
        return nil
    }

    static func connected(_ wifi: CWInterface) -> Bool {
        // wlanChannel() and an old IPv4 address can stay behind after a network is gone.
        // SSID (when Location is allowed) and RSSI are zero/absent only while not associated.
        guard wifi.interfaceName != nil else { return true }
        return wifi.ssid() != nil || wifi.rssiValue() != 0
    }

    init?(_ wifi: CWInterface) {
        guard let name = wifi.interfaceName, wifi.powerOn() else { return nil }
        self.wifi = wifi
        self.name = name
        previous = wifi.ssid()
        if Self.connected(wifi) && previous?.isEmpty != false { return nil }
    }

    func connect(_ credentials: DirectClient.Credentials, host: [UInt8], allowed: () -> Bool) throws -> [UInt8] {
        let start = ProcessInfo.processInfo.systemUptime
        var network: CWNetwork?
        var scanned = false
        for delay in [0.0, 0.5, 1, 2, 3] {
            guard ProcessInfo.processInfo.systemUptime - start + delay < 12 else { break }
            Thread.sleep(forTimeInterval: delay)
            guard allowed() else { throw Failure.changed }
            guard let found = try? wifi.scanForNetworks(withSSID: Data(credentials.ssid.utf8)) else { continue }
            scanned = true
            network = found.first { $0.ssid == credentials.ssid }
            if network != nil { break }
        }
        guard let network else { throw scanned ? Failure.missing : Failure.scan }
        guard wifi.ssid() == previous, previous != nil || !Self.connected(wifi), allowed() else { throw Failure.changed }
        joined = credentials.ssid
        do { try wifi.associate(to: network, password: credentials.password) }
        catch { throw Failure.association }
        for _ in 0..<50 {
            if let ip = Self.address(name, matching: host) {
                local = ip
                return ip
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw Failure.address
    }

    func restore() -> Bool {
        guard let joined else { return true }
        self.joined = nil
        // Never undo a user's manual switch to a third network.
        if let current = wifi.ssid(), current != joined { return true }
        if wifi.ssid() == nil, Self.connected(wifi), local == nil || Self.address(name) != local { return true }
        if wifi.ssid() == joined || (local != nil && Self.address(name) == local) { wifi.disassociate() }
        guard let previous else { return true }
        let restore = Process()
        restore.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        restore.arguments = ["-setairportnetwork", name, previous]
        restore.standardOutput = FileHandle.nullDevice
        restore.standardError = FileHandle.nullDevice
        do { try restore.run() } catch { return false }
        restore.waitUntilExit()
        return restore.terminationStatus == 0 && wifi.ssid() == previous
    }
}

public final class DirectSession {
    private let core: NexusClient
    public let radio: DirectClient
    private let queue = DispatchQueue(label: "Nexus.Direct.WiFi")
    private var lease: WiFiLease?
    private var pending: ((UUID?) -> Void)?
    private var deadline = Date.distantPast
    private var opening = false
    private var active: UUID?
    private var terminator: NSObjectProtocol?
    private var generation = UUID()
    private let location = CLLocationManager()
    private var stopping = false
    public var busy: () -> Bool = { true }
    public var status: (String) -> Void = { _ in }

    public init(core: NexusClient) {
        self.core = core
        radio = DirectClient(core: core)
        radio.canJoin = { [weak self] _, manual in
            guard let self, !self.opening, self.active == nil, let wifi = CWWiFiClient.shared().interface() else { return false }
            return manual || (wifi.powerOn() && !WiFiLease.connected(wifi))
        }
        radio.approve = { [weak self] id, manual in self?.prepare(id, manual: manual) == true }
        radio.join = { [weak self] attempt, credentials, host in self?.join(attempt, credentials, host) }
        radio.failed = { [weak self] in self?.complete(nil) }
        radio.canPair = { [weak self] in
            guard let self else { return false }
            return self.pending == nil && self.active == nil && !self.opening
        }
        terminator = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.stop()
        }
    }

    deinit { if let terminator { NotificationCenter.default.removeObserver(terminator) } }

    public func request(_ id: UUID, done: @escaping (UUID?) -> Void) {
        if core.directActive(id) { done(id); return }
        guard pending == nil, active == nil, !opening else { done(nil); return }
        pending = done
        deadline = Date().addingTimeInterval(110)
        radio.requested = id
    }

    public func requestFailed(_ id: UUID) {
        guard radio.requested == id, pending != nil, !opening, lease == nil else { return }
        complete(nil)
        status(String(localized: "Could not negotiate Nexus Direct over Bluetooth."))
    }

    private func complete(_ id: UUID?) {
        let done = pending
        pending = nil
        radio.requested = nil
        done?(id)
    }

    private func prepare(_ id: UUID, manual: Bool) -> Bool {
        guard !stopping, !opening, active == nil, let wifi = CWWiFiClient.shared().interface() else { return false }
        guard wifi.powerOn() else {
            if manual { status(String(localized: "Turn on Wi-Fi to connect through Nexus Direct.")) }
            return false
        }
        guard let device = try? core.devices().first(where: { $0.id == id && $0.trust == .trusted && !$0.lan }) else { return false }
        let hadNetwork = WiFiLease.connected(wifi)
        let oldName = wifi.ssid()
        if hadNetwork {
            guard manual else { return false }
            if oldName == nil {
                if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
                status(String(localized: "Allow location access to identify your Wi-Fi network, then try again."))
                return false
            }
            guard !busy() else {
                status(String(localized: "Finish the active session before changing Wi-Fi."))
                return false
            }
            let alert = NSAlert()
            alert.messageText = String(localized: "Change Wi-Fi for Nexus Direct?")
            alert.informativeText = String(localized: "To connect to \(device.name), this Mac will leave its current Wi-Fi network. Internet access may stop. Nexus will try to restore the network afterwards.")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Change Wi-Fi"))
            guard alert.runModal() == .alertSecondButtonReturn, !busy() else { return false }
        }
        guard let next = WiFiLease(wifi), next.previous == oldName,
              hadNetwork == WiFiLease.connected(wifi) else {
            if manual { status(String(localized: "Nexus cannot identify the current Wi-Fi network to restore it.")) }
            return false
        }
        lease = next
        return true
    }

    private func join(_ attempt: UUID, _ credentials: DirectClient.Credentials, _ host: [UInt8]) {
        guard let lease, !opening, active == nil else { core.cancelDirect(attempt); return }
        opening = true
        let token = generation
        queue.async { [weak self, core] in
            defer { core.cancelDirect(attempt) }
            do {
                let local = try lease.connect(credentials, host: host) {
                    DispatchQueue.main.sync {
                        guard let self, self.generation == token else { return false }
                        return lease.previous == nil || !self.busy()
                    }
                }
                let peer = try core.openDirect(attempt, local: local, host: host)
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { core.closeDirect(peer); return }
                    self.active = peer
                    self.opening = false
                    self.complete(peer)
                }
            } catch {
                let message = (error as? WiFiLease.Failure)?.message ?? String(localized: "Wi-Fi connected, but the secure session could not be established.")
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.release()
                    self.status(message)
                }
            }
        }
    }

    public func poll() {
        if pending != nil && !opening && Date() > deadline { complete(nil) }
        guard let active else { return }
        if !core.pollDirect(active, busy: busy()) { release() }
    }

    private func release() {
        active = nil
        opening = true
        complete(nil)
        let old = lease
        lease = nil
        queue.async { [weak self] in
            let restored = old?.restore() ?? true
            DispatchQueue.main.async {
                self?.opening = false
                if !restored { self?.status(String(localized: "Could not restore the previous Wi-Fi network.")) }
            }
        }
    }

    public func stop() {
        guard !stopping else { return }
        stopping = true
        generation = UUID()
        radio.cancel()
        if let active { core.closeDirect(active) }
        active = nil
        let old = lease
        lease = nil
        // A scan may be waiting for its last main-thread consent check.
        // Keep servicing that queue until the worker has returned the interface.
        let finished = DispatchGroup()
        queue.async(group: finished) { _ = old?.restore() }
        while finished.wait(timeout: .now()) == .timedOut {
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
        }
    }
}
