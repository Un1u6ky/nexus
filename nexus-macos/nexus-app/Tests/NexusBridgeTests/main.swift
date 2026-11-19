import Foundation
import NexusFFI

@main
struct NexusBridgeTests {
    static func main() {
        do {
            try run()
            print("nexus bridge tests passed")
        } catch {
            let message = (error as? NexusError)?.userMessage ?? String(describing: error)
            fputs("FAIL \(message)\n", stderr)
            exit(1)
        }
    }

    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-bridge-\(UUID().uuidString)", isDirectory: true)
        let aDir = root.appendingPathComponent("a", isDirectory: true)
        let bDir = root.appendingPathComponent("b", isDirectory: true)
        let aIn = aDir.appendingPathComponent("in", isDirectory: true)
        let bIn = bDir.appendingPathComponent("in", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let receiver = try NexusClient(dataDirectory: bDir, deviceName: "Receiver", saveDirectory: bIn, autoAcceptPairing: false, autoAcceptFiles: false, loopbackOnly: true)
        let sender = try NexusClient(dataDirectory: aDir, deviceName: "Sender", saveDirectory: aIn, autoAcceptPairing: true, autoAcceptFiles: true, loopbackOnly: true)
        receiver.deliverOnMain = false
        sender.deliverOnMain = false

        let senderID = try sender.identity()
        let receiverID = try receiver.identity()
        expect(senderID.id != receiverID.id, "each core has its own identity")
        try sender.rename("Sender Renamed")
        let renamed = try sender.identity()
        expect(renamed.id == senderID.id, "renaming keeps the same device")
        expect(renamed.name == "Sender Renamed", "the new name is stored")

        var senderEvents: [NexusEventModel] = []
        var receiverEvents: [NexusEventModel] = []
        let lock = NSLock()
        sender.onEvent = { event in
            lock.lock()
            senderEvents.append(event)
            lock.unlock()
        }
        receiver.onEvent = { event in
            lock.lock()
            receiverEvents.append(event)
            lock.unlock()
            if case .pairingRequested(let id, _, _, _, _) = event {
                try? receiver.decidePairing(device: id, accept: true)
            }
            if case .transferRequested(_, let transfer, _, _) = event {
                try? receiver.decideTransfer(id: transfer, accept: true)
            }
        }

        try receiver.start()
        try sender.start()
        let discovered = try sender.devices()
        expect(discovered.isEmpty, "loopback discovery does not invent peers")

        let payload = Data("bridge-file".utf8)
        let source = aDir.appendingPathComponent("note.txt")
        try payload.write(to: source)
        let peer = try sender.connect(host: "127.0.0.1", port: receiver.listeningPort)
        expect(peer == receiverID.id, "connect returns the receiver identity")
        // The list shows devices seen on the network or over Bluetooth, and the apps report those sightings.
        // With loopback only there is no mDNS, so the test reports the receiver the way the LAN browser does.
        try sender.noteNearbyAt(id: receiverID.id, name: "Receiver", platform: "macos", fingerprint: receiverID.fingerprint, hosts: "127.0.0.1", listenPort: receiver.listeningPort, source: .lan)
        let listed = try sender.devices()
        expect(listed.contains { $0.id == receiverID.id && $0.online }, "device list comes from the core")
        expect(listed.contains { $0.capabilities.contains("file-transfer") }, "capabilities are advertised by the core")
        let trusted = try receiver.trusted()
        expect(trusted.contains { $0.id == renamed.id && $0.state == .trusted }, "trust is stored by the core")
        lock.lock()
        let asked = receiverEvents.compactMap { event -> String? in
            if case .pairingRequested(_, _, _, _, let code) = event { return code }
            return nil
        }.first
        let shown = senderEvents.compactMap { event -> String? in
            if case .pairingCode(_, _, _, let code) = event { return code }
            return nil
        }.first
        lock.unlock()
        expect(asked?.count == 7 && asked == shown, "both screens show the same pairing code")
        let announced = try XCTUnwrapLike(sender.presenceID(), "the core gives a rotating id")
        expect(announced != senderID.id, "the rotating id is not the device id")
        waitUntil(lock: lock) { receiver.resolvePresence(announced) == senderID.id }
        expect(receiver.resolvePresence(announced) == senderID.id, "a trusted device reads the rotating id back")
        expect(sender.resolvePresence(announced) == senderID.id, "a device knows its own rotating id")
        let stranger = UUID()
        expect(receiver.resolvePresence(stranger) == stranger, "an unknown id stays as it is")

        let sha = try sender.sendFile(path: source.path, to: peer)
        let saved = try Data(contentsOf: bIn.appendingPathComponent("note.txt"))
        expect(saved == payload, "the received bytes match")
        expect(!sha.isEmpty, "the core returns a hash")

        waitUntil(lock: lock) {
            senderEvents.contains { if case .transferProgress = $0 { return true }; return false }
                && senderEvents.contains { if case .transferCompleted = $0 { return true }; return false }
                && senderEvents.contains { if case .deviceFound = $0 { return true }; return false }
        }

        let big = aDir.appendingPathComponent("big.bin")
        try Data(repeating: 9, count: 256 * 1024).write(to: big)
        sender.onEvent = { event in
            if case .transferProgress = event {
                sender.cancelTransfer()
            }
        }
        do {
            _ = try sender.sendFile(path: big.path, to: peer)
            fail("cancellation should not finish as success")
        } catch let error as NexusError {
            expect(error == .io("cancelled") || error.userMessage == "The transfer could not be completed." || error == .protocolError("cancelled"), "cancel is reported")
        }
        let leftovers = (try? FileManager.default.contentsOfDirectory(at: bIn, includingPropertiesForKeys: nil)) ?? []
        expect(!leftovers.contains { $0.lastPathComponent.contains("partial") || $0.lastPathComponent == "big.bin" }, "a cancelled transfer leaves no partial file")

        do {
            try sender.callFeature("media-streaming")
            fail("a feature that lives in the app must not succeed in the core")
        } catch let error as NexusError {
            expect(error == .unsupported, "the core says the app owns this feature")
            expect(!error.userMessage.lowercased().contains("panic"), "users do not see internal details")
        }

        sender.onEvent = nil
        receiver.onEvent = nil
        sender.stop()
        receiver.stop()
        sender.shutdown()
        receiver.shutdown()
    }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL \(message)\n", stderr)
        exit(1)
    }
}

private func XCTUnwrapLike<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { fail(message) }
    return value
}

private func fail(_ message: String) -> Never {
    fputs("FAIL \(message)\n", stderr)
    exit(1)
}

private func waitUntil(lock: NSLock, _ predicate: () -> Bool) {
    let start = Date()
    while Date().timeIntervalSince(start) < 2 {
        lock.lock()
        let done = predicate()
        lock.unlock()
        if done { return }
        Thread.sleep(forTimeInterval: 0.01)
    }
    fail("timed out waiting for events")
}
