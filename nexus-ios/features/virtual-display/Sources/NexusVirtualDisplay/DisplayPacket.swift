import CoreGraphics
import CryptoKit
import Foundation
import Security

// NXRD as the Mac, Windows, and Linux viewers speak it: the 28-byte header, the two parity packets of each group,
// the frame assembler, and the sealed session. Kept the same as nexus-macos/features/remote-desktop, so a change to
// the packet is made in both places. The iPhone is only ever a viewer, of a virtual display.

public enum DesktopPacketKind: UInt8 {
    case video = 1
    case requestKeyframe = 2
    case mouseMove = 3
    case mouseButton = 4
    case key = 5
    case hello = 6
    case accept = 7
    case reject = 8
    case scroll = 9
    case parity = 10
    case parity2 = 11
    case trace = 12
    case cursor = 13
    /// A viewer asks a trusted computer at a known address whether it shares its screen. Mesh networks carry no mDNS.
    case probe = 14
    /// The answer to a probe: the host's id and its mode.
    case present = 15
    /// The host's answer to a hello: its nonce, open. Nothing changes on the host until the viewer proves the key.
    case challenge = 16
    /// The viewer's answer to a challenge, sealed with the new session key. It proves the viewer holds the key.
    case answer = 17
    /// Sealed, from the viewer every 2 seconds. A host that hears nothing for 10 seconds lets the viewer go.
    case keepalive = 18
}

public struct DesktopPacket {
    public static let magic = [UInt8]("NXRD".utf8)
    /// Version 2: a hello carries a rotating id and a nonce, and each session has its own key. Version 1 is dropped.
    public static let version: UInt8 = 2
    public static let nonceSize = 16
    public static let headerSize = 28
    public static let maxDatagram = 1200
    public static let sealOverhead = 28
    public static let maxPayload = maxDatagram - headerSize - sealOverhead
    public static let fecGroup = 8
    public static let shardSize = maxPayload - 2
    public static let keyframeFlag: UInt16 = 1
    // Flag 2 once marked a JPEG still picture. Nothing sends or reads it now; keep the bit free.
    public static let naturalScrollFlag: UInt16 = 4
    /// On a hello: the viewer asks the host for a new virtual monitor. Width and height carry the viewer's screen in pixels.
    public static let virtualDisplayFlag: UInt16 = 8

    public var kind: DesktopPacketKind
    public var flags: UInt16
    public var session: UInt32
    public var frameID: UInt32
    public var fragmentIndex: UInt16
    public var fragmentCount: UInt16
    public var timestamp: UInt32
    public var width: UInt16
    public var height: UInt16
    public var payload: Data

    public init(
        kind: DesktopPacketKind,
        flags: UInt16 = 0,
        session: UInt32 = 0,
        frameID: UInt32 = 0,
        fragmentIndex: UInt16 = 0,
        fragmentCount: UInt16 = 1,
        timestamp: UInt32 = 0,
        width: UInt16 = 0,
        height: UInt16 = 0,
        payload: Data = Data()
    ) {
        self.kind = kind
        self.flags = flags
        self.session = session
        self.frameID = frameID
        self.fragmentIndex = fragmentIndex
        self.fragmentCount = fragmentCount
        self.timestamp = timestamp
        self.width = width
        self.height = height
        self.payload = payload
    }

    public var isKeyframe: Bool { flags & Self.keyframeFlag != 0 }

    public func encode() -> Data {
        var bytes = [UInt8](repeating: 0, count: Self.headerSize + payload.count)
        writeHeader(into: &bytes)
        bytes.replaceSubrange(Self.headerSize..., with: payload)
        return Data(bytes)
    }

    public func writeHeader(into bytes: inout [UInt8]) {
        bytes.replaceSubrange(0..<4, with: Self.magic)
        bytes[4] = Self.version
        bytes[5] = kind.rawValue
        write(flags, at: 6, into: &bytes)
        write(session, at: 8, into: &bytes)
        write(frameID, at: 12, into: &bytes)
        write(fragmentIndex, at: 16, into: &bytes)
        write(fragmentCount, at: 18, into: &bytes)
        write(timestamp, at: 20, into: &bytes)
        write(width, at: 24, into: &bytes)
        write(height, at: 26, into: &bytes)
    }

