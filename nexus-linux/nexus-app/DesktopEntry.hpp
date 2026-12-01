#pragma once

#include <QString>

namespace nexus {

// What makes Nexus an app of this desktop, written under the home folder, no password needed:
// the launcher entry and its icons, the autostart entry, and Share with Nexus in the file manager.

// True when Nexus runs from an installed package (/usr/bin/nexus), not from a checkout.
bool installedFromPackage();
// True when Nexus runs from an AppImage, the portable build.
bool portableApp();
// The file that starts Nexus: the AppImage itself when Nexus runs from one (the files inside it are
// mounted only while it runs), otherwise the binary. Launchers, autostart, and a restart use it.
QString launchPath();

// The launcher entry (~/.local/share/applications/nexus.desktop) and the icons, rewritten when
// the binary moved. It also makes Nexus the app for tel: and sms: links when the person picks it.
// Installed from a package, the package's own entry is used and the copy under the home folder is removed.
void installDesktopEntry();

bool autostartOn();
void setAutostart(bool on);

// Share with Nexus on a right click in Files (Nautilus): an extension when the Nautilus Python
// package is there, and a script under Scripts in any case.
bool shareMenuInstalled();
void setShareMenu(bool on);
// Installs it the first time Nexus runs; later the switch in Settings decides.
void installShareMenuOnce(const QString& dataDir);

}
