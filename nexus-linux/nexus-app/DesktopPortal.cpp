#include "DesktopPortal.hpp"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusVariant>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusReply>
#include <QFile>

#include <cstdio>
#include <unistd.h>

namespace nexus {
namespace {

constexpr const char* kService = "org.freedesktop.portal.Desktop";
constexpr const char* kPath = "/org/freedesktop/portal/desktop";
constexpr const char* kRemote = "org.freedesktop.portal.RemoteDesktop";
constexpr const char* kCast = "org.freedesktop.portal.ScreenCast";

// All DesktopPortal instances use the same session bus from the GUI thread.
unsigned nextPortalToken = 0;

QDBusConnection bus() {
    return QDBusConnection::sessionBus();
}

QString senderPath() {
    QString name = bus().baseService().mid(1);
    name.replace('.', '_');
    return name;
}

QDBusMessage portalCall(const QString& interface, const QString& method) {
    return QDBusMessage::createMethodCall(kService, kPath, interface, method);
}

}

DesktopPortal::DesktopPortal(const QString& tokenFile, QObject* parent) : QObject(parent), tokenFile_(tokenFile) {}

QString DesktopPortal::token() const {
    QFile file(tokenFile_);
    return file.open(QIODevice::ReadOnly) ? QString::fromUtf8(file.readAll()).trimmed() : QString();
}

void DesktopPortal::saveToken(const QString& value) {
    QFile file(tokenFile_);
    if (!value.isEmpty() && file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(value.toUtf8());
    }
}

void DesktopPortal::request(const QString& interface, const QString& method, const QList<QVariant>& arguments, std::function<void(uint, QVariantMap)> next) {
    const QString handle = QString("nexus%1").arg(++nextPortalToken);
    QList<QVariant> args = arguments;
    // The options map is always the last argument; it carries the token that names the request object.
    QVariantMap options = args.takeLast().toMap();
    options.insert("handle_token", handle);
    args.append(options);
    waiting_ = QString("/org/freedesktop/portal/desktop/request/%1/%2").arg(senderPath(), handle);
    next_ = std::move(next);
    bus().connect(kService, waiting_, "org.freedesktop.portal.Request", "Response", this, SLOT(response(QDBusMessage)));
    QDBusMessage message = portalCall(interface, method);
    message.setArguments(args);
    // Asynchronous: Start waits for the person in GNOME's dialog, and a blocking call
    // could miss the answer.
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(message, 5 * 60 * 1000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, method, requestPath = waiting_](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (waiting_ != requestPath || !next_) return;
        const QDBusMessage reply = self->reply();
        if (reply.type() == QDBusMessage::ErrorMessage) {
            std::fprintf(stderr, "Portal: %s failed: %s\n", qPrintable(method), qPrintable(reply.errorMessage()));
            bus().disconnect(kService, waiting_, "org.freedesktop.portal.Request", "Response", this, SLOT(response(QDBusMessage)));
            waiting_.clear();
            next_ = nullptr;
            fail(reply.errorMessage());
            return;
        }
        const QString path = reply.arguments().isEmpty() ? QString() : reply.arguments().first().value<QDBusObjectPath>().path();
        if (!path.isEmpty() && path != waiting_) {
            bus().disconnect(kService, waiting_, "org.freedesktop.portal.Request", "Response", this, SLOT(response(QDBusMessage)));
            waiting_ = path;
            bus().connect(kService, waiting_, "org.freedesktop.portal.Request", "Response", this, SLOT(response(QDBusMessage)));
        }
    });
}

void DesktopPortal::response(const QDBusMessage& message) {
    if (message.path() != waiting_) return;
    bus().disconnect(kService, waiting_, "org.freedesktop.portal.Request", "Response", this, SLOT(response(QDBusMessage)));
    waiting_.clear();
    const uint code = message.arguments().isEmpty() ? 2u : message.arguments().at(0).toUInt();
    QVariantMap results;
    if (message.arguments().size() > 1) {
        results = qdbus_cast<QVariantMap>(message.arguments().at(1).value<QDBusArgument>());
    }
    auto next = std::move(next_);
    next_ = nullptr;
    if (next) {
        next(code, results);
    }
}

