import Foundation
import NexusDirect
import NexusFFI
import Network

/// Exercise both directions through the real P2P service and a loopback-only
/// echo socket in place of the desktop host. No display permissions required.
private func testDesktopRoute(_ port: UInt16, presence: UUID) throws {
    let options = NWParameters.udp
    options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 47623)
    let host = try NWListener(using: options)
    let viewer = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .udp)
    defer { viewer.cancel(); host.cancel() }
    let header = Data([78, 88, 82, 68, 2, 14] + Array(repeating: UInt8(0), count: 22))
    let probe = header + Data(presence.uuidString.utf8) + Data(count: 65)
    var received = false
    host.newConnectionHandler = { connection in
        connection.start(queue: .main)
        connection.receiveMessage { data, _, _, _ in
            connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    host.stateUpdateHandler = { state in
        guard case .ready = state else { return }
        viewer.start(queue: .main)
        viewer.receiveMessage { data, _, _, _ in received = data == probe }
        viewer.send(content: probe, completion: .idempotent)
    }
    host.start(queue: .main)
    let end = Date().addingTimeInterval(6)
    while !received && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    guard received else { throw NSError(domain: "AppleDirectTest", code: 4) }
}

/// Two isolated cores on this Mac. Simulate BLE discovery and carry the real pairing packets in memory.
/// Bonjour, both TCP bridges, the TLS handshake and the file transfer are real.
func testAppleRoute() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = folder.appendingPathComponent("first")
    let second = folder.appendingPathComponent("second")
    let sender = try NexusClient(dataDirectory: first, deviceName: "Sender", saveDirectory: first, loopbackOnly: true)
    let receiver = try NexusClient(dataDirectory: second, deviceName: "Receiver", saveDirectory: second, loopbackOnly: true)
    let a = AppleDirect(core: sender)
    let b = AppleDirect(core: receiver)
    defer {
        a.stop()
        b.stop()
        sender.shutdown()
        receiver.shutdown()
        _ = NexusClient.forgetIdentity(dataDirectory: first)
        _ = NexusClient.forgetIdentity(dataDirectory: second)
    }
    try sender.start()
    try receiver.start()
    let source = try sender.identity().id
    let target = try receiver.identity().id
    let payload = Data(repeating: 0x4e, count: 256 * 1024)
    let file = first.appendingPathComponent("direct.bin")
    try payload.write(to: file)
    sender.onEvent = { [weak sender] event in
        if case let .pairingRequested(id, _, _, _, _) = event, id == target {
            try? sender?.decidePairing(device: id, accept: true)
        }
    }
    receiver.onEvent = { [weak receiver] event in
        switch event {
        case let .pairingRequested(id, _, _, _, _) where id == source:
            try? receiver?.decidePairing(device: id, accept: true)
        case let .transferRequested(id, transfer, _, _) where id == source:
            try? receiver?.decideTransfer(id: transfer, accept: true)
        default: break
        }
    }
    let outgoing = try sender.beginDirectPair(receiver.presenceID()!, outgoing: true)
    let incoming = try receiver.beginDirectPair(sender.presenceID()!, outgoing: false)
    var pending = Data()
    var paired = [UUID?](repeating: nil, count: 2)
    let pairingDeadline = Date().addingTimeInterval(10)
    while paired.contains(nil) {
        guard Date() < pairingDeadline else { throw NSError(domain: "AppleDirectTest", code: 3) }
        for (index, item) in [(sender, outgoing), (receiver, incoming)].enumerated() where paired[index] == nil {
            (pending, paired[index]) = try item.0.pairDirect(item.1, input: pending)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    precondition(paired == [target, source])
    a.allow(target)
    b.allow(source)
    let end = Date().addingTimeInterval(25)
    var started = false
    let done = DispatchSemaphore(value: 0)
    while Date() < end {
        try sender.noteNearby(id: receiver.presenceID()!, name: "Receiver", platform: "macos", fingerprint: "")
        try receiver.noteNearby(id: sender.presenceID()!, name: "Sender", platform: "macos", fingerprint: "")
        let devices = try sender.devices()
        a.update(devices)
        b.update(try receiver.devices())
        if !started, let peer = devices.first(where: a.owns), let port = a.desktopPort(target) {
            try testDesktopRoute(port, presence: sender.presenceID()!)
            started = true
            DispatchQueue.global().async {
                defer { done.signal() }
                do {
                    let id = try sender.connectDevice(peer.id)
                    guard id == target else { return }
                    _ = try sender.sendFile(path: file.path, to: target)
                } catch { print("Apple Direct transfer failed: \(error)") }
            }
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        if started, done.wait(timeout: .now()) == .success {
            precondition((try? Data(contentsOf: second.appendingPathComponent("direct.bin"))) == payload)
            return
        }
    }
    throw NSError(domain: "AppleDirectTest", code: started ? 2 : 1)
}
