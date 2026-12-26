#pragma once

#include "Packet.hpp"
#include "Seal.hpp"

#include <QImage>
#include <QWidget>

#include <atomic>
#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <mutex>
#include <netinet/in.h>
#include <thread>

class QProcess;
struct AVCodecContext;
struct AVFrame;
struct AVPacket;
struct SwsContext;

class QPainter;

namespace nexus {

class Session;

// A window with another computer's screen. It sends the mouse and keyboard back.
class DesktopViewer : public QWidget {
    Q_OBJECT

public:
    // display: ask the host for a new monitor the size of `screen` (Virtual display) instead of its own screen.
    // relay: no window; decoded pictures go to the sink for Nexus Web instead of being painted here.
    DesktopViewer(Session* session, QString peerId, QString peerName, QString host, QWidget* parent = nullptr, bool display = false, QSize screen = {}, bool relay = false);
    ~DesktopViewer() override;

    void setRelaySink(std::function<void(const AVFrame*)> sink) {
        std::lock_guard<std::mutex> guard(relaySinkLock_);
        onDecoded_ = std::move(sink);
    }
    bool relay() const { return relay_; }
    void relayMove(double x, double y);
    void relayButton(int button, bool down, double x, double y);
    void relayScroll(double delta);
    void relayKey(std::uint16_t mac, bool down, std::uint8_t modifiers);
    void askKeyframe();

signals:
    void ended(QString message);

protected:
    void paintEvent(QPaintEvent* event) override;
    void mouseMoveEvent(QMouseEvent* event) override;
    void mousePressEvent(QMouseEvent* event) override;
    void mouseReleaseEvent(QMouseEvent* event) override;
    void wheelEvent(QWheelEvent* event) override;
    void keyPressEvent(QKeyEvent* event) override;
    void keyReleaseEvent(QKeyEvent* event) override;
    void focusInEvent(QFocusEvent* event) override;
    void focusOutEvent(QFocusEvent* event) override;
    void closeEvent(QCloseEvent* event) override;
    bool event(QEvent* event) override;
    void resizeEvent(QResizeEvent* event) override;
    void enterEvent(QEnterEvent* event) override;
    void mouseDoubleClickEvent(QMouseEvent* event) override;
    void leaveEvent(QEvent* event) override;

private:
    void receiveLoop();
    void decodeLoop();
    void sendHello();
    // The host answered the hello with its nonce. The sealed answer proves this viewer holds the session key.
    void answerChallenge(const DesktopPacket& challenge);
    void sendKeepalive();
    void sendInput(DesktopKind kind, std::uint16_t x, std::uint16_t y, Bytes payload);
    void requestKeyframe();
    void handleKey(QKeyEvent* event, bool down);
    QRect pictureRect() const;
    std::pair<std::uint16_t, std::uint16_t> framePoint(const QPointF& point) const;
    void finish(const QString& message);

    Session* session_;
    bool display_ = false;
    bool relay_ = false;
    std::mutex relaySinkLock_;
    std::function<void(const AVFrame*)> onDecoded_;
    std::atomic<int> relayWidth_{1920};
    std::atomic<int> relayHeight_{1080};
    bool cursorOverridden_ = false;
    // On Wayland Nexus draws the window's title bar itself: the header above the picture moves the window, its
    // buttons minimize, maximize, and close it, and the edges resize it. Not as a monitor, and not full screen.
    bool chrome_ = false;
    int header() const;
    // A header button under the point: minimize, maximize, close, or empty.
    QString headerButton(const QPointF& point) const;
    // The window edges under the point, for resizing.
    Qt::Edges edgesAt(const QPointF& point) const;
    // Handles a press in the header or on an edge; true when it was one.
    bool chromePress(QMouseEvent* event);
    void paintHeader(QPainter& painter);
    QSize screen_;
    QString peerId_;
    QString peerName_;
    QString fingerprint_;
    sockaddr_in host_{};
    int socket_ = -1;
    std::atomic<bool> running_{true};
    std::thread receiver_;
    std::thread decoder_;

    std::mutex lock_;
    std::condition_variable wake_;
    std::deque<AssembledFrame> frames_;
    std::optional<DesktopKey> key_;
    // This viewer's nonce, and the keys of the challenges it answered, by session.
    Bytes helloNonce_;
    std::map<std::uint32_t, DesktopKey> offered_;
    // The last sealed packet from the host. Silence for 5 seconds starts the hello again.
    std::int64_t lastHeardMs_ = 0;
    std::int64_t lastHelloMs_ = 0;
    std::int64_t lastKeepaliveMs_ = 0;
    bool accepted_ = false;
    std::uint32_t session_id_ = 0;
    std::uint32_t sequence_ = 1;
    bool naturalScroll_ = false;
    std::int64_t lastKeyframeAsk_ = 0;
    bool waitingKeyframe_ = true;
    std::atomic<int> targetWidth_{1280};
    std::atomic<int> targetHeight_{720};
    std::optional<std::uint32_t> lastFrameId_;

    QImage picture_;
    int frameWidth_ = 0;
    int frameHeight_ = 0;
    QImage cursor_;
    QPoint cursorHot_;
    QPoint cursorAt_;
    bool cursorVisible_ = false;
    std::map<std::uint16_t, Bytes> cursorParts_;
    std::uint32_t cursorShape_ = 0;
    int frames_count_ = 0;
    std::int64_t fpsStart_ = 0;
    int shownFps_ = 0;
    bool swallowSwitch_ = false;
    QProcess* layoutWatch_ = nullptr;
    std::int64_t lastSwitchMs_ = 0;
    void sendLanguageSwitch();
};

}
