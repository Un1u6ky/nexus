import LocalAuthentication
import XCTest

final class DeviceFeatureTests: XCTestCase {
    func testBatteryLine() {
        XCTAssertEqual(PhoneBattery.line(percent: 80, state: "charging"), "80%, charging")
        XCTAssertEqual(PhoneBattery.line(percent: nil, state: "charging"), "Charging")
        XCTAssertEqual(PhoneBattery.line(percent: 100, state: "full"), "100%, full")
        XCTAssertEqual(PhoneBattery.line(percent: nil, state: "full"), "Full")
        XCTAssertEqual(PhoneBattery.line(percent: 70, state: "unplugged"), "70%")
        XCTAssertEqual(PhoneBattery.line(percent: nil, state: "unplugged"), "On battery")
        XCTAssertEqual(PhoneBattery.line(percent: 10, state: "none"), "No battery")
        XCTAssertFalse(PhoneBattery.stamp(Date()).isEmpty)
    }

    func testBatteryRead() {
        let battery = PhoneBattery.read()
        XCTAssertTrue(["charging", "full", "unplugged", "none"].contains(battery.state))
        if let percent = battery.percent {
            XCTAssertTrue((0...100).contains(percent))
        }
    }

    func testModelNames() {
        XCTAssertEqual(DeviceFacts.present("  Desk  "), "Desk")
        XCTAssertEqual(DeviceFacts.present("iPhone17,1"), "iPhone 16 Pro")
        XCTAssertEqual(DeviceFacts.present("iPhone19,2"), "iPhone 18 Pro")
        XCTAssertEqual(DeviceFacts.present("Mac17,2"), "MacBook Pro")
        XCTAssertEqual(DeviceFacts.present("Mac17,5"), "MacBook Neo")
        XCTAssertEqual(DeviceFacts.present("MacBook Pro · M5"), "MacBook Pro · M5")
    }

    func testLinuxComputerIsRecognized() {
        XCTAssertTrue(DeviceFacts.isLinux(system: "Ubuntu 24.04.3 LTS"))
        XCTAssertTrue(DeviceFacts.isLinux(system: "Fedora Linux 41"))
        XCTAssertFalse(DeviceFacts.isLinux(system: "Windows 11 25H2 (26200)"))
        XCTAssertFalse(DeviceFacts.isLinux(system: "Android 12"))
        XCTAssertFalse(DeviceFacts.isLinux(system: "iOS 27.2"))
    }

    func testThisPhone() {
        let facts = DeviceFacts.current()
        XCTAssertFalse(facts.model.isEmpty)
        XCTAssertTrue(facts.system.hasPrefix("iOS ") || facts.system.hasPrefix("iPadOS "))
        XCTAssertTrue(["charging", "full", "unplugged", "none"].contains(facts.state))
        if let percent = facts.percent {
            XCTAssertTrue((0...100).contains(percent))
        }
        let details = DeviceFacts.details()
        XCTAssertEqual(details.model, facts.model)
        XCTAssertEqual(details.system, facts.system)
        XCTAssertLessThan(abs(details.updated.timeIntervalSinceNow), 5)
    }

    func testAReceivedFileCanBeShownInFiles() {
        var received = TransferSnapshot(id: UUID(), peerName: "Mac", direction: .incoming, fileName: "a b.txt", bytesDone: 1, bytesTotal: 1, phase: .completed, speedBytesPerSecond: 0, etaSeconds: nil, statusText: "Completed")
        XCTAssertFalse(received.canReveal, "nothing to show without a saved path")
        received.savedPaths = ["/var/mobile/Documents/a b.txt"]
        XCTAssertTrue(received.canReveal)
        received.direction = .outgoing
        XCTAssertFalse(received.canReveal, "a sent file is not shown in Files")
        XCTAssertEqual(SavedFiles.filesLink("/var/mobile/Documents/a b.txt")?.absoluteString, "shareddocuments:///var/mobile/Documents/a%20b.txt")
    }

    func testFindTone() {
        let samples = FindTone.samples
        XCTAssertEqual(samples.count, 48_000 * 20)
        let pulse = samples[48_000 / 100]
        XCTAssertNotEqual(pulse, 0)
        XCTAssertLessThanOrEqual(abs(pulse), 1)
        XCTAssertEqual(samples[48_000 * 4 / 10], 0)
        let peer = FindPeer(id: UUID(), name: "Mac")
        XCTAssertEqual(peer.name, "Mac")
    }

