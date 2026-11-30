#include "InputCapture.hpp"
#include "PrimaryScreen.hpp"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusUnixFileDescriptor>
#include <QGuiApplication>
#include <QScreen>
#include <QSocketNotifier>

#include <libei.h>

#include <cstdio>
#include <unistd.h>

namespace nexus {
namespace {

constexpr const char* kService = "org.freedesktop.portal.Desktop";
constexpr const char* kPath = "/org/freedesktop/portal/desktop";
constexpr const char* kCapture = "org.freedesktop.portal.InputCapture";

QDBusConnection bus() {
    return QDBusConnection::sessionBus();
}

QString senderPath() {
    QString name = bus().baseService().mid(1);
    name.replace('.', '_');
    return name;
}

struct Quad {
    int x1 = 0, y1 = 0, x2 = 0, y2 = 0;
};

QDBusArgument& operator<<(QDBusArgument& argument, const Quad& quad) {
    argument.beginStructure();
    argument << quad.x1 << quad.y1 << quad.x2 << quad.y2;
    argument.endStructure();
    return argument;
}

const QDBusArgument& operator>>(const QDBusArgument& argument, Quad& quad) {
    argument.beginStructure();
    argument >> quad.x1 >> quad.y1 >> quad.x2 >> quad.y2;
    argument.endStructure();
    return argument;
}

struct Point {
    double x = 0, y = 0;
};

QDBusArgument& operator<<(QDBusArgument& argument, const Point& point) {
    argument.beginStructure();
    argument << point.x << point.y;
    argument.endStructure();
    return argument;
}

const QDBusArgument& operator>>(const QDBusArgument& argument, Point& point) {
    argument.beginStructure();
    argument >> point.x >> point.y;
    argument.endStructure();
    return argument;
}

}
}

Q_DECLARE_METATYPE(nexus::Quad)
Q_DECLARE_METATYPE(nexus::Point)

namespace nexus {

InputCapture::InputCapture(QObject* parent) : QObject(parent) {
    qDBusRegisterMetaType<Quad>();
    qDBusRegisterMetaType<Point>();
    qDBusRegisterMetaType<QList<QVariantMap>>();
}

InputCapture::~InputCapture() {
    stop();
}

void InputCapture::request(const QString& method, const QList<QVariant>& arguments, std::function<void(uint, QVariantMap)> next) {
    const QString handle = QString("nexusic%1").arg(++counter_);
    QList<QVariant> args = arguments;
    // The options map is the second argument for every InputCapture call.
    QVariantMap options = args.at(1).toMap();
    options.insert("handle_token", handle);
    args[1] = options;
    waiting_ = QString("/org/freedesktop/portal/desktop/request/%1/%2").arg(senderPath(), handle);
    next_ = std::move(next);
    bus().connect(kService, waiting_, "org.freedesktop.portal.Request", "Response", this, SLOT(response(QDBusMessage)));
    QDBusMessage message = QDBusMessage::createMethodCall(kService, kPath, kCapture, method);
    message.setArguments(args);
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(message, 5 * 60 * 1000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, method](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (self->reply().type() == QDBusMessage::ErrorMessage) {
            std::fprintf(stderr, "InputCapture: %s failed: %s\n", qPrintable(method), qPrintable(self->reply().errorMessage()));
            next_ = nullptr;
            fail(self->reply().errorMessage());
        }
    });
}

