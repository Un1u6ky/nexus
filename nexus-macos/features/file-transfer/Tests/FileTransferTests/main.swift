import Foundation
import NexusCore
import NexusFileTransfer

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

let terminal: [TransferPhase] = [.completed, .rejected, .failed, .cancelled]
let open: [TransferPhase] = [.idle, .requested, .waitingForAcceptance, .accepted, .transferring, .verifying]
for phase in terminal {
    check(phase.isTerminal, "\(phase.rawValue) ends a transfer")
}
for phase in open {
    check(!phase.isTerminal, "\(phase.rawValue) is still in progress")
}

func snapshot(done: Int64, total: Int64, phase: TransferPhase) -> TransferSnapshot {
    TransferSnapshot(
        id: UUID(),
        peerName: "Other",
        direction: .incoming,
        fileName: "note.txt",
        bytesDone: done,
        bytesTotal: total,
        phase: phase,
        speedBytesPerSecond: 0,
        etaSeconds: nil,
        statusText: ""
    )
}

check(snapshot(done: 0, total: 0, phase: .transferring).fraction == 0, "an empty transfer has not started")
check(snapshot(done: 0, total: 0, phase: .completed).fraction == 1, "a completed empty transfer is finished")
check(snapshot(done: 50, total: 100, phase: .transferring).fraction == 0.5, "progress is bytes done over the total")
check(snapshot(done: 150, total: 100, phase: .transferring).fraction == 1, "progress does not pass the end")

let file = IncomingFile(index: 2, filename: "photo.jpg", size: 40, mimeType: "image/jpeg")
check(file.id == 2, "a file in an offer is identified by its index")
let transfer = UUID()
let offer = IncomingOffer(transferId: transfer, peerName: "Mac", peerId: UUID(), files: [file])
check(offer.id == transfer && offer.files == [file], "an incoming offer is the transfer and its files")

