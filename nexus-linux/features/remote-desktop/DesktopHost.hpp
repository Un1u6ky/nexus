#pragma once

#include "HevcEncoder.hpp"
#include "Packet.hpp"
#include "ScreenStream.hpp"
#include "HostHandshake.hpp"
#include "Seal.hpp"

#include <QObject>
#include <QPointer>
#include <QString>

#include <atomic>
#include <condition_variable>
#include <mutex>
#include <map>
#include <netinet/in.h>
#include <set>
#include <thread>

struct AVFrame;

namespace nexus {

class DesktopPortal;
class Mdns;
class Session;

// Shares this screen with a trusted Mac, Windows PC, or Linux computer over NXRD on UDP 47623.
class DesktopHost : public QObject {
    Q_OBJECT

public:
    static constexpr int kPort = 47623;

    // display: this host offers a new monitor (Virtual display) instead of the screen it has.
    DesktopHost(Session* session, Mdns* mdns, const QString& dataDir, QObject* parent = nullptr, bool display = false);
    bool canAddDisplay() const;
    ~DesktopHost() override;

    void share(int fps);
    void stopSharing();
    bool sharing() const { return sharing_; }
    void allow();
    void reject();
    // The monitor by its connector name (DP-3); empty is the primary one.
    void setMonitor(const QString& connector);
    QString status() const { return status_; }
    // The trusted device that shows this screen or this monitor now, a phone or a computer; empty when none.
    QString viewerId() const;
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
    void addDisplay(int width, int height);
    void viewerLeft();
    // NEXUS_DESKTOP_SELFTEST: a viewer that is not there, so the capture and the encoder can be timed over ssh.
    void selfTest();
    void receiveLoop();
    void encodeLoop();
    void hello(const DesktopPacket& packet, sockaddr_in from);
    // The viewer sealed its answer with the session key: only now is it let in, or moved to the new key.
    void answer(const DesktopPacket& packet, sockaddr_in from);
    // A viewer that is no longer trusted (removed or blocked) loses the screen at once.
    void keepTrusted();
    // A trusted viewer that could not see mDNS, over a mesh network, asks whether this computer shares.
    void answerProbe(const DesktopPacket& packet, sockaddr_in from);
    // The core's key for one session with a trusted computer; nothing for a blocked or removed one.
    std::optional<DesktopKey> sessionKey(const QString& id, const Bytes& context) const;
    void input(DesktopPacket packet);
    void send(const DesktopPacket& packet, const sockaddr_in& to, const std::optional<DesktopKey>& key);
    void sendReject(const sockaddr_in& to, std::uint32_t session);
    // The pointer goes to the viewer apart from the picture, as the Windows host sends it.
    void sendCursor();
    // A new picture for the encoder, in memory or as CUDA NV12 on the card. PipeWire thread.
    void picture(const std::uint8_t* pixels, int width, int height, int stride, int format);
    bool cardPicture(const DmabufPicture& picture);
    void key(std::uint16_t mac, bool down, std::uint8_t modifiers);
    void syncModifiers(std::uint8_t modifiers);
    bool known(const QString& id) const;
    void remember(const QString& id);
    void setStatus(const QString& text);

    Session* session_;
    // The window may take the announcer away first when Nexus quits while sharing.
    QPointer<Mdns> mdns_;
    DesktopPortal* portal_;
    QString allowFile_;
    bool display_ = false;
    bool adding_ = false;
    int displayWidth_ = 0;
    int displayHeight_ = 0;
    // Remote desktop and Virtual display use the same port, so one of them shares at a time.
    static DesktopHost* active_;
    bool sharing_ = false;
    // The service record carries a rotating id, never the device id; these let it follow the core.
    void announce(const QString& mode);
    QString announcedId_;
    QString announcedMode_;
    bool announced_ = false;
    // Read by the encoder thread: a change while sharing opens the encoder again at the new rate.
    std::atomic<int> fps_{60};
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
    HostHandshake handshake_;
    // The last sealed packet from the viewer. Silence for 10 seconds lets it go.
    std::int64_t lastViewerMs_ = 0;
    QString pendingName_;
    ScreenFrame latest_;
    // The newest picture made on the graphics card, for NVENC; it wins over latest_ when both are there.
    AVFrame* latestCard_ = nullptr;
    // Cleared when NVENC would not take pictures from the card: they are read back instead.
    std::atomic<bool> cardEncode_{true};
    std::vector<std::uint8_t> readback_;
    bool fresh_ = false;
    bool trace_ = false;
    std::int64_t lastCaptureNs_ = 0;
    std::int64_t maxCaptureGapNs_ = 0;
    int captured_ = 0;
    bool keyframeWanted_ = false;
    std::int64_t lastKeyframeMs_ = 0;
    std::uint32_t frameId_ = 0;
    std::string encoderName_;
    int frameWidth_ = 0;
    int frameHeight_ = 0;

    // The pointer on the shared monitor, in the stream's pixels, and its picture (BGRA).
    int streamWidth_ = 0;
    int streamHeight_ = 0;
    int cursorX_ = 0;
    int cursorY_ = 0;
    bool cursorVisible_ = false;
    bool cursorKnown_ = false;
    // Where this host last put the pointer on a virtual monitor, and when.
    double pointedX_ = 0;
    double pointedY_ = 0;
    std::int64_t pointedMs_ = 0;
    void pointTo(double x, double y);
    Bytes cursorPixels_;
    int cursorWidth_ = 0;
    int cursorHeight_ = 0;
    int cursorHotX_ = 0;
    int cursorHotY_ = 0;
    std::uint32_t cursorShape_ = 0;
    // The picture goes again to a new viewer and now and then, in case its packets were lost.
    std::uint32_t cursorShapeSession_ = 0;
    std::int64_t cursorShapeSentMs_ = 0;

    std::uint32_t lastMouse_ = 0;
    InputWindow seen_;
    std::set<int> held_;
    // A Control-click from a Mac went out as a right click; its release goes out the same way.
    bool controlClick_ = false;
};

}