void DesktopPortal::fail(const QString& error) {
    starting_ = false;
    stop();
    node_ = 0;
    auto waiting = std::move(done_);
    done_.clear();
    for (auto& done : waiting) {
        done(false, error);
    }
}

bool DesktopPortal::mutterAvailable() const {
    if (qEnvironmentVariableIsSet("NEXUS_USE_PORTAL")) {
        return false;
    }
    const QDBusReply<bool> reply = bus().interface()->isServiceRegistered("org.gnome.Mutter.RemoteDesktop");
    return reply.isValid() && reply.value();
}

void DesktopPortal::finishStart() {
    starting_ = false;
    auto waiting = std::move(done_);
    done_.clear();
    for (auto& done : waiting) {
        done(true, {});
    }
}

bool DesktopPortal::virtualAvailable() const {
    const bool wayland = qEnvironmentVariable("XDG_SESSION_TYPE") == "wayland" || !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
    return wayland && mutterAvailable();
}

void DesktopPortal::startVirtual(std::function<void(bool, QString)> done) {
    if (running()) {
        stop();
    }
    done_.push_back(std::move(done));
    if (starting_) {
        return;
    }
    if (!virtualAvailable()) {
        fail("A virtual display needs GNOME on Wayland.");
        return;
    }
    starting_ = true;
    withScreen_ = true;
    startMutter(true, {}, true);
}

