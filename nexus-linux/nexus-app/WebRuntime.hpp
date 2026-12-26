#pragma once

#include "HevcEncoder.hpp"
#include "ScreenStream.hpp"

#include <QJsonObject>
#include <QObject>
#include <QString>
#include <QTimer>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <thread>
#include <vector>

struct NexusMediaC;

namespace nexus {

class DesktopPortal;
class Session;
class CameraDecoder;
struct RemoteScreen;

// Nexus Web on this PC: the screen as H.264, remote pointer/keyboard through the desktop portal,
// the browser camera/microphone as Nexus Camera/Microphone, and this PC's sound to browsers.
class WebRuntime : public QObject {
    Q_OBJECT

public:
    using MicrophonePush = std::function<void(const std::int16_t*, std::size_t)>;
    using MicrophoneReset = std::function<void()>;
    using SoundSamples = std::function<void(std::uint64_t, const std::uint8_t*, std::size_t)>;
    using SoundFailed = std::function<void(QString)>;
    using SoundStart = std::function<void(SoundSamples, SoundFailed)>;
    using SoundMute = std::function<void(bool)>;
    using SoundStop = std::function<void()>;

    WebRuntime(Session* session, MicrophonePush pushMicrophone, MicrophoneReset resetMicrophone,
        SoundStart startSound, SoundMute muteSound, SoundStop stopSound, QObject* parent = nullptr);
    ~WebRuntime() override;

    /// True while a browser camera or microphone relayed to another PC uses this PC's media session.
    bool relaysMediaTo(const QString& id) const {
        std::lock_guard<std::mutex> guard(mediaRelayLock_);
        return !mediaRelayTarget_.isEmpty() && mediaRelayTarget_ == id && (mediaRelayCamera_ || mediaRelayMicrophone_);
    }

public slots:
    void screenEvent(const QString& json);
    void inputEvent(const QString& json);
    void mediaEvent(const QString& json);
    void soundEvent(const QString& action);

private:
    void startScreen(int width, int height, int fps, bool virtualDisplay = false);
    void openScreenPortal();
    void bindScreenStream();
    void stopScreen();
    void screenFrame(const std::uint8_t* pixels, int width, int height, int stride, int format);
    void screenEncodeLoop();
    void adaptScreen(const QJsonObject& message);

    void beginInput();
    void stopInput();
    void injectInput(const QJsonObject& message);
    void releaseInput();
    void portalClosed();

    void webMediaNotice(const NexusMediaC& event);
    void stopAll();

    // Remote screen and input of another trusted computer through its NXRD host.
    std::shared_ptr<RemoteScreen> ensureRemoteSession(const QString& device, bool display, int width, int height);
    void remoteScreenEvent(const QString& device, const QJsonObject& value);
    void remoteInputEvent(const QString& device, const QJsonObject& value);
    void releaseRemoteInput(const std::shared_ptr<RemoteScreen>& session);
    void stopRemoteSession(const QString& device);
    void stopAllRemoteScreens();

    Session* session_;
    MicrophonePush pushMicrophone_;
    MicrophoneReset resetMicrophone_;
    SoundStart startSound_;
    SoundMute muteSound_;
    SoundStop stopSound_;
    DesktopPortal* portal_ = nullptr;
    ScreenStream stream_;
    HevcEncoder encoder_;
    std::thread screenThread_;
    std::mutex screenLock_;
    std::condition_variable screenWake_;
    ScreenFrame latest_;
    bool frameFresh_ = false;
    std::atomic<bool> screenRunning_{false};
    std::atomic<bool> keyframeWanted_{true};
    bool screenActive_ = false;
    bool screenVirtual_ = false;
    int screenWidth_ = 1920;
    int screenHeight_ = 1080;
    int screenFps_ = 60;
    std::int64_t lastAdaptMs_ = 0;
    // The screen capture portal session is also used for input while active.
    bool inputActive_ = false;
    bool inputStarting_ = false;
    bool screenStarting_ = false;
    double pointerX_ = 0.5;
    double pointerY_ = 0.5;
    std::set<int> heldKeys_;
    std::set<int> heldButtons_;
    QTimer inputTimer_;
    std::unique_ptr<CameraDecoder> camera_;
    bool cameraActive_ = false;
    bool microphoneActive_ = false;
    bool soundActive_ = false;
    bool closing_ = false;
    QString mediaRelayTarget_;
    bool mediaRelayCamera_ = false;
    bool mediaRelayMicrophone_ = false;
    bool mediaRelaySending_ = false;
    mutable std::mutex mediaRelayLock_;
    std::map<QString, std::shared_ptr<RemoteScreen>> remote_;
};

}
