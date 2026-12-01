#pragma once

#include <QObject>
#include <QString>

#include <functional>

namespace nexus {

// What Settings › Drivers and plug-ins can install with this system's package manager: the v4l2loopback
// module for Nexus Camera and the Python extension of Files. The installer is /usr/lib/nexus/install-extra
// from the package, the same file inside the AppImage, or packaging/install-extra.sh next to a build
// from source; pkexec runs it as root. Root cannot read the mounted AppImage, so from an AppImage the
// installer's text goes to pkexec's shell instead of its path.

enum class CameraModule {
    Loaded,      // Nexus Camera works.
    NotLoaded,   // The module is installed but not loaded: a restart, with Secure Boot an enrolled key.
    Missing,
};

CameraModule cameraModule();
// Files (Nautilus) is installed, and its Python extension that puts Share with Nexus in the menu itself.
bool filesInstalled();
bool filesExtensionInstalled();

// Empty when neither installer is there, and then no Install button shows.
QString extraInstaller();

// How the installer ended, as its exit code and pkexec's say.
enum class InstallResult {
    Done,
    NoPackage,       // The system's repositories have no such package.
    NeedsRestart,    // The camera module is there but did not load.
    NotAuthorized,   // The password dialog was closed or refused.
    Failed,
};
InstallResult installResult(int exitCode, bool crashed);

// Runs the installer for "camera" or "files" and calls `done` on the thread of `context`.
void installExtra(const QString& what, QObject* context, std::function<void(InstallResult)> done);

// The AppImage brings the polkit rule for pairing (local.nexus.pair) but cannot put it in the system:
// Install in Settings does, through the same installer. Empty when this is not an AppImage.
QString bundledPairingRule();
void installPairingRule(QObject* context, std::function<void(InstallResult)> done);

}
