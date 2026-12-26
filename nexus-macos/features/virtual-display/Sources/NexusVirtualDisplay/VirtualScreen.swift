import AppKit
import CoreGraphics
import CVirtualDisplay
import Foundation
import ScreenCaptureKit

public enum VirtualDisplayError: LocalizedError {
    case unavailable
    case notCreated
    case notListed
    case wrongRate(wanted: Int, got: Double)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            String(localized: "This version of macOS cannot add a virtual display.")
        case .notCreated:
            "macOS did not add the virtual display."
        case .notListed:
            String(localized: "The virtual display was added but cannot be captured. Allow Nexus in Screen Recording settings.")
        case let .wrongRate(wanted, got):
            "The virtual display runs at \(Int(got.rounded())) Hz instead of \(wanted) Hz."
        }
    }
}

/// Owns one virtual monitor this Mac shows on another computer or as a browser's extended desktop.
@MainActor
public final class VirtualScreen {
    private var display: NXVirtualDisplay?
    private var size: (width: Int, height: Int, rate: Int)?

    public init() {}

    public var displayID: UInt32? { display?.displayID }

    /// Makes a monitor of `width` × `height` pixels at `rate` Hz, or keeps the current one when it already matches.
    public func create(width: Int, height: Int, rate: Int) async throws -> UInt32 {
        let rate = VirtualDisplayPlan.rate(rate)
        if let display, let size, size.width == width, size.height == height, size.rate == rate {
            return display.displayID
        }
        remove()
        guard NXVirtualDisplay.isAvailable() else { throw VirtualDisplayError.unavailable }
        let modes = VirtualDisplayPlan.modes(width: width, height: height).map {
            NSValue(size: CGSize(width: $0.width, height: $0.height))
        }
        let millimeters = VirtualDisplayPlan.millimeters(width: width, height: height)
        guard let made = NXVirtualDisplay(
            name: "Nexus Display",
            maxWidth: UInt(width),
            maxHeight: UInt(height),
            sizeInMillimeters: CGSize(width: millimeters.width, height: millimeters.height),
            modes: modes,
            refreshRate: Double(rate),
            hiDPI: true
        ) else {
            throw VirtualDisplayError.notCreated
        }
        display = made
        size = (width, height, rate)
        let id = made.displayID
        selectStartMode(id, width: width, height: height)
        let listed = await waitUntilListed(id)
        // A newer request can replace the monitor while ScreenCaptureKit enumerates displays.
        guard display === made else { throw CancellationError() }
        guard listed else {
            remove()
            throw VirtualDisplayError.notListed
        }
        if let mode = CGDisplayCopyDisplayMode(id), !VirtualDisplayPlan.rateMatches(reported: mode.refreshRate, wanted: rate) {
            let got = mode.refreshRate
            remove()
            throw VirtualDisplayError.wrongRate(wanted: rate, got: got)
        }
        return id
    }

    public func remove() {
        display = nil
        size = nil
    }

    private func selectStartMode(_ id: CGDirectDisplayID, width: Int, height: Int) {
        let start = VirtualDisplayPlan.startMode(width: width, height: height)
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
        guard let mode = modes.first(where: { $0.width == start.width && $0.height == start.height && $0.pixelWidth == width }) else { return }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
        if CGCompleteDisplayConfiguration(config, .forSession) != .success {
            CGCancelDisplayConfiguration(config)
        }
    }

    /// A new monitor takes a moment to appear in ScreenCaptureKit.
    private func waitUntilListed(_ id: CGDirectDisplayID) async -> Bool {
        for _ in 0..<30 {
            if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
               content.displays.contains(where: { $0.displayID == id }) {
                return true
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }
}
