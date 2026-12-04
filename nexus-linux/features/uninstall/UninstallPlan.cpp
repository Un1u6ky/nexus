#include "UninstallPlan.hpp"

#include <algorithm>
#include <filesystem>
#include <system_error>

namespace nexus::uninstall {

namespace fs = std::filesystem;

const char* title(Kind kind) {
    switch (kind) {
    case Kind::Package: return "The Nexus package, with Nexus Camera's settings and the pairing password rule";
    case Kind::SystemFiles: return "Nexus Camera's settings and the pairing password rule";
    case Kind::Autostart: return "Start at sign-in";
    case Kind::Launcher: return "The launcher entry and its icons";
    case Kind::ShareMenu: return "Share with Nexus in Files";
    case Kind::Identity: return "The device key and the list of trusted devices";
    case Kind::Data: return "Settings, clipboard history, and device details";
    case Kind::Cache: return "Cached files";
    case Kind::AppImage: return "The Nexus AppImage";
    }
    return "";
}

Places Places::from(const std::string& home, const std::string& configHome, const std::string& dataHome,
    const std::string& cacheHome, const std::string& appImage, const std::string& packageKind) {
    Places places;
    places.home = home;
    places.configHome = configHome.empty() ? home + "/.config" : configHome;
    places.dataHome = dataHome.empty() ? home + "/.local/share" : dataHome;
    places.cacheHome = cacheHome.empty() ? home + "/.cache" : cacheHome;
    places.appImage = appImage;
    places.packageKind = packageKind;
    return places;
}

std::string Places::dataDir() const {
    return dataHome + "/nexus";
}

const char* const polkitRule = "/usr/share/polkit-1/actions/local.nexus.pair.policy";
const char* const packagedBinary = "/usr/bin/nexus";

const std::vector<std::string>& identityFiles() {
    static const std::vector<std::string> names{"identity.json", "trust.json"};
    return names;
}

std::vector<Item> everything(const Places& places) {
    std::vector<std::string> launcher{places.dataHome + "/applications/nexus.desktop"};
    for (const int size : {48, 128, 256, 512}) {
        launcher.push_back(places.dataHome + "/icons/hicolor/" + std::to_string(size) + "x" + std::to_string(size) + "/apps/nexus.png");
    }
    std::vector<std::string> identity;
    for (const auto& name : identityFiles()) {
        identity.push_back(places.dataDir() + "/" + name);
    }
    return {
        {Kind::Package, true, {packagedBinary}},
        // install-extra writes the camera files to /etc only when the package's /usr/lib copies are not there.
        {Kind::SystemFiles, true, {
            "/etc/modprobe.d/nexus-camera.conf",
            "/etc/modules-load.d/nexus-camera.conf",
            "/etc/sysctl.d/60-nexus.conf",
            polkitRule,
        }},
        {Kind::Autostart, false, {places.configHome + "/autostart/nexus.desktop"}},
        {Kind::Launcher, false, launcher},
        {Kind::ShareMenu, false, {
            places.dataHome + "/nautilus/scripts/Share with Nexus",
            places.dataHome + "/nautilus/scripts/Поделиться через Nexus",
            places.dataHome + "/nautilus-python/extensions/nexus_share.py",
        }},
        {Kind::Identity, false, identity},
        {Kind::Data, false, {places.dataDir()}},
        {Kind::Cache, false, {places.cacheHome + "/Nexus"}},
        {Kind::AppImage, false, {places.appImage}},
    };
}

std::vector<Item> present(const Places& places, bool forgetIdentity, const std::function<bool(const std::string&)>& exists) {
    std::vector<Item> found;
    for (Item item : everything(places)) {
        bool here = false;
        switch (item.kind) {
        case Kind::Package:
            here = !places.packageKind.empty();
            break;
        case Kind::AppImage:
            here = !places.appImage.empty() && exists(places.appImage);
            break;
        case Kind::Identity:
            here = forgetIdentity && std::any_of(item.paths.begin(), item.paths.end(), exists);
            break;
        case Kind::SystemFiles:
            // The rest is listed when it is there. The polkit rule is the package's own file when a package is
            // installed: a copy started from a checkout or an AppImage leaves it to that package.
            item.paths.erase(std::remove_if(item.paths.begin(), item.paths.end(), [&](const std::string& path) {
                const bool packageRule = path == polkitRule && places.packageKind.empty() && exists(packagedBinary);
                return packageRule || !exists(path);
            }), item.paths.end());
            here = !item.paths.empty();
            break;
        default:
            here = std::any_of(item.paths.begin(), item.paths.end(), exists);
            break;
        }
        if (here) {
            found.push_back(item);
        }
    }
    return found;
}

std::string quote(const std::string& text) {
    std::string quoted = "'";
    for (const char c : text) {
        if (c == '\'') {
            quoted += "'\\''";
        } else {
            quoted += c;
        }
    }
    return quoted + "'";
}

std::string removeCommand(const std::string& packageKind) {
    if (packageKind == "linux-deb") {
        return "env DEBIAN_FRONTEND=noninteractive apt-get remove -y nexus";
    }
    if (packageKind == "linux-rpm") {
        return "dnf remove -y nexus";
    }
    if (packageKind == "linux-pacman") {
        return "pacman -R --noconfirm nexus";
    }
    return {};
}

std::string administratorScript(const std::vector<Item>& items, const std::string& packageKind) {
    std::string script;
    for (const Item& item : items) {
        if (item.kind == Kind::SystemFiles) {
            script += "rm -f";
            for (const auto& path : item.paths) {
                script += " " + quote(path);
            }
            script += "\n";
        }
    }
    const bool package = std::any_of(items.begin(), items.end(), [](const Item& item) { return item.kind == Kind::Package; });
    if (package && !removeCommand(packageKind).empty()) {
        script += removeCommand(packageKind) + "\n";
    }
    return script;
}

std::string manualCommand(const std::vector<Item>& items, const std::string& packageKind) {
    std::vector<std::string> commands;
    for (const Item& item : items) {
        if (item.kind == Kind::SystemFiles) {
            std::string command = "sudo rm -f";
            for (const auto& path : item.paths) {
                command += " " + quote(path);
            }
            commands.push_back(command);
        }
        if (item.kind == Kind::Package && !removeCommand(packageKind).empty()) {
            commands.push_back("sudo " + removeCommand(packageKind));
        }
    }
    std::string joined;
    for (const auto& command : commands) {
        joined += (joined.empty() ? "" : "\n") + command;
    }
    return joined;
}

std::string afterExitScript(long pid, const std::vector<Item>& items, const Places& places, bool keepIdentity) {
    std::string script = "while kill -0 " + std::to_string(pid) + " 2>/dev/null; do sleep 0.5; done\n";
    for (const Item& item : items) {
        if (item.kind == Kind::Data) {
            const std::string folder = quote(places.dataDir());
            if (keepIdentity) {
                script += "find " + folder + " -mindepth 1 -maxdepth 1";
                for (const auto& name : identityFiles()) {
                    script += " ! -name " + quote(name);
                }
                script += " -exec rm -rf {} +\n";
                script += "rmdir " + folder + " 2>/dev/null\n";
            } else {
                script += "rm -rf " + folder + "\n";
            }
        } else if (item.kind == Kind::Cache || item.kind == Kind::AppImage) {
            script += "rm -rf " + quote(item.paths.front()) + "\n";
        }
    }
    return script;
}

namespace {

bool removePath(const std::string& path) {
    std::error_code error;
    fs::remove_all(path, error);
    return !error && !fs::exists(fs::symlink_status(path, error));
}

}

std::vector<Kind> removeUserItems(const std::vector<Item>& items, const Places& places, bool keepIdentity) {
    std::vector<Kind> left;
    for (const Item& item : items) {
        if (item.needsAdministrator || item.kind == Kind::AppImage || item.kind == Kind::Identity) {
            continue;
        }
        bool ok = true;
        if (item.kind == Kind::Data) {
            std::error_code error;
            const fs::path folder = places.dataDir();
            for (const auto& entry : fs::directory_iterator(folder, error)) {
                const std::string name = entry.path().filename().string();
                const auto& keep = identityFiles();
                if (keepIdentity && std::find(keep.begin(), keep.end(), name) != keep.end()) {
                    continue;
                }
                ok = removePath(entry.path().string()) && ok;
            }
            if (fs::is_empty(folder, error)) {
                fs::remove(folder, error);
            }
        } else {
            for (const auto& path : item.paths) {
                ok = removePath(path) && ok;
            }
        }
        if (!ok) {
            left.push_back(item.kind);
        }
    }
    return left;
}

}
