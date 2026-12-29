#include "CameraPage.hpp"

#include "PhoneMedia.hpp"
#include "Session.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QDateTime>
#include <QElapsedTimer>
#include <QHBoxLayout>
#include <QLabel>
#include <QPainter>
#include <QPointer>
#include <QPushButton>
#include <QTimer>
#include <QVBoxLayout>

namespace nexus {

// The phone picture, fitted into the panel.
class CameraPreview : public QWidget {
public:
    explicit CameraPreview(QWidget* parent) : QWidget(parent) { setMinimumHeight(280); }
    void show(const QImage& image) {
        image_ = image;
        update();
    }
    void clear() {
        image_ = QImage();
        update();
    }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        painter.fillRect(rect(), Qt::black);
        if (image_.isNull()) {
            return;
        }
        const QSize size = image_.size().scaled(this->size(), Qt::KeepAspectRatio);
        const QRect target(QPoint((width() - size.width()) / 2, (height() - size.height()) / 2), size);
        painter.setRenderHint(QPainter::SmoothPixmapTransform);
        painter.drawImage(target, image_);
    }

private:
    QImage image_;
};

namespace {

double monotonicMs() {
    static QElapsedTimer clock = [] {
        QElapsedTimer started;
        started.start();
        return started;
    }();
    return static_cast<double>(clock.nsecsElapsed()) / 1e6;
}

}

CameraPage::CameraPage(Session* session, PhoneMedia* media, QWidget* parent) : Page(parent), session_(session), media_(media) {
    // The Camera tab, as on the Mac: Camera with Start, Preview under it, the picture below.
    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(0);
    row_ = listRow("Camera", Glyph::Camera, QColor(0xFF, 0x45, 0x5A), detail_);
    start_ = button("Start", row_.frame);
    stop_ = button("Stop", row_.frame);
    row_.controls->addWidget(start_);
    row_.controls->addWidget(stop_);
    // Without v4l2loopback other apps get no Nexus Camera; the line says what to do.
    install_ = noteLabel("", row_.frame);
    row_.below->addWidget(install_);
    previewSwitch_ = new Switch;
    auto* previewLine = new QHBoxLayout;
    previewLine->addWidget(label("Preview", row_.frame), 1);
    previewLine->addWidget(previewSwitch_);
    row_.below->addLayout(previewLine);
    preview_ = new CameraPreview(row_.frame);
    preview_->hide();
    row_.below->addWidget(preview_);
    column->addWidget(row_.frame);

    decoder_ = std::make_unique<CameraDecoder>();
    QPointer<CameraPreview> target = preview_;
    decoder_->onPreview = [this, target](QImage image, double captureMs) {
        // Marked on the decoder thread, as the frame is made: a stop or a silence after this
        // moment drops it. Marked later, on the window thread, a frame decoded just before a stop
        // took the new mark and stayed frozen on screen.
        const quint64 generation = generation_.load();
        QMetaObject::invokeMethod(this, [this, target, image, captureMs, generation] {
            if (!previewOn_ || target.isNull() || generation != generation_.load() || stopped_.load() || stale_) {
                return;
            }
            const double now = monotonicMs();
            const double due = pacer_.due(now, captureMs);
            // A precise timer: the default one may fire 5% late, which made the frames jitter.
            QTimer::singleShot(static_cast<int>(std::max(0.0, due - now)), Qt::PreciseTimer, this, [this, target, image, generation] {
                // A frame that was on its way when the camera stopped is not shown.
                if (previewOn_ && !target.isNull() && generation == generation_.load() && !stopped_.load() && !stale_) {
                    target->show(image);
                }
            });
        }, Qt::QueuedConnection);
    };
    media_->onVideo = [this](const std::uint8_t* data, std::size_t size, bool keyframe, std::uint64_t timestampUs) {
        // After Stop, what the phone still sends on its way out is not shown: it froze the last frame.
        if (stopped_.load()) {
            return;
        }
        decoder_->push(data, size, keyframe, timestampUs);
        QMetaObject::invokeMethod(this, [this] {
            lastFrameMs_ = monotonicMs();
            stale_ = false;
        }, Qt::QueuedConnection);
    };
    media_->onCameraStarted = [this] {
        stopped_.store(false);
        stale_ = false;
        lastFrameMs_ = monotonicMs();
        ++generation_;
    };
    media_->onCameraStopped = [this] {
        // Stopped from the phone or by a lost connection: the same as Stop here, until Start.
        stopped_.store(true);
        ++generation_;
        stale_ = true;
        decoder_->reset();
        pacer_.reset();
        preview_->clear();
    };
    // When frames stop coming, the last picture does not stay frozen: the preview and
    // Nexus Camera go black until the phone sends again.
    auto* watchdog = new QTimer(this);
    connect(watchdog, &QTimer::timeout, this, [this] {
        if (!stale_ && monotonicMs() - lastFrameMs_ > 1000) {
            stale_ = true;
            ++generation_;
            pacer_.reset();
            preview_->clear();
            decoder_->blank();
        }
    });
    watchdog->start(250);

    connect(start_, &QPushButton::clicked, this, [this] {
        // Start is never grey: pressed while the phone is away, it says why under the row.
        error_ = media_->whyNot(media_->cameraSelection(), true);
        if (!error_.isEmpty()) {
            render();
            return;
        }
        stopped_.store(false);
        media_->startCamera();
    });
    // Stop takes the picture away at once instead of leaving the last frame until the phone answers.
    connect(stop_, &QPushButton::clicked, this, [this] {
        error_.clear();
        if (media_->sendingCamera()) {
            media_->stopSending(true);
            return;
        }
        stopped_.store(true);
        ++generation_;
        stale_ = true;
        pacer_.reset();
        preview_->clear();
        decoder_->reset();
        media_->stopCamera();
    });
    connect(previewSwitch_, &Switch::toggled, this, [this](bool on) {
        previewOn_ = on;
        decoder_->setPreview(previewOn_);
        pacer_.reset();
        if (!previewOn_) {
            ++generation_;
            preview_->clear();
        }
        render();
    });
    connect(media_, &PhoneMedia::changed, this, &CameraPage::render);
}

