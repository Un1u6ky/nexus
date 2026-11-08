import Darwin
import Foundation

final class DesktopSocket {
    let fd: Int32

    init() throws {
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        if fd < 0 { throw DesktopError.socket("The UDP socket could not be opened.") }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse)))
        var buffer = 8 << 20
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &buffer, socklen_t(MemoryLayout.size(ofValue: buffer)))
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &buffer, socklen_t(MemoryLayout.size(ofValue: buffer)))
    }

    func bind(port: UInt16 = 0) throws -> UInt16 {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = INADDR_ANY.bigEndian
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                Darwin.bind(fd, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bound != 0 { throw DesktopError.socket("The UDP socket could not listen.") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        var actual = sockaddr_in()
        let result = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                getsockname(fd, raw, &length)
            }
        }
        if result != 0 { throw DesktopError.socket("The UDP port could not be read.") }
        return UInt16(bigEndian: actual.sin_port)
    }

    @discardableResult
    func send(_ packet: DesktopPacket, to address: sockaddr_in) -> Bool {
        var address = address
        if address.sin_len == 0 { address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size) }
        let bytes = packet.encode()
        let sent = bytes.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rawAddress in
                    Darwin.sendto(fd, base, raw.count, 0, rawAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent >= 0
    }

    func sendVectors(_ vectors: [iovec], to address: sockaddr_in) {
        var address = address
        var vectors = vectors
        var message = msghdr()
        withUnsafeMutablePointer(to: &address) { addressPointer in
            message.msg_name = UnsafeMutableRawPointer(addressPointer)
            message.msg_namelen = socklen_t(MemoryLayout<sockaddr_in>.size)
            vectors.withUnsafeMutableBufferPointer { buffer in
                message.msg_iov = buffer.baseAddress
                message.msg_iovlen = Int32(buffer.count)
                var attempt = 0
                while true {
                    if sendmsg(fd, &message, 0) >= 0 || attempt == 8 { break }
                    let error = errno
                    if error != EAGAIN && error != EWOULDBLOCK && error != ENOBUFS { break }
                    attempt += 1
                    usleep(250)
                }
            }
        }
    }

    func receive() -> (DesktopPacket, sockaddr_in)? {
        var buffer = [UInt8](repeating: 0, count: 2048)
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = buffer.withUnsafeMutableBytes { raw in
            withUnsafeMutablePointer(to: &address) { addressPointer in
                addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rawAddress in
                    recvfrom(fd, raw.baseAddress, raw.count, 0, rawAddress, &length)
                }
            }
        }
        guard count > 0 else { return nil }
        let data = Data(buffer.prefix(count))
        guard let packet = DesktopPacket.decode(data) else { return nil }
        return (packet, address)
    }

    func close() {
        _ = Darwin.close(fd)
    }

    static func address(host: String, port: UInt16) -> sockaddr_in? {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return nil }
        return address
    }

    static func host(_ address: sockaddr_in) -> String {
        var address = address
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &address.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buffer)
    }
}

enum DesktopError: LocalizedError {
    case socket(String)
    case noDisplay
    case capture(String)
    case encoder(String)

    var errorDescription: String? {
        switch self {
        case .socket(let message), .capture(let message), .encoder(let message):
            return message
        case .noDisplay:
            return String(localized: "This Mac has no main display to share.")
        }
    }
}