void InputCapture::response(const QDBusMessage& message) {
    bus().disconnect(kService, waiting_, "org.freedesktop.portal.Request", "Response", this, SLOT(response(QDBusMessage)));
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

void InputCapture::fail(const QString& error) {
    stop();
    if (done_) {
        auto done = std::move(done_);
        done_ = nullptr;
        done(false, error);
    }
}

void InputCapture::start(std::function<void(bool, QString)> done) {
    if (running()) {
        done(true, {});
        return;
    }
    done_ = std::move(done);
    QVariantMap options;
    options.insert("session_handle_token", QString("nexusic_session%1").arg(counter_ + 1));
    options.insert("capabilities", 3u);
    request("CreateSession", {QString(), options}, [this](uint code, const QVariantMap& results) {
        if (code != 0) {
            fail("Input capture was not allowed.");
            return;
        }
        {
            // The handle is a string on RemoteDesktop and an object path on InputCapture.
            const QVariant handle = results.value("session_handle");
            session_ = handle.canConvert<QDBusObjectPath>() && !handle.value<QDBusObjectPath>().path().isEmpty() ? handle.value<QDBusObjectPath>().path() : handle.toString();
        }
        bus().connect(kService, kPath, kCapture, "Activated", this, SLOT(activated(QDBusMessage)));
        bus().connect(kService, kPath, kCapture, "Deactivated", this, SLOT(deactivated(QDBusMessage)));
        zones();
    });
}

void InputCapture::zones() {
    request("GetZones", {QVariant::fromValue(QDBusObjectPath(session_)), QVariantMap()}, [this](uint code, const QVariantMap& results) {
        if (code != 0) {
            fail("The screen layout could not be read.");
            return;
        }
        std::vector<QRect> zones;
        const QDBusArgument list = results.value("zones").value<QDBusArgument>();
        list.beginArray();
        while (!list.atEnd()) {
            uint width = 0, height = 0;
            int x = 0, y = 0;
            list.beginStructure();
            list >> width >> height >> x >> y;
            list.endStructure();
            zones.emplace_back(x, y, static_cast<int>(width), static_cast<int>(height));
        }
        list.endArray();
        barriers(zones, results.value("zone_set").toUInt());
    });
}

void InputCapture::setEdges(bool left, bool right) {
    if (left == edgeLeft_ && right == edgeRight_) {
        return;
    }
    edgeLeft_ = left;
    edgeRight_ = right;
    if (barriersSet_ && !session_.isEmpty()) {
        barriers(zones_, zoneSet_);
    }
}

void InputCapture::barriers(const std::vector<QRect>& zones, uint zoneSet) {
    zones_ = zones;
    zoneSet_ = zoneSet;
    // Only the primary monitor leads to the other computer: its outer left and right edges.
    QRect all;
    for (const auto& zone : zones) {
        all = all.united(zone);
    }
    QScreen* primary = nexus::primaryScreen();
    desktop_ = zones.empty() ? QRect() : zones.front();
    for (const auto& zone : zones) {
        if (primary != nullptr && zone == primary->geometry()) {
            desktop_ = zone;
        }
    }
    const auto blocked = [&](int x) {
        // Another monitor right against this edge: the pointer must reach it, so no barrier there.
        for (const auto& zone : zones) {
            if (zone == desktop_) continue;
            const bool touches = zone.left() == x || zone.right() + 1 == x;
            const bool overlaps = zone.top() <= desktop_.bottom() && zone.bottom() >= desktop_.top();
            if (touches && overlaps) return true;
        }
        return false;
    };
    QList<QVariantMap> list;
    const auto barrier = [](uint id, int x1, int y1, int x2, int y2) {
        QVariantMap map;
        map.insert("barrier_id", id);
        map.insert("position", QVariant::fromValue(Quad{x1, y1, x2, y2}));
        return map;
    };
    leftBarrier_ = 0;
    rightBarrier_ = 0;
    // Arrangement › On the left or On the right: the other edge stays a plain edge.
    if (!desktop_.isEmpty() && edgeLeft_ && !blocked(desktop_.left())) {
        leftBarrier_ = 1;
        list.append(barrier(1, desktop_.left(), desktop_.top(), desktop_.left(), desktop_.bottom()));
    }
    if (!desktop_.isEmpty() && edgeRight_ && !blocked(desktop_.right() + 1)) {
        rightBarrier_ = 2;
        list.append(barrier(2, desktop_.right() + 1, desktop_.top(), desktop_.right() + 1, desktop_.bottom()));
    }
    request("SetPointerBarriers", {QVariant::fromValue(QDBusObjectPath(session_)), QVariantMap(), QVariant::fromValue(list), zoneSet}, [this](uint code, const QVariantMap&) {
        if (code != 0) {
            fail("The screen edges could not be set.");
            return;
        }
        // Set again after Arrangement changed: the input connection is there already.
        if (barriersSet_) {
            return;
        }
        barriersSet_ = true;
        connectEis();
    });
}

void InputCapture::connectEis() {
    QDBusMessage message = QDBusMessage::createMethodCall(kService, kPath, kCapture, "ConnectToEIS");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << QVariantMap();
    const QDBusMessage reply = bus().call(message);
    if (reply.type() == QDBusMessage::ErrorMessage || reply.arguments().isEmpty()) {
        fail("Input capture could not connect.");
        return;
    }
    const int fd = dup(reply.arguments().first().value<QDBusUnixFileDescriptor>().fileDescriptor());
    ei_ = ei_new_receiver(nullptr);
    ei_configure_name(ei_, "Nexus");
    if (ei_setup_backend_fd(ei_, fd) != 0) {
        fail("Input capture could not connect.");
        return;
    }
    notifier_ = new QSocketNotifier(ei_get_fd(ei_), QSocketNotifier::Read, this);
    connect(notifier_, &QSocketNotifier::activated, this, &InputCapture::dispatch);
    QDBusMessage enable = QDBusMessage::createMethodCall(kService, kPath, kCapture, "Enable");
    enable << QVariant::fromValue(QDBusObjectPath(session_)) << QVariantMap();
    bus().call(enable, QDBus::NoBlock);
    if (done_) {
        auto done = std::move(done_);
        done_ = nullptr;
        done(true, {});
    }
}

void InputCapture::dispatch() {
    if (ei_ == nullptr) {
        return;
    }
    ei_dispatch(ei_);
    while (ei_event* event = ei_get_event(ei_)) {
        switch (ei_event_get_type(event)) {
        case EI_EVENT_SEAT_ADDED:
            ei_seat_bind_capabilities(ei_event_get_seat(event), EI_DEVICE_CAP_POINTER, EI_DEVICE_CAP_POINTER_ABSOLUTE, EI_DEVICE_CAP_BUTTON, EI_DEVICE_CAP_SCROLL, EI_DEVICE_CAP_KEYBOARD, nullptr);
            break;
        case EI_EVENT_POINTER_MOTION:
            if (onMotion) onMotion(ei_event_pointer_get_dx(event), ei_event_pointer_get_dy(event));
            break;
        case EI_EVENT_BUTTON_BUTTON:
            if (onButton) onButton(static_cast<int>(ei_event_button_get_button(event)), ei_event_button_get_is_press(event));
            break;
        case EI_EVENT_SCROLL_DISCRETE:
            if (onWheel) onWheel(ei_event_scroll_get_discrete_dy(event));
            break;
        case EI_EVENT_SCROLL_DELTA:
            if (onScroll) onScroll(ei_event_scroll_get_dy(event));
            break;
        case EI_EVENT_KEYBOARD_KEY:
            if (onKey) onKey(static_cast<int>(ei_event_keyboard_get_key(event)), ei_event_keyboard_get_key_is_press(event));
            break;
        default:
            break;
        }
        ei_event_unref(event);
    }
}

void InputCapture::activated(const QDBusMessage& message) {
    if (message.arguments().size() < 2 || message.arguments().at(0).value<QDBusObjectPath>().path() != session_) {
        return;
    }
    const QVariantMap options = qdbus_cast<QVariantMap>(message.arguments().at(1).value<QDBusArgument>());
    activation_ = options.value("activation_id").toUInt();
    double x = 0, y = 0;
    if (options.contains("cursor_position")) {
        const QDBusArgument position = options.value("cursor_position").value<QDBusArgument>();
        position.beginStructure();
        position >> x >> y;
        position.endStructure();
    }
    const uint barrier = options.value("barrier_id").toUInt();
    const int side = barrier == leftBarrier_ || (barrier != rightBarrier_ && x <= desktop_.center().x()) ? -1 : 1;
    if (onActivated) onActivated(x, y, side);
}

void InputCapture::deactivated(const QDBusMessage& message) {
    if (message.arguments().isEmpty() || message.arguments().at(0).value<QDBusObjectPath>().path() != session_) {
        return;
    }
    if (onDeactivated) onDeactivated();
}

void InputCapture::release(double x, double y) {
    if (session_.isEmpty()) {
        return;
    }
    QVariantMap options;
    options.insert("activation_id", activation_);
    options.insert("cursor_position", QVariant::fromValue(Point{x, y}));
    QDBusMessage message = QDBusMessage::createMethodCall(kService, kPath, kCapture, "Release");
    message << QVariant::fromValue(QDBusObjectPath(session_)) << options;
    bus().call(message, QDBus::NoBlock);
}

void InputCapture::stop() {
    if (notifier_ != nullptr) {
        notifier_->deleteLater();
        notifier_ = nullptr;
    }
    if (ei_ != nullptr) {
        ei_unref(ei_);
        ei_ = nullptr;
    }
    if (!session_.isEmpty()) {
        bus().disconnect(kService, kPath, kCapture, "Activated", this, SLOT(activated(QDBusMessage)));
        bus().disconnect(kService, kPath, kCapture, "Deactivated", this, SLOT(deactivated(QDBusMessage)));
        bus().call(QDBusMessage::createMethodCall(kService, session_, "org.freedesktop.portal.Session", "Close"), QDBus::NoBlock);
        session_.clear();
    }
    barriersSet_ = false;
}

}
