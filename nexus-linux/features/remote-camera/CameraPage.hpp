#pragma once

#include "CameraDecoder.hpp"
#include "Page.hpp"
#include "ui/Ui.hpp"

#include <atomic>
#include <QStackedWidget>

#include <memory>

class QLabel;
class QPushButton;

namespace nexus {

class CameraPreview;
class PhoneMedia;
class Session;

class CameraPage : public Page {
    Q_OBJECT

public:
    CameraPage(Session* session, PhoneMedia* media, QWidget* parent);

    QString title() const override { return "Remote camera"; }
    QString section() const override { return "phone"; }
    QString tab() const override { return "media"; }
    QString featureKey() const override { return "camera"; }
    Pick pick() const override { return Pick::Phones; }
    void select(const QString& id) override;
    Glyph glyph() const override { return Glyph::Camera; }
    QWidget* detail() override { return detail_; }
    void render() override;

private:
    Session* session_;
    PhoneMedia* media_;
    QWidget* detail_ = nullptr;
    ActionRow row_;
    Switch* previewSwitch_ = nullptr;
    QLabel* install_ = nullptr;
    QPushButton* start_ = nullptr;
    QPushButton* stop_ = nullptr;
    // Why Start could not ask the phone, under the camera's row.
    QString error_;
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
