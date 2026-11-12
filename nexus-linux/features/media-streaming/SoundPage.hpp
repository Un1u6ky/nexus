#pragma once

#include "Page.hpp"
#include "PipeWireSound.hpp"

#include <QString>

class QLabel;
class QPushButton;

namespace nexus {

class DeviceListWidget;
class Session;

// Sound on phone: what this computer plays goes to a phone, and a phone's sound plays here.
// One stream at a time, in one direction, as the core allows.
class SoundPage : public Page {
    Q_OBJECT

public:
    SoundPage(Session* session, QWidget* parent);
    ~SoundPage() override;

    QString title() const override { return "Sound on phone"; }
    Glyph glyph() const override { return Glyph::Headphones; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void render() override;

private:
    void start();
    void stopSending(const QString& reason);
    void opened(int sampleRate, int channels);
    void stopped(const QString& reason);

    Session* session_;
    QWidget* side_ = nullptr;
    QWidget* detail_ = nullptr;
    DeviceListWidget* phones_ = nullptr;
    QLabel* sendState_ = nullptr;
    QLabel* playState_ = nullptr;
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