void CameraPage::select(const QString& id) {
    // A new Start uses the Media toolbar selection; Stop uses the live session.
    if (id != media_->cameraSelection()) {
        error_.clear();
        media_->selectCamera(id);
    }
}

void CameraPage::render() {
    const QString& connection = media_->cameraConnection;
    const bool sending = media_->sendingCamera();
    const bool pending = media_->cameraPending();
    const bool on = connection == "Connected" && !sending && !pending;
    row_.state->setText(sending ? L::f("Sending to %@", media_->sendingName()) :
        pending || connection == "Connecting" ? L::t("Connecting") : on ? L::t(media_->cameraState) : L::t("Off"));
    const bool running = sending || pending || connection != "Not connected";
    start_->setVisible(!running);
    stop_->setVisible(running);
    if (running) {
        error_.clear();
    }
    const QString notice = !error_.isEmpty() ? error_ : !media_->cameraDirectError.isEmpty() ? media_->cameraDirectError : !media_->cameraSendingError.isEmpty() ? media_->cameraSendingError : media_->noticeFor == "camera" ? media_->notice : QString();
    setRowError(row_, notice.isEmpty() ? QString() : L::t(notice));
    const bool installed = decoder_->cameraInstalled();
    install_->setText(installed ? QString() : L::t("Nexus Camera is not installed. Install it in Settings › Drivers and plug-ins."));
    install_->setVisible(!installed && !sending);
    previewSwitch_->setEnabled(on);
    preview_->setVisible(on && previewOn_);
    preview_->setMinimumHeight(on && previewOn_ ? 280 : 0);
}

}
