import XCTest
import NexusFFI
@testable import NexusWeb

@MainActor
private final class FakeWebBackend: WebBackend {
    var status = NexusWebStatus.disabled
    var failStart: String?
    var calls: [String] = []
    var autostartCalled = false

    func webStatus() -> NexusWebStatus? {
        status
    }

    func webStart(httpsPort: UInt16, bootstrapPort: UInt16, advertise: Bool) throws {
        calls.append("start")
        if let failStart {
            throw NexusError.io(failStart)
        }
        status.enabled = true
        status.preferred = true
        status.url = "https://nexus-test.local:47624/"
        status.bootstrapUrl = "http://nexus-test.local:47625/"
        status.pairingCode = "12345678"
        status.pairingCodeExpiresUnix = UInt64(Date().timeIntervalSince1970) + 300
    }

    func webAutostart() throws {
        autostartCalled = true
        calls.append("autostart")
        if status.preferred {
            try webStart(httpsPort: 0, bootstrapPort: 0, advertise: true)
        }
    }

    func webStop() throws {
        calls.append("stop")
        status.enabled = false
        status.preferred = false
    }

    func webRotateCode() -> NexusWebStatus? {
        calls.append("rotate")
        guard status.enabled else { return nil }
        status.pairingCode = "87654321"
        return status
    }

    func webSetPermission(_ id: UUID, name: String, allowed: Bool) throws {
        calls.append("permission:\(name):\(allowed)")
        guard let index = status.browsers.firstIndex(where: { $0.deviceId == id }), let permission = NexusWebPermissions.Name(rawValue: name) else {
            throw NexusError.invalidArgument("unknown browser")
        }
        permission.set(allowed, in: &status.browsers[index].permissions)
    }

    func webDisconnect(_ id: UUID) throws {
        calls.append("disconnect")
        guard let index = status.browsers.firstIndex(where: { $0.deviceId == id }) else { return }
        status.browsers[index].connected = false
        status.browsers[index].activeSessions = 0
    }

    func webRevoke(_ id: UUID) throws {
        calls.append("revoke")
        status.browsers.removeAll { $0.deviceId == id }
    }

    func webStopBrowserMedia() throws {
        calls.append("stopMedia")
        if var activity = status.activity {
            activity.camera = false
            activity.microphone = false
            activity.sound = false
            status.activity = activity
        }
    }
}

@MainActor
final class WebModelTests: XCTestCase {
    func testOffByDefaultAndTurningOnStartsTheServer() {
        let backend = FakeWebBackend()
        let model = WebModel(backend: backend)
        XCTAssertFalse(model.isOn)
        XCTAssertFalse(model.status.preferred)

        model.setEnabled(true)

        XCTAssertTrue(model.isOn)
        XCTAssertEqual(model.status.url, "https://nexus-test.local:47624/")
        XCTAssertEqual(backend.calls, ["start"])
        XCTAssertNil(model.errorMessage)
    }

    func testStartFailureStaysOffAndShowsTheMessage() {
        let backend = FakeWebBackend()
        backend.failStart = "The Nexus Web HTTPS port could not be opened."
        let model = WebModel(backend: backend)

        model.setEnabled(true)

        XCTAssertFalse(model.isOn)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.errorMessage, "The Nexus Web HTTPS port could not be opened.")
    }

    func testAutostartOnlyStartsWhenThePersonLeftItOn() {
        let backend = FakeWebBackend()
        let model = WebModel(backend: backend)
        model.autostart()
        XCTAssertFalse(model.isOn)
        XCTAssertTrue(backend.autostartCalled)

        backend.status.preferred = true
        model.autostart()
        XCTAssertTrue(model.isOn)
    }

    func testRotateReplacesThePairingCode() {
        let backend = FakeWebBackend()
        let model = WebModel(backend: backend)
        model.setEnabled(true)
        XCTAssertEqual(model.status.pairingCode, "12345678")

        model.rotateCode()

        XCTAssertEqual(model.status.pairingCode, "87654321")
        XCTAssertTrue(backend.calls.contains("rotate"))
    }

    func testPermissionChangesReachTheBackendAndRefreshTheList() {
        let backend = FakeWebBackend()
        let id = UUID()
        backend.status.enabled = true
        backend.status.browsers = [NexusWebBrowser(deviceId: id, name: "Test iPad", connected: true, activeSessions: 1)]
        let model = WebModel(backend: backend)
        XCTAssertFalse(model.status.browsers[0].permissions.files)

        model.setPermission(.files, browser: id, allowed: true)

        XCTAssertTrue(model.status.browsers[0].permissions.files)
        XCTAssertEqual(backend.calls.last, "permission:files:true")
        XCTAssertFalse(model.status.browsers[0].permissions.remoteInput)
    }

    func testStopBrowserMediaReportsActivityAndClearsIt() {
        let backend = FakeWebBackend()
        let id = UUID()
        backend.status.enabled = true
        backend.status.browsers = [NexusWebBrowser(deviceId: id, name: "Test iPad", connected: true, activeSessions: 1)]
        backend.status.activity = NexusWebActivity(camera: true, microphone: true, sound: true)
        let model = WebModel(backend: backend)

        model.stopBrowserMedia()

        XCTAssertEqual(backend.calls.last, "stopMedia")
        XCTAssertEqual(model.status.activity?.camera, false)
        XCTAssertEqual(model.status.activity?.microphone, false)
        XCTAssertEqual(model.status.activity?.sound, false)
    }

    func testRefreshPicksUpBrowserConnectionWithoutPermissionChange() {
        let backend = FakeWebBackend()
        let id = UUID()
        backend.status.enabled = true
        backend.status.browsers = [NexusWebBrowser(deviceId: id, name: "Test iPad", connected: false, activeSessions: 1)]
        let model = WebModel(backend: backend)
        XCTAssertFalse(model.status.browsers[0].connected)

        backend.status.browsers[0].connected = true
        model.refresh()

        XCTAssertTrue(model.status.browsers[0].connected)
        XCTAssertEqual(backend.calls, [])
    }

    func testDisconnectKeepsTrustAndRevokeRemovesTheBrowser() {
        let backend = FakeWebBackend()
        let id = UUID()
        backend.status.enabled = true
        backend.status.browsers = [NexusWebBrowser(deviceId: id, name: "Test iPad", connected: true, activeSessions: 1)]
        let model = WebModel(backend: backend)

        model.disconnect(id)
        XCTAssertEqual(model.status.browsers.count, 1)
        XCTAssertFalse(model.status.browsers[0].connected)

        model.revoke(id)
        XCTAssertTrue(model.status.browsers.isEmpty)
        XCTAssertEqual(backend.calls, ["disconnect", "revoke"])
    }
}
