#pragma once

#include <functional>
#include <string>
#include <vector>

namespace nexus::uninstall {

// Settings › Uninstall Nexus on Linux, without Qt: the one list of what Nexus writes on this computer, what of
// it is here, the one command run through pkexec, and this user's part.

enum class Kind {
    Package,      // the .deb, .rpm or Arch package, through the package manager
    SystemFiles,  // what install-extra and install-deps.sh put in /etc and /usr/share for an AppImage or a checkout
    Autostart,
    Launcher,     // the launcher entry and icons Nexus writes for an AppImage or a checkout
    ShareMenu,    // Share with Nexus in Files
    Identity,     // the device key (Secret Service) and the trust list
    Data,
    Cache,
    AppImage,
};

struct Item {
    Kind kind;
    bool needsAdministrator;
    std::vector<std::string> paths;
};

// The English title the window translates.
const char* title(Kind kind);

// Where this user's folders are. Empty XDG values take the defaults under home.
struct Places {
    std::string home;
    std::string configHome;  // $XDG_CONFIG_HOME or ~/.config
    std::string dataHome;    // $XDG_DATA_HOME or ~/.local/share
    std::string cacheHome;   // $XDG_CACHE_HOME or ~/.cache
    std::string appImage;    // $APPIMAGE, empty otherwise
    std::string packageKind; // "linux-deb", "linux-rpm", "linux-pacman" for Nexus from a package, empty otherwise

    static Places from(const std::string& home, const std::string& configHome, const std::string& dataHome,
        const std::string& cacheHome, const std::string& appImage, const std::string& packageKind);
    std::string dataDir() const;  // the folder of Session::dataDirectory()
};

// The device key and the trust list in the data folder, kept when the person keeps them.
const std::vector<std::string>& identityFiles();

// Everything Nexus can leave, in the order it is removed.
std::vector<Item> everything(const Places& places);

// What is here. Without forgetIdentity the key and the trust list stay and are not listed.
std::vector<Item> present(const Places& places, bool forgetIdentity, const std::function<bool(const std::string&)>& exists);

// The package manager's remove command for the kind, or empty.
std::string removeCommand(const std::string& packageKind);

// The shell script run once as root through pkexec, or empty when nothing needs it.
std::string administratorScript(const std::vector<Item>& items, const std::string& packageKind);

// What to run by hand when the password was refused.
std::string manualCommand(const std::vector<Item>& items, const std::string& packageKind);

// Removes this user's part of items (not Identity's Secret Service key: the app clears it; not the AppImage: it goes
// last). keepIdentity keeps the key and the trust list in the data folder. Returns the kinds that stayed.
std::vector<Kind> removeUserItems(const std::vector<Item>& items, const Places& places, bool keepIdentity);

// Runs once Nexus has quit (sh): the data folder again, without the kept key and trust list, the cache, and the
// AppImage, since Nexus may write to them while it quits.
std::string afterExitScript(long pid, const std::vector<Item>& items, const Places& places, bool keepIdentity);

// Single quotes for sh.
std::string quote(const std::string& text);

}
