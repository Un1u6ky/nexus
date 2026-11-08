import IOKit.ps
import SwiftUI

public enum MacBattery {
    public static func read() -> (percent: Int?, state: String) {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return (nil, "none") }
        guard let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, "none") }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            guard (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int
            let max = description[kIOPSMaxCapacityKey] as? Int
            let charging = (description[kIOPSIsChargingKey] as? Bool) ?? false
            let charged = (description[kIOPSIsChargedKey] as? Bool) ?? false
            let percent: Int? = {
                guard let current, let max, max > 0 else { return nil }
                return min(100, Swift.max(0, current * 100 / max))
            }()
            if charging { return (percent, "charging") }
            if charged { return (percent ?? 100, "full") }
            if percent != nil { return (percent, "unplugged") }
            return (nil, "none")
        }
        return (nil, "none")
    }

    public static func line(percent: Int?, state: String) -> String {
        switch state {
        case "charging":
            if let percent { return "\(percent)%, charging" }
            return String(localized: "Charging")
        case "full":
            if let percent { return "\(percent)%, full" }
            return String(localized: "Full")
        case "unplugged":
            if let percent { return "\(percent)%" }
            return String(localized: "On battery")
        default:
            return String(localized: "No battery")
        }
    }

    public static func stamp(_ date: Date) -> String {
        clock.string(from: date)
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()
}

public struct BatteryMeter: View {
    public var percent: Int?
    public var state: String
    public var updated: Date

    public init(percent: Int?, state: String, updated: Date) {
        self.percent = percent
        self.state = state
        self.updated = updated
    }

    public var body: some View {
        HStack(spacing: 8) {
            if state == "none" {
                Label("No battery", systemImage: "powerplug")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .frame(width: 18)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(tint)
                        .frame(width: 64 * CGFloat(min(max(percent ?? 0, 0), 100)) / 100)
                }
                .frame(width: 64, height: 5)
                Text(MacBattery.line(percent: percent, state: state))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("Updated \(MacBattery.stamp(updated))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private var icon: String {
        if state == "charging" || state == "full" { return "battery.100.bolt" }
        let level = percent ?? 0
        if level > 75 { return "battery.100" }
        if level > 40 { return "battery.75" }
        if level > 15 { return "battery.25" }
        return "battery.0"
    }

    private var tint: Color {
        let level = percent ?? 0
        if state == "charging" || state == "full" { return .green }
        if level <= 20 { return .red }
        if level <= 40 { return .orange }
        return .green
    }
}
