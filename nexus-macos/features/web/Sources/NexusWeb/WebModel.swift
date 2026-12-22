import Combine
import Foundation
import NexusFFI

/// The core calls the Nexus Web panel makes. The real app passes `NexusClient`; tests pass a fake.
@MainActor
public protocol WebBackend: AnyObject {
    func webStatus() -> NexusWebStatus?
    func webStart(httpsPort: UInt16, bootstrapPort: UInt16, advertise: Bool) throws
    func webAutostart() throws
    func webStop() throws
    func webRotateCode() -> NexusWebStatus?
    func webSetPermission(_ id: UUID, name: String, allowed: Bool) throws
    func webDisconnect(_ id: UUID) throws
    func webRevoke(_ id: UUID) throws
    func webStopBrowserMedia() throws
}

extension NexusClient: WebBackend {}

/// The Settings › Nexus Web panel: switches the local server on and off, shows the addresses, the one-time
/// pairing code and QR, and lists the paired browsers with their permissions.
@MainActor
public final class WebModel: ObservableObject {
    @Published public private(set) var status: NexusWebStatus = .disabled
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var busy = false

    public var backend: WebBackend?

    public init(backend: WebBackend? = nil) {
        self.backend = backend
        refresh()
    }

    public var isOn: Bool {
        status.enabled
    }

    public func attach(_ backend: WebBackend?) {
        self.backend = backend
        errorMessage = nil
        refresh()
    }

    /// Starts the server again after launch when the person left it on.
    public func autostart() {
        guard let backend else { return }
        do {
            try backend.webAutostart()
        } catch {
            errorMessage = message(for: error)
        }
        refresh()
    }

    public func refresh() {
        guard let backend else {
            status = .disabled
            return
        }
        let next = backend.webStatus() ?? .disabled
        if next != status {
            status = next
        }
    }

    public func setEnabled(_ enabled: Bool) {
        guard let backend, !busy else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            if enabled {
                try backend.webStart(httpsPort: 0, bootstrapPort: 0, advertise: true)
            } else {
                try backend.webStop()
            }
        } catch {
            errorMessage = message(for: error)
        }
        refresh()
    }

    public func rotateCode() {
        guard let backend else { return }
        errorMessage = nil
        if let next = backend.webRotateCode() {
            status = next
        } else {
            refresh()
        }
    }

    public func setPermission(_ name: NexusWebPermissions.Name, browser id: UUID, allowed: Bool) {
        guard let backend else { return }
        errorMessage = nil
        do {
            try backend.webSetPermission(id, name: name.rawValue, allowed: allowed)
        } catch {
            errorMessage = message(for: error)
        }
        refresh()
    }

    public func disconnect(_ id: UUID) {
        guard let backend else { return }
        errorMessage = nil
        do {
            try backend.webDisconnect(id)
        } catch {
            errorMessage = message(for: error)
        }
        refresh()
    }

    public func revoke(_ id: UUID) {
        guard let backend else { return }
        errorMessage = nil
        do {
            try backend.webRevoke(id)
        } catch {
            errorMessage = message(for: error)
        }
        refresh()
    }

    /// Stops the browser camera, microphone, and sound from the native panel.
    public func stopBrowserMedia() {
        guard let backend else { return }
        errorMessage = nil
        do {
            try backend.webStopBrowserMedia()
        } catch {
            errorMessage = message(for: error)
        }
        refresh()
    }

    private func message(for error: Error) -> String {
        if let nexus = error as? NexusError {
            return nexus.userMessage
        }
        return error.localizedDescription
    }
}
