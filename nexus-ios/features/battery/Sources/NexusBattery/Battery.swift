import SwiftUI
import UIKit

enum PhoneBattery {
    static func read() -> (percent: Int?, state: String) {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        let percent = level >= 0 ? Int((level * 100).rounded()) : nil
        let state: String
        switch UIDevice.current.batteryState {
        case .charging:
            state = "charging"
        case .full:
            state = "full"
        case .unplugged:
            state = percent == nil ? "none" : "unplugged"
        default:
            state = "none"
        }
        return (percent, state)
    }

    static func line(percent: Int?, state: String) -> String {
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

    static func stamp(_ date: Date) -> String {
        clock.string(from: date)
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()
}

struct BatteryMeter: View {
    var percent: Int?
    var state: String
    var updated: Date

    var body: some View {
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
                Text(PhoneBattery.line(percent: percent, state: state))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("Updated \(PhoneBattery.stamp(updated))")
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