    public static func decode(_ data: Data) -> DesktopPacket? {
        guard data.count >= headerSize else { return nil }
        let bytes = [UInt8](data)
        guard bytes.prefix(4).elementsEqual(magic), bytes[4] == version else { return nil }
        guard let kind = DesktopPacketKind(rawValue: bytes[5]) else { return nil }
        return DesktopPacket(
            kind: kind,
            flags: readU16(bytes, 6),
            session: readU32(bytes, 8),
            frameID: readU32(bytes, 12),
            fragmentIndex: readU16(bytes, 16),
            fragmentCount: readU16(bytes, 18),
            timestamp: readU32(bytes, 20),
            width: readU16(bytes, 24),
            height: readU16(bytes, 26),
            payload: data.dropFirst(headerSize)
        )
    }

    public static func videoPackets(
        session: UInt32,
        frameID: UInt32,
        timestamp: UInt32,
        width: UInt16,
        height: UInt16,
        keyframe: Bool,
        payload: Data
    ) -> [DesktopPacket] {
        let chunks = max(1, (payload.count + shardSize - 1) / shardSize)
        let safeCount = UInt16(min(chunks, Int(UInt16.max)))
        var packets: [DesktopPacket] = []
        packets.reserveCapacity(Int(safeCount))
        var flags: UInt16 = 0
        if keyframe { flags |= keyframeFlag }
        var offset = 0
        for index in 0..<safeCount {
            let end = min(offset + shardSize, payload.count)
            let slice = offset < payload.count ? payload.subdata(in: offset..<end) : Data()
            packets.append(DesktopPacket(
                kind: .video,
                flags: flags,
                session: session,
                frameID: frameID,
                fragmentIndex: index,
                fragmentCount: safeCount,
                timestamp: timestamp,
                width: width,
                height: height,
                payload: slice
            ))
            offset = end
        }
        return packets
    }

    public static func protectedVideoPackets(
        session: UInt32,
        frameID: UInt32,
        timestamp: UInt32,
        width: UInt16,
        height: UInt16,
        keyframe: Bool,
        payload: Data
    ) -> [DesktopPacket] {
        let data = videoPackets(session: session, frameID: frameID, timestamp: timestamp, width: width, height: height, keyframe: keyframe, payload: payload)
        var packets: [DesktopPacket] = []
        packets.reserveCapacity(data.count + (data.count + fecGroup - 1) / fecGroup)
        var index = 0
        while index < data.count {
            let end = min(index + fecGroup, data.count)
            let group = Array(data[index..<end])
            packets.append(contentsOf: group)
            packets.append(parityPacket(group))
            packets.append(parityPacket2(group))
            index = end
        }
        return packets
    }

    static func parityPacket(_ group: [DesktopPacket]) -> DesktopPacket {
        let first = group[0]
        var xor: [UInt8] = []
        var finalLength = shardSize
        for packet in group {
            let bytes = [UInt8](packet.payload)
            if Int(packet.fragmentIndex) + 1 == Int(packet.fragmentCount) {
                finalLength = bytes.count
            }
            if xor.count < bytes.count {
                xor.append(contentsOf: repeatElement(0, count: bytes.count - xor.count))
            }
            for offset in bytes.indices {
                xor[offset] ^= bytes[offset]
            }
        }
        var payload = Data([UInt8((finalLength >> 8) & 0xFF), UInt8(finalLength & 0xFF)])
        payload.append(contentsOf: xor)
        return DesktopPacket(
            kind: .parity,
            flags: first.flags,
            session: first.session,
            frameID: first.frameID,
            fragmentIndex: first.fragmentIndex,
            fragmentCount: first.fragmentCount,
            timestamp: first.timestamp,
            width: first.width,
            height: first.height,
            payload: payload
        )
    }

    static func parityPacket2(_ group: [DesktopPacket]) -> DesktopPacket {
        let first = group[0]
        var length = 0
        var finalLength = shardSize
        for packet in group {
            length = max(length, packet.payload.count)
            if Int(packet.fragmentIndex) + 1 == Int(packet.fragmentCount) {
                finalLength = packet.payload.count
            }
        }
        var mixed = [UInt8](repeating: 0, count: length)
        for packet in group {
            let coef = Gf256.exp[Int(packet.fragmentIndex) - Int(first.fragmentIndex)]
            Gf256.xorMul(&mixed, [UInt8](packet.payload), coef)
        }
        var payload = Data([UInt8((finalLength >> 8) & 0xFF), UInt8(finalLength & 0xFF)])
        payload.append(contentsOf: mixed)
        return DesktopPacket(
            kind: .parity2,
            flags: first.flags,
            session: first.session,
            frameID: first.frameID,
            fragmentIndex: first.fragmentIndex,
            fragmentCount: first.fragmentCount,
            timestamp: first.timestamp,
            width: first.width,
            height: first.height,
            payload: payload
        )
    }

