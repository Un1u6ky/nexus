import class Nexus.AppleDirect
@testable import class Nexus.BluetoothNearby
import class Nexus.HotspotDirect
@testable import class Nexus.LocalAlerts
import struct Nexus.NexusDevice
import LocalAuthentication
import CryptoKit
import UIKit
import UniformTypeIdentifiers
import XCTest

final class DeviceFeatureTests: XCTestCase {
    func testCompactAndroidAdvertisementRequestsInfo() throws {
        // Manufacturer ID, version, Android, rotating UUID, port, zero IPv4 addresses.
        var response = Data([0x58, 0x4e, 2, 5])
        response.append(contentsOf: 0...15)
        response.append(contentsOf: [0xba, 0x06, 0])
        let compact = try XCTUnwrap(BluetoothNearby.parse(response, fallbackName: nil))
        XCTAssertEqual(compact.platform, "android")
        XCTAssertEqual(compact.listenPort, 47622)
        XCTAssertTrue(compact.hosts.isEmpty)

        let radio = BluetoothNearby()
        let peripheral = UUID()
        var reads = 0
        var hosts: [String] = []
        radio.onNearby = { hosts.append($0.hosts) }
        radio.handleAdvertisement(compact, from: peripheral) { reads += 1 }
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(hosts.isEmpty)

        var full = compact
        full.hosts = "192.168.1.20"
        radio.handleAdvertisement(full, from: peripheral) { reads += 1 }
        radio.handleAdvertisement(compact, from: peripheral) { reads += 1 }
        XCTAssertEqual(hosts, [full.hosts])
        XCTAssertEqual(reads, 1, "A fresh sighting needs no further read")
    }

