import Foundation
import NexusBattery

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

check(MacBattery.line(percent: 80, state: "charging") == "80%, charging", "a charging battery shows the percent")
check(MacBattery.line(percent: nil, state: "charging") == "Charging", "charging without a percent stays short")
check(MacBattery.line(percent: 100, state: "full") == "100%, full", "a full battery shows the percent")
check(MacBattery.line(percent: nil, state: "full") == "Full", "full without a percent stays short")
check(MacBattery.line(percent: 70, state: "unplugged") == "70%", "battery power shows only the percent")
check(MacBattery.line(percent: nil, state: "unplugged") == "On battery", "battery power without a percent says so")
check(MacBattery.line(percent: 10, state: "none") == "No battery", "a desktop without a battery says so")
check(!MacBattery.stamp(Date()).isEmpty, "the received time is visible")

let battery = MacBattery.read()
check(["charging", "full", "unplugged", "none"].contains(battery.state), "the battery state is one this app understands")
if let percent = battery.percent {
    check((0...100).contains(percent), "the battery percent stays between 0 and 100")
}

print("battery tests passed")
