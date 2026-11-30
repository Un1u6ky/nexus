#include "PresenceCenter.hpp"

#include "FeatureWire.hpp"
#include "Session.hpp"
#include "SystemControl.hpp"

#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDateTime>
#include <QFile>
#include <QTimer>

#include <cmath>

namespace nexus {
namespace {

std::int64_t nowSeconds() {
    return QDateTime::currentSecsSinceEpoch();
}

}

PresenceCenter::PresenceCenter(Session* session, QObject* parent) : QObject(parent), session_(session) {
    since_ = static_cast<std::uint64_t>(nowSeconds());
    file_ = Session::dataDirectory() + "/lock-when-away.txt";
    QFile saved(file_);
    if (saved.open(QIODevice::ReadOnly)) {
        const QStringList lines = QString::fromUtf8(saved.readAll()).split('\n');
        awayOn_ = lines.value(0).trimmed() == "on";
        awayPhone_ = lines.value(1).trimmed();
    }
    // Every 2 seconds, as on Windows.
    auto* state = new QTimer(this);
    connect(state, &QTimer::timeout, this, &PresenceCenter::poll);
    state->start(2000);
    auto* away = new QTimer(this);
    connect(away, &QTimer::timeout, this, &PresenceCenter::checkAway);
    away->start(1000);
    connect(session_, &Session::featureArrived, this, [this](const QString& peerId, const QString& feature, const QString& json) {
        if (feature != "presence") {
            return;
        }
        const QJsonObject message = wire::parse(json);
        if (message.value("kind").toString() == "state") {
            emit stateHeard(peerId, message);
            // The greeting of the other side may have been lost, and it sends again only on a change.
            const auto sent = sentAt_.find(peerId);
            if (presenceAnswers(sent == sentAt_.end() ? std::nullopt : std::optional<std::int64_t>(*sent), nowSeconds())) {
                send(peerId);
            }
        }
        const QString state = message.value("state").toString();
        if (message.value("kind").toString() == "state" && !presenceLabel(state.toStdString()).empty() && states_.value(peerId) != state) {
            states_.insert(peerId, state);
            emit changed();
        }
    });
    connect(session_, &Session::deviceAppeared, this, &PresenceCenter::send);
    poll();
}

// GNOME knows both: Mutter counts the time without input, the screen saver says whether the
// session shows the lock screen. On another desktop the answers stay "active".
void PresenceCenter::poll() {
    auto idle = QDBusMessage::createMethodCall("org.gnome.Mutter.IdleMonitor", "/org/gnome/Mutter/IdleMonitor/Core", "org.gnome.Mutter.IdleMonitor", "GetIdletime");
    auto* idleWatch = new QDBusPendingCallWatcher(QDBusConnection::sessionBus().asyncCall(idle, 1500), this);
    connect(idleWatch, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
            idleSeconds_ = static_cast<std::int64_t>(reply.arguments().first().toULongLong() / 1000);
        }
        evaluate();
    });
    auto lock = QDBusMessage::createMethodCall("org.gnome.ScreenSaver", "/org/gnome/ScreenSaver", "org.gnome.ScreenSaver", "GetActive");
    auto* lockWatch = new QDBusPendingCallWatcher(QDBusConnection::sessionBus().asyncCall(lock, 1500), this);
    connect(lockWatch, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
            locked_ = reply.arguments().first().toBool();
        }
        evaluate();
    });
}

void PresenceCenter::evaluate() {
    const QString next = QString::fromStdString(presenceState(locked_, idleSeconds_));
    if (next == state_) {
        return;
    }
    state_ = next;
    since_ = static_cast<std::uint64_t>(nowSeconds());
    for (const auto* device : session_->peers("presence")) {
        send(QString::fromStdString(device->id));
    }
}

void PresenceCenter::send(const QString& peerId) {
    const Device* device = session_->device(peerId);
    if (device == nullptr || device->trust != 1 || std::find(device->capabilities.begin(), device->capabilities.end(), "presence") == device->capabilities.end()) {
        return;
    }
    QJsonObject message = wire::body("presence", "state");
    message.insert("state", state_);
    message.insert("since", static_cast<double>(since_));
    if (decorate) {
        decorate(peerId, message);
    }
    sentAt_.insert(peerId, nowSeconds());
    session_->sendFeature(peerId, wire::encode(message));
}

void PresenceCenter::announce() {
    for (const auto* device : session_->peers("presence")) {
        send(QString::fromStdString(device->id));
    }
}

QString PresenceCenter::label(const QString& peerId) const {
    return QString::fromStdString(presenceLabel(states_.value(peerId).toStdString()));
}

std::vector<PresenceCenter::Phone> PresenceCenter::phones() const {
    std::vector<Phone> list;
    for (const auto& record : session_->trusted()) {
        if (record.trust == 1 && (record.platform == "ios" || record.platform == "android")) {
            list.push_back({QString::fromStdString(record.id), QString::fromStdString(record.name)});
        }
    }
    return list;
}

void PresenceCenter::setAway(bool on, const QString& phoneId) {
    const bool turned = on != awayOn_;
    awayOn_ = on;
    awayPhone_ = phoneId;
    save();
    away_.reset();
    linked_ = false;
    shown_.clear();
    if (turned) {
        emit awayChanged(on);
    }
    emit changed();
}

void PresenceCenter::save() {
    QFile file(file_);
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(((awayOn_ ? "on\n" : "off\n") + awayPhone_ + "\n").toUtf8());
    }
}

void PresenceCenter::heard(const QString& deviceId, int rssi) {
    if (awayOn_ && !awayPhone_.isEmpty() && deviceId.compare(awayPhone_, Qt::CaseInsensitive) == 0) {
        away_.heard(rssi, nowSeconds());
    }
}

std::optional<double> PresenceCenter::signal() const {
    return away_.signal(nowSeconds());
}

std::optional<int> PresenceCenter::quiet() const {
    const auto last = away_.lastHeard();
    return last ? std::optional<int>(static_cast<int>(nowSeconds() - *last)) : std::nullopt;
}

void PresenceCenter::checkAway() {
    if (!awayOn_ || awayPhone_.isEmpty()) {
        return;
    }
    // A connection counts as hearing the phone, also before its Nexus was ever heard: a locked
    // iPhone does not advertise Nexus, and the PC still has to lock once the connection drops.
    // It says nothing about the signal, so none is made up for it.
    linked_ = connectedOtherwise && connectedOtherwise(awayPhone_);
    if (linked_) {
        away_.connected(nowSeconds());
    }
    // Settings shows the signal, the connection, or the silence; it draws again when one of them changes.
    const auto level = signal();
    const QString now = QString("%1|%2|%3").arg(level ? QString::number(std::lround(*level)) : QString()).arg(linked_).arg(quiet().value_or(-1));
    if (now != shown_) {
        shown_ = now;
        emit changed();
    }
    if (!away_.shouldLock(nowSeconds(), idleSeconds_, locked_)) {
        return;
    }
    away_.locked();
    lockNow(1);
}

void PresenceCenter::lockNow(int attempt) {
    // GNOME does not lock while an app holds the keyboard, and an open menu of this window does.
    const bool closed = beforeLock && beforeLock();
    QTimer::singleShot(closed ? 500 : 0, this, [this, attempt] {
        lockThisComputer();
        // loginctl answers before GNOME tries, so look whether the screen really locked.
        QTimer::singleShot(4000, this, [this, attempt] {
            if (!locked_ && awayOn_ && attempt < 3 && idleSeconds_ >= AwayRule().idleAtLeastSeconds) {
                lockNow(attempt + 1);
            }
        });
    });
}

}
