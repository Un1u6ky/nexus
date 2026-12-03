import CNexus
import Foundation

/// Update from Settings › About through the Rust core: the signed latest.json, the version, and the downloaded
/// file's SHA-256. The core does not touch the network; NexusAppUpdate downloads.
public enum NexusUpdateCore {
    /// A failure as the core's English sentence, translated where it is shown.
    public struct Failure: Error, Equatable {
        public let message: String
    }

    public static var manifestURL: URL { URL(string: String(cString: nexus_update_manifest_url()))! }
    public static var signatureURL: URL { URL(string: String(cString: nexus_update_signature_url()))! }

    /// The offer as JSON (see ffi.md).
    public static func check(manifest: Data, signature: Data, current: String, kind: String) throws -> Data {
        var json: UnsafeMutablePointer<CChar>?
        let result = manifest.withUnsafeBytes { m in
            signature.withUnsafeBytes { s in
                nexus_update_check(
                    m.bindMemory(to: UInt8.self).baseAddress, m.count,
                    s.bindMemory(to: UInt8.self).baseAddress, s.count,
                    current, kind, &json)
            }
        }
        try take(result)
        defer { if let json { nexus_string_free(json) } }
        return Data(json.map { String(cString: $0) }?.utf8 ?? "".utf8)
    }

    public static func verifyFile(manifest: Data, signature: Data, name: String, path: String) throws {
        let result = manifest.withUnsafeBytes { m in
            signature.withUnsafeBytes { s in
                nexus_update_verify_file(
                    m.bindMemory(to: UInt8.self).baseAddress, m.count,
                    s.bindMemory(to: UInt8.self).baseAddress, s.count,
                    name, path)
            }
        }
        try take(result)
    }

    private static func take(_ result: NexusResult) throws {
        let text = result.message.map { String(cString: $0) } ?? ""
        if let message = result.message {
            nexus_string_free(message)
        }
        if result.status != NEXUS_OK {
            throw Failure(message: text.isEmpty ? "The update list could not be read." : text)
        }
    }
}
