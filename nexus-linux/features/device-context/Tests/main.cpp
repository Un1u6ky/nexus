#include "DeviceFacts.hpp"

#include <cstdlib>
#include <iostream>

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    expect(nexus::modelFrom("Micro-Star International Co., Ltd.\n", "MS-7C02") == "Micro-Star International Co., Ltd. MS-7C02", "vendor and product");
    expect(nexus::modelFrom("To Be Filled By O.E.M.", "To Be Filled By O.E.M.") == "Linux PC", "firmware placeholders");
    expect(nexus::systemFrom("NAME=\"Ubuntu\"\nPRETTY_NAME=\"Ubuntu 24.04.3 LTS\"\n") == "Ubuntu 24.04.3 LTS", "pretty name");
    expect(nexus::systemFrom("NAME=Fedora\n") == "Fedora", "name without pretty name");
    expect(nexus::systemFrom("") == "Linux", "no os-release");

    auto battery = nexus::batteryFrom("Charging\n", "57\n");
    expect(battery.state == "charging" && battery.percent == 57, "charging battery");
    battery = nexus::batteryFrom("Discharging", "80");
    expect(battery.state == "unplugged" && battery.percent == 80, "on battery");
    battery = nexus::batteryFrom("Not charging", "100");
    expect(battery.state == "full", "a full battery that does not charge");
    battery = nexus::batteryFrom("Unknown", "");
    expect(battery.state == "none" && battery.percent == -1, "no battery");

    expect(nexus::batteryLine(57, "charging") == "57%, charging", "charging line");
    expect(nexus::batteryLine(-1, "charging") == "Charging", "charging without percent");
    expect(nexus::batteryLine(100, "full") == "100%, full", "full line");
    expect(nexus::batteryLine(80, "unplugged") == "80%", "battery line");
    expect(nexus::batteryLine(-1, "unplugged") == "On battery", "battery without percent");
    expect(nexus::batteryLine(-1, "none") == "No battery", "desktop line");

    expect(nexus::sharesDetails({"file-transfer", "device-context"}), "lists device-context");
    expect(nexus::sharesDetails({}), "lists nothing");
    expect(nexus::sharesDetails({"file-transfer"}), "Bluetooth placeholder");
    expect(!nexus::sharesDetails({"file-transfer", "clipboard"}), "does not share");

    std::map<std::string, nexus::DeviceDetail> details;
    details["a"] = {"MacBook\tPro", "macOS 16", 81, "charging", 1234};
    const auto back = nexus::readDetails(nexus::writeDetails(details));
    expect(back.size() == 1 && back.at("a").model == "MacBook Pro" && back.at("a").percent == 81 && back.at("a").updated == 1234, "store round trip");
    expect(nexus::readDetails("broken line\n").empty(), "a broken line is skipped");

    expect(nexus::shouldAsk(std::nullopt, std::nullopt, false, 100000), "ask with no details");
    expect(!nexus::shouldAsk(90000, std::nullopt, false, 100000), "fresh details wait");
    expect(nexus::shouldAsk(60000, std::nullopt, false, 100000), "old details ask again");
    expect(!nexus::shouldAsk(std::nullopt, 99000, true, 100000), "never twice in 2 s");
    expect(nexus::shouldAsk(95000, 90000, true, 100000), "the open page asks");
    std::cout << checks << " checks passed\n";
    return 0;
}