    static func restore(payload: Data, parts: [Data], groupStart: Int, groupEnd: Int, missing: Int, frameCount: Int) -> Data? {
        guard payload.count >= 2 else { return nil }
        let bytes = [UInt8](payload)
        let declared = (Int(bytes[0]) << 8) | Int(bytes[1])
        var recovered = Array(bytes.dropFirst(2))
        for index in groupStart..<groupEnd where index != missing {
            let part = [UInt8](parts[index])
            if recovered.count < part.count {
                recovered.append(contentsOf: repeatElement(0, count: part.count - recovered.count))
            }
            for offset in part.indices {
                recovered[offset] ^= part[offset]
            }
        }
        let length = missing == frameCount - 1 ? min(declared, recovered.count) : min(shardSize, recovered.count)
        return Data(recovered.prefix(length))
    }

    static func restoreOne(payload: Data, parts: [Data], groupStart: Int, groupEnd: Int, missing: Int, frameCount: Int) -> Data? {
        guard payload.count >= 2 else { return nil }
        let bytes = [UInt8](payload)
        let declared = (Int(bytes[0]) << 8) | Int(bytes[1])
        var mixed = Array(bytes.dropFirst(2))
        for index in groupStart..<groupEnd where index != missing {
            Gf256.xorMul(&mixed, [UInt8](parts[index]), Gf256.exp[index - groupStart])
        }
        let inverse = Gf256.inv(Gf256.exp[missing - groupStart])
        for offset in mixed.indices {
            mixed[offset] = Gf256.mul(mixed[offset], inverse)
        }
        let length = missing == frameCount - 1 ? min(declared, mixed.count) : min(shardSize, mixed.count)
        return Data(mixed.prefix(length))
    }

    static func restoreTwo(xor: Data, mixed: Data, parts: [Data], groupStart: Int, groupEnd: Int, left: Int, right: Int, frameCount: Int) -> (Data, Data)? {
        guard xor.count >= 2, mixed.count >= 2, left >= 0, right >= 0 else { return nil }
        let bytes = [UInt8](xor)
        let declared = (Int(bytes[0]) << 8) | Int(bytes[1])
        var sum = Array(bytes.dropFirst(2))
        var weighted = Array([UInt8](mixed).dropFirst(2))
        for index in groupStart..<groupEnd where index != left && index != right {
            let part = [UInt8](parts[index])
            if sum.count < part.count { sum.append(contentsOf: repeatElement(0, count: part.count - sum.count)) }
            for offset in part.indices { sum[offset] ^= part[offset] }
            Gf256.xorMul(&weighted, part, Gf256.exp[index - groupStart])
        }
        let leftCoef = Gf256.exp[left - groupStart]
        let rightCoef = Gf256.exp[right - groupStart]
        let denom = Gf256.inv(leftCoef ^ rightCoef)
        let width = max(sum.count, weighted.count)
        var leftBytes = [UInt8](repeating: 0, count: width)
        var rightBytes = [UInt8](repeating: 0, count: width)
        for offset in 0..<width {
            let p: UInt8 = offset < sum.count ? sum[offset] : 0
            let q: UInt8 = offset < weighted.count ? weighted[offset] : 0
            leftBytes[offset] = Gf256.mul(q ^ Gf256.mul(p, rightCoef), denom)
            rightBytes[offset] = p ^ leftBytes[offset]
        }
        let leftLength = left == frameCount - 1 ? min(declared, leftBytes.count) : min(shardSize, leftBytes.count)
        let rightLength = right == frameCount - 1 ? min(declared, rightBytes.count) : min(shardSize, rightBytes.count)
        return (Data(leftBytes.prefix(leftLength)), Data(rightBytes.prefix(rightLength)))
    }
}

enum Gf256 {
    static let exp: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 512)
        var value = 1
        for index in 0..<255 {
            table[index] = UInt8(value)
            value <<= 1
            if value & 0x100 != 0 { value ^= 0x11d }
        }
        for index in 255..<512 { table[index] = table[index - 255] }
        return table
    }()
    static let log: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        for index in 0..<255 { table[Int(exp[index])] = UInt8(index) }
        return table
    }()

    static func mul(_ left: UInt8, _ right: UInt8) -> UInt8 {
        if left == 0 || right == 0 { return 0 }
        return exp[Int(log[Int(left)]) + Int(log[Int(right)])]
    }

    static func inv(_ value: UInt8) -> UInt8 { exp[255 - Int(log[Int(value)])] }

    static func xorMul(_ acc: inout [UInt8], _ part: [UInt8], _ coef: UInt8) {
        if acc.count < part.count { acc.append(contentsOf: repeatElement(0, count: part.count - acc.count)) }
        for offset in part.indices { acc[offset] ^= mul(part[offset], coef) }
    }
}