void DesktopPortal::startMutter(bool withScreen, const QString& connector, bool virtualMonitor) {
    mutter_ = true;
    const QDBusMessage created = bus().call(QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", "/org/gnome/Mutter/RemoteDesktop", "org.gnome.Mutter.RemoteDesktop", "CreateSession"));
    if (created.type() == QDBusMessage::ErrorMessage || created.arguments().isEmpty()) {
        fail("GNOME did not start a remote desktop session.");
        return;
    }
    session_ = created.arguments().first().value<QDBusObjectPath>().path();
    bus().connect("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "Closed", this, SLOT(mutterClosed(QDBusMessage)));
    QDBusMessage get = QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.freedesktop.DBus.Properties", "Get");
    get << QString("org.gnome.Mutter.RemoteDesktop.Session") << QString("SessionId");
    const QDBusMessage idReply = bus().call(get);
    const QString id = idReply.arguments().isEmpty() ? QString() : idReply.arguments().first().value<QDBusVariant>().variant().toString();
    if (withScreen) {
        QVariantMap properties;
        properties.insert("remote-desktop-session-id", id);
        QDBusMessage cast = QDBusMessage::createMethodCall("org.gnome.Mutter.ScreenCast", "/org/gnome/Mutter/ScreenCast", "org.gnome.Mutter.ScreenCast", "CreateSession");
        cast << properties;
        const QDBusMessage castReply = bus().call(cast);
        if (castReply.type() == QDBusMessage::ErrorMessage || castReply.arguments().isEmpty()) {
            fail("GNOME did not start a screen cast.");
            return;
        }
        castSession_ = castReply.arguments().first().value<QDBusObjectPath>().path();
        QVariantMap options;
        // The pointer comes as metadata of the stream, not drawn into the picture: it then moves for the viewer
        // while nothing else on the screen changes, and the host knows where it is (see DesktopHost::pointTo).
        options.insert("cursor-mode", 2u);
        QDBusMessage record = QDBusMessage::createMethodCall("org.gnome.Mutter.ScreenCast", castSession_, "org.gnome.Mutter.ScreenCast.Session", virtualMonitor ? "RecordVirtual" : "RecordMonitor");
        if (virtualMonitor) {
            // A platform monitor is laid out next to the real ones, so windows can be moved onto it.
            options.insert("is-platform", true);
            record << options;
        } else {
            record << connector << options;
        }
        const QDBusMessage recordReply = bus().call(record);
        if (recordReply.type() == QDBusMessage::ErrorMessage || recordReply.arguments().isEmpty()) {
            std::fprintf(stderr, "Mutter: RecordMonitor %s failed: %s\n", qPrintable(connector), qPrintable(recordReply.errorMessage()));
            fail("That monitor could not be shared.");
            return;
        }
        stream_ = recordReply.arguments().first().value<QDBusObjectPath>().path();
        bus().connect("org.gnome.Mutter.ScreenCast", stream_, "org.gnome.Mutter.ScreenCast.Stream", "PipeWireStreamAdded", this, SLOT(mutterStreamAdded(QDBusMessage)));
    }
    const QDBusMessage started = bus().call(QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "Start"));
    if (started.type() == QDBusMessage::ErrorMessage) {
        fail("GNOME did not start sharing: " + started.errorMessage());
        return;
    }
    if (!withScreen) {
        finishStart();
    }
}

void DesktopPortal::mutterStreamAdded(const QDBusMessage& message) {
    node_ = message.arguments().isEmpty() ? 0 : message.arguments().first().toUInt();
    QDBusMessage get = QDBusMessage::createMethodCall("org.gnome.Mutter.ScreenCast", stream_, "org.freedesktop.DBus.Properties", "Get");
    get << QString("org.gnome.Mutter.ScreenCast.Stream") << QString("Parameters");
    const QDBusMessage reply = bus().call(get);
    if (!reply.arguments().isEmpty()) {
        const QVariantMap parameters = qdbus_cast<QVariantMap>(reply.arguments().first().value<QDBusVariant>().variant().value<QDBusArgument>());
        const auto pair = [&](const char* name) {
            int a = 0, b = 0;
            if (parameters.contains(name)) {
                const QDBusArgument value = parameters.value(name).value<QDBusArgument>();
                value.beginStructure();
                value >> a >> b;
                value.endStructure();
            }
            return std::make_pair(a, b);
        };
        const auto position = pair("position");
        const auto size = pair("size");
        rect_ = QRect(position.first, position.second, size.first, size.second);
    }
    finishStart();
}

void DesktopPortal::mutterClosed(const QDBusMessage&) {
    session_.clear();
    node_ = 0;
    emit closed();
}

void DesktopPortal::start(bool withScreen, std::function<void(bool, QString)> done, const QString& connector) {
    if (!starting_ && running() && (!withScreen || hasScreen())) {
        done(true, {});
        return;
    }
    done_.push_back(std::move(done));
    if (starting_) {
        return;
    }
    if (running()) {
        stop();
    }
    starting_ = true;
    withScreen_ = withScreen;
    if (mutterAvailable()) {
        startMutter(withScreen, connector);
        return;
    }
    mutter_ = false;
    QVariantMap options;
    options.insert("session_handle_token", QString("nexus_session%1").arg(nextPortalToken + 1));
    request(kRemote, "CreateSession", {options}, [this](uint code, const QVariantMap& results) {
        if (code != 0) {
            fail("The screen sharing request was declined.");
            return;
        }
        {
            // The handle is a string on RemoteDesktop and an object path on InputCapture.
            const QVariant handle = results.value("session_handle");
            session_ = handle.canConvert<QDBusObjectPath>() && !handle.value<QDBusObjectPath>().path().isEmpty() ? handle.value<QDBusObjectPath>().path() : handle.toString();
        }
        bus().connect(kService, session_, "org.freedesktop.portal.Session", "Closed", this, SLOT(sessionClosed(QDBusMessage)));
        QVariantMap devices;
        devices.insert("types", 3u);
        devices.insert("persist_mode", 2u);
        const QString saved = token();
        if (!saved.isEmpty()) {
            devices.insert("restore_token", saved);
        }
        request(kRemote, "SelectDevices", {QVariant::fromValue(QDBusObjectPath(session_)), devices}, [this](uint code, const QVariantMap&) {
            if (code != 0) {
                fail("Input control was declined.");
                return;
            }
            const auto startSession = [this] {
                request(kRemote, "Start", {QVariant::fromValue(QDBusObjectPath(session_)), QString(), QVariantMap()}, [this](uint code, const QVariantMap& results) {
                    if (code != 0) {
                        fail("Screen sharing was not allowed.");
                        return;
                    }
                    if (!withScreen_ && (results.value("devices").toUInt() & 3u) != 3u) {
                        fail("Input control was declined.");
                        return;
                    }
                    saveToken(results.value("restore_token").toString());
                    node_ = 0;
                    if (results.contains("streams")) {
                        const QDBusArgument streams = results.value("streams").value<QDBusArgument>();
                        streams.beginArray();
                        while (!streams.atEnd()) {
                            quint32 node = 0;
                            QVariantMap properties;
                            streams.beginStructure();
                            streams >> node >> properties;
                            streams.endStructure();
                            if (node_ == 0) {
                                node_ = node;
                                QPoint position;
                                QSize size;
                                if (properties.contains("position")) {
                                    const QDBusArgument value = properties.value("position").value<QDBusArgument>();
                                    int x = 0, y = 0;
                                    value.beginStructure();
                                    value >> x >> y;
                                    value.endStructure();
                                    position = {x, y};
                                }
                                if (properties.contains("size")) {
                                    const QDBusArgument value = properties.value("size").value<QDBusArgument>();
                                    int w = 0, h = 0;
                                    value.beginStructure();
                                    value >> w >> h;
                                    value.endStructure();
                                    size = {w, h};
                                }
                                rect_ = QRect(position, size);
                            }
                        }
                        streams.endArray();
                    }
                    starting_ = false;
                    auto waiting = std::move(done_);
                    done_.clear();
                    for (auto& done : waiting) {
                        done(true, {});
                    }
                });
            };
            if (!withScreen_) {
                startSession();
                return;
            }
            QVariantMap sources;
            sources.insert("types", 1u);
            sources.insert("multiple", false);
            sources.insert("cursor_mode", 2u);
            request(kCast, "SelectSources", {QVariant::fromValue(QDBusObjectPath(session_)), sources}, [this, startSession](uint code, const QVariantMap&) {
                if (code != 0) {
                    fail("No monitor was chosen.");
                    return;
                }
                startSession();
            });
        });
    });
}

void DesktopPortal::sessionClosed(const QDBusMessage&) {
    session_.clear();
    node_ = 0;
    if (starting_) {
        if (next_) {
            bus().disconnect(kService, waiting_, "org.freedesktop.portal.Request", "Response", this, SLOT(response(QDBusMessage)));
            waiting_.clear();
            next_ = nullptr;
        }
        fail("Input control was declined.");
    }
    emit closed();
}

void DesktopPortal::stop() {
    if (session_.isEmpty()) {
        return;
    }
    if (mutter_) {
        bus().disconnect("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "Closed", this, SLOT(mutterClosed(QDBusMessage)));
        if (!stream_.isEmpty()) {
            bus().disconnect("org.gnome.Mutter.ScreenCast", stream_, "org.gnome.Mutter.ScreenCast.Stream", "PipeWireStreamAdded", this, SLOT(mutterStreamAdded(QDBusMessage)));
        }
        bus().call(QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "Stop"), QDBus::NoBlock);
        session_.clear();
        castSession_.clear();
        stream_.clear();
        node_ = 0;
        return;
    }
    bus().disconnect(kService, session_, "org.freedesktop.portal.Session", "Closed", this, SLOT(sessionClosed(QDBusMessage)));
    bus().call(QDBusMessage::createMethodCall(kService, session_, "org.freedesktop.portal.Session", "Close"), QDBus::NoBlock);
    session_.clear();
    node_ = 0;
}

int DesktopPortal::pipeWireFd() {
    if (session_.isEmpty()) {
        return -1;
    }
    if (mutter_) {
        // Mutter's stream is on the user's own PipeWire daemon.
        return 0;
    }
    QDBusMessage message = portalCall(kCast, "OpenPipeWireRemote");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << QVariantMap();
    const QDBusReply<QDBusUnixFileDescriptor> reply = bus().call(message);
    if (!reply.isValid()) {
        return -1;
    }
    return dup(reply.value().fileDescriptor());
}

void DesktopPortal::moveTo(double x, double y) {
    if (mutter_ && !session_.isEmpty() && !stream_.isEmpty()) {
        QDBusMessage message = QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "NotifyPointerMotionAbsolute");
        message << stream_ << x << y;
        bus().call(message, QDBus::NoBlock);
        return;
    }
    if (session_.isEmpty() || node_ == 0) return;
    QDBusMessage message = portalCall(kRemote, "NotifyPointerMotionAbsolute");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << QVariantMap() << node_ << x << y;
    bus().call(message, QDBus::NoBlock);
}

