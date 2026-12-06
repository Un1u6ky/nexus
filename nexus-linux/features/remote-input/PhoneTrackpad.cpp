#include "PhoneTrackpad.hpp"

#include "DesktopPortal.hpp"
#include "FeatureWire.hpp"
#include "L.hpp"
#include "Session.hpp"

#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusReply>
#include <QDBusServiceWatcher>

#include <linux/input-event-codes.h>
#include <xkbcommon/xkbcommon.h>

#include <utility>

namespace nexus {
namespace {

constexpr auto kFeature = "remote-input";
constexpr auto kGnomeSaver = "org.gnome.ScreenSaver";
constexpr auto kDesktopSaver = "org.freedesktop.ScreenSaver";

int keycode(TrackpadKey key) {
    switch (key) {
    case TrackpadKey::Meta: return KEY_LEFTMETA;
    case TrackpadKey::PageUp: return KEY_PAGEUP;
    case TrackpadKey::PageDown: return KEY_PAGEDOWN;
    case TrackpadKey::Left: return KEY_LEFT;
    case TrackpadKey::Right: return KEY_RIGHT;
    case TrackpadKey::Control: return KEY_LEFTCTRL;
    case TrackpadKey::Enter: return KEY_ENTER;
    case TrackpadKey::Backspace: return KEY_BACKSPACE;
    }
    return KEY_RESERVED;
}

int buttonCode(const QString& name) {
    if (name == "left") return BTN_LEFT;
    if (name == "right") return BTN_RIGHT;
    if (name == "middle") return BTN_MIDDLE;
    return 0;
}

}

PhoneTrackpad::PhoneTrackpad(Session* session, std::function<bool()> allowed, QObject* parent)
    : QObject(parent), session_(session), allowed_(std::move(allowed)),
      portal_(new DesktopPortal(session->dataDir() + "/trackpad-portal-token.txt", this)),
      gesture_([this](TrackpadKey key, bool down) { portal_->key(keycode(key), down); }) {
    motionTimer_.setTimerType(Qt::PreciseTimer);
    motionTimer_.setInterval(4);
    connect(&motionTimer_, &QTimer::timeout, this, &PhoneTrackpad::stepMotion);
    heldTimeout_.setSingleShot(true);
    heldTimeout_.setInterval(2000);
    connect(&heldTimeout_, &QTimer::timeout, this, &PhoneTrackpad::releaseInput);
    idleTimeout_.setSingleShot(true);
    idleTimeout_.setInterval(60000);
    connect(&idleTimeout_, &QTimer::timeout, this, [this] {
        // Keep the mobile panel ready. Mutter can reopen its session on the next event.
        releaseInput();
        portal_->stop();
    });

    auto bus = QDBusConnection::sessionBus();
    bus.connect(kGnomeSaver, "/org/gnome/ScreenSaver", kGnomeSaver, "ActiveChanged",
                this, SLOT(screenLockChanged(bool)));
    bus.connect(kDesktopSaver, "/ScreenSaver", kDesktopSaver, "ActiveChanged",
                this, SLOT(screenLockChanged(bool)));
    auto* watcher = new QDBusServiceWatcher(this);
    watcher->setConnection(bus);
    watcher->setWatchedServices({kGnomeSaver, kDesktopSaver});
    watcher->setWatchMode(QDBusServiceWatcher::WatchForUnregistration);
    connect(watcher, &QDBusServiceWatcher::serviceUnregistered, this, [this] { screenLockChanged(true); });

    connect(portal_, &DesktopPortal::closed, this, &PhoneTrackpad::stop);
    connect(session_, &Session::featureArrived, this, &PhoneTrackpad::receive);
    connect(session_, &Session::changed, this, &PhoneTrackpad::refreshAccess);
    connect(session_, &Session::deviceDisconnected, this, [this](const QString& peer) {
        waiting_.remove(peer);
        ready_.remove(peer);
        if (motionPeer_ == peer) finishMotion(false);
        if (owner_ == peer) releaseInput();
        if (ready_.isEmpty() && waiting_.isEmpty() && !starting_) portal_->stop();
    });
}

PhoneTrackpad::~PhoneTrackpad() {
    releaseInput();
    portal_->stop();
}

bool PhoneTrackpad::allowed(const QString& peer) const {
    const auto* record = session_->trustedRecord(peer);
    return allowed_() && record && record->trust == 1
        && (record->platform == "ios" || record->platform == "android")
        && session_->allows(DevicePermissions::Kind::Remote, peer);
}

void PhoneTrackpad::refreshAccess() {
    for (const auto& peer : (waiting_ | ready_)) {
        if (allowed(peer)) continue;
        waiting_.remove(peer);
        ready_.remove(peer);
        if (motionPeer_ == peer) finishMotion(false);
        if (owner_ == peer) releaseInput();
        sendState(peer, false);
    }
    if (ready_.isEmpty() && waiting_.isEmpty() && !starting_) portal_->stop();
}

void PhoneTrackpad::screenLockChanged(bool locked) {
    ++lockRevision_;
    unlocked_ = !locked;
    if (locked) stop();
}

void PhoneTrackpad::stop() {
    releaseInput();
    idleTimeout_.stop();
    const auto peers = waiting_ | ready_;
    waiting_.clear();
    ready_.clear();
    for (const auto& peer : peers) sendState(peer, false);
    if (!starting_) portal_->stop();
}

void PhoneTrackpad::sendState(const QString& peer, bool enabled) {
    auto state = wire::body(kFeature, "state");
    state.insert("enabled", enabled);
    if (enabled) {
        state.insert("actions", QJsonArray{"move", "button", "click", "scroll", "text", "key"});
        state.insert("spaces", workspaceKeys_.has_value());
        state.insert("magnify", touchpad_.available());
    }
    session_->sendFeature(peer, wire::encode(state));
}

void PhoneTrackpad::start(const QString& peer) {
    waiting_.insert(peer);
    if (starting_) return;
    starting_ = true;

    const auto bus = QDBusConnection::sessionBus();
    auto* busInterface = bus.interface();
    const bool gnome = busInterface && busInterface->isServiceRegistered(kGnomeSaver).value();
    workspaceKeys_.reset();
    if (gnome) {
        workspaceKeys_ = WorkspaceKeys::Gnome;
    } else if (busInterface && busInterface->isServiceRegistered("org.kde.KWin").value()) {
        workspaceKeys_ = WorkspaceKeys::Plasma;
    }
    const auto request = QDBusMessage::createMethodCall(gnome ? kGnomeSaver : kDesktopSaver,
        gnome ? "/org/gnome/ScreenSaver" : "/ScreenSaver", gnome ? kGnomeSaver : kDesktopSaver, "GetActive");
    auto* watcher = new QDBusPendingCallWatcher(bus.asyncCall(request, 1500), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, revision = lockRevision_](QDBusPendingCallWatcher* call) {
        const QDBusPendingReply<bool> reply = *call;
        call->deleteLater();
        if (revision == lockRevision_) unlocked_ = reply.isValid() && !reply.value();
        if (!unlocked_ || waiting_.isEmpty()) {
            starting_ = false;
            if (!unlocked_) stop();
            return;
        }
        portal_->start(false, [this](bool ok, const QString&) {
            starting_ = false;
            const auto peers = std::exchange(waiting_, {});
            for (const auto& peer : peers) {
                if (!unlocked_ || !allowed(peer)) {
                    sendState(peer, false);
                } else if (ok) {
                    ready_.insert(peer);
                    sendState(peer, true);
                } else {
                    session_->sendFeature(peer, wire::error(kFeature, {}, L::t("Linux could not start mouse and keyboard control. Allow input control if prompted and try again.")));
                }
            }
            if (ready_.isEmpty()) {
                portal_->stop();
            } else if (portal_->usesMutter()) {
                idleTimeout_.start();
            }
        });
    });
}