public struct AssembledFrame: Equatable {
    public var id: UInt32
    public var isKeyframe: Bool
    public var width: UInt16
    public var height: UInt16
    public var timestamp: UInt32
    public var payload: Data
}

public struct FrameAssembler {
    private var active = false
    private var sawFrame = false
    private var latestID: UInt32 = 0
    private var frameID: UInt32 = 0
    private var count: UInt16 = 0
    private var got: [Bool] = []
    private var parts: [Data] = []
    private var received = 0
    private var isKeyframe = false
    private var width: UInt16 = 0
    private var height: UInt16 = 0
    private var timestamp: UInt32 = 0
    private var parity: [Int: Data] = [:]
    private var parity2: [Int: Data] = [:]

    public init() {}

    public var currentFrameID: UInt32? { active ? frameID : nil }
    public private(set) var replacedUnfinishedFrame = false
    public private(set) var skippedFrame = false
    public private(set) var droppedID: UInt32 = 0
    public private(set) var droppedGot = 0
    public private(set) var droppedCount = 0
    public private(set) var droppedKeyframe = false
    public private(set) var droppedMissing = ""

    public mutating func ingest(_ packet: DesktopPacket) -> AssembledFrame? {
        guard packet.kind == .video || packet.kind == .parity || packet.kind == .parity2, packet.fragmentCount > 0, packet.fragmentCount <= 4096, packet.fragmentIndex < packet.fragmentCount else {
            return nil
        }
        if !sawFrame || newer(packet.frameID, than: latestID) {
            replacedUnfinishedFrame = false
            skippedFrame = false
            if active {
                replacedUnfinishedFrame = true
                droppedID = frameID
                droppedGot = received
                droppedCount = Int(count)
                droppedKeyframe = isKeyframe
                droppedMissing = got.enumerated().compactMap { $0.element ? nil : String($0.offset) }.joined(separator: ",")
            }
            if sawFrame, packet.frameID != latestID &+ 1 {
                skippedFrame = true
            }
            begin(packet)
            sawFrame = true
            latestID = packet.frameID
        } else if !active || packet.frameID != frameID || packet.fragmentCount != count {
            return nil
        }
        if packet.kind == .parity {
            parity[Int(packet.fragmentIndex)] = packet.payload
        } else if packet.kind == .parity2 {
            parity2[Int(packet.fragmentIndex)] = packet.payload
        } else {
            let index = Int(packet.fragmentIndex)
            if !got[index] {
                got[index] = true
                parts[index] = packet.payload
                received += 1
            }
        }
        if packet.isKeyframe { isKeyframe = true }
        if packet.width != 0 { width = packet.width }
        if packet.height != 0 { height = packet.height }
        timestamp = packet.timestamp
        return complete()
    }

    private mutating func complete() -> AssembledFrame? {
        recover()
        guard received == Int(count) else { return nil }
        var payload = Data()
        for part in parts { payload.append(part) }
        let frame = AssembledFrame(id: frameID, isKeyframe: isKeyframe, width: width, height: height, timestamp: timestamp, payload: payload)
        active = false
        return frame
    }

    private mutating func recover() {
        var start = 0
        while start < Int(count) {
            let end = min(start + DesktopPacket.fecGroup, Int(count))
            let missing = (start..<end).filter { !got[$0] }
            if missing.count == 1, let payload = parity[start], let restored = DesktopPacket.restore(payload: payload, parts: parts, groupStart: start, groupEnd: end, missing: missing[0], frameCount: Int(count)) {
                got[missing[0]] = true
                parts[missing[0]] = restored
                received += 1
            } else if missing.count == 1, let payload = parity2[start], let restored = DesktopPacket.restoreOne(payload: payload, parts: parts, groupStart: start, groupEnd: end, missing: missing[0], frameCount: Int(count)) {
                got[missing[0]] = true
                parts[missing[0]] = restored
                received += 1
            } else if missing.count == 2, let first = parity[start], let second = parity2[start], let pair = DesktopPacket.restoreTwo(xor: first, mixed: second, parts: parts, groupStart: start, groupEnd: end, left: missing[0], right: missing[1], frameCount: Int(count)) {
                got[missing[0]] = true
                got[missing[1]] = true
                parts[missing[0]] = pair.0
                parts[missing[1]] = pair.1
                received += 2
            }
            start = end
        }
    }

