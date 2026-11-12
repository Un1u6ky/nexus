#pragma once

#include "CameraDecoder.hpp"
#include "Page.hpp"

#include <atomic>
#include <QStackedWidget>

#include <memory>

class QLabel;
class QPushButton;

namespace nexus {

class CameraPreview;
class DeviceListWidget;
class PhoneMedia;
class Session;

class CameraPage : public Page {
    Q_OBJECT

public:
    CameraPage(Session* session, PhoneMedia* media, QWidget* parent);

    QString title() const override { return "Remote camera"; }
    QString group() const override { return "Phone"; }
    Glyph glyph() const override { return Glyph::Camera; }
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
    QLabel* previewOff_ = nullptr;
    QPushButton* start_ = nullptr;
    QPushButton* stop_ = nullptr;
    QPushButton* previewButton_ = nullptr;
    CameraPreview* preview_ = nullptr;
    std::unique_ptr<CameraDecoder> decoder_;
    FramePacer pacer_;
    bool previewOn_ = false;
    // Read by the decoder thread when a frame is made.
    std::atomic<quint64> generation_{0};
    double lastFrameMs_ = 0;
    bool stale_ = true;
    // Stop was pressed: video still on its way is dropped until the camera starts again.
    std::atomic<bool> stopped_{false};
};

}
