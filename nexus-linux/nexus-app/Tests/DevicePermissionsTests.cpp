// What this computer lets each confirmed device do: on until turned off, kept as on the Mac and Windows.
#include "DevicePermissions.hpp"

#include <cstdlib>
#include <iostream>

using namespace nexus;
using Kind = DevicePermissions::Kind;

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
    const std::string phone = "6f1c2a90-1111-4222-8333-944455556666";
    const std::string mac = "0a0b0c0d-0000-4000-8000-000000000001";
    DevicePermissions permissions;
    expect(permissions.allows(Kind::Clipboard, phone) && permissions.allows(Kind::Remote, phone), "everything is on at first");
    permissions.set(Kind::Remote, phone, false);
    permissions.set(Kind::Clipboard, mac, false);
    permissions.set(Kind::Pointer, mac, false);
    expect(!permissions.allows(Kind::Remote, phone) && permissions.allows(Kind::Clipboard, phone), "one kind off, the others on");
    expect(!permissions.allows(Kind::Remote, "6F1C2A90-1111-4222-8333-944455556666"), "ids match in any case");
    expect(permissions.serialize() == "{\"clipboard\":[\"" + mac + "\"],\"pointer\":[\"" + mac + "\"],\"remote\":[\"" + phone + "\"]}", "stored as kind and ids, in order");

    const DevicePermissions back = DevicePermissions::parse(permissions.serialize());
    expect(!back.allows(Kind::Pointer, mac) && !back.allows(Kind::Remote, phone) && back.allows(Kind::Links, mac), "it comes back");
    // The Mac writes it with spaces and newlines.
    const DevicePermissions fromMac = DevicePermissions::parse("{\n  \"notifications\" : [ \"" + phone + "\" ],\n  \"teleport\" : [ \"x\" ],\n  \"links\" : [ ]\n}");
    expect(!fromMac.allows(Kind::Notifications, phone) && fromMac.allows(Kind::Links, phone), "the Mac's form, an unknown kind skipped");
    expect(DevicePermissions::parse("not json").serialize() == "{}", "broken text keeps everything on");
    expect(DevicePermissions::parse("").serialize() == "{}", "no file keeps everything on");

    permissions.set(Kind::Remote, phone, true);
    expect(permissions.allows(Kind::Remote, phone), "turned on again");
    permissions.forget(mac);
    expect(permissions.allows(Kind::Clipboard, mac) && permissions.allows(Kind::Pointer, mac), "a removed device starts with everything on");
    expect(permissions.serialize() == "{}", "nothing off is stored as an empty object");
    permissions.set(Kind::Calls, phone, false);
    auto saved = DevicePermissions::parse(permissions.serialize());
    expect(!saved.allows(Kind::Calls, phone) && saved.allows(Kind::Messages, phone), "calls and messages are independent");
    saved.set(Kind::Messages, phone, false);
    expect(!DevicePermissions::parse(saved.serialize()).allows(Kind::Messages, phone), "messages stay disabled");
    saved.forget(phone);
    expect(saved.serialize() == "{}", "forget both phone permissions");

    std::cout << checks << " checks passed\n";
    return 0;
}