    @MainActor
    func testEmptyFilterDoesNotSuppressAndroidOnRequest() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "Nexus.shareQuiet")
        var launches = [URL]()
        let quiet = QuietMode(defaults: defaults, readStatus: { false }) { url, done in
            launches.append(url)
            done(true)
        }
        quiet.automatic = true
        quiet.updateFilter(NexusFocusFilter().share == true)
        XCTAssertEqual(quiet.current, false)
        quiet.receive(try XCTUnwrap(FeatureWire.encode(QuietState(on: true, since: 10))), from: UUID())
        XCTAssertEqual(launches.count, 1)
    }

    func testDisplayRejectsStaleDirectEndpoints() {
        let loop = "127.0.0.1"
        XCTAssertTrue(DisplayPlan.current(host: loop, port: 52001, addresses: loop, directPort: 52001))
        XCTAssertFalse(DisplayPlan.current(host: loop, port: 52001, addresses: loop, directPort: 52002))
        XCTAssertFalse(DisplayPlan.current(host: loop, port: 52001, addresses: loop, directPort: nil))
        XCTAssertFalse(DisplayPlan.current(host: "10.0.0.1", port: 47623, addresses: loop, directPort: 52001))
        XCTAssertTrue(DisplayPlan.current(host: "10.0.0.1", port: 47623, addresses: "10.1.1.4, 10.0.0.1", directPort: nil))
    }

    @MainActor
    func testFocusFilterSharesBothChangesEvenWhenSharedStatusStaysOff() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "Nexus.shareQuiet")
        let quiet = QuietMode(defaults: defaults, readStatus: { false })
        quiet.refresh()
        var bluetooth = [QuietState]()
        var lan = [QuietState]()
        let peer = UUID()
        quiet.peers = { [peer] }
        quiet.sendBluetooth = { bluetooth.append($0) }
        quiet.send = { json, _ in
            if let state = FeatureWire.decode(QuietState.self, json) { lan.append(state) }
        }
        quiet.updateFilter(true)
        quiet.refresh()
        XCTAssertEqual(quiet.current, true)
        XCTAssertEqual(quiet.bluetoothState, bluetooth.last)
        quiet.updateFilter(false)
        XCTAssertEqual(quiet.current, false)
        XCTAssertEqual(bluetooth.map(\.on), [true, false])
        XCTAssertEqual(lan, bluetooth)
        XCTAssertGreaterThan(try XCTUnwrap(lan.last).since, try XCTUnwrap(lan.first).since)
        quiet.setEnabled(false)
        quiet.updateFilter(true)
        XCTAssertNil(quiet.bluetoothState)
        XCTAssertEqual(bluetooth.count, 2)
    }

    func testQuietBluetoothWrites() throws {
        let key = Data(0..<32)
        let writes = NotificationBleWire.quietWrites(on: true, since: 42, sequence: 1, key: key)
        XCTAssertEqual(writes.map(\.count), [17, 17, 17])
        XCTAssertEqual(writes.compactMap(\.first), [8, 9, 10])
        let packet = Data(writes.flatMap { $0.dropFirst() })
        let box = try AES.GCM.SealedBox(combined: packet)
        let body = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data("NEXUS-IOS-QUIET-1".utf8))
        XCTAssertEqual(Array(body), [0,0,0,0,0,0,0,1, 0,0,0,0,0,0,0,42, 0,0,0,1])
        XCTAssertNil(NotificationBleWire.open(packet, key: key))
    }

    @MainActor
    func testShortcutImportOpensOnlySelectedBundleResource() throws {
        var files = [URL]()
        let quiet = QuietMode(open: { url, done in
            files.append(url)
            done(files.count == 2)
        })
        quiet.importShortcut(true)
        XCTAssertTrue(quiet.importFailed)
        quiet.importShortcut(false)
        XCTAssertFalse(quiet.importFailed)
        XCTAssertEqual(files.map(\.lastPathComponent), ["Nexus Focus On.shortcut", "Nexus Focus Off.shortcut"])
        for file in files {
            XCTAssertTrue(file.isFileURL)
            XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL, Bundle.main.bundleURL.standardizedFileURL)
            XCTAssertGreaterThan(try Data(contentsOf: file).count, 0)
        }
    }

    @MainActor
    func testFocusShortcutConfirmationSurvivesRelaunch() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "Nexus.shareQuiet")
        var opened: URL?
        let quiet = QuietMode(defaults: defaults, readStatus: { nil }) { url, done in
            opened = url
            done(true)
        }

        quiet.importShortcut(true)
        XCTAssertEqual(quiet.unconfirmedShortcuts, [true, false])
        quiet.runShortcut(true)
        let run = try XCTUnwrap(opened)
        let callbacks = try XCTUnwrap(URLComponents(url: run, resolvingAgainstBaseURL: false)?.queryItems)
        let success = try XCTUnwrap(callbacks.first { $0.name == "x-success" }?.value.flatMap(URL.init(string:)))
        quiet.returnedFromShortcut(success)
        XCTAssertEqual(quiet.unconfirmedShortcuts, [false])

        quiet.confirmShortcuts()
        XCTAssertTrue(QuietMode(defaults: defaults).unconfirmedShortcuts.isEmpty)
        quiet.runShortcut(false)
        let retry = try XCTUnwrap(opened)
        let retryCallbacks = try XCTUnwrap(URLComponents(url: retry, resolvingAgainstBaseURL: false)?.queryItems)
        let error = try XCTUnwrap(retryCallbacks.first { $0.name == "x-error" }?.value.flatMap(URL.init(string:)))
        quiet.returnedFromShortcut(error)
        XCTAssertEqual(QuietMode(defaults: defaults).unconfirmedShortcuts, [false])
    }

    func testNotificationFinishesOnMainBeforeOpeningShortcuts() async {
        let completed = expectation(description: "notification completion")
        let opened = expectation(description: "open after completion")
        completed.assertForOverFulfill = true
        DispatchQueue.global().async {
            LocalAlerts.shared.finishResponse({
                XCTAssertTrue(Thread.isMainThread)
                completed.fulfill()
            }, then: {
                XCTAssertTrue(Thread.isMainThread)
                opened.fulfill()
            })
        }
        await fulfillment(of: [completed, opened], timeout: 3, enforceOrder: true)
    }

    @MainActor
    func testFocusNotificationAfterRelaunchChecksTrustAndLatestRequest() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "Nexus.shareQuiet")
        let peer = UUID()
        let original = QuietMode(defaults: defaults, readStatus: { false })
        original.receive(try XCTUnwrap(FeatureWire.encode(QuietState(on: true, since: 20))), from: peer)
        var launches = 0
        let restored = QuietMode(defaults: defaults, readStatus: { false }) { _, done in
            launches += 1
            done(true)
        }
        restored.openRequest(since: 20, on: true)
        XCTAssertEqual(launches, 0)
        restored.isTrusted = { $0 == peer }
        restored.openRequest(since: 19, on: true)
        restored.openRequest(since: 20, on: false)
        XCTAssertEqual(launches, 0)
        restored.openRequest(since: 20, on: true)
        restored.openRequest(since: 20, on: true)
        XCTAssertEqual(launches, 1)
        restored.setEnabled(false)
        XCTAssertNil(defaults.data(forKey: "Nexus.pendingFocusRequest"))
    }

    func testBluetoothRestoresOnlyLastAuthenticatedAddressPerTrustedPeer() {
        let peer = UUID(), previous = UUID(), current = UUID(), removed = UUID()
        let saved = [previous: peer, UUID(): removed]
        let updated = BlePeerCache.remember(current, for: peer, in: saved)
        XCTAssertNil(updated[previous])
        XCTAssertEqual(BlePeerCache.retained(updated, trusted: [peer]), [current: peer])
        XCTAssertTrue(BlePeerCache.retained(updated, trusted: []).isEmpty)
    }

    @MainActor
    func testQuietAutomationDoesNotOpenShortcuts() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "Nexus.shareQuiet")
        let quiet = QuietMode(defaults: defaults, readStatus: { false }) { _, _ in
            XCTFail("An automation must not open another app")
        }
        let peer = UUID()
        XCTAssertEqual(quiet.takeForAutomation(), .unchanged)
        for (index, on) in [true, false, true, false].enumerated() {
            let json = try XCTUnwrap(FeatureWire.encode(QuietState(on: on, since: UInt64(index + 1))))
            quiet.receive(json, from: peer)
            XCTAssertEqual(quiet.takeForAutomation(), on ? .turnOn : .turnOff)
            quiet.receive(json, from: peer)
            XCTAssertEqual(quiet.takeForAutomation(), .unchanged)
        }
        quiet.setEnabled(false)
        quiet.receive(try XCTUnwrap(FeatureWire.encode(QuietState(on: true, since: 9))), from: peer)
        XCTAssertEqual(quiet.takeForAutomation(), .unchanged)
    }

    @MainActor
    func testQuietModeOffWhenFocusStatusStaysFalse() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "Nexus.shareQuiet")
        var urls = [URL]()
        let quiet = QuietMode(defaults: defaults, readStatus: { false }) { url, done in
            urls.append(url)
            done(true)
        }
        quiet.automatic = true
        var clock = 0.0
        quiet.uptime = { clock }
        let peer = UUID()
        for (index, on) in [true, false].enumerated() {
            let json = try XCTUnwrap(FeatureWire.encode(QuietState(on: on, since: UInt64(index + 1))))
            quiet.receive(json, from: peer)
            if !on {
                XCTAssertEqual(urls.count, 1)
                clock += 1
                quiet.applyIfActive()
            }
            XCTAssertEqual(urls.count, index + 1)
            let items = try XCTUnwrap(URLComponents(url: try XCTUnwrap(urls.last), resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(items.first?.value, FocusCommand.name(on))
            let callback = try XCTUnwrap(items.first { $0.name == "x-success" }?.value.flatMap(URL.init(string:)))
            quiet.returnedFromShortcut(callback)
            XCTAssertEqual(quiet.statusUnconfirmed, on)
            XCTAssertNil(quiet.pending)
            quiet.receive(json, from: peer)
            XCTAssertEqual(urls.count, index + 1)
        }
        XCTAssertNil(quiet.pending)
    }

    @MainActor
    func testQuietModeRequests() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "Nexus.shareQuiet")
        var observed: Bool? = false
        var opened = [URL]()
        let quiet = QuietMode(defaults: defaults, readStatus: { observed }) { url, done in
            opened.append(url)
            done(true)
        }
        let peer = UUID()
        func receive(_ on: Bool, _ since: UInt64) throws {
            let json = try XCTUnwrap(FeatureWire.encode(QuietState(on: on, since: since)))
            quiet.receive(json, from: peer)
        }
        quiet.isTrusted = { $0 == peer }
        quiet.runShortcut(true)
        quiet.runShortcut(false)
        XCTAssertEqual(opened.map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first?.value },
                       ["Nexus Focus On", "Nexus Focus Off"])
        let callbacks = try XCTUnwrap(URLComponents(url: opened[1], resolvingAgainstBaseURL: false)?.queryItems)
        let error = try XCTUnwrap(callbacks.first { $0.name == "x-error" }?.value.flatMap(URL.init(string:)))
        quiet.returnedFromShortcut(error)
        XCTAssertTrue(quiet.launchFailed)
        quiet.uptime = { .greatestFiniteMagnitude }
        opened.removeAll()
        try receive(true, 10)
        XCTAssertTrue(opened.isEmpty)
        try receive(false, 11)
        quiet.openRequest(since: 10, on: true)
        XCTAssertNil(quiet.pending)
        XCTAssertTrue(opened.isEmpty)
        quiet.automatic = true
        try receive(true, 12)
        quiet.applyIfActive()
        try receive(true, 12)
        quiet.openRequest(since: 12, on: true)
        XCTAssertEqual(opened.count, 1)
        observed = true
        quiet.refresh()
        XCTAssertNil(quiet.pending)
        observed = nil
        try receive(false, 13)
        XCTAssertEqual(opened.count, 1)
        quiet.setEnabled(false)
        XCTAssertNil(quiet.pending)
        XCTAssertFalse(quiet.automatic)
    }

    func testDirectWaitsForAddressOnGroupSubnet() {
        let host: [UInt8] = [192, 168, 49, 1]
        XCTAssertTrue(HotspotDirect.sameSubnet([192, 168, 49, 8], [255, 255, 255, 0], host))
        let old: [UInt8] = [192, 168, 49, 8]
        XCTAssertFalse(HotspotDirect.readyToOpen(original: old, matching: old, confirmed: false))
        XCTAssertFalse(HotspotDirect.readyToOpen(original: old, matching: nil, confirmed: true))
        XCTAssertTrue(HotspotDirect.readyToOpen(original: old, matching: old, confirmed: true))
        XCTAssertTrue(HotspotDirect.readyToOpen(original: old, matching: [192, 168, 49, 9], confirmed: false))
        XCTAssertTrue(HotspotDirect.readyToOpen(original: nil, matching: old, confirmed: false))
        XCTAssertFalse(HotspotDirect.sameSubnet([192, 168, 1, 8], [255, 255, 255, 0], host))
        XCTAssertFalse(HotspotDirect.sameSubnet(host, [255, 255, 255, 0], host))
        XCTAssertFalse(HotspotDirect.sameSubnet([], [], host))
    }

    func testDirectWaitsForPrivateWiFiAfterSettings() {
        let mask: [UInt8] = [255, 255, 255, 0]
        XCTAssertFalse(HotspotDirect.sameSubnet([169, 254, 1, 3], mask, [169, 254, 1, 1]))
        XCTAssertFalse(HotspotDirect.sameSubnet([192, 168, 137, 8], [0, 0, 0, 0], [192, 168, 137, 1]))
        XCTAssertTrue(HotspotDirect.sameSubnet([192, 168, 137, 8], mask, [192, 168, 137, 1]))
    }

    func testAppleDirectRouteSelection() {
        var phone = NexusDevice(id: UUID(), name: "Phone", platform: "ios", host: "", port: 0, fingerprint: "",
                                capabilities: [], trust: .trusted, online: true, bluetooth: true)
        XCTAssertTrue(AppleDirect.eligible(phone))
        phone.lan = true
        phone.host = "192.168.1.2"
        XCTAssertFalse(AppleDirect.eligible(phone))
        phone.host = "127.0.0.1"
        XCTAssertTrue(AppleDirect.eligible(phone))
        phone.trust = .blocked
        XCTAssertFalse(AppleDirect.eligible(phone))
        phone.trust = .trusted
        phone.platform = "android"
        XCTAssertFalse(AppleDirect.eligible(phone))
    }

    func testQuietModeCommands() throws {
        for on in [true, false] {
            let name = on ? "Nexus Focus On" : "Nexus Focus Off"
            let file = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "shortcut"))
            XCTAssertGreaterThan(try Data(contentsOf: file).count, 0)
            let token = UUID()
            let url = try XCTUnwrap(FocusCommand.runURL(on, token: token))
            XCTAssertEqual(url.scheme, "shortcuts")
            XCTAssertEqual(url.host, "x-callback-url")
            XCTAssertEqual(url.path, "/run-shortcut")
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(items.first, URLQueryItem(name: "name", value: name))
            for result in ["success", "error", "cancel"] {
                XCTAssertTrue(items.contains(URLQueryItem(name: "x-\(result)", value: "nexus-focus://\(result)/\(token.uuidString)")))
            }
        }
    }

    func testQuietModeStateTimestamp() {
        let local = QuietState(on: false, since: 20)
        XCTAssertFalse(local.takes(QuietState(on: true, since: 19)))
        XCTAssertTrue(local.takes(QuietState(on: true, since: 20)))
        XCTAssertFalse(QuietState(on: true, since: 20).takes(local))
        XCTAssertTrue(local.takes(QuietState(on: false, since: 21)))
        XCTAssertFalse(local.takes(QuietState(on: false, since: 20)))
    }

    func testReceivedPhotosRecognizeImagesAndSkipOtherFiles() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }

        let photo = directory.appendingPathComponent("Photo.PNG")
        try UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }.write(to: photo)
        let invalid = directory.appendingPathComponent("Not a photo.jpg")
        try Data("plain text".utf8).write(to: invalid)
        let folder = directory.appendingPathComponent("Folder.jpg")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)

        XCTAssertTrue(ReceivedPhotos.isPhotoFile(photo))
        XCTAssertFalse(ReceivedPhotos.isPhotoFile(invalid))
        XCTAssertFalse(ReceivedPhotos.isPhotoFile(folder))
        XCTAssertFalse(ReceivedPhotos.isPhotoFile(directory.appendingPathComponent("Missing.jpg")))
    }

    func testSharedPeerCacheAndLinkReceipt() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: container) }
        let peer = SharedPeer(id: UUID(), name: "Mac", platform: "macos", host: "192.168.1.2",
                              port: 3030, capabilities: ["file-transfer", "handoff"])
        XCTAssertTrue(SharedPeerCache.load(in: container).isEmpty)
        try SharedPeerCache.save([peer], in: container)
        let cached = SharedPeerCache.load(in: container)
        XCTAssertEqual(cached, [peer])
        // The extension may get no Bonjour results while the app knows the Mac's address.
        XCTAssertEqual(SharedPeerCache.recipients(cached: cached, live: [], trusted: [peer.id], capability: "file-transfer"), [peer])
        XCTAssertEqual(SharedPeerCache.recipients(cached: cached, live: [], trusted: [peer.id], capability: "handoff"), [peer])
        XCTAssertTrue(SharedPeerCache.recipients(cached: cached, live: [], trusted: [], capability: "handoff").isEmpty)
        let moved = SharedPeer(id: peer.id, name: peer.name, platform: peer.platform, host: "192.168.1.3",
                               port: 3031, capabilities: [])
        let updated = SharedPeerCache.recipients(cached: cached, live: [moved], trusted: [peer.id], capability: "handoff")
        XCTAssertEqual(updated.first?.host, moved.host)
        XCTAssertEqual(updated.first?.capabilities, peer.capabilities)
        try SharedPeerCache.save([], in: container)
        XCTAssertTrue(SharedPeerCache.load(in: container).isEmpty)

        let record = HandoffRecord(peerName: peer.name, incoming: false, shown: "https://example.com/")
        try SharedLinks.recordSent(record, in: container)
        XCTAssertEqual(SharedLinks.sentRecords(in: container).map(\.record), [record])
    }

    func testSharedLinksReadURLProvider() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/a?q=one%20two"))
        let provider = NSItemProvider(object: url as NSURL)
        XCTAssertTrue(SharedLinks.canImport(provider))
        let imported = try await SharedLinks.read(from: provider)
        XCTAssertEqual(imported, url)
        XCTAssertFalse(SharedLinks.canImport(NSItemProvider(object: "A note" as NSString)))
        XCTAssertFalse(SharedLinks.canImport(NSItemProvider(object: URL(fileURLWithPath: "/private/file") as NSURL)))
    }

    func testSharedLinksPersistUntilRemovedAndRejectUnsafeSchemes() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: container) }
        let first = try XCTUnwrap(URL(string: "https://example.com/a?q=one%20two"))
        let second = try XCTUnwrap(URL(string: "http://example.org/b"))
        XCTAssertTrue(SharedLinks.pending(in: container).isEmpty)
        try SharedLinks.save(first, in: container)
        try SharedLinks.save(second, in: container)
        XCTAssertThrowsError(try SharedLinks.save(URL(fileURLWithPath: "/private/file"), in: container))
        XCTAssertThrowsError(try SharedLinks.save(try XCTUnwrap(URL(string: "shortcuts://run-shortcut")), in: container))

        let pending = SharedLinks.pending(in: container)
        XCTAssertEqual(Set(pending.map(\.url)), Set([first, second]))
        XCTAssertEqual(SharedLinks.pending(in: container), pending)
        try SharedLinks.remove(try XCTUnwrap(pending.first { $0.url == first }))
        XCTAssertEqual(SharedLinks.pending(in: container).map(\.url), [second])
    }

    func testSharedVideosOnlyImportPublishedBatchesAndKeepDuplicateNames() throws {
        let manager = FileManager.default
        let container = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: container) }
        let temporary = container.appendingPathComponent("app-temporary")
        let batch = try SharedVideos.stage(in: container)
        for value in ["first", "second"] {
            let item = batch.appendingPathComponent(UUID().uuidString)
            try manager.createDirectory(at: item, withIntermediateDirectories: false)
            try Data(value.utf8).write(to: item.appendingPathComponent("IMG_0001.MOV"))
        }

        XCTAssertTrue(SharedVideos.takePending(in: container, temporaryDirectory: temporary).isEmpty)
        try SharedVideos.publish(batch)
        let imported = SharedVideos.takePending(in: container, temporaryDirectory: temporary)
        XCTAssertEqual(imported.map(\.lastPathComponent), ["IMG_0001.MOV", "IMG_0001.MOV"])
        XCTAssertEqual(Set(try imported.map { try String(contentsOf: $0, encoding: .utf8) }), ["first", "second"])
        XCTAssertTrue(SharedVideos.takePending(in: container, temporaryDirectory: temporary).isEmpty)
        XCTAssertEqual(Set(SharedVideos.takePending(in: container, recovering: true, temporaryDirectory: temporary)), Set(imported))

        imported.forEach(SharedVideos.remove)
        XCTAssertTrue(SharedVideos.takePending(in: container, recovering: true, temporaryDirectory: temporary).isEmpty)
    }

    func testDiscardDeferredShareDoesNotReturnAfterRestart() throws {
        let manager = FileManager.default
        let container = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: container) }
        let temporary = container.appendingPathComponent("app-temporary")
        let batch = try SharedVideos.stage(in: container)
        for name in ["first.mov", "second.mov"] {
            let item = batch.appendingPathComponent(UUID().uuidString)
            try manager.createDirectory(at: item, withIntermediateDirectories: false)
            try Data(name.utf8).write(to: item.appendingPathComponent(name))
        }
        try SharedVideos.publish(batch)
        let imported = SharedVideos.takePending(in: container, temporaryDirectory: temporary)
        XCTAssertEqual(imported.count, 2)
        for file in imported { try SharedVideos.discard(file) }
        XCTAssertTrue(SharedVideos.takePending(in: container, recovering: true, temporaryDirectory: temporary).isEmpty)
        try SharedVideos.discard(try XCTUnwrap(imported.first))

        try SharedLinks.save(try XCTUnwrap(URL(string: "https://example.com/1")), in: container)
        try SharedLinks.save(try XCTUnwrap(URL(string: "https://example.com/2")), in: container)
        let links = SharedLinks.pending(in: container)
        XCTAssertEqual(links.count, 2)
        for link in links { try SharedLinks.remove(link) }
        XCTAssertTrue(SharedLinks.pending(in: container).isEmpty)
        try SharedLinks.remove(try XCTUnwrap(links.first))
    }

    func testRestartAbandonsPresentedDeferredShareButKeepsNewItems() throws {
        let manager = FileManager.default
        let container = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: container) }
        let temporary = container.appendingPathComponent("app-temporary")
        func publish(_ name: String) throws {
            let batch = try SharedVideos.stage(in: container)
            let item = batch.appendingPathComponent(UUID().uuidString)
            try manager.createDirectory(at: item, withIntermediateDirectories: false)
            try Data(name.utf8).write(to: item.appendingPathComponent(name))
            try SharedVideos.publish(batch)
        }
        try publish("shown.mov")
        let shown = SharedVideos.takePending(in: container, temporaryDirectory: temporary)
        XCTAssertEqual(shown.map(\.lastPathComponent), ["shown.mov"])
        SharedVideos.markPresented(Set(shown))

        try publish("not-shown.mov")
        let notShown = SharedVideos.takePending(in: container, temporaryDirectory: temporary)
        XCTAssertEqual(notShown.map(\.lastPathComponent), ["not-shown.mov"])
        try publish("new.mov")

        // A new process must discard the old picker, but preserve imports it never showed.
        let afterRestart = SharedVideos.takePending(in: container, recovering: true, temporaryDirectory: temporary)
        XCTAssertEqual(Set(afterRestart.map(\.lastPathComponent)), ["not-shown.mov", "new.mov"])
        XCTAssertFalse(manager.fileExists(atPath: try XCTUnwrap(shown.first).path))
        SharedVideos.markPresented(Set(afterRestart))
        XCTAssertTrue(SharedVideos.takePending(in: container, recovering: true, temporaryDirectory: temporary).isEmpty)

        let old = try XCTUnwrap(URL(string: "https://example.com/old"))
        let fresh = try XCTUnwrap(URL(string: "https://example.com/new"))
        try SharedLinks.save(old, in: container)
        SharedLinks.markPresented(SharedLinks.pending(in: container))
        // Returning from the background within the same process still retains the link.
        XCTAssertEqual(SharedLinks.pending(in: container).map(\.url), [old])
        try SharedLinks.save(fresh, in: container)
        SharedLinks.discardPresented(in: container)
        XCTAssertEqual(SharedLinks.pending(in: container).map(\.url), [fresh])
        SharedLinks.markPresented(SharedLinks.pending(in: container))
        SharedLinks.discardPresented(in: container)
        XCTAssertTrue(SharedLinks.pending(in: container).isEmpty)
    }

    func testSharedVideoSendingLeaseAndHistory() throws {
        let manager = FileManager.default
        let container = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: container) }
        let temporary = container.appendingPathComponent("app-temporary")
        let batch = try SharedVideos.stage(in: container)
        for name in ["sent.mov", "pending.mov"] {
            let directory = batch.appendingPathComponent(UUID().uuidString)
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data(name.utf8).write(to: directory.appendingPathComponent(name))
        }
        var lease: SharedVideos.Lease? = try SharedVideos.prepareForSending(batch)
        XCTAssertNotNil(lease)
        XCTAssertEqual(Set(SharedVideos.files(in: batch).map(\.lastPathComponent)), ["sent.mov", "pending.mov"])
        // The app must not take a batch that is being sent by the extension.
        XCTAssertTrue(SharedVideos.takePending(in: container, temporaryDirectory: temporary).isEmpty)
        let sent = try XCTUnwrap(SharedVideos.files(in: batch).first { $0.lastPathComponent == "sent.mov" })
        let record = TransferRecord(id: UUID(), file: sent.lastPathComponent, from: "iPhone", to: "Mac",
                                    date: Date(), incoming: false)
        try SharedVideos.recordSent(record, in: container)
        SharedVideos.remove(sent)
        XCTAssertEqual(SharedVideos.sentRecords(in: container).map(\.record), [record])
        // A terminated extension releases its lock; only the remaining video is recovered.
        lease = nil
        let recovered = SharedVideos.takePending(in: container, temporaryDirectory: temporary)
        XCTAssertEqual(recovered.map(\.lastPathComponent), ["pending.mov"])
        recovered.forEach(SharedVideos.remove)
        XCTAssertTrue(SharedVideos.takePending(in: container, recovering: true, temporaryDirectory: temporary).isEmpty)
    }

    func testCustomizeTabsAndRestoreTheirFeatures() throws {
        let suite = "nexus-page-visibility-tests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var visibility = PageVisibility(defaults: defaults)
        XCTAssertTrue(AppTab.allCases.allSatisfy(visibility.shows))
        XCTAssertEqual(visibility.sharePages, [.files, .clipboard, .links])

        visibility.setTab(.devices, enabled: false)
        XCTAssertTrue(visibility.shows(.devices))
        visibility.setFeature(.files, enabled: false)
        visibility.setFeature(.links, enabled: false)
        XCTAssertEqual(visibility.sharePages, [.clipboard])
        XCTAssertEqual(visibility.entry(for: .share), .clipboardSync)
        XCTAssertFalse(visibility.allows(.fileTransfer))

        visibility.setTab(.share, enabled: false)
        visibility.setFeature(.camera, enabled: false)
        visibility.setFeature(.microphone, enabled: false)
        visibility.setFeature(.sound, enabled: false)
        visibility.setFeature(.remoteControl, enabled: false)
        visibility.save(to: defaults)

        visibility = PageVisibility(defaults: defaults)
        XCTAssertNil(visibility.entry(for: .share))
        XCTAssertTrue(visibility.shows(.media))
        XCTAssertTrue(visibility.shows(.virtualDisplay))
        XCTAssertFalse(visibility.shows(.camera))
        XCTAssertFalse(visibility.shows(.microphone))
        XCTAssertFalse(visibility.shows(.sound))
        XCTAssertTrue(visibility.shows(.remote))
        XCTAssertTrue(visibility.shows(.trackpad))
        XCTAssertFalse(visibility.shows(.remoteControl))

        visibility.setTab(.share, enabled: true)
        XCTAssertEqual(visibility.sharePages, [.clipboard])
        visibility.setFeature(.clipboard, enabled: false)
        XCTAssertFalse(visibility.shows(.share))
        visibility.setTab(.share, enabled: true)
        XCTAssertEqual(visibility.sharePages, [.files, .clipboard, .links])
    }

    func testPhotoDropLoadsConcreteImageRepresentation() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { _ in }
        try bytes.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let provider = NSItemProvider()
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { completion in
            completion(source, false, nil)
            return nil
        }
        XCTAssertEqual(DroppedFileImporter.contentType(for: provider), .png)
        let imported = expectation(description: "Photo imported")
        DroppedFileImporter.load(provider) { url in
            defer { imported.fulfill() }
            guard let url else { XCTFail("Photo was not imported"); return }
            defer { SendFileStaging.remove(url) }
            XCTAssertTrue(SendFileStaging.owns(url))
            XCTAssertEqual(url.pathExtension, "png")
            XCTAssertEqual(try? Data(contentsOf: url), bytes)
        }
        wait(for: [imported], timeout: 5)
    }

    func testPhotoDropAcceptsImageObject() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 3)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 3))
        }
        let provider = NSItemProvider(object: image)
        provider.suggestedName = "Photo"
        XCTAssertTrue(DroppedFileImporter.canLoad(provider))
        let imported = expectation(description: "Image object imported")
        DroppedFileImporter.load(provider) { url in
            defer { imported.fulfill() }
            guard let url else { XCTFail("Image was not imported"); return }
            defer { SendFileStaging.remove(url) }
            XCTAssertTrue(SendFileStaging.owns(url))
            XCTAssertNotNil(UIImage(contentsOfFile: url.path))
        }
        wait(for: [imported], timeout: 5)
    }

    func testFilesWithSameNameHaveIndependentStagingPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = root.appendingPathComponent("first").appendingPathComponent("test.txt")
        let second = root.appendingPathComponent("second").appendingPathComponent("test.txt")
        try FileManager.default.createDirectory(at: first.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("one".utf8).write(to: first)
        try Data("two".utf8).write(to: second)
        let stagedFirst = try SendFileStaging.keep(first)
        let stagedSecond = try SendFileStaging.keep(second)
        defer { SendFileStaging.remove(stagedFirst); SendFileStaging.remove(stagedSecond) }
        XCTAssertNotEqual(stagedFirst, stagedSecond)
        XCTAssertEqual(stagedFirst.lastPathComponent, "test.txt")
        XCTAssertEqual(stagedSecond.lastPathComponent, "test.txt")
        XCTAssertEqual(try Data(contentsOf: stagedFirst), Data("one".utf8))
        XCTAssertEqual(try Data(contentsOf: stagedSecond), Data("two".utf8))
    }

    func testTabletSectionsHaveDesktopOrderAndIndependentVisibility() throws {
        XCTAssertEqual(TabletSection.allCases, [.devices, .share, .screen, .phone, .media, .remote])
        XCTAssertEqual(TabletSection.screen.pages, [.desktop, .display])
        XCTAssertEqual(TabletSection.remote.pages, [.controls])
        XCTAssertEqual(TabletSection.phone.pages, [.notifications, .calls, .phoneData])
        XCTAssertEqual(TabletSection.media.pages, [.sound, .camera, .microphone])
        XCTAssertEqual(TabletPage(rawValue: "Remote camera")?.section, .media)
        let suite = "nexus-tablet-pages-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var visibility = PageVisibility(defaults: defaults)
        visibility.setTabletSection(.screen, enabled: false)
        XCTAssertFalse(visibility.showsTablet(.desktop))
        XCTAssertTrue(visibility.shows(.remote))
        visibility.setTabletSection(.screen, enabled: true)
        visibility.setTabletPage(.desktop, enabled: false)
        XCTAssertEqual(visibility.tabletPages(in: .screen), [.display])
        visibility.save(to: defaults)
        XCTAssertFalse(PageVisibility(defaults: defaults).showsTablet(.desktop))

        visibility.setTabletPage(.controls, enabled: false)
        XCTAssertFalse(visibility.tabletPageEnabled(.controls))
        XCTAssertTrue(visibility.showsTablet(.controls), "The trackpad keeps the Remote workspace available")
        visibility.setFeature(.trackpad, enabled: false)
        XCTAssertFalse(visibility.showsTablet(.remote))
        visibility.setTabletSection(.remote, enabled: true)
        XCTAssertTrue(visibility.tabletPageEnabled(.controls))
        XCTAssertTrue(visibility.featureEnabled(.trackpad))
    }

    func testTabletMessageRecipientsAcceptNumbersAndEmails() {
        XCTAssertEqual(TabletMessageDraft.recipients("+1 555 123; person@example.com, invalid"), ["+1 555 123", "person@example.com"])
    }

    func testTabletDesktopKeyboardUsesPhysicalMacKeyCodes() {
        XCTAssertEqual(DisplayKeyboard.macCode(for: 4), 0)
        XCTAssertEqual(DisplayKeyboard.macCode(for: 40), 36)
        XCTAssertEqual(DisplayKeyboard.macCode(for: 79), 124)
        XCTAssertEqual(DisplayKeyboard.macCode(for: 227), 55)
        XCTAssertNil(DisplayKeyboard.macCode(for: 0))
    }

    func testTabletLayoutUsesCurrentWindowAndPreservesSidebarPreference() {
        XCTAssertFalse(TabletLayout.compactSidebar(windowWidth: 834, collapsed: false))
        XCTAssertFalse(TabletLayout.compactSidebar(windowWidth: 1194, collapsed: false))
        XCTAssertTrue(TabletLayout.compactSidebar(windowWidth: 834, collapsed: true))
        XCTAssertTrue(TabletLayout.compactSidebar(windowWidth: 500, collapsed: false))
        XCTAssertEqual(TabletLayout.sidebarWidth(compact: true), 66)
        XCTAssertEqual(TabletLayout.sidebarWidth(compact: false), 226)
        XCTAssertFalse(TabletLayout.usesColumns(workspaceWidth: 719))
        XCTAssertTrue(TabletLayout.usesColumns(workspaceWidth: 720))
        XCTAssertFalse(TabletLayout.usesDeviceColumns(workspaceWidth: 758, landscape: false))
        XCTAssertFalse(TabletLayout.usesDeviceColumns(workspaceWidth: 1000, landscape: false))
        XCTAssertTrue(TabletLayout.usesDeviceColumns(workspaceWidth: 958, landscape: true))
        XCTAssertFalse(TabletLayout.usesDeviceColumns(workspaceWidth: 700, landscape: true))
    }

    func testSharedRequestsHaveOneVisibleWindow() {
        var model = VisibleWindowOrder()
        let first = UUID()
        let second = UUID()
        model.set(first, visible: true)
        model.set(second, visible: true)
        XCTAssertEqual(model.first, first)
        model.set(first, visible: false)
        XCTAssertEqual(model.first, second)
        model.set(first, visible: true)
        XCTAssertEqual(model.first, second)
        model.prefer(first)
        XCTAssertEqual(model.first, first)
        model.prefer(UUID())
        XCTAssertEqual(model.first, first)
        model.set(second, visible: false)
        model.set(first, visible: false)
        XCTAssertNil(model.first)
    }

    func testTrackpadTapsAndThreeFingerSwipe() {
        var g = TrackpadGesture()
        let p = CGPoint(x: 100, y: 30)
        for (fingers, button) in [(1, InputButton.left), (2, .right), (3, .middle)] {
            for n in 1...fingers { XCTAssertTrue(g.contacts(n, at: p, time: 0).isEmpty) }
            for n in (0..<fingers).reversed() {
                XCTAssertEqual(g.contacts(n, at: p, time: 0.1), n == 0 ? [.click(button)] : [])
            }
        }
        for n in 1...3 { _ = g.contacts(n, at: p, time: 1) }
        XCTAssertEqual(g.motion(to: CGPoint(x: 55, y: 32), time: 1.6, speed: 1, direction: 1), [.space(.next)])
        XCTAssertTrue(g.motion(to: CGPoint(x: 40, y: 31), time: 1.7, speed: 1, direction: 1).isEmpty)
        for n in (0..<3).reversed() { XCTAssertTrue(g.contacts(n, at: p, time: 1.8).isEmpty) }
    }

    func testWindowSwitcherStepsUntilLastFingerLifts() {
        var g = TrackpadGesture()
        g.windowSwitcher = true
        let p = CGPoint(x: 150, y: 30)
        _ = g.contacts(3, at: p, time: 0)
        XCTAssertEqual(g.motion(to: CGPoint(x: 100, y: 30), time: 0.1, speed: 1, direction: 1), [.windowSwitch(.next)])
        XCTAssertEqual(g.motion(to: CGPoint(x: 60, y: 30), time: 0.2, speed: 1, direction: 1), [.windowSwitch(.next)])
        XCTAssertEqual(g.motion(to: CGPoint(x: 110, y: 30), time: 0.3, speed: 1, direction: 1), [.windowSwitch(.previous)])
        XCTAssertTrue(g.contacts(2, at: p, time: 0.4).isEmpty)
        XCTAssertTrue(g.contacts(1, at: p, time: 0.5).isEmpty)
        XCTAssertEqual(g.contacts(0, at: p, time: 0.6), [.windowSwitch(.commit)])

        _ = g.contacts(3, at: p, time: 1)
        _ = g.motion(to: CGPoint(x: 100, y: 30), time: 1.1, speed: 1, direction: 1)
        XCTAssertEqual(g.cancel(), [.windowSwitch(.cancel)])
    }

    func testTrackpadPinchZoomAndScrollAreSeparate() {
        let center = CGPoint(x: 100, y: 100)
        var gesture = TrackpadGesture()
        gesture.zoomEnabled = true
        _ = gesture.contacts(2, at: center, time: 0, span: 80)
        XCTAssertEqual(gesture.motion(to: center, time: 0.1, speed: 1, direction: 1, span: 100), [.magnify(scale: 1.25)])
        XCTAssertEqual(gesture.motion(to: center, time: 0.2, speed: 1, direction: 1, span: 80), [.magnify(scale: 0.8)])
        XCTAssertEqual(gesture.inertia(at: 0.2), .zero)
        XCTAssertEqual(gesture.contacts(0, at: .zero, time: 0.3), [.magnifyEnd])
        _ = gesture.contacts(2, at: center, time: 1, span: 80)
        XCTAssertEqual(gesture.motion(to: CGPoint(x: 100, y: 110), time: 1.1, speed: 1, direction: 1, span: 80), [.scroll(0, 10)])
    }

    func testTrackpadSpacesSupportAndDirections() throws {
        let olderMac = #"{"feature":"remote-input","kind":"state","enabled":true,"actions":["move","scroll"]}"#
        XCTAssertNil(try XCTUnwrap(FeatureWire.decode(InputState.self, olderMac)).spaces)
        for direction in [SpaceDirection.next, .previous] {
            let json = try XCTUnwrap(FeatureWire.encode(InputMessage.space(direction)))
            XCTAssertEqual(FeatureWire.envelope(json)?.kind, "space")
            XCTAssertEqual(FeatureWire.decode(InputMessage.self, json)?.direction, direction)
        }
    }

    func testTrackpadTypingPreservesUnicodeAndLimitsEachMessage() {
        let text = "👩‍💻" + String(repeating: "\u{301}", count: 800)
        let messages = InputMessage.typing(text + "\r\nПривет")
        let chunks = messages.prefix { $0.kind == "text" }
        XCTAssertEqual(chunks.compactMap(\.text).joined(), text)
        XCTAssertTrue(chunks.allSatisfy { (1...1024).contains($0.text?.utf8.count ?? 0) })
        XCTAssertEqual(Array(messages.dropFirst(chunks.count)), [.key(.enter), InputMessage(kind: "text", text: "Привет")])
    }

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

    func testLaunchSplashPlaysOnceForALaunchByHand() {
        var splash = LaunchSplash()
        XCTAssertTrue(splash.take(secondsSinceLaunch: 0.4, foreground: true))
        // A second window, or the window again after the app was in the background: no animation.
        XCTAssertFalse(splash.take(secondsSinceLaunch: 0.5, foreground: true))

        var background = LaunchSplash()
        XCTAssertFalse(background.take(secondsSinceLaunch: 0.1, foreground: false))
        var reopened = LaunchSplash()
        XCTAssertFalse(reopened.take(secondsSinceLaunch: 40, foreground: true))
    }

    func testLaunchSplashSteps() {
        XCTAssertEqual(LaunchSplash.step(at: 0.1), .background)
        XCTAssertEqual(LaunchSplash.step(at: 0.3), .logo)
        XCTAssertEqual(LaunchSplash.step(at: 0.6), .pulse)
        XCTAssertEqual(LaunchSplash.step(at: 0.8), .text)
        XCTAssertEqual(LaunchSplash.step(at: 0.95), .app)
        XCTAssertEqual(LaunchSplash.progress(0, from: 0.2, to: 0.5), 0)
        XCTAssertEqual(LaunchSplash.progress(0.5, from: 0.2, to: 0.5), 1)
        XCTAssertGreaterThan(LaunchSplash.progress(0.35, from: 0.2, to: 0.5), 0.5)
    }

    func testBatteryLook() {
        XCTAssertEqual(BatteryLook.icon(percent: 50, state: "charging"), "battery.100.bolt")
        XCTAssertEqual(BatteryLook.icon(percent: 90, state: "unplugged"), "battery.100")
        XCTAssertEqual(BatteryLook.icon(percent: 10, state: "unplugged"), "battery.0")
        XCTAssertEqual(BatteryLook.tint(percent: 15, state: "unplugged"), .red)
        XCTAssertEqual(BatteryLook.tint(percent: 15, state: "charging"), .green)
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

    func testRunningTransferKeepsTheAppAwake() {
        XCTAssertTrue(TransferPhase.transferring.keepsAppAwake)
        XCTAssertTrue(TransferPhase.verifying.keepsAppAwake)
        XCTAssertTrue(TransferPhase.requested.keepsAppAwake)
        XCTAssertFalse(TransferPhase.waitingForAcceptance.keepsAppAwake, "an offer that waits for a tap does not hold iOS")
        for phase in [TransferPhase.completed, .failed, .cancelled, .rejected, .idle] {
            XCTAssertFalse(phase.keepsAppAwake, "\(phase) is over")
        }
    }

    func testSecondOfferWaitsForTheFirst() {
        let first = IncomingOffer(transferId: UUID(), peerName: "A", peerId: UUID(), files: [])
        let second = IncomingOffer(transferId: UUID(), peerName: "B", peerId: UUID(), files: [])
        var line = OfferLine()
        line.add(first)
        line.add(second)
        XCTAssertEqual(line.shown, first)
        XCTAssertEqual(line.waiting, [second])
        line.drop(first.transferId)
        XCTAssertEqual(line.shown, second)
        line.drop(second.transferId)
        XCTAssertNil(line.shown)
    }

    func testDesktopQuietPacket() throws {
        let hex = "4e585131000102030405060708090a0b0c0d0e0f000102030405060708090a0b4702d61ba0b6331b8c41978bb18c2b9d7cd68734f07b5f7c3867e5851d6900b20110aefcafc1129874a47fed88872838ee59608d5ad6a3da3f972a1918e3f5eef03cc67ad3d126611c54aa6eef8f0ee8388ac96276635368fdfd9ecc78f0b98dcbf859e6a441c81a9e1c3e651207b2073538475299a7fbd6f2d6d3"
        var packet = Data(stride(from: 0, to: hex.count, by: 2).compactMap { offset in
            UInt8(hex.dropFirst(offset).prefix(2), radix: 16)
        })
        let key: (UUID, Data) -> Data? = { _, _ in Data(0..<32) }
        let (sender, state) = try XCTUnwrap(DesktopQuietPacket.open(packet, now: 1700000000, key: key))
        let nonce = try AES.GCM.Nonce(data: Data(0..<12))
        XCTAssertEqual(DesktopQuietPacket.seal(state, presence: sender, now: 1700000000,
                                               key: Data(0..<32), nonce: nonce), packet)
        XCTAssertNotEqual(DesktopQuietPacket.toDesktop, DesktopQuietPacket.context)
        XCTAssertEqual(sender, UUID(uuidString: "00010203-0405-0607-0809-0a0b0c0d0e0f"))
        XCTAssertEqual(state, QuietState(on: true, since: 1699999999))
        XCTAssertNil(DesktopQuietPacket.open(packet, now: 1700000061, key: key))
        XCTAssertNil(DesktopQuietPacket.open(packet, now: 1700000000) { _, _ in nil })
        packet[4] ^= 1
        XCTAssertNil(DesktopQuietPacket.open(packet, now: 1700000000, key: key))
    }

    @MainActor
    func testDesktopOffOverBluetoothAndLANOpensOneShortcut() throws {
        let hex = "4e585131000102030405060708090a0b0c0d0e0f000102030405060708090a0b4702d61ba0b6331b8d41978bb18c2b9d7cd68734f07b5f7c3867e5851d6900b20110aefcafc1129874a47fed88872838ee59608d5ad6a3da3f972a1918e3f5eef03cc67ad3d126611c54aa6eef8f0ee8388ac96276635368fdfd9ecc78f0b98dcbf859e6a441c81a9e1c3e017a45b3405ff7ca3b9a0ed3a28d265a"
        let packet = Data(stride(from: 0, to: hex.count, by: 2).compactMap {
            UInt8(hex.dropFirst($0).prefix(2), radix: 16)
        })
        let (sender, state) = try XCTUnwrap(DesktopQuietPacket.open(packet, now: 1700000000) { _, context in
            XCTAssertEqual(context, Data("NEXUS-BLE-DESKTOP-QUIET-1".utf8))
            return Data(0..<32)
        })
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "Nexus.shareQuiet")
        var launches = [URL]()
        let quiet = QuietMode(defaults: defaults, readStatus: { true }) { url, done in
            launches.append(url)
            done(true)
        }
        quiet.automatic = true
        quiet.receive(try XCTUnwrap(FeatureWire.encode(state)), from: sender)
        quiet.receive(#"{"on":false,"since":1699999999,"feature":"quiet-mode","kind":"state"}"#, from: sender)
        XCTAssertEqual(launches.count, 1)
        let url = try XCTUnwrap(launches.first)
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "Nexus Focus Off")
    }

    func testNotificationBleWireMatchesAndroid() throws {
        let key = Data(0..<32)
        let hex = "000102030405060708090a0b4702d61bc5e5c21af663f1eed09d0d1fe6f4bd169e142b155e0e86e469006fdc7232d32a3abefb750e0d53e0a1ff3bfbb96dbe"
        let packet = Data(stride(from: 0, to: hex.count, by: 2).compactMap { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)
        })
        let decoded = try XCTUnwrap(NotificationBleWire.open(packet, key: key))
        XCTAssertEqual(decoded.sequence, 1)
        XCTAssertEqual(decoded.json, "{\"feature\":\"notifications\"}")
        XCTAssertNil(NotificationBleWire.open(packet, key: Data(repeating: 0, count: 32)))
        var corrupted = packet
        corrupted[corrupted.count - 1] ^= 1
        XCTAssertNil(NotificationBleWire.open(corrupted, key: key))
        XCTAssertEqual(NotificationBleWire.proof(key, role: "ipad").map { String(format: "%02x", $0) }.joined(), "7175581e9f94a9fe8d2a65007e507aa8")
    }

    func testNotificationCodeDetectionAndLocalPrivacy() {
        XCTAssertEqual(OneTimeCode.find(in: "Your verification code is 482913. Do not share it."), "482913")
        XCTAssertEqual(OneTimeCode.find(in: "Код подтверждения 123 456"), "123456")
        XCTAssertNil(OneTimeCode.find(in: "Заказ от 19.12.2026, сумма 1234 руб."))
        XCTAssertNil(OneTimeCode.find(in: "Call +1 555 1234567"))
        XCTAssertTrue(PasteboardAccess.isPrivate([PasteboardAccess.concealed]))
        XCTAssertTrue(PasteboardAccess.isPrivate([PasteboardAccess.transient]))
        XCTAssertFalse(PasteboardAccess.isPrivate(["public.utf8-plain-text"]))
    }

    func testClipboardThumbnailRejectsEmptyData() {
        XCTAssertNil(PasteboardAccess.thumbnail(Data()))
        let disabled = UIDevice.current.userInterfaceIdiom == .pad
            ? String(localized: "Clipboard sync is off. Copies stay on this iPad.")
            : String(localized: "Clipboard sync is off. Copies stay on this iPhone.")
        XCTAssertEqual(PasteboardAccess.explanation(enabled: false, peerNames: ["Mac"]), disabled)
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

import AudioToolbox
import Contacts
import SwiftUI
import UIKit

/// The features that travel as feature messages: the same JSON the Rust core checks.
final class FeatureMessageTests: XCTestCase {
    func testEnvelopeShape() {
        XCTAssertEqual(FeatureWire.encode(HandoffOpen(url: "https://example.com/a")), #"{"feature":"handoff","kind":"open","url":"https://example.com/a"}"#)
        let json = FeatureWire.encode(ListRequest(feature: FeatureName.contacts, requestId: "r1", offset: 0, limit: 999)) ?? ""
        XCTAssertEqual(FeatureWire.envelope(json), FeatureEnvelope(feature: "contacts", kind: "list", requestId: "r1"))
        XCTAssertEqual(FeatureWire.decode(ListRequest.self, json)?.limit, 200)
    }

    func testHandoffHistoryKeepsFive() {
        var history: [HandoffRecord] = []
        for index in 0..<7 {
            history = HandoffHistory.adding(HandoffRecord(peerName: "Mac", incoming: index % 2 == 0, shown: "https://example.com/\(index)"), to: history)
        }
        XCTAssertEqual(history.count, 5)
        XCTAssertEqual(history.first?.shown, "https://example.com/6")
        XCTAssertEqual(history.last?.shown, "https://example.com/2")
        XCTAssertEqual(HandoffHistory.decode(HandoffHistory.encode(history)), history, "the history comes back after Nexus closes")
        XCTAssertTrue(HandoffHistory.decode(Data("not a list".utf8)).isEmpty)
        XCTAssertTrue(HandoffHistory.decode(nil).isEmpty)
    }

    func testHandoffDraft() {
        XCTAssertEqual(HandoffDraft.message(for: "example.com/x")?.url, "https://example.com/x")
        XCTAssertEqual(HandoffDraft.message(for: "a note")?.text, "a note")
        XCTAssertNil(HandoffDraft.message(for: "  "))
        XCTAssertNil(HandoffOpen.link(from: "file:///etc/hosts"))
    }

    func testCallsAndMessages() {
        XCTAssertEqual(PhoneDial.url(for: "+31 (20) 555-0100")?.absoluteString, "tel:+31205550100")
        XCTAssertNil(PhoneDial.url(for: "no number"))
        let compose = MessageCompose(recipients: ["+3120555"], body: "On my way")
        XCTAssertEqual(MessageLink.url(for: compose)?.absoluteString, "sms:+3120555&body=On%20my%20way")
    }

    func testPresence() {
        XCTAssertEqual(PhonePresence.state(phase: .active, protectedDataAvailable: true), .active)
        XCTAssertEqual(PhonePresence.state(phase: .background, protectedDataAvailable: true), .background)
        XCTAssertEqual(PhonePresence.state(phase: .active, protectedDataAvailable: false), .locked)
        var book = PresenceBook()
        let id = UUID()
        book.receive(FeatureWire.encode(PresenceState(state: .idle, since: 1)) ?? "", from: id)
        XCTAssertEqual(book.label(for: id), "Idle")
    }

    func testSoundUnpackAndJitter() {
        var data = Data()
        for value: Int16 in [16384, -16384, 32767, 0] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let planes = PCMUnpack.planes(data, channels: 2)
        XCTAssertEqual(planes.count, 2)
        XCTAssertEqual(planes[0], [0.5, Float(32767) / 32768])
        XCTAssertEqual(planes[1], [-0.5, 0])
        XCTAssertFalse(JitterRule().shouldDrop(queued: 0.2))
        XCTAssertTrue(JitterRule().shouldDrop(queued: 1))
    }

    func testAppGroupFollowsTheSideloadedSignature() {
        let profile = Data("""
        garbage<?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Entitlements</key><dict>
        <key>com.apple.security.application-groups</key><array><string>group.local.nexus.ios.ABCDE12345</string></array>
        </dict></dict></plist>more
        """.utf8)
        let provisioned = PhoneSoundShare.groups(inProfile: profile)
        XCTAssertEqual(provisioned, ["group.local.nexus.ios.ABCDE12345"])
        XCTAssertEqual(
            PhoneSoundShare.groupCandidates(named: "group.local.nexus.ios", provisioned: provisioned, bundleID: "local.nexus.ios.ABCDE12345.broadcast"),
            ["group.local.nexus.ios.ABCDE12345", "group.local.nexus.ios"]
        )
        XCTAssertEqual(
            PhoneSoundShare.groupCandidates(named: "group.local.nexus.ios", provisioned: [], bundleID: "local.nexus.ios"),
            ["group.local.nexus.ios"]
        )
        XCTAssertEqual(
            PhoneSoundShare.groupCandidates(named: "group.local.nexus.ios", provisioned: [], bundleID: "local.nexus.ios.ABCDE12345.share"),
            ["group.local.nexus.ios.ABCDE12345", "group.local.nexus.ios"]
        )
        XCTAssertEqual(PhoneSoundShare.groups(inProfile: Data("no plist".utf8)), [])
    }

    func testIncomingLinksOnlyOpenTheWebMailAndPhone() {
        XCTAssertNotNil(HandoffOpen.link(from: "https://example.com/a"))
        XCTAssertNotNil(HandoffOpen.link(from: "tel:+123"))
        XCTAssertNil(HandoffOpen.link(from: "itms-apps://apps.apple.com/app/id1"), "an app's own scheme lands on the clipboard instead")
        XCTAssertNil(HandoffOpen.link(from: "shortcuts://run-shortcut?name=x"))
    }

    func testFindWritesStayWithinAPacket() {
        var parts: [UUID: Data] = [:]
        let central = UUID()
        let packet = Data((0..<155).map { UInt8($0) })
        XCTAssertEqual(FindWrites.write(&parts, central: central, offset: 0, value: packet.prefix(100), size: 155), .waiting)
        XCTAssertEqual(FindWrites.write(&parts, central: central, offset: 100, value: packet.suffix(55), size: 155), .packet(packet))
        XCTAssertTrue(parts.isEmpty)
        XCTAssertEqual(FindWrites.write(&parts, central: central, offset: 60_000, value: Data(count: 20), size: 155), .refused)
        XCTAssertEqual(FindWrites.write(&parts, central: central, offset: 0, value: Data(count: 400), size: 155), .refused)
        for _ in 0..<1000 { _ = FindWrites.write(&parts, central: UUID(), offset: 0, value: Data(count: 10), size: 155) }
        XCTAssertEqual(parts.count, FindWrites.senders, "a stream of new centrals keeps only a few")
    }

    func testSameNamedPhotosGetACopyName() {
        var taken = Set<String>()
        func next(_ name: String, _ id: String) -> String {
            let picked = PhotoSharing.fileName(name, id: id, taken: taken)
            taken.insert(picked)
            return picked
        }
        XCTAssertEqual(next("IMG_0001.HEIC", "a"), "IMG_0001.HEIC")
        XCTAssertEqual(next("IMG_0001.HEIC", "b"), "IMG_0001-copy.HEIC")
        XCTAssertEqual(next("IMG_0001.HEIC", "c"), "IMG_0001-copy-2.HEIC")
        XCTAssertEqual(next("a/b.png", "d"), "a_b.png")
        XCTAssertEqual(next("..", "E/1"), "photo-E1")
    }

    func testPhotoThumbnailFitsFrame() {
        let size = CGSize(width: 1200, height: 1200)
        // Photos hands over thumbnails at one pixel per point.
        let photo = UIGraphicsImageRendererFormat()
        photo.scale = 1
        let noisy = UIGraphicsImageRenderer(size: size, format: photo).image { context in
            for x in stride(from: 0, to: 1200, by: 6) {
                for y in stride(from: 0, to: 1200, by: 6) {
                    UIColor(hue: CGFloat((x * 7 + y * 13) % 360) / 360, saturation: 1, brightness: 1, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 6, height: 6))
                }
            }
        }
        let jpeg = PhotoSharing.jpeg(noisy)
        XCTAssertNotNil(jpeg)
        XCTAssertLessThanOrEqual(jpeg?.count ?? .max, PhotoThumb.maxBytes)
        // A smaller copy is smaller in pixels too, not three times wider at the screen's scale.
        let shrunk = jpeg.flatMap { UIImage(data: $0) }
        XCTAssertLessThan((shrunk?.size.width ?? .infinity) * (shrunk?.scale ?? 1), 1200)
    }

    func testContactItem() {
        let contact = CNMutableContact()
        contact.givenName = "Anna"
        contact.familyName = "de Vries"
        contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "+31 6 1234 5678"))]
        let item = ContactSharing.item(contact)
        XCTAssertTrue(item.name.contains("Anna"))
        XCTAssertEqual(item.phones.first?.value, "+31 6 1234 5678")
        XCTAssertFalse(item.phones.first?.label.isEmpty ?? true)
    }

    func testCalendarColour() {
        XCTAssertEqual(CalendarSharing.hex(UIColor(red: 1, green: 0, blue: 0, alpha: 1).cgColor), "#FF0000")
        XCTAssertNil(CalendarSharing.hex(nil))
        let events = (0..<300).map { CalendarEvent(id: "\($0)", title: String(repeating: "t", count: 300), start: 0, end: 1, allDay: false, location: nil, calendar: nil, color: nil) }
        let pages = FeaturePaging.pages(events, limit: 500)
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertEqual(pages.reduce(0) { $0 + $1.count }, 300)
        for page in pages {
            XCTAssertLessThan(FeatureWire.encode(CalendarItems(requestId: "r", items: page, total: 300))?.utf8.count ?? .max, 64 * 1024)
        }
    }

    func testBroadcastBeat() {
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(PhoneSoundShare.isSending(since: start, beat: start, now: start.addingTimeInterval(1)))
        XCTAssertTrue(PhoneSoundShare.isSending(since: start, beat: start.addingTimeInterval(600), now: start.addingTimeInterval(600 + PhoneSoundShare.beatExpires)), "a long broadcast lives while the beat comes")
        XCTAssertFalse(PhoneSoundShare.isSending(since: start, beat: start.addingTimeInterval(2), now: start.addingTimeInterval(2 + PhoneSoundShare.beatExpires + 1)), "iOS ended the extension: the beat stopped, so the broadcast is over")
        XCTAssertFalse(PhoneSoundShare.isSending(since: start, beat: nil, now: start), "a mark from a build without the beat is not a live broadcast")
        XCTAssertFalse(PhoneSoundShare.isSending(since: nil, beat: start, now: start))
        XCTAssertGreaterThan(PhoneSoundShare.beatExpires, PhoneSoundShare.beatEvery * 2, "one late beat does not end the broadcast")
    }

    func testPhoneSoundPacking() {
        // Int16, big-endian, interleaved stereo, as ReplayKit often hands app sound over.
        var big = AudioStreamBasicDescription(mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsBigEndian, mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var data = Data()
        for value: Int16 in [1000, -1000, 32767, 0] {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
        let packed = PhoneSoundPack.pack([data], big)
        let values = packed.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Int16(littleEndian: $0) }
        XCTAssertEqual(values, [1000, -1000, 32767, 0])
        XCTAssertEqual(PhoneSoundPack.format(big), PhoneSoundPack.Format(sampleRate: 44_100, channels: 2))

        // Float32, non-interleaved planes.
        let planar = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved, mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        let left = [Float(0.5), -1].withUnsafeBufferPointer { Data(buffer: $0) }
        let right = [Float(0), 2].withUnsafeBufferPointer { Data(buffer: $0) }
        let mixed = PhoneSoundPack.pack([left, right], planar).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertEqual(mixed, [16384, 0, -32767, 32767])

        big.mSampleRate = 16_000
        XCTAssertNil(PhoneSoundPack.format(big), "the stream takes 44.1 or 48 kHz only")
    }

    func testMuteWhileSending() {
        XCTAssertEqual(SendingMute.step(sending: true, enabled: true, remembered: nil, current: 0.6), .mute(remember: 0.6))
        XCTAssertEqual(SendingMute.step(sending: true, enabled: true, remembered: 0.6, current: 0), .none, "muted once, not again")
        XCTAssertEqual(SendingMute.step(sending: false, enabled: true, remembered: 0.6, current: 0), .restore(0.6))
        XCTAssertEqual(SendingMute.step(sending: false, enabled: false, remembered: 0.6, current: 0), .restore(0.6), "turning the toggle off still brings the volume back")
        XCTAssertEqual(SendingMute.step(sending: true, enabled: false, remembered: nil, current: 0.6), .none)
        XCTAssertEqual(SendingMute.step(sending: true, enabled: false, remembered: 0.6, current: 0), .restore(0.6), "the switch going off during a broadcast brings the volume back at once")
        XCTAssertEqual(SendingMute.step(sending: true, enabled: true, remembered: nil, current: 0), .none, "a silent phone has nothing to remember")
        XCTAssertTrue(SendingMute.needsVolumeView(.mute(remember: 0.6)))
        XCTAssertTrue(SendingMute.needsVolumeView(.restore(0.6)))
        XCTAssertFalse(SendingMute.needsVolumeView(.none), "the volume buttons show the system indicator the rest of the time")
        XCTAssertLessThan(SendingMute.quickRetry * Double(SendingMute.quickTries), 3, "the quick tries are over within a few seconds")
        XCTAssertLessThanOrEqual(SendingMute.quickRetry, 0.3, "the phone goes quiet well within a second of the broadcast starting")
        XCTAssertTrue(PhoneSoundShare.sendingChanged.hasSuffix(".sending"))
    }

    func testRecentTransfersKeepTheNewestTwentyFive() {
        var list: [TransferRecord] = []
        for n in 1...30 {
            list = TransferHistory.add(list, TransferRecord(id: UUID(), file: "f\(n)", from: "iPhone", to: "Desk", date: Date(), incoming: false))
        }
        XCTAssertEqual(list.count, TransferHistory.limit)
        XCTAssertEqual(list.first?.file, "f30")
        let again = TransferHistory.add(list, list[3])
        XCTAssertEqual(again.count, TransferHistory.limit)
        XCTAssertEqual(again.first?.id, list[3].id)
        let defaults = UserDefaults(suiteName: "nexus-tests-\(UUID().uuidString)")!
        TransferHistory.save(list, defaults)
        XCTAssertEqual(TransferHistory.load(defaults), list)
    }

    func testMicrophoneLevel() {
        func block(_ value: Int16) -> Data {
            var data = Data()
            for _ in 0..<960 { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
            return data
        }
        XCTAssertEqual(MicLevel.of(block(0)), 0)
        XCTAssertEqual(MicLevel.of(Data()), 0)
        XCTAssertEqual(MicLevel.of(block(.max)), 1, accuracy: 0.001)
        XCTAssertGreaterThan(MicLevel.of(block(9000)), MicLevel.of(block(300)))
        XCTAssertGreaterThan(MicLevel.of(block(300)), 0)
    }

    func testRecentTransferTileAndPeer() {
        XCTAssertEqual(FileKind(fileName: "Презентация.PDF"), .pdf)
        XCTAssertEqual(FileKind(fileName: "Фото_отпуск.jpg"), .image)
        XCTAssertEqual(FileKind(fileName: "Архив проекта.zip"), .archive)
        XCTAssertEqual(FileKind(fileName: "Makefile"), .other)
        XCTAssertEqual(TransferRecord(id: UUID(), file: "a", from: "Desk", to: "iPhone", date: Date(), incoming: true).peer, "Desk")
        XCTAssertEqual(TransferRecord(id: UUID(), file: "a", from: "iPhone", to: "Desk", date: Date(), incoming: false).peer, "Desk")
    }

    // MARK: Virtual display

    func testDisplaySizeIsTheScreenInLandscape() {
        // An iPhone 16 Pro reports its screen in portrait; the monitor is asked for in landscape.
        XCTAssertTrue(DisplayPlan.size(width: 1206, height: 2622) == (2616, 1200))
        XCTAssertTrue(DisplayPlan.size(width: 2622, height: 1206) == (2616, 1200))
        // Sizes become multiples of 8, and a screen larger than 4K is scaled down to fit.
        XCTAssertTrue(DisplayPlan.size(width: 1081, height: 2401) == (2400, 1080))
        XCTAssertTrue(DisplayPlan.size(width: 4320, height: 7680) == (3840, 2160))
        XCTAssertTrue(DisplayPlan.size(width: 0, height: 0) == (1920, 1080))
    }

    func testDisplayTargetsAreIPv4Addresses() {
        let id = UUID()
        let targets = DisplayPlan.targets([(id: id, host: "192.168.2.36, fe80::1, 100.64.0.2"), (id: UUID(), host: "")])
        XCTAssertEqual(targets.map(\.host), ["192.168.2.36", "100.64.0.2"])
        XCTAssertTrue(targets.allSatisfy { $0.id == id })
        XCTAssertFalse(DisplayPlan.isIPv4("192.168.2.256"))
        XCTAssertFalse(DisplayPlan.isIPv4("192.168.02.1"))
    }

    func testScrollNeverLooksLikeWheelNotches() {
        XCTAssertEqual(DisplayPlan.scrollDelta(120), 119)
        XCTAssertEqual(DisplayPlan.scrollDelta(-240), -239)
        XCTAssertEqual(DisplayPlan.scrollDelta(37), 37)
        XCTAssertEqual(DisplayPlan.scrollDelta(100_000), 32_000)
    }

    func testTapClicksWhereTheFingerLanded() {
        var mouse = TouchMouse()
        XCTAssertEqual(mouse.touches(1, x: 100, y: 50, at: 0), [.move(x: 100, y: 50)])
        XCTAssertEqual(mouse.touches(1, x: 104, y: 53, at: 0.05), [])
        XCTAssertEqual(mouse.ended(x: 104, y: 53), [.button(0, down: true, x: 100, y: 50), .button(0, down: false, x: 100, y: 50)])
    }

    func testDragHoldsTheLeftButton() {
        var mouse = TouchMouse()
        _ = mouse.touches(1, x: 10, y: 10, at: 0)
        XCTAssertEqual(mouse.touches(1, x: 40, y: 10, at: 0.1), [.button(0, down: true, x: 10, y: 10), .move(x: 40, y: 10)])
        XCTAssertEqual(mouse.touches(1, x: 80, y: 20, at: 0.2), [.move(x: 80, y: 20)])
        // A drag is not a hold: the right click never comes.
        XCTAssertEqual(mouse.tick(at: 2), [])
        XCTAssertEqual(mouse.ended(x: 90, y: 20), [.move(x: 90, y: 20), .button(0, down: false, x: 90, y: 20)])
    }

    func testHoldIsARightClick() {
        var mouse = TouchMouse()
        _ = mouse.touches(1, x: 30, y: 30, at: 1)
        XCTAssertEqual(mouse.tick(at: 1.3), [])
        XCTAssertEqual(mouse.tick(at: 1.5), [.button(1, down: true, x: 30, y: 30), .button(1, down: false, x: 30, y: 30)])
        // Lifting the finger afterwards adds no left click.
        XCTAssertEqual(mouse.ended(x: 30, y: 30), [])
    }

    func testTwoFingersScrollWithTheContent() {
        var mouse = TouchMouse()
        mouse.scale = 3
        _ = mouse.touches(1, x: 50, y: 50, at: 0)
        XCTAssertEqual(mouse.touches(2, x: 50, y: 50, at: 0.02), [])
        // The fingers go down 10 points: the content follows them down, 30 pixels on a 3x screen.
        XCTAssertEqual(mouse.touches(2, x: 50, y: 60, at: 0.05), [.scroll(30)])
        XCTAssertEqual(mouse.touches(2, x: 50, y: 55, at: 0.08), [.scroll(-15)])
        // One finger left of the two does not start a drag.
        XCTAssertEqual(mouse.touches(1, x: 90, y: 90, at: 0.1), [])
        XCTAssertEqual(mouse.ended(x: 90, y: 90), [])
    }

    func testThreeFingersShowTheBarOnce() {
        var mouse = TouchMouse()
        _ = mouse.touches(1, x: 10, y: 10, at: 0)
        _ = mouse.touches(1, x: 60, y: 10, at: 0.1)
        // A drag in progress lets go first.
        XCTAssertEqual(mouse.touches(3, x: 60, y: 10, at: 0.2), [.button(0, down: false, x: 60, y: 10), .menu])
        XCTAssertEqual(mouse.touches(3, x: 70, y: 10, at: 0.3), [])
        XCTAssertEqual(mouse.ended(x: 70, y: 10), [])
    }

    func testDisplayFramesSurviveTwoLostFragments() {
        let payload = Data((0..<20_000).map { UInt8($0 % 251) })
        let packets = DesktopPacket.protectedVideoPackets(session: 7, frameID: 3, timestamp: 9, width: 2622, height: 1206, keyframe: true, payload: payload)
        var assembler = FrameAssembler()
        var frame: AssembledFrame?
        // The first and the third data fragment of the first group are lost; both parity packets arrive.
        for (index, packet) in packets.enumerated() where index != 0 && index != 2 {
            if let done = assembler.ingest(packet) { frame = done }
        }
        XCTAssertEqual(frame?.payload, payload)
        XCTAssertEqual(frame?.isKeyframe, true)
        XCTAssertEqual(frame?.width, 2622)
    }

    func testDisplaySessionSealsWithTheHeaderAsExtraData() throws {
        let key = Data(repeating: 7, count: 32)
        let packet = DesktopPacket(kind: .mouseMove, session: 5, frameID: 1, width: 10, height: 20)
        let sealed = DesktopGuard.protect(packet, key: key)
        XCTAssertNotEqual(sealed.payload, packet.payload)
        let opened = try XCTUnwrap(DesktopGuard.reveal(DesktopPacket.decode(sealed.encode())!, key: key))
        XCTAssertEqual(opened.width, 10)
        // Another session number in the header does not open.
        var moved = sealed
        moved.session = 6
        XCTAssertNil(DesktopGuard.reveal(moved, key: key))
        // A hello stays open: the host reads the rotating id before any key exists.
        let hello = DesktopPacket(kind: .hello, flags: DesktopPacket.virtualDisplayFlag, width: 2622, height: 1206, payload: DesktopHandshake.hello(id: UUID(), nonce: DesktopHandshake.nonce()))
        XCTAssertEqual(DesktopGuard.protect(hello, key: key).payload, hello.payload)
    }

    func testUpdateCheckAsksOnlyWhenPressedAndReadsTheNotice() async throws {
        var asked: [URL] = []
        let manifest = URL(string: "https://github.com/Un1u6ky/nexus/releases/latest/download/latest.json")!
        let signature = URL(string: "https://github.com/Un1u6ky/nexus/releases/latest/download/latest.json.sig")!
        let check = UpdateCheck(
            fetch: { url in asked.append(url); return Data("x".utf8) },
            verify: { _, _, current, kind in
                XCTAssertEqual(current, "1.0")
                XCTAssertEqual(kind, "ios-ipa")
                return Data(#"{"available":true,"version":"1.1","date":"","notes":"Fixes.","release_url":"https://github.com/Un1u6ky/nexus/releases/tag/v1.1","manual":true,"file":null}"#.utf8)
            },
            manifestURL: manifest,
            signatureURL: signature)
        XCTAssertTrue(asked.isEmpty, "nothing is downloaded before Check for updates")
        let notice = try await check.check(current: "1.0")
        XCTAssertEqual(asked, [manifest, signature])
        XCTAssertTrue(notice.available)
        XCTAssertEqual(notice.version, "1.1")
        XCTAssertEqual(notice.releaseURL.absoluteString, "https://github.com/Un1u6ky/nexus/releases/tag/v1.1")
    }

    func testUpdateCheckPassesTheCoreRefusalOn() async {
        let check = UpdateCheck(
            fetch: { _ in Data() },
            verify: { _, _, _, _ in throw UpdateCheckError(message: "The update list is not signed by the Nexus release key.") },
            manifestURL: URL(string: "https://github.com/a")!,
            signatureURL: URL(string: "https://github.com/b")!)
        do {
            _ = try await check.check(current: "1.0")
            XCTFail("an unsigned list is refused")
        } catch {
            XCTAssertEqual(error as? UpdateCheckError, UpdateCheckError(message: "The update list is not signed by the Nexus release key."))
        }
    }

    func testAReleaseWithoutTheListIsNotANetworkError() async {
        let check = UpdateCheck(
            fetch: { _ in throw UpdateCheckError(message: UpdateCheck.noList) },
            verify: { _, _, _, _ in Data() },
            manifestURL: URL(string: "https://github.com/a")!,
            signatureURL: URL(string: "https://github.com/b")!)
        do {
            _ = try await check.check(current: "1.0")
            XCTFail("a release without latest.json offers nothing")
        } catch {
            XCTAssertEqual(error as? UpdateCheckError, UpdateCheckError(message: "The newest Nexus release has no update list yet."))
        }
    }
}
