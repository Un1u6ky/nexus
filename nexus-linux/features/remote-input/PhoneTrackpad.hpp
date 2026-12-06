#pragma once

#include "SyntheticTouchpad.hpp"
#include "TrackpadGesture.hpp"
#include "TrackpadMotion.hpp"

#include <QObject>
#include <QSet>
#include <QString>
#include <QTimer>

#include <functional>
#include <optional>

class QJsonObject;

namespace nexus {

class DesktopPortal;
class Session;

class PhoneTrackpad : public QObject {
    Q_OBJECT

public:
    PhoneTrackpad(Session* session, std::function<bool()> allowed, QObject* parent);
    ~PhoneTrackpad() override;
    void refreshAccess();

private slots:
    void screenLockChanged(bool locked);

private:
    bool allowed(const QString& peer) const;
    void receive(const QString& peer, const QString& feature, const QString& json);
    void start(const QString& peer);
    void sendState(const QString& peer, bool enabled);
    void inject(const QString& peer, const QString& kind, const QJsonObject& message);
    void queueMotion(const QString& peer, double dx, double dy);
    void stepMotion();
    void finishMotion(bool deliver);
    void releaseInput();
    void stop();

    Session* session_;
    std::function<bool()> allowed_;
    DesktopPortal* portal_;
    TrackpadGesture gesture_;
    SyntheticTouchpad touchpad_;
    TrackpadMotion motion_;
    QTimer motionTimer_;
    QString motionPeer_;
    QTimer heldTimeout_;
    QTimer idleTimeout_;
    QSet<QString> waiting_;
    QSet<QString> ready_;
    QSet<int> heldButtons_;
    std::optional<WorkspaceKeys> workspaceKeys_;
    QString owner_;
    unsigned lockRevision_ = 0;
    bool starting_ = false;
    bool unlocked_ = false;
};

}
