import Foundation

public struct PointerSpot: Equatable {
    public var remote: Bool
    public var x: Int
    public var y: Int

    public init(remote: Bool, x: Int, y: Int) {
        self.remote = remote
        self.x = x
        self.y = y
    }
}

public enum PointerCross: Equatable {
    case local(PointerSpot)
    case entered(PointerSpot)
    case remote(PointerSpot)
    case returned(PointerSpot)
}

public enum PointerEdge {
    public static func step(
        _ spot: PointerSpot,
        dx: Int,
        dy: Int,
        localWidth: Int,
        localHeight: Int,
        remoteWidth: Int,
        remoteHeight: Int,
        homeRight: Bool = false
    ) -> PointerCross {
        var kind: Int32 = 0
        var remote: Int32 = 0
        var x: Int32 = 0
        var y: Int32 = 0
        let status = nexus_pointer_step(
            spot.remote ? 1 : 0,
            pointerInt(spot.x),
            pointerInt(spot.y),
            pointerInt(dx),
            pointerInt(dy),
            pointerInt(localWidth),
            pointerInt(localHeight),
            pointerInt(remoteWidth),
            pointerInt(remoteHeight),
            homeRight ? 1 : 0,
            &kind,
            &remote,
            &x,
            &y
        )
        let landed = PointerSpot(remote: remote != 0, x: Int(x), y: Int(y))
        if status != 0 {
            return .local(spot)
        }
        switch kind {
        case 1: return .entered(landed)
        case 2: return .remote(landed)
        case 3: return .returned(landed)
        default: return .local(landed)
        }
    }
}
