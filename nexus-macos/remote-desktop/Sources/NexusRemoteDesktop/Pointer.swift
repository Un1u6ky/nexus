import CoreGraphics
import Foundation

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

    /// `display` is `CGDisplayBounds` for the main display: origin at its top left.
    public static func displayPosition(frameX: UInt16, frameY: UInt16, frameWidth: Int, frameHeight: Int, display: CGRect) -> CGPoint {
        guard frameWidth > 0, frameHeight > 0, display.width > 0, display.height > 0 else { return display.origin }
        let nx = min(max(CGFloat(frameX) / CGFloat(frameWidth), 0), 1)
        let ny = min(max(CGFloat(frameY) / CGFloat(frameHeight), 0), 1)
        return CGPoint(x: display.minX + nx * display.width, y: display.minY + ny * display.height)
    }
}
