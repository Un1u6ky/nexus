#pragma once

#include "Page.hpp"
#include "ui/Ui.hpp"
#include "PipeWireSound.hpp"

#include <QString>

#include <atomic>
#include <functional>
#include <mutex>
#include <optional>

class QLabel;
class QPushButton;

namespace nexus {

class Session;

// Sound on phone: what this computer plays goes to a phone, and a phone's sound plays here.
// One stream at a time, in one direction, as the core allows.
class SoundPage : public Page {
    Q_OBJECT

public:
    SoundPage(Session* session, QWidget* parent);
    ~SoundPage() override;

    QString title() const override { return "Sound"; }
    QString section() const override { return "media"; }
    QString tab() const override { return "sound"; }
    QString featureKey() const override { return "sound"; }
    Glyph glyph() const override { return Glyph::Headphones; }
    Pick pick() const override { return Pick::Media; }
    void select(const QString& id) override { if (selected_ != id) { selected_ = id; sendNote_.clear(); } }
    QWidget* detail() override { return detail_; }
    void render() override;
    // Nexus Web listens to this computer's sound, sharing the phone capture when it runs.
    void startWebSound(std::function<void(std::uint64_t, const std::uint8_t*, std::size_t)> samples, std::function<void(QString)> failed);
    void stopWebSound();
    void setWebMute(bool on);

private:
    void dispatchSamples(std::uint64_t timestamp, const std::uint8_t* bytes, std::size_t length);
    void captureFailed();
    void start();
    void stopSending(const QString& reason);
    void opened(const QString& id, int sampleRate, int channels);
    void stopped(const QString& reason);
    // Mutes this computer while its sound plays on the phone and the switch is on; see StreamMute.
    void applyMute();

    Session* session_;
    QWidget* detail_ = nullptr;
    ActionRow sendRow_;
    ActionRow playRow_;
    Switch* mute_ = nullptr;
    QLabel* muteTitle_ = nullptr;
    bool muteHere_ = false;
    std::optional<bool> remembered_;
    QPushButton* start_ = nullptr;
    QPushButton* stop_ = nullptr;
    QPushButton* stopPlaying_ = nullptr;
    QString selected_;
    QString sendingTo_;
    QString sendNote_;
    QString playingFrom_;
    QString playNote_;
    unsigned captureGeneration_ = 0;
    SoundCapture capture_;
    SoundPlayer player_;
    std::mutex webLock_;
    std::function<void(std::uint64_t, const std::uint8_t*, std::size_t)> webSamples_;
    std::function<void(QString)> webFailed_;
    std::atomic<bool> phoneActive_{false};
    bool webActive_ = false;
    bool webMute_ = false;
    unsigned webGeneration_ = 0;
};

}
