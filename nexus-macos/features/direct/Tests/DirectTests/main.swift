import CoreWLAN
import Foundation
import NexusDirect
import NexusFFI

let arguments = CommandLine.arguments.dropFirst()
if arguments == ["--apple"] {
    try testAppleRoute()
    print("Apple Direct transfer passed")
    exit(0)
}
if arguments.isEmpty || arguments == ["--write-batches"] {
    var phone = NexusDevice(id: UUID(), name: "Phone", platform: "ios", host: "", port: 0, fingerprint: "",
                capabilities: [], trust: .trusted, online: true, bluetooth: true)
    precondition(AppleDirect.eligible(phone))
    phone.lan = true
    phone.host = "192.168.1.2"
    precondition(!AppleDirect.eligible(phone))
    phone.host = "127.0.0.1"
    precondition(AppleDirect.eligible(phone))
    phone.trust = .blocked
    precondition(!AppleDirect.eligible(phone))
    phone.trust = .trusted
    phone.platform = "android"
    precondition(!AppleDirect.eligible(phone))
    let packet = Data((0..<129).map(UInt8.init))
    let fragments: [DirectWrite.Fragment?] = stride(from: 0, to: packet.count, by: 18).map { offset in
        (offset, Data(packet.dropFirst(offset).prefix(18)))
    }
    precondition(DirectWrite.assemble(fragments) == packet)
    precondition(DirectWrite.assemble(fragments.reversed()) == packet)
    precondition(DirectWrite.assemble([(0, packet)]) == packet)
    precondition(DirectWrite.assemble(Array(fragments.dropFirst())) == nil)
    precondition(DirectWrite.assemble(fragments + [(129, Data([1]))]) == nil)
    precondition(DirectWrite.assemble([nil, (0, packet)]) == nil)
    print("Direct GATT write batch tests passed")
    exit(0)
}

// Opt-in hardware test. Never associate with a network or print credentials.
guard arguments == ["--radio"] else { exit(2) }
let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Nexus")
guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("identity.json").path) else { exit(2) }
guard let core = try? NexusClient(dataDirectory: folder, deviceName: "Nexus", saveDirectory: folder.appendingPathComponent("incoming"), loopbackOnly: true),
      let trusted = try? core.trusted() else {
    print("Could not open Nexus data")
    exit(2)
}
let pcs = trusted.filter { $0.platform == "windows" && $0.state == .trusted }
guard pcs.count == 1 else {
    print("Expected one trusted Windows PC")
    exit(2)
}
let client = DirectClient(core: core, peer: pcs[0].id)
client.onAdvertising = { print("BLE advertising") }
client.start { result in
    switch result {
    case .success(let credentials):
        guard credentials.ssid.hasPrefix("DIRECT-"), credentials.password.count == 32 else { exit(1) }
        print("Authenticated. Received Wi-Fi Direct readiness over BLE.")
        // A directed scan does not join the group. Some systems hide scan results.
        if let wifi = CWWiFiClient.shared().interface(),
           let networks = try? wifi.scanForNetworks(withSSID: Data(credentials.ssid.utf8)),
           networks.contains(where: { $0.ssid == credentials.ssid }) {
            print("Matched the temporary network over Wi-Fi without joining.")
        } else {
            print("Wi-Fi scan inconclusive.")
        }
        exit(0)
    case .failure(let error):
        print("BLE failed: \(error)")
        exit(1)
    }
}
RunLoop.main.run()
