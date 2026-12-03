#pragma once

#include <string>

namespace nexus {

// Update from Settings › About, without Qt: which release file this copy of Nexus installs, the AppImage swap,
// and the command shown when pkexec was refused.

// "linux-appimage" when $APPIMAGE is set, "linux-deb", "linux-rpm" or "linux-pacman" for Nexus from a package
// (/usr/bin/nexus) on that family, and "" for a build from source, which updates by hand.
// osRelease is the text of /etc/os-release.
std::string updateKind(const std::string& appImage, const std::string& executable, const std::string& osRelease);

// The AppImage swap: downloaded becomes target, executable, and the old file is gone. A running AppImage stays
// mounted from its open file, so the rename is safe while Nexus runs. Returns false and leaves target as it was
// when a step fails.
bool swapAppImage(const std::string& target, const std::string& downloaded);

// What to run by hand when the password was refused, for the checked package at path.
std::string manualInstallCommand(const std::string& kind, const std::string& path);

// The package manager command the root helper runs for the kind, or empty for any other kind.
std::string packageCommand(const std::string& kind);

}
