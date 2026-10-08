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
        remoteHeight: Int
    ) -> PointerCross {
        let localWidth = max(localWidth, 1)
        let localHeight = max(localHeight, 1)
        let remoteWidth = max(remoteWidth, 1)
        let remoteHeight = max(remoteHeight, 1)
        if !spot.remote {
            let nextY = clamp(spot.y + dy, 0, localHeight - 1)
            let nextX = spot.x + dx
            if nextX >= localWidth {
                let landed = PointerSpot(
                    remote: true,
                    x: clamp(nextX - localWidth, 0, remoteWidth - 1),
                    y: middle(remoteHeight)
                )
                return .entered(landed)
            }
            if nextX < 0 {
                let landed = PointerSpot(
                    remote: true,
                    x: clamp(remoteWidth + nextX, 0, remoteWidth - 1),
                    y: middle(remoteHeight)
                )
                return .entered(landed)
            }
            return .local(PointerSpot(remote: false, x: clamp(nextX, 0, localWidth - 1), y: nextY))
        }
        let nextY = clamp(spot.y + dy, 0, remoteHeight - 1)
        let nextX = spot.x + dx
        if nextX < 0 {
            let landed = PointerSpot(
                remote: false,
                x: clamp(localWidth + nextX, 0, localWidth - 1),
                y: middle(localHeight)
            )
            return .returned(landed)
        }
        if nextX >= remoteWidth {
            let landed = PointerSpot(
                remote: false,
                x: clamp(nextX - remoteWidth, 0, localWidth - 1),
                y: middle(localHeight)
            )
            return .returned(landed)
        }
        return .remote(PointerSpot(remote: true, x: clamp(nextX, 0, remoteWidth - 1), y: nextY))
    }

    private static func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int {
        min(max(value, low), max(low, high))
    }

    private static func middle(_ height: Int) -> Int {
        max(height, 1) / 2
    }
}
