#include "DesktopEntry.hpp"

#include "L.hpp"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QStandardPaths>

namespace nexus {
namespace {

QString dataHome() {
    return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
}

QString binary() {
    return launchPath();
}

// Writes the file only when its text changed. True when it was written.
bool writeIfChanged(const QString& path, const QByteArray& text, bool executable = false) {
    QFile old(path);
    if (old.open(QIODevice::ReadOnly) && old.readAll() == text) {
        return false;
    }
    old.close();
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        return false;
    }
    file.write(text);
    file.close();
    if (executable) {
        file.setPermissions(file.permissions() | QFileDevice::ExeOwner | QFileDevice::ExeGroup | QFileDevice::ExeOther);
    }
    return true;
}

QString autostartFile() {
    return QStandardPaths::writableLocation(QStandardPaths::ConfigLocation) + "/autostart/nexus.desktop";
}

QString scriptsFolder() {
    return dataHome() + "/nautilus/scripts";
}

QString extensionFile() {
    return dataHome() + "/nautilus-python/extensions/nexus_share.py";
}

// Both names, so a switch of the language does not leave the old one behind.
const char* const kScriptNames[] = {"Share with Nexus", "Поделиться через Nexus"};

}

bool installedFromPackage() {
    return QCoreApplication::applicationFilePath().startsWith("/usr/") && !portableApp();
}

bool portableApp() {
    // The AppImage runtime sets APPIMAGE to the file it was started from.
    const QString image = qEnvironmentVariable("APPIMAGE");
    return !image.isEmpty() && QFileInfo(image).isFile();
}

QString launchPath() {
    return portableApp() ? qEnvironmentVariable("APPIMAGE") : QCoreApplication::applicationFilePath();
}

void installDesktopEntry() {
    const int sizes[] = {48, 128, 256, 512};
    if (installedFromPackage()) {
        // The package brings the launcher and the icons under /usr/share. A copy under the home folder,
        // left by Nexus run from a checkout, would hide them and point at a binary that may be gone.
        QFile::remove(dataHome() + "/applications/nexus.desktop");
        for (const int size : sizes) {
            QFile::remove(QString("%1/icons/hicolor/%2x%2/apps/nexus.png").arg(dataHome()).arg(size));
        }
        return;
    }
    for (const int size : sizes) {
        QFile icon(QString(":/nexus/icon-%1.png").arg(size));
        if (icon.open(QIODevice::ReadOnly)) {
            writeIfChanged(QString("%1/icons/hicolor/%2x%2/apps/nexus.png").arg(dataHome()).arg(size), icon.readAll());
        }
    }
    const QByteArray entry =
        "[Desktop Entry]\n"
        "Type=Application\n"
        "Name=Nexus\n"
        "Comment=Files, clipboard, screen, and phone between your own devices\n"
        "Comment[ru]=Файлы, буфер, экран и телефон между вашими устройствами\n"
        "Exec=\"" + binary().toUtf8() + "\" %U\n"
        "Icon=nexus\n"
        "Terminal=false\n"
        "Categories=Network;Utility;\n"
        "MimeType=x-scheme-handler/tel;x-scheme-handler/sms;\n"
        "StartupWMClass=Nexus\n"
        "StartupNotify=true\n";
    writeIfChanged(dataHome() + "/applications/nexus.desktop", entry);
}

bool autostartOn() {
    return QFile::exists(autostartFile());
}

void setAutostart(bool on) {
    if (!on) {
        QFile::remove(autostartFile());
        return;
    }
    // Signed in, Nexus starts in the tray without its window.
    // TryExec: after Nexus is removed, the entry left behind does nothing.
    writeIfChanged(autostartFile(), "[Desktop Entry]\nType=Application\nName=Nexus\nIcon=nexus\nExec=\"" + binary().toUtf8() + "\" --hidden\nTryExec=" + binary().toUtf8() + "\nX-GNOME-Autostart-enabled=true\n");
}

bool shareMenuInstalled() {
    if (QFile::exists(extensionFile())) {
        return true;
    }
    for (const char* name : kScriptNames) {
        if (QFile::exists(scriptsFolder() + "/" + QString::fromUtf8(name))) {
            return true;
        }
    }
    return false;
}

void setShareMenu(bool on) {
    for (const char* name : kScriptNames) {
        QFile::remove(scriptsFolder() + "/" + QString::fromUtf8(name));
    }
    if (!on) {
        QFile::remove(extensionFile());
        return;
    }
    const QString label = L::t("Share with Nexus");
    // Files runs a script with the selected files as its arguments.
    const QByteArray script = "#!/bin/sh\n# Written by Nexus. Settings › File manager turns it off.\nexec \"" + binary().toUtf8() + "\" --send \"$@\"\n";
    writeIfChanged(scriptsFolder() + "/" + label, script, true);
    // With python3-nautilus the entry sits in the menu itself, not under Scripts.
    const QByteArray extension =
        "# Written by Nexus. Settings > File manager turns it off.\n"
        "import subprocess\n"
        "from urllib.parse import unquote, urlparse\n"
        "from gi.repository import GObject, Nautilus\n\n"
        "NEXUS = " + QByteArray("\"") + binary().toUtf8().replace("\\", "\\\\").replace("\"", "\\\"") + "\"\n"
        "LABEL = \"" + label.toUtf8() + "\"\n\n\n"
        "class NexusShare(GObject.GObject, Nautilus.MenuProvider):\n"
        "    def get_file_items(self, *args):\n"
        "        files = args[-1]\n"
        "        paths = [unquote(urlparse(item.get_uri()).path) for item in files if item.get_uri_scheme() == \"file\"]\n"
        "        if not paths:\n"
        "            return []\n"
        "        entry = Nautilus.MenuItem(name=\"NexusShare::share\", label=LABEL)\n"
        "        entry.connect(\"activate\", lambda *_: subprocess.Popen([NEXUS, \"--send\"] + paths))\n"
        "        return [entry]\n";
    writeIfChanged(extensionFile(), extension);
}

void installShareMenuOnce(const QString& dataDir) {
    const QString marker = dataDir + "/share-menu.txt";
    if (QFile::exists(marker)) {
        // The binary may have moved, or the language changed: write the files again when they are on.
        if (shareMenuInstalled()) {
            setShareMenu(true);
        }
        return;
    }
    QDir().mkpath(dataDir);
    QFile file(marker);
    if (file.open(QIODevice::WriteOnly)) {
        file.write("installed");
    }
    setShareMenu(true);
}

}
