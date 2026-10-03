import Foundation
import NexusFFI

@main
struct NearbyDropCLI {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.isEmpty || arguments.contains("-h") || arguments.contains("--help") {
            printUsage()
            return
        }
        var home: String?
        var rest: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--home", index + 1 < arguments.count {
                home = arguments[index + 1]
                index += 2
                continue
            }
            if argument == "--key-tag" || argument == "--verbose" {
                if argument == "--key-tag" { index += 2 } else { index += 1 }
                continue
            }
            rest.append(argument)
            index += 1
        }
        guard let command = rest.first else {
            printUsage()
            exit(2)
        }
        let root = URL(fileURLWithPath: home ?? (NSHomeDirectory() + "/Library/Application Support/NearbyDrop/nexus"), isDirectory: true)
        let save = URL(fileURLWithPath: option("--dir", in: rest) ?? root.appendingPathComponent("incoming").path, isDirectory: true)
        do {
            let client = try NexusClient(
                dataDirectory: root,
                deviceName: Host.current().localizedName ?? "Mac",
                saveDirectory: save,
                autoAcceptPairing: true,
                autoAcceptFiles: true,
                loopbackOnly: false
            )
            client.deliverOnMain = false
            client.onEvent = { event in
                switch event {
                case .transferProgress(let progress):
                    emit("[TRANSFER] \(progress.bytesDone)/\(progress.bytesTotal)")
                case .transferCompleted(let id, let sha):
                    emit("[TRANSFER] completed \(id) \(sha)")
                case .transferFailed(_, let message):
                    emit("[TRANSFER] failed \(message)")
                case .transferCancelled:
                    emit("[TRANSFER] cancelled")
                case .pairingCompleted(let id):
                    emit("[PAIRING] trusted \(id)")
                case .error(let message):
                    emit("[ERROR] \(message)")
                default:
                    break
                }
            }
            switch command {
            case "identity":
                let identity = try client.identity()
                emit("deviceId: \(identity.id.uuidString.lowercased())")
                emit("name: \(identity.name)")
                emit("fingerprint: \(identity.fingerprint)")
            case "listen":
                try client.start()
                let identity = try client.identity()
                emit("deviceId: \(identity.id.uuidString.lowercased())")
                emit("port: \(client.listeningPort)")
                emit("fingerprint: \(identity.fingerprint)")
                dispatchMain()
            case "send":
                guard let host = option("--host", in: rest), let portString = option("--port", in: rest), let port = UInt16(portString) else {
                    printUsage()
                    exit(2)
                }
                let files = positionalFiles(in: rest)
                guard !files.isEmpty else {
                    printUsage()
                    exit(2)
                }
                let peer = try client.connect(host: host, port: port)
                for file in files {
                    let sha = try client.sendFile(path: file, to: peer)
                    emit("sha256 \(sha)")
                }
                client.shutdown()
            default:
                printUsage()
                exit(2)
            }
        } catch {
            let message = (error as? NexusError)?.userMessage ?? "Nexus could not complete that."
            print("[ERROR] \(message)")
            exit(1)
        }
    }

    private static func option(_ name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static func positionalFiles(in arguments: [String]) -> [String] {
        var files: [String] = []
        var skipNext = false
        for (index, argument) in arguments.enumerated() {
            if index == 0 { continue }
            if skipNext {
                skipNext = false
                continue
            }
            if argument == "--host" || argument == "--port" || argument == "--dir" || argument == "--home" {
                skipNext = true
                continue
            }
            if argument.hasPrefix("--") { continue }
            files.append(argument)
        }
        return files
    }

    private static func emit(_ line: String) {
        print(line)
        fflush(stdout)
    }

    private static func printUsage() {
        print("""
        nearbydrop-cli identity
        nearbydrop-cli listen [--port N] [--dir PATH]
        nearbydrop-cli send --host HOST --port PORT file...
        Options: --home PATH
        Protocol: NXS1 through Nexus Core
        """)
    }
}
