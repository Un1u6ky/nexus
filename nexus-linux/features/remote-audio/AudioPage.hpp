#pragma once

#include "Page.hpp"
#include "ui/Ui.hpp"
#include "PipeWireMicrophone.hpp"

#include <QStackedWidget>

#include <atomic>
#include <memory>

class QLabel;
class QPushButton;

namespace nexus {

class LevelMeter;
class PhoneMedia;
class Session;

class AudioPage : public Page {
    Q_OBJECT

public:
    AudioPage(Session* session, PhoneMedia* media, QWidget* parent);

    QString title() const override { return "Microphone"; }
    QString section() const override { return "media"; }
    QString tab() const override { return "microphone"; }
    QString featureKey() const override { return "microphone"; }
    Pick pick() const override { return Pick::Media; }
    void select(const QString& id) override;
    Glyph glyph() const override { return Glyph::Microphone; }
    QWidget* detail() override { return detail_; }
    void render() override;
    // Browser microphone from Nexus Web shares this Nexus Microphone source.
    void pushWebMicrophone(const std::int16_t* samples, std::size_t count);
    void resetWebMicrophone();

private:
    Session* session_;
    PhoneMedia* media_;
    QWidget* detail_ = nullptr;
    ActionRow row_;
    // Why Start could not ask the phone, under the microphone's row.
    QString error_;
    QPushButton* start_ = nullptr;
    QPushButton* stop_ = nullptr;
    LevelMeter* meter_ = nullptr;
    std::unique_ptr<PipeWireMicrophone> microphone_;
    std::atomic<double> level_{0};
};

}