void DesktopPortal::moveBy(double dx, double dy) {
    if (mutter_ && !session_.isEmpty()) {
        QDBusMessage message = QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "NotifyPointerMotionRelative");
        message << dx << dy;
        bus().call(message, QDBus::NoBlock);
        return;
    }
    if (session_.isEmpty()) return;
    QDBusMessage message = portalCall(kRemote, "NotifyPointerMotion");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << QVariantMap() << dx << dy;
    bus().call(message, QDBus::NoBlock);
}

void DesktopPortal::button(int evdevButton, bool down) {
    if (mutter_ && !session_.isEmpty()) {
        QDBusMessage message = QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "NotifyPointerButton");
        message << evdevButton << down;
        bus().call(message, QDBus::NoBlock);
        return;
    }
    if (session_.isEmpty()) return;
    QDBusMessage message = portalCall(kRemote, "NotifyPointerButton");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << QVariantMap() << evdevButton << (down ? 1u : 0u);
    bus().call(message, QDBus::NoBlock);
}

void DesktopPortal::scroll(double dx, double dy) {
    if (mutter_ && !session_.isEmpty()) {
        QDBusMessage message = QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "NotifyPointerAxis");
        message << dx << dy << 0u;
        bus().call(message, QDBus::NoBlock);
        return;
    }
    if (session_.isEmpty()) return;
    QVariantMap options;
    options.insert("finish", false);
    QDBusMessage message = portalCall(kRemote, "NotifyPointerAxis");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << options << dx << dy;
    bus().call(message, QDBus::NoBlock);
}

