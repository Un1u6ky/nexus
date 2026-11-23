#include "DesktopEntry.hpp"
#include "L.hpp"
#include "MainWindow.hpp"
#include "Session.hpp"
#include "ui/Ui.hpp"

#include <QApplication>
#include <QDir>
#include <QFileInfo>
#include <QIcon>
#include <QLocalServer>
#include <QLocalSocket>
#include <QProcess>
#include <QSystemTrayIcon>
#include <QTimer>
#include <QUrl>

#include <unistd.h>

namespace {

// Qt 6.4 does not report the GNOME color scheme, so ask GNOME directly.
bool prefersDark() {
    QProcess gsettings;
    gsettings.start("gsettings", {"get", "org.gnome.desktop.interface", "color-scheme"});
    if (!gsettings.waitForFinished(1500)) {
        return false;
    }
    return gsettings.readAllStandardOutput().contains("dark");
}

// What this start was asked to open: files after --send or given as they are, and tel: or sms: links.
QStringList wanted(const QStringList& arguments) {
    QStringList out;
    for (const QString& argument : arguments.mid(1)) {
        if (argument.startsWith("--")) {
            continue;
        }
        if (argument.startsWith("tel:", Qt::CaseInsensitive) || argument.startsWith("sms:", Qt::CaseInsensitive)) {
            out << argument;
        } else if (argument.startsWith("file://")) {
            out << QUrl(argument).toLocalFile();
        } else if (QFileInfo::exists(argument)) {
            out << QFileInfo(argument).absoluteFilePath();
        }
    }
    return out;
}

}

int main(int argc, char* argv[]) {
    // The window is drawn on Wayland when there is one: XWayland 23 with the NVIDIA driver showed old frames of
    // it (another page) on hover. GNOME hides the Wayland clipboard from an app in the background, so the
    // clipboard and the shared pointer's screen edges go through XWayland on a connection of their own (XBridge).
    if (qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM")) {
        qputenv("QT_QPA_PLATFORM", qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY") ? "xcb" : "wayland;xcb");
    }
    QApplication app(argc, argv);
    QApplication::setApplicationName("Nexus");
    QApplication::setApplicationVersion(QStringLiteral(NEXUS_VERSION));
    QApplication::setDesktopFileName("nexus");
    QApplication::setStyle("Fusion");
    QApplication::setWindowIcon(QIcon(":/nexus/logo.png"));

    const QStringList arguments = QApplication::arguments();
    const QStringList opens = wanted(arguments);
    const bool snapshot = qEnvironmentVariableIsSet("NEXUS_SNAPSHOT");

    // One Nexus per person: a second start hands its files or link to the first and leaves.
    const QString channel = QString("nexus-%1").arg(getuid());
    if (!snapshot) {
        QLocalSocket running;
        running.connectToServer(channel);
        if (running.waitForConnected(300)) {
            running.write(opens.join('\n').toUtf8());
            running.waitForBytesWritten(1000);
            running.disconnectFromServer();
            return 0;
        }
    }

    const QString dataDir = nexus::Session::dataDirectory();
    QDir().mkpath(dataDir);
    nexus::L::load(dataDir);
    nexus::applyTheme(app, prefersDark());
    nexus::installDesktopEntry();
    nexus::installShareMenuOnce(dataDir);

    nexus::Session session;
    nexus::MainWindow window(&session);
    // The window can hide into the tray, so closing it does not end Nexus by itself.
    QApplication::setQuitOnLastWindowClosed(false);
    // An autostart entry written by an older Nexus opened the window; write it again with --hidden.
    if (nexus::autostartOn()) {
        nexus::setAutostart(true);
    }
    // Started at sign-in, Nexus stays in the tray until it is opened. The tray of the desktop may
    // come up after Nexus, so the window waits for it instead of opening at once.
    window.start(arguments.contains("--hidden"));
    session.start();

    QLocalServer server;
    if (!snapshot) {
        QLocalServer::removeServer(channel);
        server.listen(channel);
        QObject::connect(&server, &QLocalServer::newConnection, &window, [&server, &window] {
            QLocalSocket* socket = server.nextPendingConnection();
            QObject::connect(socket, &QLocalSocket::disconnected, &window, [socket, &window] {
                const QString text = QString::fromUtf8(socket->readAll());
                socket->deleteLater();
                window.open(text.split('\n', Qt::SkipEmptyParts));
            });
        });
    }
    if (!opens.isEmpty()) {
        // The devices are found a moment after the start.
        QTimer::singleShot(1200, &window, [&window, opens] { window.open(opens); });
    }

    // A picture of the window for checks over ssh: NEXUS_SNAPSHOT=/path/to.png, with
    // NEXUS_SNAPSHOT_PAGE=<index> for a page or NEXUS_SNAPSHOT_SETTINGS=1 for Settings.
    if (snapshot) {
        const QString file = qEnvironmentVariable("NEXUS_SNAPSHOT");
        if (qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_PAGE")) {
            QTimer::singleShot(1500, &window, [&window] { window.showPage(qEnvironmentVariableIntValue("NEXUS_SNAPSHOT_PAGE")); });
        }
        if (qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_SETTINGS")) {
            QTimer::singleShot(1500, &window, [&window] { window.showSettings(); });
        }
        QTimer::singleShot(qEnvironmentVariableIntValue("NEXUS_SNAPSHOT_MS") > 0 ? qEnvironmentVariableIntValue("NEXUS_SNAPSHOT_MS") : 3000, &window, [&window, file] {
            window.grab().save(file);
            QApplication::quit();
        });
    }
    return app.exec();
}
