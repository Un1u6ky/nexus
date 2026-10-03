import Foundation
@testable import NearbyDropCore

struct IntegrationTests {
    func localhostTransfer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nearbydrop-it-\(UUID().uuidString)", isDirectory: true)
        let serverHome = root.appendingPathComponent("server", isDirectory: true)
        let clientHome = root.appendingPathComponent("client", isDirectory: true)
        let inbox = root.appendingPathComponent("inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: serverHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: clientHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let serverTag = "local.nearbydrop.test.\(UUID().uuidString)"
        let clientTag = "local.nearbydrop.test.\(UUID().uuidString)"
        defer {
            KeychainIdentityStore.delete(tag: serverTag)
            KeychainIdentityStore.delete(tag: clientTag)
        }

        AppLog.shared.onAppend = { print($0) }
        let server = try NearbyNode(paths: AppPaths(root: serverHome), keyTag: serverTag)
        let client = try NearbyNode(paths: AppPaths(root: clientHome), keyTag: clientTag)
        defer {
            server.stop()
            client.stop()
        }
        server.pairingHandler = { _ in true }
        client.pairingHandler = { _ in true }
        server.incomingHandler = { _ in
            IncomingDecision(accepted: true, directory: inbox)
        }
        try await server.start(listenPort: 0, discover: false, loopbackOnly: true)
        try expect(server.listeningPort > 0)

        let source = clientHome.appendingPathComponent("photo.jpg")
        let payload = Data((0..<180_000).map { UInt8(($0 * 3) % 251) })
        try payload.write(to: source)
        try await client.send(files: [source], host: "127.0.0.1", port: server.listeningPort, loopbackOnly: true)

        let received = inbox.appendingPathComponent("photo.jpg")
        let got = try Data(contentsOf: received)
        try expectEqual(got, payload)
        try expectEqual(try FileHasher.sha256(of: received), FileHasher.sha256(data: payload))
    }
}
