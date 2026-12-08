#pragma once

#include "Page.hpp"
#include "ui/Ui.hpp"
#include "PipeWireSound.hpp"

#include <QString>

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

    QString title() const override { return "Sound on phone"; }
    QString section() const override { return "phone"; }
    QString tab() const override { return "media"; }
    QString featureKey() const override { return "sound"; }
    Glyph glyph() const override { return Glyph::Headphones; }
    Pick pick() const override { return Pick::Phones; }
    void select(const QString& id) override { selected_ = id; }
    QWidget* detail() override { return detail_; }
    void render() override;

private:
    void start();
    void stopSending(const QString& reason);
    void opened(int sampleRate, int channels);
    void stopped(const QString& reason);
    // Mutes this computer while its sound plays on the phone and the switch is on; see StreamMute.
    void applyMute();

    Session* session_;
    QWidget* detail_ = nullptr;
    ActionRow sendRow_;
    ActionRow playRow_;
    Switch* mute_ = nullptr;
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
    SoundCapture capture_;
    SoundPlayer player_;
};

}
