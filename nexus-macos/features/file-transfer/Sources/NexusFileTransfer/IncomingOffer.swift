import Foundation

public struct IncomingFile: Identifiable, Sendable, Equatable {
    public var id: Int { index }
    public var index: Int
    public var filename: String
    public var size: Int64
    public var mimeType: String

    public init(index: Int, filename: String, size: Int64, mimeType: String) {
        self.index = index
        self.filename = filename
        self.size = size
        self.mimeType = mimeType
    }
}

public struct IncomingOffer: Identifiable, Sendable, Equatable {
    public var id: UUID { transferId }
    public var transferId: UUID
    public var peerName: String
    public var peerId: UUID
    public var files: [IncomingFile]

    public init(transferId: UUID, peerName: String, peerId: UUID, files: [IncomingFile]) {
        self.transferId = transferId
        self.peerName = peerName
        self.peerId = peerId
        self.files = files
    }
}

/// Offers that wait for Accept or Decline. One shows at a time; the next comes up once it is answered, closed,
/// or withdrawn. Before, a second offer took the place of the first, which then waited forever.
public struct OfferLine: Sendable, Equatable {
    public private(set) var shown: IncomingOffer?
    public private(set) var waiting: [IncomingOffer] = []

    public init() {}

    public mutating func add(_ offer: IncomingOffer) {
        guard shown?.transferId != offer.transferId, !waiting.contains(where: { $0.transferId == offer.transferId }) else { return }
        if shown == nil {
            shown = offer
        } else {
            waiting.append(offer)
        }
    }

    /// The offer is answered, closed, or withdrawn by the sender. If it was the one on screen, the next one shows.
    public mutating func drop(_ transferId: UUID) {
        waiting.removeAll { $0.transferId == transferId }
        if shown?.transferId == transferId {
            shown = waiting.isEmpty ? nil : waiting.removeFirst()
        }
    }

    public func holds(_ transferId: UUID) -> Bool {
        shown?.transferId == transferId || waiting.contains { $0.transferId == transferId }
    }
}