// Two devices offer files at once: both are asked about, one after the other.
do {
    let first = IncomingOffer(transferId: UUID(), peerName: "A", peerId: UUID(), files: [])
    let second = IncomingOffer(transferId: UUID(), peerName: "B", peerId: UUID(), files: [])
    let third = IncomingOffer(transferId: UUID(), peerName: "C", peerId: UUID(), files: [])
    var line = OfferLine()
    line.add(first)
    line.add(second)
    line.add(second)
    check(line.shown == first && line.waiting == [second], "a second offer waits instead of replacing the first")
    line.drop(first.transferId)
    check(line.shown == second && line.waiting.isEmpty, "the next offer shows once the first is answered")
    line.add(third)
    line.drop(third.transferId)
    check(line.shown == second && !line.holds(third.transferId), "an offer the sender withdrew leaves the line")
    line.drop(second.transferId)
    check(line.shown == nil, "nothing shows once every offer is answered")
}
let sendURL = URL(string: "nexus-send://send?path=/tmp/a.txt&path=/tmp/b")!
check(SendOfferText.paths(from: sendURL) == ["/tmp/a.txt", "/tmp/b"], "a send link lists each file")
let app = "/Applications/Nexus.app"
check(SendOfferText.trustedSender("/Applications/Nexus.app/Contents/PlugIns/NexusFinderSync.appex/Contents/MacOS/NexusFinderSync", app: app), "the Finder extension may open the Send window")
check(!SendOfferText.trustedSender("/usr/bin/open", app: app), "a link from another program is ignored")
check(!SendOfferText.trustedSender("/Applications/Safari.app/Contents/MacOS/Safari", app: app), "a link from a web page is ignored")
check(!SendOfferText.trustedSender("/Applications/Nexus.app.evil/Contents/MacOS/x", app: app), "a look-alike folder is not this app")
check(!SendOfferText.trustedSender(nil, app: app), "an event without a sender is ignored")
check(SendOfferText.paths(from: URL(string: "https://example.com")!).isEmpty, "other links are not a file send")
check(SendOfferText.title(paths: ["/tmp/a.txt"]) == "a.txt", "one file is shown by its name")
check(SendOfferText.title(paths: ["a", "b"]) == "2 items", "several files are shown as a count")
check(SendOfferText.keepMain(userRequested: true, mainVisible: true), "an open main window stays open during a send")
check(!SendOfferText.keepMain(userRequested: false, mainVisible: true), "a send that launched Nexus does not count as opening the main window")
check(SendOfferText.detail(platform: "Mac", trusted: true) == "Mac · Trusted", "a trusted computer is marked")
check(SendPreview.target([#filePath])?.path == #filePath, "one file gets its preview")
check(SendPreview.target([#filePath, #filePath]) == nil, "several files keep the icon")
check(SendPreview.target([NSTemporaryDirectory()]) == nil, "a folder keeps the icon")
check(SendPreview.target(["/no/such/file"]) == nil, "a missing file has no preview")
check(SendOfferText.sizeLabel(500) == "500 B", "a small file is shown in bytes")
check(TransferProgressText.eta(30) == "30 s left", "a short transfer is shown in seconds")
check(TransferProgressText.eta(90) == "1 min left", "a longer transfer is shown in minutes")
check(TransferProgressText.eta(3660) == "1 h 1 min left", "a long transfer is shown in hours")
check(DeviceLink.line(lan: true) == "On the local network", "a computer on the local network shows no address")
check(DeviceLink.line(lan: false) == "Nearby via Bluetooth", "a computer without a network address is nearby")
check(DeviceLink.line(lan: true, online: false) == "Offline", "a device that left the network is offline")
check(DeviceLink.links([.direct, .localNetwork, .bluetooth]) == ["Nexus Direct", "BLE"], "a verified direct route replaces the LAN badge")
check(DeviceLink.links([.bluetooth]) == ["BLE"], "a sighting alone is not a direct route")
check(DeviceLink.links([.localNetwork, .bluetooth]) == ["LAN", "BLE"], "show both discovery routes before confirmation")
check(DeviceLink.summary(platform: "Mac", lan: true, bluetooth: false, online: true, capabilities: ["file-transfer"], trust: .trusted) == "Mac · LAN · Online · file-transfer · Trusted", "a device row lists how it was found")

let ipad = NearbyDevice(deviceId: UUID(), deviceName: "iPad", platform: .ios, protocolVersion: 1, publicKeyX963: Data(), capabilities: [Capability(rawValue: "phone-client")], transports: [])
check(ipad.isIPad, "an iPad that announces phone-client is iPadOS")
let iphone = NearbyDevice(deviceId: UUID(), deviceName: "iPhone", platform: .ios, protocolVersion: 1, publicKeyX963: Data(), capabilities: [.fileTransfer], transports: [])
check(!iphone.isIPad, "an iPhone without phone-client stays iOS")
let androidTablet = NearbyDevice(deviceId: UUID(), deviceName: "Tablet", platform: .android, protocolVersion: 1, publicKeyX963: Data(), capabilities: [Capability(rawValue: "phone-client")], transports: [])
check(!androidTablet.isIPad, "only iOS becomes iPadOS")
check(androidTablet.isTablet, "an Android tablet uses the tablet mark")
let androidPhone = NearbyDevice(deviceId: UUID(), deviceName: "Phone", platform: .android, protocolVersion: 1, publicKeyX963: Data(), capabilities: [.fileTransfer], transports: [])
check(!androidPhone.isTablet, "an Android phone keeps its phone mark")

let knock = TransferCue.samples(.sending)
let finished = TransferCue.samples(.sent)
check(knock.count == Int(0.24 * 48_000), "a single chime is one knock")
check(finished.count > knock.count, "a finished transfer knocks twice")
check(abs(knock[400]) > 0 && knock.allSatisfy { abs($0) <= 1.2 }, "the knock stays inside the speaker range")
let now = Date()
check(TransferCue.accepts(previous: nil, now: now), "the first chime plays")
check(!TransferCue.accepts(previous: now, now: now.addingTimeInterval(0.2)), "a repeat inside a third of a second is dropped")
check(TransferCue.accepts(previous: now, now: now.addingTimeInterval(0.35)), "a later chime plays")

var received = TransferSnapshot(id: UUID(), peerName: "PC", direction: .incoming, fileName: "a.txt", bytesDone: 1, bytesTotal: 1, phase: .completed, speedBytesPerSecond: 0, etaSeconds: nil, statusText: "Completed")
check(!received.canReveal, "a transfer without a saved path has nothing to show")
received.savedPaths = ["/tmp/a.txt"]
check(received.canReveal, "a finished incoming transfer can be shown in Finder")
var sent = received
sent.direction = .outgoing
check(!sent.canReveal, "a sent transfer is not shown in Finder")
var running = received
running.phase = .transferring
check(!running.canReveal, "an unfinished transfer is not shown yet")
let kept = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-saved-\(UUID().uuidString).txt")
FileManager.default.createFile(atPath: kept.path, contents: Data("x".utf8))
check(SavedFiles.existing([kept.path, "/nonexistent/nexus/gone.txt"]).map(\.path) == [kept.path], "a moved or deleted file is left out")
try? FileManager.default.removeItem(at: kept)

check(ByteFormat.format(129_000_000) == "129.0 MB", "a megabyte is a million bytes, with a dot")
check(SendOfferText.sizeLabel(129_000_000) == "129.0 MB", "the send window shows the same size text")
check(SendOfferText.sizeLabel(1_500) == "1.5 KB" && SendOfferText.sizeLabel(2_500_000_000) == "2.50 GB", "kilobytes and gigabytes match too")

do {
    let first = PairingPrompt(deviceId: UUID(), deviceName: "iPhone", platform: "ios", fingerprintHex: "aa")
    let second = PairingPrompt(deviceId: UUID(), deviceName: "Pixel", platform: "android", fingerprintHex: "bb")
    var line = PairingLine()
    line.add(first)
    line.add(second)
    check(line.shown == first && line.waiting == [second], "a second pairing request waits instead of replacing the first")
    var again = second
    again.code = "123 456"
    line.add(again)
    check(line.waiting == [again], "a repeat from the same device keeps its place")
    line.drop(second.deviceId)
    check(line.shown == first && line.waiting.isEmpty, "a withdrawn request leaves the line")
    line.drop(first.deviceId)
    check(line.shown == nil, "nothing shows once every request is answered")
}

do {
    var parts: [UUID: Data] = [:]
    let central = UUID()
    let packet = Data((0..<155).map { UInt8($0) })
    check(FindWrites.write(&parts, central: central, offset: 0, value: packet.prefix(100), size: 155) == .waiting, "the first piece of a Find packet waits")
    check(FindWrites.write(&parts, central: central, offset: 100, value: packet.suffix(55), size: 155) == .packet(packet), "the pieces make the packet")
    check(FindWrites.write(&parts, central: central, offset: 60_000, value: Data(count: 20), size: 155) == .refused, "a write far past the packet is refused")
    check(FindWrites.write(&parts, central: central, offset: 0, value: Data(count: 400), size: 155) == .refused, "a write longer than the packet is refused")
    for _ in 0..<1000 { _ = FindWrites.write(&parts, central: UUID(), offset: 0, value: Data(count: 10), size: 155) }
    check(parts.count == FindWrites.senders, "a stream of new centrals keeps only a few")
}

print("file transfer tests passed")
