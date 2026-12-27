#include "CallWindowHost.hpp"
#include "DesktopEntry.hpp"
#include "L.hpp"
#include "Mdns.hpp"
#include "MainWindow.hpp"
#include "Session.hpp"
#include "SystemTheme.hpp"
#include "ui/Ui.hpp"
#include "ui/WindowChrome.hpp"

#include <QApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QIcon>
#include <QLocalServer>
#include <QLocalSocket>
#include <QLockFile>
#include <QProcess>
#include <QSocketNotifier>
#include <QStandardPaths>
#include <QSystemTrayIcon>
#include <QTimer>
#include <QUrl>

#include <csignal>
#include <unistd.h>

#include <algorithm>
#include <cstdio>
#include <cstring>

namespace {

// Gives the files or link of this start to the Nexus that is already running. False when none answers.
bool handOff(const QString& channel, const QStringList& opens) {
    QLocalSocket running;
    running.connectToServer(channel);
    if (!running.waitForConnected(300)) {
        return false;
    }
    running.write(opens.join('\n').toUtf8());
    running.waitForBytesWritten(1000);
    running.disconnectFromServer();
    return true;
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

// SIGTERM (the build closing a running Nexus, a logout) and SIGINT end Nexus as Exit in the tray does, so the tray icon,
// the services on the network, and a muted speaker are put back. The handler only writes a byte; Qt reads it.
int quitPipe[2] = {-1, -1};

void quitSignal(int) {
    const char byte = 1;
    [[maybe_unused]] auto written = ::write(quitPipe[1], &byte, 1);
}

int main(int argc, char* argv[]) {
    for (int index = 1; index < argc; ++index) {
        if (std::strcmp(argv[index], "--call-window-helper") == 0) {
            qputenv("QT_QPA_PLATFORM", "xcb");
            return nexus::runCallWindowHelper(argc, argv);
        }
    }
    // The window is drawn on Wayland when there is one: XWayland 23 with the NVIDIA driver showed old frames of
    // it (another page) on hover. GNOME hides the Wayland clipboard from an app in the background, so the
    // clipboard and the shared pointer's screen edges go through XWayland on a connection of their own (XBridge).
    if (qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM")) {
        qputenv("QT_QPA_PLATFORM", qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY") ? "xcb" : "wayland;xcb");
    }
    // On Wayland Nexus draws its own title bar, in the theme: Qt 6.4 draws only a light one.
    nexus::prepareDecoration();
    QApplication app(argc, argv);
    QApplication::setApplicationName("Nexus");
    QApplication::setApplicationVersion(QStringLiteral(NEXUS_VERSION));
    QApplication::setDesktopFileName("nexus");
    QApplication::setStyle("Fusion");
    QApplication::setWindowIcon(QIcon(":/nexus/logo.png"));

    const QStringList arguments = QApplication::arguments();
    const QStringList opens = wanted(arguments);
    const bool snapshot = qEnvironmentVariableIsSet("NEXUS_SNAPSHOT");

    // One Nexus per person: a second start hands its files or link to the first and leaves. The lock is taken
    // before anything else, so a start while the first one is still coming up (autostart and a click at
    // sign-in) waits for it instead of becoming a copy. A Nexus that crashed leaves a lock of a dead process,
    // which QLockFile takes over. A snapshot run takes no lock: it is not on the network and not on screen.
    const QString channel = QString("nexus-%1").arg(getuid());
    QString runtime = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation);
    if (runtime.isEmpty()) {
        runtime = QDir::tempPath();
    }
    QLockFile lock(QDir(runtime).filePath(channel + ".lock"));
    lock.setStaleLockTime(0);
    if (::pipe(quitPipe) == 0) {
        auto* notifier = new QSocketNotifier(quitPipe[0], QSocketNotifier::Read, &app);
        QObject::connect(notifier, &QSocketNotifier::activated, &app, [] { QApplication::quit(); });
        struct sigaction action {};
        action.sa_handler = quitSignal;
        sigemptyset(&action.sa_mask);
        action.sa_flags = SA_RESTART;
        sigaction(SIGTERM, &action, nullptr);
        sigaction(SIGINT, &action, nullptr);
    }
    QLocalServer server;
    if (!snapshot) {
        // After Restart Nexus the old one is still quitting: wait for it rather than hand over to it.
        const bool restarted = arguments.contains("--restarted");
        QElapsedTimer waited;
        waited.start();
        while (!lock.tryLock(200)) {
            if (!restarted && handOff(channel, opens)) {
                return 0;
            }
            if (waited.elapsed() > 15000) {
                // The other Nexus holds the lock but does not answer. A second one would be a copy.
                fprintf(stderr, "Nexus is already running and does not answer.\n");
                return 1;
            }
        }
        QLocalServer::removeServer(channel);
        server.listen(channel);
    }

    const QString dataDir = nexus::Session::dataDirectory();
    QDir().mkpath(dataDir);
    nexus::L::load(dataDir);
    // Light or dark as GNOME says, and again whenever it changes.
    new nexus::SystemTheme(app);
    nexus::installDesktopEntry();
    nexus::installShareMenuOnce(dataDir);

    nexus::Mdns::setSilent(snapshot);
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
    if (snapshot) {
        // A picture only: nothing shows on the screen or in the tray.
        window.setAttribute(Qt::WA_DontShowOnScreen);
    }
    // The launch animation plays for a launch by hand: not at sign-in (--hidden), not for a launch that only shares
    // files, not after Restart Nexus.
    window.start(arguments.contains("--hidden"), !snapshot, !opens.isEmpty() || arguments.contains("--restarted"));
    if (snapshot && qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_SPLASH")) {
        // NEXUS_SNAPSHOT_SPLASH=0.6: the launch animation as it is 0.6 s in.
        window.showSplash(qEnvironmentVariable("NEXUS_SNAPSHOT_SPLASH").toDouble());
    }
    // A snapshot run reads the confirmed devices but does not go on the network: a second Nexus with the
    // same device key would show up on the other devices as a copy of this one.
    session.start(!snapshot);

    if (!snapshot) {
        // Starts that came while this one was coming up wait in the server's queue.
        const auto take = [&server, &window] {
            while (QLocalSocket* socket = server.nextPendingConnection()) {
                const auto finish = [socket, &window] {
                    const QString text = QString::fromUtf8(socket->readAll());
                    socket->deleteLater();
                    window.open(text.split('\n', Qt::SkipEmptyParts));
                };
                if (socket->state() == QLocalSocket::UnconnectedState) {
                    finish();
                } else {
                    QObject::connect(socket, &QLocalSocket::disconnected, &window, finish);
                }
            }
        };
        QObject::connect(&server, &QLocalServer::newConnection, &window, take);
        take();
    }
    if (!opens.isEmpty()) {
        // The devices are found a moment after the start.
        QTimer::singleShot(1200, &window, [&window, opens] { window.open(opens); });
    }

    // A picture of the window for checks over ssh: NEXUS_SNAPSHOT=/path/to.png, with NEXUS_SNAPSHOT_PAGE=<path>
    // for a section and its tab (share/files, phone/data/contacts, screen) or NEXUS_SNAPSHOT_SETTINGS=1 for
    // Settings, and NEXUS_SNAPSHOT_WIDTH (and _HEIGHT) for the size of the window, 0 for its smallest.
    if (snapshot) {
        const QString file = qEnvironmentVariable("NEXUS_SNAPSHOT");
        if (qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_WIDTH") || qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_HEIGHT")) {
            const int width = qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_WIDTH") ? qEnvironmentVariableIntValue("NEXUS_SNAPSHOT_WIDTH") : window.width();
            const int height = qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_HEIGHT") ? qEnvironmentVariableIntValue("NEXUS_SNAPSHOT_HEIGHT") : window.height();
            window.resize(std::max(width, window.minimumWidth()), std::max(height, window.minimumHeight()));
        }
        if (qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_PAGE")) {
            QTimer::singleShot(1500, &window, [&window] { window.showPath(qEnvironmentVariable("NEXUS_SNAPSHOT_PAGE")); });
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
