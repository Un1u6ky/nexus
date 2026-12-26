#pragma once

#include <QObject>
#include <QString>

#include <atomic>
#include <cstdint>
#include <memory>
#include <functional>
#include <vector>

struct NexusMediaC;

namespace nexus {

class Session;
struct Device;
class LocalCameraCapture;
class SoundCapture;

// The one media session with a trusted device that the camera and microphone pages share, as on Windows:
// starting or stopping one side leaves the other running.
class PhoneMedia : public QObject {
    Q_OBJECT

public:
    explicit PhoneMedia(Session* session, QObject* parent = nullptr);
    ~PhoneMedia() override;

    void selectCamera(const QString& id);
    void selectAudio(const QString& id);
    QString cameraSelection() const { return cameraSelection_; }
    QString audioSelection() const { return audioSelection_; }
    void startCamera();
    void stopCamera();
    void startAudio();
    void stopAudio();
    bool canStartCamera() const;
    bool canStartAudio() const;
    /// Nexus Web sends a browser camera/microphone through another PC: open one media session to it
    /// and receive its picture and sound here, as this PC does for a phone's media.
    void receiveWeb(const QString& id, bool camera, bool microphone);
    void stopWeb(const QString& id);
    /// True while an incoming camera/microphone session belongs to Nexus Web's relay to another PC.
    std::function<bool(const QString&)> webRelay;

    QString cameraConnection;
    QString audioConnection;
    QString cameraState;
    QString microphoneState;
    QString notice;
    // Which start the notice belongs to, camera or audio: it shows under that row.
    QString noticeFor;
    // Why the camera or the microphone cannot start with this device now, or empty when it can be asked.
    QString whyNot(const QString& id, bool camera) const;
    bool sendingCamera() const { return sendingCamera_; }
    bool sendingMicrophone() const { return sendingMicrophone_; }
    QString sendingName() const;
    QString cameraSendingError;
    QString microphoneSendingError;
    void stopSending(bool camera, const char* reason = nullptr);

    // Called on the core's media thread; the bytes are valid only during the call.
    std::function<void(const std::uint8_t*, std::size_t, bool keyframe, std::uint64_t timestampUs)> onVideo;
    std::function<void(const std::int16_t*, std::size_t)> onAudio;
    std::function<void()> onCameraStarted;
    std::function<void()> onCameraStopped;
    std::function<void()> onAudioStarted;
    std::function<void()> onAudioStopped;

signals:
    void changed();

private:
    void apply(int kind, std::uint32_t width, std::uint32_t height, std::uint32_t fps, std::uint32_t sampleRate, std::uint32_t channels, const QString& reason);
    void beginLocalCapture(const QString& id, unsigned flags, unsigned width, unsigned height, unsigned fps);
    void stopLocalCaptures();
    void publishReady();
    void localFailure(bool camera);
    void resetReceiving();
    void reconcile();
    const Device* target(const QString& id, bool camera) const;

    Session* session_;
    QString cameraSelection_;
    QString audioSelection_;
    std::atomic<bool> cameraWanted_{false};
    std::atomic<bool> audioWanted_{false};
    std::unique_ptr<LocalCameraCapture> localCamera_;
    std::unique_ptr<SoundCapture> localMicrophone_;
    QString sendingTo_;
    bool sendingCamera_ = false;
    bool sendingMicrophone_ = false;
    bool microphoneReady_ = false;
    int localWidth_ = 0;
    int localHeight_ = 0;
    int localFps_ = 0;
    unsigned generation_ = 0;
    std::atomic<unsigned> controlGeneration_{0};
    std::atomic<bool> sendingReady_{false};
    std::string host_;
    int port_ = 0;
};

}
