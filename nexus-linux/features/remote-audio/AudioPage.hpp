#pragma once

#include "Page.hpp"
#include "PipeWireMicrophone.hpp"

#include <QStackedWidget>

#include <atomic>
#include <memory>

class QLabel;
class QPushButton;

namespace nexus {

class DeviceListWidget;
class LevelMeter;
class PhoneMedia;
class Session;

class AudioPage : public Page {
    Q_OBJECT

public:
    AudioPage(Session* session, PhoneMedia* media, QWidget* parent);

    QString title() const override { return "Remote audio"; }
    QString group() const override { return "Phone"; }
    Glyph glyph() const override { return Glyph::Microphone; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void render() override;

private:
    Session* session_;
    PhoneMedia* media_;
    QWidget* side_ = nullptr;
    QStackedWidget* detail_ = nullptr;
    DeviceListWidget* phones_ = nullptr;
    QLabel* name_ = nullptr;
    QLabel* connection_ = nullptr;
    QLabel* state_ = nullptr;
    QLabel* notice_ = nullptr;
    QPushButton* start_ = nullptr;
    QPushButton* stop_ = nullptr;
    LevelMeter* meter_ = nullptr;
    std::unique_ptr<PipeWireMicrophone> microphone_;
    std::atomic<double> level_{0};
};

}
