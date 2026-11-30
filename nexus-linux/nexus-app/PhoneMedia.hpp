#pragma once

#include <QObject>
#include <QString>

#include <cstdint>
#include <functional>
#include <vector>

struct NexusMediaC;

namespace nexus {

class Session;
struct Device;

// The one media session with a phone that the camera and microphone pages share, as on Windows:
// starting or stopping one side leaves the other running.
class PhoneMedia : public QObject {
    Q_OBJECT

public:
    explicit PhoneMedia(Session* session, QObject* parent = nullptr);
    ~PhoneMedia() override;

    std::vector<const Device*> phones() const;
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

    QString cameraConnection;
    QString audioConnection;
    QString cameraState;
    QString microphoneState;
    QString notice;
    // Which start the notice belongs to, camera or audio: it shows under that row.
    QString noticeFor;
    // Why the camera or the microphone cannot start with this phone now, or empty when it can be asked.
    QString whyNot(const QString& id) const;

    // Called on the core's media thread; the bytes are valid only during the call.
    std::function<void(const std::uint8_t*, std::size_t, bool keyframe, std::uint64_t timestampUs)> onVideo;
    std::function<void(const std::int16_t*, std::size_t)> onAudio;
    std::function<void()> onCameraStopped;
    std::function<void()> onAudioStarted;
    std::function<void()> onAudioStopped;

signals:
    void changed();

private:
    void apply(int kind, std::uint32_t width, std::uint32_t height, std::uint32_t fps, std::uint32_t sampleRate, std::uint32_t channels);
    void reconcile();
    const Device* target(const QString& id) const;

    Session* session_;
    QString cameraSelection_;
    QString audioSelection_;
    bool cameraWanted_ = false;
    bool audioWanted_ = false;
    std::string host_;
    int port_ = 0;
};

}
