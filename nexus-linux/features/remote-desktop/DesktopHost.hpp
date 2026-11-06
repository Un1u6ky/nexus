#pragma once

#include "HevcEncoder.hpp"
#include "Packet.hpp"
#include "ScreenStream.hpp"
#include "Seal.hpp"

#include <QObject>
#include <QString>

#include <atomic>
#include <condition_variable>
#include <mutex>
#include <netinet/in.h>
#include <set>
#include <thread>

namespace nexus {

class DesktopPortal;
class Mdns;
class Session;

// Shares this screen with a trusted Mac, Windows PC, or Linux computer over NXRD on UDP 47623.
class DesktopHost : public QObject {
    Q_OBJECT

public:
    static constexpr int kPort = 47623;

    DesktopHost(Session* session, Mdns* mdns, const QString& dataDir, QObject* parent = nullptr);
    ~DesktopHost() override;

    void share(int fps);
    void stopSharing();
    bool sharing() const { return sharing_; }
    void allow();
    void reject();
    // The monitor by its connector name (DP-3); empty is the primary one.
    void setMonitor(const QString& connector);
    QString status() const { return status_; }
    QString encoder() const;

signals:
    void changed();
    void askAllow(QString name);

private:
    struct Viewer {
        sockaddr_in address{};
        DesktopKey key{};
        QString id;
        std::uint32_t session = 0;
    };

    void openStream();
    void receiveLoop();
    void encodeLoop();
    void hello(const DesktopPacket& packet, sockaddr_in from);
    void input(DesktopPacket packet);
    void send(const DesktopPacket& packet, const sockaddr_in& to, const std::optional<DesktopKey>& key);
    void sendReject(const sockaddr_in& to, std::uint32_t session);
    void key(std::uint16_t mac, bool down, std::uint8_t modifiers);
    void syncModifiers(std::uint8_t modifiers);
    bool known(const QString& id, const QString& address) const;
    void remember(const QString& id, const QString& address);
    void setStatus(const QString& text);

    Session* session_;
    Mdns* mdns_;
    DesktopPortal* portal_;
    QString allowFile_;
    bool sharing_ = false;
    int fps_ = 60;
    QString monitor_;
    QString status_;
    int socket_ = -1;
    std::atomic<bool> running_{false};
    std::thread receiver_;
    std::thread encoder_;
    ScreenStream stream_;

    mutable std::mutex lock_;
    std::condition_variable wake_;
    std::optional<Viewer> viewer_;
    std::optional<Viewer> pending_;
    QString pendingName_;
    ScreenFrame latest_;
    bool fresh_ = false;
    bool keyframeWanted_ = false;
    std::int64_t lastKeyframeMs_ = 0;
    std::uint32_t frameId_ = 0;
    std::string encoderName_;
    int frameWidth_ = 0;
    int frameHeight_ = 0;

    std::uint32_t lastMouse_ = 0;
    std::set<std::uint32_t> seen_;
    std::set<int> held_;
};

}
