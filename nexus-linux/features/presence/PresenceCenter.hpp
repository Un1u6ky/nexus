#pragma once

#include "PresenceRule.hpp"

#include <QHash>
#include <QJsonObject>
#include <QObject>
#include <QString>

#include <functional>
#include <vector>

namespace nexus {

class Session;

// Presence: tells trusted devices whether someone is at this PC (active, idle, or locked), keeps
// what they said about themselves, and locks this PC when the chosen phone goes away.
class PresenceCenter : public QObject {
    Q_OBJECT

public:
    struct Phone {
        QString id;
        QString name;
    };

    PresenceCenter(Session* session, QObject* parent);

    // The word for what a trusted device last said: Active, Idle, Locked, In background. English.
    QString label(const QString& peerId) const;

    // Settings › Lock when away.
    bool awayOn() const { return awayOn_; }
    QString awayPhone() const { return awayPhone_; }
    void setAway(bool on, const QString& phoneId);
    // Trusted phones, on the network or not.
    std::vector<Phone> phones() const;
    // The chosen phone's Bluetooth advertisement was heard this strong, in dBm.
    void heard(const QString& deviceId, int rssi);
    // The phone's signal while it was heard in the last seconds.
    std::optional<double> signal() const;
    // The phone is connected some other way now, so it counts as near without a signal.
    bool linked() const { return linked_; }
    // Seconds since the phone was last heard.
    std::optional<int> quiet() const;
    // While the phone is connected some other way (an iPhone over ANCS), it is near even when its Nexus does not advertise.
    std::function<bool(const QString& phoneId)> connectedOtherwise;
    // Closes what holds the keyboard or the pointer in this app (an open menu), which GNOME refuses to
    // lock past. Returns true when something was closed.
    std::function<bool()> beforeLock;
    // Adds fields of other features to this computer's state message for one device: the pointer's place.
    std::function<void(const QString& peerId, QJsonObject& message)> decorate;
    // Sends this computer's state again to every device that speaks presence, as after a new pointer place.
    void announce();

signals:
    void changed();
    // A device's state message arrived, with any fields of other features in it.
    void stateHeard(QString peerId, QJsonObject message);
    // Lock when away was turned on or off: the radio then listens without its pause.
    void awayChanged(bool on);

private:
    void poll();
    void evaluate();
    void send(const QString& peerId);
    void checkAway();
    void lockNow(int attempt);
    void save();

    Session* session_;
    QString state_ = "active";
    std::uint64_t since_ = 0;
    std::int64_t idleSeconds_ = 0;
    bool locked_ = false;
    QHash<QString, QString> states_;
    // When this computer last told each device how it is doing.
    QHash<QString, std::int64_t> sentAt_;
    QString file_;
    bool awayOn_ = false;
    QString awayPhone_;
    AwayWatch away_;
    bool linked_ = false;
    QString shown_;
};

}
