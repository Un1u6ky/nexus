import Foundation

/// When the Mac's Bluetooth looks again. CoreBluetooth reports each device once per scan without duplicates,
/// and a phone changes its address now and then, so neither a read nor a ring can wait for the next report.
public enum RadioTiming {
    /// How often the scan starts over, so each device nearby is heard and read again. The same as the
    /// time between reads, and well inside the 45 seconds the core keeps a Bluetooth sighting.
    public static let rescanSeconds: TimeInterval = 20
    /// A device that advertises only the service (a Linux or Windows PC) is read again once its last read is
    /// this old. Less than `rescanSeconds`, so a read lands on every scan: at 20 seconds, the same as the scan,
    /// the read a few seconds late was not due yet, it fell to every other scan, about 40 seconds, and one slow
    /// or failed read took the PC past the core's 45 seconds and off BLE. The same 15 seconds as on Linux.
    public static let readAgainSeconds: TimeInterval = 15
    /// Linux refreshes Link every 20 s. Allow for jitter, then resume Info reads before expiry.
    public static let linuxRefreshSeconds: TimeInterval = 30
    /// How long a ring waits for its link before the device is looked for anew.
    public static let ringLinkSeconds: TimeInterval = 3
    /// How long a read of a device's info may take, link included. A connect never times out on its own, and a
    /// read that hung kept the device marked as being read, so it was never read again until Nexus restarted.
    public static let readLinkSeconds: TimeInterval = 10
    /// How long the core keeps a Bluetooth sighting (`BLUETOOTH_FRESH` in nexus-core).
    public static let sightingSeconds: TimeInterval = 45

    /// Whether the periodic restart runs. While the signal is followed the scan already reports every advertisement.
    public static func rescans(watchingSignal: Bool) -> Bool {
        !watchingSignal
    }

    /// Whether a device whose advertisement names it but carries no addresses (a phone that left the network,
    /// or whose addresses did not fit) is read over a link now: when its last read is old and none is under way.
    public static func readsAdvertised(due: Bool, reading: Bool) -> Bool {
        due && !reading
    }

    /// Whether a read still open after `readLinkSeconds` is given up so the device can be read again. A ring
    /// keeps its own watch.
    public static func readGivesUp(stillReading: Bool, ringPending: Bool) -> Bool {
        stillReading && !ringPending
    }

    /// Whether a ring still waiting after `ringLinkSeconds` should look for the device anew.
    public static func ringLooksAgain(pending: Bool, connected: Bool) -> Bool {
        pending && !connected
    }
}
