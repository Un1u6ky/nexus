import Foundation

// An exchange packet can carry one kind byte and up to 128 bytes of pairing data.
public enum DirectWrite {
    public typealias Fragment = (offset: Int, bytes: Data)

    public static func assemble(_ fragments: [Fragment?]) -> Data? {
        guard (1...129).contains(fragments.count) else { return nil }
        let writes = fragments.compactMap { $0 }
        guard writes.count == fragments.count else { return nil }
        var packet = Data()
        for fragment in writes.sorted(by: { $0.offset < $1.offset }) {
            guard fragment.offset == packet.count, !fragment.bytes.isEmpty,
                  fragment.bytes.count <= 129 - packet.count else { return nil }
            packet.append(fragment.bytes)
        }
        return packet
    }
}