void DesktopPortal::scrollSteps(int vertical) {
    if (mutter_ && !session_.isEmpty() && vertical != 0) {
        QDBusMessage message = QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "NotifyPointerAxisDiscrete");
        message << 0u << vertical;
        bus().call(message, QDBus::NoBlock);
        return;
    }
    if (session_.isEmpty() || vertical == 0) return;
    QDBusMessage message = portalCall(kRemote, "NotifyPointerAxisDiscrete");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << QVariantMap() << 0u << vertical;
    bus().call(message, QDBus::NoBlock);
}

void DesktopPortal::key(int evdevKey, bool down) {
    if (mutter_ && !session_.isEmpty()) {
        QDBusMessage message = QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "NotifyKeyboardKeycode");
        message << static_cast<uint>(evdevKey) << down;
        bus().call(message, QDBus::NoBlock);
        return;
    }
    if (session_.isEmpty()) return;
    QDBusMessage message = portalCall(kRemote, "NotifyKeyboardKeycode");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << QVariantMap() << evdevKey << (down ? 1u : 0u);
    bus().call(message, QDBus::NoBlock);
}

void DesktopPortal::keysym(quint32 keysym, bool down) {
    if (mutter_ && !session_.isEmpty()) {
        QDBusMessage message = QDBusMessage::createMethodCall("org.gnome.Mutter.RemoteDesktop", session_, "org.gnome.Mutter.RemoteDesktop.Session", "NotifyKeyboardKeysym");
        message << keysym << down;
        bus().call(message, QDBus::NoBlock);
        return;
    }
    if (session_.isEmpty()) return;
    QDBusMessage message = portalCall(kRemote, "NotifyKeyboardKeysym");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << QVariantMap() << static_cast<int>(keysym) << (down ? 1u : 0u);
    bus().call(message, QDBus::NoBlock);
}

}
