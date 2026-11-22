import Foundation

/// When the Mac's Bluetooth looks again. CoreBluetooth reports each device once per scan without duplicates,
/// and a phone changes its address now and then, so neither a read nor a ring can wait for the next report.
public enum RadioTiming {
    /// How often the scan starts over, so each device nearby is heard and read again. The same as the
    /// time between reads, and well inside the 45 seconds the core keeps a Bluetooth sighting.
    public static let rescanSeconds: TimeInterval = 20
    /// How long a ring waits for its link before the device is looked for anew.
    public static let ringLinkSeconds: TimeInterval = 3
    /// How long the core keeps a Bluetooth sighting (`BLUETOOTH_FRESH` in nexus-core).
    public static let sightingSeconds: TimeInterval = 45

    /// Whether the periodic restart runs. While the signal is followed the scan already reports every advertisement.
    public static func rescans(watchingSignal: Bool) -> Bool {
        !watchingSignal
    }

    /// Whether a ring still waiting after `ringLinkSeconds` should look for the device anew.
    public static func ringLooksAgain(pending: Bool, connected: Bool) -> Bool {
        pending && !connected
    }
}