void PhoneTrackpad::receive(const QString& peer, const QString& feature, const QString& json) {
    if (feature != kFeature) return;
    const auto message = wire::parse(json);
    const auto kind = message.value("kind").toString();
    if (kind == "release") {
        waiting_.remove(peer);
        if (motionPeer_ == peer) finishMotion(allowed(peer) && unlocked_ && ready_.contains(peer));
        if (owner_ == peer) releaseInput();
        return;
    }
    if (!allowed(peer)) {
        if (kind == "state-request") sendState(peer, false);
        return;
    }
    if (kind == "state-request") {
        start(peer);
        return;
    }
    if (!ready_.contains(peer) || !unlocked_ || (!owner_.isEmpty() && owner_ != peer)) return;

    if (!portal_->running()) {
        // Only a previously authorized Mutter session is suspended for idleness. It starts synchronously.
        if (starting_) return;
        if (!portal_->mutterAvailable()) {
            stop();
            return;
        }
        starting_ = true;
        const auto revision = lockRevision_;
        portal_->start(false, [this, peer, kind, message, revision](bool ok, const QString&) {
            starting_ = false;
            if (!ok || !portal_->usesMutter() || !unlocked_ || revision != lockRevision_) {
                stop();
                return;
            }
            if (ready_.contains(peer) && allowed(peer)) {
                idleTimeout_.start();
                inject(peer, kind, message);
            }
        });
        return;
    }
    if (starting_) return;
    if (portal_->usesMutter()) idleTimeout_.start();
    inject(peer, kind, message);
}