    private mutating func begin(_ packet: DesktopPacket) {
        active = true
        frameID = packet.frameID
        count = packet.fragmentCount
        got = Array(repeating: false, count: Int(packet.fragmentCount))
        parts = Array(repeating: Data(), count: Int(packet.fragmentCount))
        parity = [:]
        parity2 = [:]
        received = 0
        isKeyframe = packet.isKeyframe
        width = packet.width
        height = packet.height
        timestamp = packet.timestamp
    }
}

public enum HevcAccessUnit {
    public static func accessUnit(_ payload: Data) -> (sets: [Data], sample: Data)? {
        let bytes = [UInt8](payload)
        if bytes.count >= 4, bytes[0] == 0, bytes[1] == 0, bytes[2] == 1 || (bytes.count >= 4 && bytes[0] == 0 && bytes[1] == 0 && bytes[2] == 0 && bytes[3] == 1) {
            return splitAnnex(bytes)
        }
        return VideoPayload.unpack(payload)
    }

    private static func splitAnnex(_ bytes: [UInt8]) -> (sets: [Data], sample: Data)? {
        var nals: [Data] = []
        var index = 0
        while index < bytes.count {
            guard let start = findStart(bytes, index) else { break }
            let header = start + (bytes[start + 2] == 1 ? 3 : 4)
            let next = findStart(bytes, header) ?? bytes.count
            if header < next {
                nals.append(Data(bytes[header..<next]))
            }
            index = next
        }
        guard !nals.isEmpty else { return nil }
        var sets: [Data] = []
        var sample = Data()
        for nal in nals {
            guard let kind = nal.first else { continue }
            let type = (kind >> 1) & 0x3F
            if type == 32 || type == 33 || type == 34 {
                sets.append(nal)
                continue
            }
            var length = UInt32(nal.count).bigEndian
            sample.append(Data(bytes: &length, count: 4))
            sample.append(nal)
        }
        guard !sample.isEmpty else { return nil }
        return (sets, sample)
    }

    private static func findStart(_ bytes: [UInt8], _ from: Int) -> Int? {
        var index = max(from, 0)
        while index + 2 < bytes.count {
            if bytes[index] == 0, bytes[index + 1] == 0 {
                if bytes[index + 2] == 1 { return index }
                if index + 3 < bytes.count, bytes[index + 2] == 0, bytes[index + 3] == 1 { return index }
            }
            index += 1
        }
        return nil
    }
}

public enum VideoPayload {
    public static func pack(parameterSets: [Data], sample: Data) -> Data {
        var data = Data([UInt8(min(parameterSets.count, 255))])
        for set in parameterSets.prefix(255) {
            var length = UInt16(min(set.count, Int(UInt16.max))).bigEndian
            data.append(Data(bytes: &length, count: 2))
            data.append(set.prefix(Int(UInt16.max)))
        }
        data.append(sample)
        return data
    }

    public static func unpack(_ data: Data) -> (sets: [Data], sample: Data)? {
        // The offsets below count from 0: a slice of a larger Data starts further on and trapped in subdata.
        let data = Data(data)
        guard let count = data.first else { return nil }
        var offset = 1
        var sets: [Data] = []
        let bytes = [UInt8](data)
        for _ in 0..<count {
            guard offset + 2 <= bytes.count else { return nil }
            let length = Int(readU16(bytes, offset))
            offset += 2
            guard offset + length <= bytes.count else { return nil }
            sets.append(data.subdata(in: offset..<(offset + length)))
            offset += length
        }
        return (sets, data.dropFirst(offset))
    }
}

func newer(_ incoming: UInt32, than current: UInt32) -> Bool {
    Int32(bitPattern: incoming &- current) > 0
}

private func write<T: FixedWidthInteger>(_ value: T, at offset: Int, into bytes: inout [UInt8]) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { raw in
        for (index, byte) in raw.enumerated() {
            bytes[offset + index] = byte
        }
    }
}

func readU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
}

func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
}

enum UdpSeal {
    static func seal(key: Data, extra: Data, plain: Data) -> Data? {
        guard let nonce = try? AES.GCM.Nonce(),
              let sealed = try? AES.GCM.seal(plain, using: SymmetricKey(data: key), nonce: nonce, authenticating: extra) else {
            return nil
        }
        var output = Data()
        nonce.withUnsafeBytes { output.append(contentsOf: $0) }
        output.append(sealed.ciphertext)
        output.append(sealed.tag)
        return output
    }

