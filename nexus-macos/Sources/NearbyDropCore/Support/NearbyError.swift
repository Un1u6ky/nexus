import Foundation

public enum ProtocolError: Error, Equatable, Sendable {
    case badMagic
    case unsupportedVersion(UInt8)
    case payloadTooLarge(Int)
    case malformed(String)
    case unexpectedType
}

public enum NearbyError: Error, Equatable, Sendable, CustomStringConvertible {
    case protocolViolation(String)
    case identityMismatch
    case blocked
    case rejected
    case timeout
    case cancelled
    case bluetoothTransferUnsupported
    case noLocalNetwork
    case busy
    case hashMismatch
    case sizeMismatch
    case invalidFilename
    case unsupported(String)
    case fileSystem(String)
    case closed
    case keychain(String)
    case tls(String)
    case invalidState(String)

    public var description: String {
        switch self {
        case .protocolViolation(let message): return message
        case .identityMismatch: return "Peer identity did not match"
        case .blocked: return "Device is blocked"
        case .rejected: return "Transfer was rejected"
        case .timeout: return "Timed out"
        case .cancelled: return "Cancelled"
        case .bluetoothTransferUnsupported: return "Bluetooth cannot carry files"
        case .noLocalNetwork: return "A shared local network is required to send files"
        case .busy: return "A transfer is already in progress"
        case .hashMismatch: return "File hash did not match"
        case .sizeMismatch: return "File size did not match"
        case .invalidFilename: return "Filename is not allowed"
        case .unsupported(let message): return message
        case .fileSystem(let message): return message
        case .closed: return "Connection closed"
        case .keychain(let message): return message
        case .tls(let message): return message
        case .invalidState(let message): return message
        }
    }
}