void PhoneTrackpad::inject(const QString& peer, const QString& kind, const QJsonObject& message) {
    if (kind != "move" && motion_.pending()) finishMotion(true);
    if (kind == "space" && workspaceKeys_ && heldButtons_.isEmpty() && !touchpad_.pinching()) {
        gesture_.switchWorkspace(*workspaceKeys_, message.value("direction").toString() == "previous");
    } else if (kind == "move" || kind == "scroll") {
        const double dx = message.value("dx").toDouble();
        const double dy = message.value("dy").toDouble();
        if (kind == "move") queueMotion(peer, dx, dy);
        else portal_->scroll(dx, dy);
    } else if (kind == "button" || kind == "click") {
        const int button = buttonCode(message.value("button").toString());
        if (!button) return;
        if (kind == "button") {
            const bool down = message.value("down").toBool();
            if (down != heldButtons_.contains(button)) {
                if (down) heldButtons_.insert(button);
                else heldButtons_.remove(button);
                portal_->button(button, down);
            }
        } else if (!heldButtons_.contains(button)) {
            const int count = message.value("count").toInt();
            for (int click = 0; click < count; ++click) {
                portal_->button(button, true);
                portal_->button(button, false);
            }
        }
    } else if (kind == "text") {
        for (const auto codepoint : message.value("text").toString().toUcs4()) {
            const auto keysym = xkb_utf32_to_keysym(codepoint);
            portal_->keysym(keysym, true);
            portal_->keysym(keysym, false);
        }
    } else if (kind == "key") {
        const auto key = message.value("key").toString() == "enter" ? TrackpadKey::Enter : TrackpadKey::Backspace;
        portal_->key(keycode(key), true);
        portal_->key(keycode(key), false);
    } else if (kind == "magnify" && heldButtons_.isEmpty()) {
        const bool available = touchpad_.available();
        touchpad_.pinch(message.value("scale").toDouble());
        if (available && !touchpad_.available()) sendState(peer, true);
    } else if (kind == "magnify-end") {
        touchpad_.endPinch();
    } else {
        return;
    }
    if (touchpad_.pinching() || !heldButtons_.isEmpty()) {
        owner_ = peer;
        heldTimeout_.start();
    } else {
        owner_.clear();
        heldTimeout_.stop();
    }
}

void PhoneTrackpad::queueMotion(const QString& peer, double dx, double dy) {
    if (dx == 0 && dy == 0) return;
    if (motion_.pending() && motionPeer_ != peer) finishMotion(true);
    const bool starting = !motion_.pending();
    motionPeer_ = peer;
    motion_.add(dx, dy);
    if (starting) {
        stepMotion();
        motionTimer_.start();
    }
}

void PhoneTrackpad::stepMotion() {
    const auto delta = motion_.step();
    if (delta.x != 0 || delta.y != 0) portal_->moveBy(delta.x, delta.y);
    if (!motion_.pending()) finishMotion(false);
}

void PhoneTrackpad::finishMotion(bool deliver) {
    motionTimer_.stop();
    motionPeer_.clear();
    const auto delta = motion_.finish();
    if (deliver && (delta.x != 0 || delta.y != 0)) portal_->moveBy(delta.x, delta.y);
}

void PhoneTrackpad::releaseInput() {
    finishMotion(false);
    touchpad_.endPinch();
    for (int button : std::exchange(heldButtons_, {})) portal_->button(button, false);
    owner_.clear();
    heldTimeout_.stop();
}

}
