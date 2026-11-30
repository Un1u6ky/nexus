#include "SystemTheme.hpp"

#include "ui/Ui.hpp"

#include <QApplication>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusReply>
#include <QProcess>

namespace nexus {

namespace {

const char* kPortal = "org.freedesktop.portal.Desktop";
const char* kPath = "/org/freedesktop/portal/desktop";
const char* kSettings = "org.freedesktop.portal.Settings";

QString gsetting(const QString& key) {
    QProcess gsettings;
    gsettings.start("gsettings", {"get", "org.gnome.desktop.interface", key});
    if (!gsettings.waitForFinished(1500)) {
        gsettings.kill();
        gsettings.waitForFinished(500);
        return {};
    }
    return QString::fromUtf8(gsettings.readAllStandardOutput()).trimmed();
}

// 0 no preference, 1 dark, 2 light; -1 when the portal does not answer.
int portalScheme() {
    QDBusMessage call = QDBusMessage::createMethodCall(kPortal, kPath, kSettings, "ReadOne");
    call << QString("org.freedesktop.appearance") << QString("color-scheme");
    const QDBusMessage reply = QDBusConnection::sessionBus().call(call, QDBus::Block, 1500);
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) {
        return -1;
    }
    QVariant value = reply.arguments().first();
    while (value.canConvert<QDBusVariant>() && value.userType() == qMetaTypeId<QDBusVariant>()) {
        value = value.value<QDBusVariant>().variant();
    }
    bool ok = false;
    const int scheme = value.toInt(&ok);
    return ok ? scheme : -1;
}

}

bool darkFrom(int portal, const QString& gnomeScheme, const QString& gtkTheme) {
    if (portal == 1) {
        return true;
    }
    if (portal == 2) {
        return false;
    }
    // GNOME's own key says 'prefer-dark'; an older setup only picks a theme such as 'Yaru-dark'.
    return gnomeScheme.contains("dark", Qt::CaseInsensitive) || gtkTheme.contains("-dark", Qt::CaseInsensitive);
}

SystemTheme::SystemTheme(QApplication& app) : QObject(&app), app_(app) {
    // NEXUS_THEME=dark or light fixes it, for snapshots of both looks.
    const QString forced = qEnvironmentVariable("NEXUS_THEME");
    if (forced == "dark" || forced == "light") {
        dark_ = forced == "dark";
        applyTheme(app_, dark_);
        return;
    }
    const int portal = portalScheme();
    // With no preference the portal says 0; GNOME's own keys then still tell a dark GTK theme.
    dark_ = darkFrom(portal, portal == 1 || portal == 2 ? QString() : gsetting("color-scheme"), portal == 1 || portal == 2 ? QString() : gsetting("gtk-theme"));
    applyTheme(app_, dark_);
    QDBusConnection::sessionBus().connect(kPortal, kPath, kSettings, "SettingChanged", this, SLOT(settingChanged(QString, QString, QDBusVariant)));
}

void SystemTheme::settingChanged(const QString& group, const QString& key, const QDBusVariant& value) {
    bool dark = dark_;
    if (group == "org.freedesktop.appearance" && key == "color-scheme") {
        const int scheme = value.variant().toInt();
        dark = darkFrom(scheme, scheme == 0 ? gsetting("color-scheme") : QString(), scheme == 0 ? gsetting("gtk-theme") : QString());
    } else if (group == "org.gnome.desktop.interface" && (key == "color-scheme" || key == "gtk-theme")) {
        dark = darkFrom(portalScheme(), gsetting("color-scheme"), gsetting("gtk-theme"));
    } else {
        return;
    }
    apply(dark);
}

void SystemTheme::apply(bool dark) {
    if (dark == dark_) {
        return;
    }
    dark_ = dark;
    // A new palette and style sheet reach every widget; those that paint their own icons redraw on PaletteChange.
    applyTheme(app_, dark_);
}

}