    static func open(key: Data, extra: Data, sealed: Data) -> Data? {
        guard key.count == 32, sealed.count >= 28 else { return nil }
        let nonceBytes = sealed.prefix(12)
        let cipher = sealed.dropFirst(12).dropLast(16)
        let tag = sealed.suffix(16)
        guard let nonce = try? AES.GCM.Nonce(data: nonceBytes),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: cipher, tag: tag),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: extra) else {
            return nil
        }
        return plain
    }
}

/// The key of one screen session: the core's HKDF of the pair key with "NXRD", the viewer's nonce, and the host's.
enum DesktopHandshake {
    static func context(viewer: Data, host: Data) -> Data {
        Data("NXRD".utf8) + viewer + host
    }

    static func nonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: DesktopPacket.nonceSize)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    /// A hello: the viewer's rotating id as 36 characters, then its nonce.
    static func hello(id: UUID, nonce: Data) -> Data {
        Data(id.uuidString.lowercased().utf8) + nonce
    }

    static func readHello(_ payload: Data) -> (id: UUID, nonce: Data)? {
        guard payload.count == 36 + DesktopPacket.nonceSize,
              let text = String(data: payload.prefix(36), encoding: .ascii),
              let id = UUID(uuidString: text) else { return nil }
        return (id, Data(payload.suffix(DesktopPacket.nonceSize)))
    }
}

enum DesktopGuard {
    static func protect(_ packet: DesktopPacket, key: Data?) -> DesktopPacket {
        guard let key, key.count == 32, !clear(packet.kind), let sealed = UdpSeal.seal(key: key, extra: header(packet), plain: packet.payload) else {
            return packet
        }
        return copy(packet, sealed)
    }

    static func reveal(_ packet: DesktopPacket, key: Data?) -> DesktopPacket? {
        if clear(packet.kind) { return packet }
        guard let key, key.count == 32, let plain = UdpSeal.open(key: key, extra: header(packet), sealed: packet.payload) else {
            return nil
        }
        return copy(packet, plain)
    }

    static func clear(_ kind: DesktopPacketKind) -> Bool {
        kind == .hello || kind == .challenge || kind == .reject || kind == .probe || kind == .present
    }

    private static func header(_ packet: DesktopPacket) -> Data {
        var bytes = [UInt8](repeating: 0, count: DesktopPacket.headerSize)
        var copy = packet
        copy.writeHeader(into: &bytes)
        return Data(bytes)
    }

    private static func copy(_ packet: DesktopPacket, _ payload: Data) -> DesktopPacket {
        DesktopPacket(
            kind: packet.kind,
            flags: packet.flags,
            session: packet.session,
            frameID: packet.frameID,
            fragmentIndex: packet.fragmentIndex,
            fragmentCount: packet.fragmentCount,
            timestamp: packet.timestamp,
            width: packet.width,
            height: packet.height,
            payload: payload
        )
    }
}


public struct FrameRateMeter: Sendable {
    private var windowStart: Int64 = 0
    private var frames = 0
    private var started = false

    public init() {}

    public mutating func advance(_ nowMs: Int64) -> Int? {
        frames += 1
        if !started {
            started = true
            windowStart = nowMs
            return nil
        }

        let elapsed = nowMs - windowStart
        if elapsed < 1000 {
            return nil
        }

        let fps = Int((Double(frames) * 1000.0 / Double(elapsed)).rounded())
        frames = 0
        windowStart = nowMs
        return fps
    }
}

public enum DesktopPointer {
    /// `viewY` is measured from the top of the viewer window.
    public static func framePosition(viewX: CGFloat, viewY: CGFloat, viewWidth: CGFloat, viewHeight: CGFloat, frameWidth: Int, frameHeight: Int) -> (x: UInt16, y: UInt16) {
        guard viewWidth > 0, viewHeight > 0, frameWidth > 0, frameHeight > 0 else { return (0, 0) }
        let nx = min(max(viewX / viewWidth, 0), 1)
        let ny = min(max(viewY / viewHeight, 0), 1)
        let x = min(Int(nx * CGFloat(frameWidth)), frameWidth - 1)
        let y = min(Int(ny * CGFloat(frameHeight)), frameHeight - 1)
        return (UInt16(clamping: x), UInt16(clamping: y))
    }
}
