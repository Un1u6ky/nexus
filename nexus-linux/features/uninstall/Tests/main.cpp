#include "UninstallPlan.hpp"

#include <algorithm>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <random>
#include <string>

namespace {

namespace fs = std::filesystem;
using namespace nexus::uninstall;

void expect(bool value, const char* what) {
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

void touch(const std::string& path) {
    fs::create_directories(fs::path(path).parent_path());
    std::ofstream(path) << "x";
}

std::string read(const std::string& path) {
    std::ifstream file(path);
    return std::string(std::istreambuf_iterator<char>(file), {});
}

bool has(const std::vector<Item>& items, Kind kind) {
    return std::any_of(items.begin(), items.end(), [kind](const Item& item) { return item.kind == kind; });
}

bool listed(const Places& places, const std::string& path) {
    for (const Item& item : everything(places)) {
        if (std::find(item.paths.begin(), item.paths.end(), path) != item.paths.end()) {
            return true;
        }
    }
    return false;
}

// A path the tests may see: only the temporary home, not this computer's own /etc.
std::function<bool(const std::string&)> inside(const std::string& home) {
    return [home](const std::string& path) { return path.rfind(home, 0) == 0 && fs::exists(path); };
}

}

int main() {
    std::random_device random;
    const fs::path home = fs::temp_directory_path() / ("nexus-uninstall-" + std::to_string(random()));
    fs::create_directories(home);
    const Places places = Places::from(home.string(), "", "", "", "", "");
    expect(places.dataDir() == home.string() + "/.local/share/nexus", "the data folder is Session::dataDirectory()");
    expect(Places::from("/h", "/c", "/d", "/k", "", "").dataDir() == "/d/nexus", "XDG_DATA_HOME moves the data folder");

    // Every place Nexus writes is in the one list.
    for (const std::string& path : {
             home.string() + "/.config/autostart/nexus.desktop",
             home.string() + "/.local/share/applications/nexus.desktop",
             home.string() + "/.local/share/icons/hicolor/512x512/apps/nexus.png",
             home.string() + "/.local/share/nautilus/scripts/Share with Nexus",
             home.string() + "/.local/share/nautilus/scripts/Поделиться через Nexus",
             home.string() + "/.local/share/nautilus-python/extensions/nexus_share.py",
             home.string() + "/.local/share/nexus",
             home.string() + "/.cache/Nexus",
             std::string("/etc/modprobe.d/nexus-camera.conf"),
             std::string("/etc/modules-load.d/nexus-camera.conf"),
             std::string("/etc/sysctl.d/60-nexus.conf"),
             std::string("/usr/share/polkit-1/actions/local.nexus.pair.policy"),
         }) {
        expect(listed(places, path), path.c_str());
    }
    // install-extra and install-deps.sh write these; the list must follow them.
    const std::string extra = read(std::string(NEXUS_SOURCE_DIR) + "/packaging/install-extra.sh");
    const std::string deps = read(std::string(NEXUS_SOURCE_DIR) + "/Scripts/install-deps.sh");
    expect(extra.find("/etc/modprobe.d/nexus-camera.conf") != std::string::npos, "install-extra writes the camera options");
    expect(extra.find("/usr/share/polkit-1/actions/local.nexus.pair.policy") != std::string::npos, "install-extra writes the polkit rule");
    expect(deps.find("/etc/sysctl.d/60-nexus.conf") != std::string::npos, "install-deps writes the sysctl file");

    // Only what is here is listed.
    expect(present(places, true, inside(home.string())).empty(), "an empty home lists nothing");
    touch(home.string() + "/.config/autostart/nexus.desktop");
    touch(home.string() + "/.local/share/applications/nexus.desktop");
    touch(home.string() + "/.local/share/nautilus/scripts/Share with Nexus");
    touch(places.dataDir() + "/identity.json");
    touch(places.dataDir() + "/trust.json");
    touch(places.dataDir() + "/language.txt");
    touch(home.string() + "/.cache/Nexus/arrow-dark.png");
    const std::string image = home.string() + "/Nexus.AppImage";
    touch(image);
    const Places portable = Places::from(home.string(), "", "", "", image, "");
    auto items = present(portable, true, inside(home.string()));
    for (const Kind kind : {Kind::Autostart, Kind::Launcher, Kind::ShareMenu, Kind::Identity, Kind::Data, Kind::Cache, Kind::AppImage}) {
        expect(has(items, kind), title(kind));
    }
    expect(!has(items, Kind::Package) && !has(items, Kind::SystemFiles), "an AppImage in an empty home needs no password");
    expect(administratorScript(items, "").empty(), "nothing for root asks for no password");
    expect(!has(present(portable, false, inside(home.string())), Kind::Identity), "a kept key is not listed");

    // The package goes through its package manager, once, with the files of /etc.
    const Places packaged = Places::from(home.string(), "", "", "", "", "linux-deb");
    auto withPackage = present(packaged, true, [](const std::string& path) { return path == "/etc/modprobe.d/nexus-camera.conf"; });
    expect(has(withPackage, Kind::Package), "a package install lists the package");
    const std::string script = administratorScript(withPackage, "linux-deb");
    expect(script.find("rm -f '/etc/modprobe.d/nexus-camera.conf'\n") != std::string::npos, "only the camera file that is there is removed");
    expect(script.find("apt-get remove -y nexus") != std::string::npos, "the .deb is removed with apt");
    expect(manualCommand(withPackage, "linux-deb").find("sudo env DEBIAN_FRONTEND=noninteractive apt-get remove -y nexus") != std::string::npos, "the manual command is shown");
    // A checkout started next to an installed package leaves the package's polkit rule alone.
    const auto beside = present(places, true, [](const std::string& path) {
        return path == "/usr/bin/nexus" || path == "/usr/share/polkit-1/actions/local.nexus.pair.policy" || path == "/etc/sysctl.d/60-nexus.conf";
    });
    const std::string besideScript = administratorScript(beside, "");
    expect(besideScript.find("local.nexus.pair.policy") == std::string::npos, "the package's polkit rule stays");
    expect(besideScript.find("/etc/sysctl.d/60-nexus.conf") != std::string::npos, "the checkout's own /etc file goes");
    expect(removeCommand("linux-rpm") == "dnf remove -y nexus", "Fedora removes with dnf");
    expect(removeCommand("linux-pacman") == "pacman -R --noconfirm nexus", "Arch removes with pacman");
    expect(removeCommand("").empty(), "a checkout has no package");
    expect(quote("it's") == "'it'\\''s'", "single quotes are escaped");

    // This user's part in the temporary home: the key stays when kept.
    auto left = removeUserItems(present(portable, false, inside(home.string())), portable, true);
    expect(left.empty(), "this user's part is removed");
    expect(!fs::exists(home / ".config/autostart/nexus.desktop"), "autostart is gone");
    expect(!fs::exists(home / ".local/share/applications/nexus.desktop"), "the launcher is gone");
    expect(!fs::exists(home / ".local/share/nautilus/scripts/Share with Nexus"), "Share with Nexus is gone");
    expect(!fs::exists(places.dataDir() + "/language.txt"), "settings are gone");
    expect(fs::exists(places.dataDir() + "/identity.json") && fs::exists(places.dataDir() + "/trust.json"), "a kept key stays");
    expect(fs::exists(image), "the AppImage goes only after Nexus quits");

    // After exit: the data folder again, the cache, and the AppImage. Nexus wrote its cache again while quitting.
    touch(home.string() + "/.cache/Nexus/arrow-dark.png");
    const std::string after = afterExitScript(4242, present(portable, false, inside(home.string())), portable, true);
    expect(after.find("kill -0 4242") != std::string::npos, "the script waits for Nexus");
    expect(after.find("! -name 'identity.json' ! -name 'trust.json'") != std::string::npos, "a kept key stays after exit");
    expect(after.find("rm -rf '" + image + "'") != std::string::npos, "the AppImage is deleted");
    expect(after.find("rm -rf '" + home.string() + "/.cache/Nexus'") != std::string::npos, "the cache is deleted");
    const std::string forget = afterExitScript(1, present(portable, true, inside(home.string())), portable, false);
    expect(forget.find("rm -rf '" + places.dataDir() + "'") != std::string::npos, "a forgotten key's folder goes whole");

    left = removeUserItems(present(portable, true, inside(home.string())), portable, false);
    expect(left.empty() && !fs::exists(places.dataDir()), "without a kept key the data folder goes");

    fs::remove_all(home);
    std::cout << "uninstall tests passed\n";
    return 0;
}
