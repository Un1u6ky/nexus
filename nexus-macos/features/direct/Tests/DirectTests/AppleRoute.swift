import Foundation
import NexusDirect
import NexusFFI

/// Two isolated cores on this Mac. Only the simulated BLE observation is injected.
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
    let end = Date().addingTimeInterval(25)
    var started = false
    let done = DispatchSemaphore(value: 0)
    while Date() < end {
        try sender.noteNearby(id: receiver.presenceID()!, name: "Receiver", platform: "macos", fingerprint: "")
        try receiver.noteNearby(id: sender.presenceID()!, name: "Sender", platform: "macos", fingerprint: "")
        let devices = try sender.devices()
        a.update(devices)
        b.update(try receiver.devices())
        if !started, let peer = devices.first(where: a.owns) {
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
