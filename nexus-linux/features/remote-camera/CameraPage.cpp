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
    side_ = new QWidget(parent);
    auto* sideColumn = new QVBoxLayout(side_);
    sideColumn->setContentsMargins(0, 0, 0, 0);
    phones_ = new DeviceListWidget(side_);
    sideColumn->addWidget(phones_, 1);
    connect(phones_, &DeviceListWidget::picked, media_, &PhoneMedia::selectCamera);

    detail_ = new QStackedWidget(parent);
    auto* empty = new QWidget(detail_);
    auto* emptyColumn = new QVBoxLayout(empty);
    emptyColumn->addStretch();
    auto* emptyTitle = pageTitle("Remote camera", empty);
    emptyTitle->setAlignment(Qt::AlignCenter);
    auto* emptyHint = noteLabel("No trusted phone is on this network.", empty);
    emptyHint->setAlignment(Qt::AlignCenter);
    emptyColumn->addWidget(emptyTitle);
    emptyColumn->addWidget(emptyHint);
    emptyColumn->addStretch();
    detail_->addWidget(empty);

    auto* panel = new QWidget(detail_);
    auto* column = new QVBoxLayout(panel);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    name_ = pageTitle("", panel);
    connection_ = noteLabel("", panel);
    state_ = noteLabel("", panel);
    notice_ = errorLabel(panel);
    column->addWidget(name_);
    column->addWidget(connection_);
    column->addWidget(state_);
    column->addWidget(notice_);
    auto* buttons = new QHBoxLayout;
    start_ = accentButton("Start", panel);
    stop_ = button("Stop", panel);
    previewButton_ = button("Show preview", panel);
    buttons->addWidget(start_);
    buttons->addWidget(stop_);
    buttons->addWidget(previewButton_);
    buttons->addStretch();
    column->addLayout(buttons);
    previewOff_ = noteLabel("Preview is off. Apps that use Nexus Camera still get the picture.", panel);
    column->addWidget(previewOff_);
    preview_ = new CameraPreview(panel);
    preview_->hide();
    column->addWidget(preview_, 1);
    column->addStretch();
    detail_->addWidget(panel);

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
        stopped_.store(false);
        media_->startCamera();
    });
    // Stop takes the picture away at once instead of leaving the last frame until the phone answers.
    connect(stop_, &QPushButton::clicked, this, [this] {
        stopped_.store(true);
        ++generation_;
        stale_ = true;
        pacer_.reset();
        preview_->clear();
        decoder_->reset();
        media_->stopCamera();
    });
    connect(previewButton_, &QPushButton::clicked, this, [this] {
        previewOn_ = !previewOn_;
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

void CameraPage::render() {
    std::vector<ListRow> rows;
    for (const auto* phone : media_->phones()) {
        rows.push_back({QString::fromStdString(phone->id), QString::fromStdString(phone->name), phone->platform == "ios" ? "iPhone" : "Android", QString::fromStdString(phone->platform)});
    }
    phones_->setRows(rows, media_->cameraSelection());
    const auto selected = std::find_if(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == media_->cameraSelection(); });
    if (selected == rows.end()) {
        detail_->setCurrentIndex(0);
        return;
    }
    detail_->setCurrentIndex(1);
    name_->setText(selected->name);
    connection_->setText(L::f("Connection: %@", L::t(media_->cameraConnection)));
    state_->setText(L::t(media_->cameraState));
    QString notice = media_->notice;
    if (notice.isEmpty() && !decoder_->cameraInstalled()) {
        notice = "Nexus Camera is not installed. Run Scripts/install-deps.sh once, then restart.";
    }
    notice_->setText(L::t(notice));
    notice_->setVisible(!notice.isEmpty());
    start_->setEnabled(media_->canStartCamera());
    stop_->setEnabled(media_->cameraConnection != "Not connected");
    previewButton_->setText(L::t(previewOn_ ? "Hide preview" : "Show preview"));
    previewOff_->setVisible(!previewOn_);
    preview_->setVisible(previewOn_);
}

}
