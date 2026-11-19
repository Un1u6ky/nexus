import Foundation

public enum PointerStatus {
    public static func text(name: String, announced: Bool, heard: Bool) -> String {
        if heard {
            return String(localized: "Move the pointer off the left or right edge. It appears on the opposite side of \(name). The far edge holds it there. Come back through the same edge.")
        }
        if announced {
            return String(localized: "\(name) is on. Waiting for its screen size.")
        }
        return String(localized: "\(name) has shared pointer turned off.")
    }
}
