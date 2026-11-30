#pragma once

#include "DropPlan.hpp"
#include "PointerSide.hpp"
#include "PointerWire.hpp"

#include <QObject>
#include <QPoint>
#include <QString>

#include <map>
#include <mutex>
#include <set>
#include <thread>

namespace nexus {

class DesktopPortal;
class EdgeCatcher;
class InputCapture;
class Mdns;
class Session;

// The pointer and keyboard moving between this computer and a Mac, Windows PC, or another
// Linux computer, over the shared-pointer UDP protocol.
class PointerEngine : public QObject {
    Q_OBJECT

public:
    struct Neighbor {
        int width = 0;
        int height = 0;
        QString host;
        // To it, for the nonce in its announcement; from it, for this run's nonce.
        DesktopKey sendKey{};
        DesktopKey openKey{};
        Bytes nonce;
        qint64 heard = 0;
    };

    PointerEngine(Session* session, Mdns* mdns, QObject* parent = nullptr);
    ~PointerEngine() override;

    void setEnabled(bool on);
    void setKeyboard(bool on) { keyboard_ = on; }
    void setTarget(const QString& id) { target_ = id; }
    // Arrangement: the pointer leaves only by the side the other computer stands on; Automatic, by both.
    void setSide(PointerSide side);
    PointerSide side() const { return side_; }
    bool enabled() const { return enabled_; }
    bool away() const { return away_; }
    bool heard(const QString& id) const;
    bool announced(const QString& id) const { return announced_.count(id) != 0; }
    QString error() const { return error_; }

signals:
    void changed();

private:
    // The id in the announcement and the service record. Never the device id.
    QString announcedId_;
    void tick();
    void announce();
    void receiveLoop();
    void announcement(const Announcement& value, const QString& host);
    void handle(int kind, const QString& from, int x, int y, int button, bool down, int scroll);
    void send(int kind, int x, int y, int button, bool down, int scroll);
    bool targetIsMac() const;
    void activated(double x, double y, int side);
    void motion(double dx, double dy);
    void comeHome(int x, int y);
    void releaseRemote();
    void stopReceiving();
    void act(const std::optional<DropPlan::Action>& action);
    void keepDropped(const std::vector<std::string>& paths);

    Session* session_;
    Mdns* mdns_;
    DesktopPortal* inject_;
    InputCapture* capture_;
    int socket_ = -1;
    bool enabled_ = false;
    bool keyboard_ = false;
    std::thread receiver_;
    bool running_ = false;
    QString error_;

    mutable std::mutex lock_;
    std::map<QString, Neighbor> neighbors_;
    // This run's nonce, in every announcement. Peers seal what they send here with the key for it.
    const Bytes ownNonce_ = pointerNonce();
    PointerCounter counter_;
    PointerReplay replay_;
    std::set<QString> announced_;
    std::map<QString, QString> mdnsHosts_;
    QString target_;
    PointerSide side_ = PointerSide::Automatic;
    // Puts the edge targets and barriers on the sides Arrangement allows.
    void placeEdges();

    bool away_ = false;
    // How many times this crossing waited for the paths of a file being dragged over the edge.
    int crossWaits_ = 0;
    bool exitedLeft_ = false;
    int spotX_ = 0;
    int spotY_ = 0;
    double carryX_ = 0;
    double carryY_ = 0;
    double scrollCarry_ = 0;
    qint64 lastTargetHeard_ = 0;
    KeyReader reader_;
    std::set<int> sentButtons_;

    bool receiving_ = false;
    qint64 lastRemote_ = 0;
    std::set<int> injectedButtons_;
    KeyInjector injector_;
    DropPlan plan_;
    std::vector<std::string> held_;
    EdgeCatcher* catchers_[2] = {nullptr, nullptr};
    int lastX_ = 0;
    int lastY_ = 0;
};

}