    func testFileTransferProgress() {
        let terminal: [TransferPhase] = [.completed, .rejected, .failed, .cancelled]
        let open: [TransferPhase] = [.idle, .requested, .waitingForAcceptance, .accepted, .transferring, .verifying]
        for phase in terminal {
            XCTAssertTrue(phase.isTerminal)
        }
        for phase in open {
            XCTAssertFalse(phase.isTerminal)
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
        XCTAssertEqual(snapshot(done: 0, total: 0, phase: .transferring).fraction, 0)
        XCTAssertEqual(snapshot(done: 0, total: 0, phase: .completed).fraction, 1)
        XCTAssertEqual(snapshot(done: 50, total: 100, phase: .transferring).fraction, 0.5)
        XCTAssertEqual(snapshot(done: 150, total: 100, phase: .transferring).fraction, 1)
        let file = IncomingFile(index: 2, filename: "photo.jpg", size: 40, mimeType: "image/jpeg")
        XCTAssertEqual(file.id, 2)
        let transfer = UUID()
        let offer = IncomingOffer(transferId: transfer, peerName: "Mac", peerId: UUID(), files: [file])
        XCTAssertEqual(offer.id, transfer)
        XCTAssertEqual(offer.files, [file])
    }

    func testClipboardThumbnailRejectsEmptyData() {
        XCTAssertNil(PasteboardAccess.thumbnail(Data()))
        XCTAssertEqual(PasteboardAccess.explanation(enabled: false, peerNames: ["Mac"]), "Clipboard sync is off. Copies stay on this iPhone.")
        XCTAssertTrue(PasteboardAccess.explanation(enabled: true, peerNames: []).contains("Confirm devices"))
        XCTAssertTrue(PasteboardAccess.explanation(enabled: true, peerNames: ["Mac"]).contains("Mac"))
    }

    func testTransferChimeAndPhotoStaging() throws {
        let knock = TransferCue.samples(.sending)
        let finished = TransferCue.samples(.sent)
        XCTAssertEqual(knock.count, Int(0.24 * 48_000))
        XCTAssertGreaterThan(finished.count, knock.count)
        XCTAssertGreaterThan(abs(knock[400]), 0)
        XCTAssertTrue(knock.allSatisfy { abs($0) <= 1.2 })
        let now = Date()
        XCTAssertTrue(TransferCue.accepts(previous: nil, now: now))
        XCTAssertFalse(TransferCue.accepts(previous: now, now: now.addingTimeInterval(0.2)))
        XCTAssertEqual(TransferProgressText.eta(90), "1 min left")
        XCTAssertEqual(CaptureStatus.power("Camera", on: true), "Camera: On")
        XCTAssertEqual(CaptureStatus.connection(false), "Connection: Not connected")

        let source = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-stage-\(UUID().uuidString).jpg")
        try Data([1, 2, 3]).write(to: source)
        let copy = try PhotoStaging.keep(source)
        XCTAssertEqual(try Data(contentsOf: copy), Data([1, 2, 3]))
        let again = try PhotoStaging.keep(source)
        XCTAssertNotEqual(again.path, copy.path)
    }

    func testDeviceDetailsAreSaved() throws {
        let id = UUID()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-device-details-\(UUID().uuidString).json")
        let saved = DeviceDetails(model: "MacBook Pro", system: "macOS 27.0.1", percent: 80, state: "charging", updated: Date(timeIntervalSince1970: 1_700_000_000))
        DeviceDetailStore.write([id: saved], to: file)
        XCTAssertEqual(deviceCardChoice(capabilities: ["file-transfer"], hasSavedDetails: true), .details)
        XCTAssertEqual(deviceCardChoice(capabilities: [], hasSavedDetails: false), .waiting)
        XCTAssertEqual(deviceCardChoice(capabilities: ["file-transfer"], hasSavedDetails: false), .waiting)
        XCTAssertEqual(deviceCardChoice(capabilities: ["file-transfer", "clipboard"], hasSavedDetails: false), .withheld)
        XCTAssertEqual(DeviceDetailStore.read(from: file)[id], saved)
        XCTAssertTrue(DeviceDetailStore.read(from: file.deletingLastPathComponent().appendingPathComponent("missing.json")).isEmpty)
        try? FileManager.default.removeItem(at: file)
    }

    func testApprovalDecision() {
        XCTAssertTrue(ApprovalDecision.cancelled(.userCancel))
        XCTAssertTrue(ApprovalDecision.cancelled(.appCancel))
        XCTAssertTrue(ApprovalDecision.cancelled(.systemCancel))
        XCTAssertFalse(ApprovalDecision.cancelled(.authenticationFailed))
        XCTAssertFalse(ApprovalDecision.cancelled(nil))

        let allowed = ApprovalDecision.outcome(confirmed: true, cancelled: false)
        XCTAssertTrue(allowed.ok)
        XCTAssertNil(allowed.message)
        let cancelled = ApprovalDecision.outcome(confirmed: false, cancelled: true)
        XCTAssertFalse(cancelled.ok)
        XCTAssertNil(cancelled.message)
        let rejected = ApprovalDecision.outcome(confirmed: false, cancelled: false)
        XCTAssertFalse(rejected.ok)
        XCTAssertEqual(rejected.message, ApprovalDecision.rejectedMessage)
        XCTAssertEqual(ApprovalDecision.passcodeMessage, "Set a device passcode before pairing a new device.")
    }
}
