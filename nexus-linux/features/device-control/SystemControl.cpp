#include "SystemControl.hpp"

#include "MediaKeys.hpp"
#include "VolumeStep.hpp"

#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDBusVariant>
#include <QProcess>
#include <QTimer>

#include <algorithm>

namespace nexus {
namespace {

constexpr const char* kSink = "@DEFAULT_AUDIO_SINK@";

bool run(const QString& program, const QStringList& arguments, QString* output = nullptr) {
    QProcess process;
    process.start(program, arguments);
    if (!process.waitForFinished(2000)) {
        process.kill();
        return false;
    }
    if (output != nullptr) {
        *output = QString::fromUtf8(process.readAllStandardOutput());
    }
    return process.exitStatus() == QProcess::NormalExit && process.exitCode() == 0;
}

bool setVolume(double level) {
    return run("wpctl", {"set-volume", kSink, QString::number(std::clamp(level, 0.0, 1.0), 'f', 4)});
}

}

SystemVolume readSystemVolume() {
    SystemVolume state;
    QString text;
    if (run("wpctl", {"get-volume", kSink}, &text)) {
        if (const auto reading = parseVolume(text.toStdString())) {
            state.volume = reading->volume;
            state.muted = reading->muted;
        }
    }
    return state;
}

QString lockThisComputer() {
    return run("loginctl", {"lock-session"}) ? QString() : QString("Linux did not lock this PC.");
}

QString runDeviceAction(const QString& action, std::optional<double> value) {
    if (action == "lock") {
        return lockThisComputer();
    }
    if (action == "sleep") {
        // Sleep right away would come before the answer leaves, so it waits a moment.
        QTimer::singleShot(500, [] { QProcess::startDetached("systemctl", {"suspend"}); });
        return {};
    }
    if (action == "display-sleep") {
        // GNOME turns the monitors off through Mutter; elsewhere DPMS does it.
        QDBusMessage set = QDBusMessage::createMethodCall("org.gnome.Mutter.DisplayConfig", "/org/gnome/Mutter/DisplayConfig", "org.freedesktop.DBus.Properties", "Set");
        set << QString("org.gnome.Mutter.DisplayConfig") << QString("PowerSaveMode") << QVariant::fromValue(QDBusVariant(1));
        const QDBusMessage reply = QDBusConnection::sessionBus().call(set, QDBus::Block, 1500);
        if (reply.type() == QDBusMessage::ReplyMessage || run("xset", {"dpms", "force", "off"})) {
            return {};
        }
        return "Linux did not turn the display off.";
    }
    if (action == "shutdown") {
        // logind powers the computer off for the user at the seat; the answer leaves first.
        QTimer::singleShot(500, [] {
            QDBusMessage off = QDBusMessage::createMethodCall("org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager", "PowerOff");
            off << false;
            const QDBusMessage reply = QDBusConnection::systemBus().call(off, QDBus::Block, 3000);
            if (reply.type() != QDBusMessage::ReplyMessage) {
                QProcess::startDetached("systemctl", {"poweroff"});
            }
        });
        return {};
    }
    if (action == "volume-up" || action == "volume-down") {
        const double now = readSystemVolume().volume.value_or(0.5);
        return setVolume(nextVolume(now, action == "volume-up")) ? QString() : QString("These speakers have no volume of their own.");
    }
    if (action == "set-volume") {
        return value && !setVolume(*value) ? QString("These speakers have no volume of their own.") : QString();
    }
    if (action == "mute") {
        return run("wpctl", {"set-mute", kSink, "toggle"}) ? QString() : QString("These speakers cannot be muted.");
    }
    return "Unknown command.";
}

QString pressMediaKey(const QString& action) {
    const auto method = mprisMethod(action.toStdString());
    if (!method) {
        return "Unknown media key.";
    }
    QDBusConnection bus = QDBusConnection::sessionBus();
    std::vector<std::pair<std::string, std::string>> players;
    const QStringList names = bus.interface()->registeredServiceNames().value();
    for (const QString& name : names) {
        if (!name.startsWith("org.mpris.MediaPlayer2.")) {
            continue;
        }
        QDBusMessage get = QDBusMessage::createMethodCall(name, "/org/mpris/MediaPlayer2", "org.freedesktop.DBus.Properties", "Get");
        get << QString("org.mpris.MediaPlayer2.Player") << QString("PlaybackStatus");
        const QDBusMessage reply = bus.call(get, QDBus::Block, 500);
        const QString status = reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()
            ? reply.arguments().first().value<QDBusVariant>().variant().toString()
            : QString();
        players.emplace_back(name.toStdString(), status.toStdString());
    }
    const auto player = pickPlayer(players);
    if (!player) {
        return "Nothing is playing on this PC.";
    }
    bus.call(QDBusMessage::createMethodCall(QString::fromStdString(*player), "/org/mpris/MediaPlayer2", "org.mpris.MediaPlayer2.Player", QString::fromStdString(*method)), QDBus::NoBlock);
    return {};
}

}
