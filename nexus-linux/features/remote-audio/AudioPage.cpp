#include "AudioPage.hpp"

#include "PhoneMedia.hpp"
#include "Session.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QHBoxLayout>
#include <QLabel>
#include <QPainter>

#include <algorithm>
#include <cmath>
#include <QPainterPath>
#include <QPushButton>
#include <QTimer>
#include <QVBoxLayout>

namespace nexus {

// The microphone level as a row of squares, as on Windows: green, the last ones red above 0.85.
class LevelMeter : public QWidget {
public:
    explicit LevelMeter(QWidget* parent) : QWidget(parent) { setFixedSize(kBlocks * 14, 10); }
    void setLevel(double level) {
        if (std::abs(level - level_) > 0.005) {
            level_ = level;
            update();
        }
    }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        QColor off = palette().color(QPalette::WindowText);
        off.setAlphaF(0.14);
        const int lit = static_cast<int>(std::lround(std::clamp(level_, 0.0, 1.0) * kBlocks));
        for (int index = 0; index < kBlocks; ++index) {
            const bool hot = index >= static_cast<int>(kBlocks * 0.85);
            const QColor color = index < lit ? (hot ? QColor(220, 60, 60) : QColor(60, 180, 90)) : off;
            QPainterPath block;
            block.addRoundedRect(QRectF(index * 14, 0, 10, 10), 2, 2);
            painter.fillPath(block, color);
        }
    }

private:
    static constexpr int kBlocks = 20;
    double level_ = 0;
};

AudioPage::AudioPage(Session* session, PhoneMedia* media, QWidget* parent) : Page(parent), session_(session), media_(media) {
    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(0);
    row_ = listRow("Microphone → Nexus Microphone", Glyph::Microphone, QColor(0xFF, 0x3B, 0x30), detail_);
    start_ = button("Start", row_.frame);
    stop_ = button("Stop", row_.frame);
    row_.controls->addWidget(start_);
    row_.controls->addWidget(stop_);
    meter_ = new LevelMeter(row_.frame);
    row_.below->addWidget(meter_);
    column->addWidget(row_.frame);
    connect(start_, &QPushButton::clicked, this, [this] {
        // Start is never grey: pressed while the phone is away, it says why under the row.
        error_ = media_->whyNot(media_->audioSelection(), false);
        if (!error_.isEmpty()) {
            render();
            return;
        }
        media_->startAudio();
    });
    connect(stop_, &QPushButton::clicked, this, [this] { error_.clear(); media_->stopAudio(); });
    connect(media_, &PhoneMedia::changed, this, &AudioPage::render);

    // The source is there for as long as Nexus runs, like the Mac's Nexus Microphone.
    microphone_ = std::make_unique<PipeWireMicrophone>();
    microphone_->open();
    media_->onAudio = [this](const std::int16_t* samples, std::size_t count) {
        level_.store(microphoneLevel(samples, count));
        microphone_->push(samples, count);
    };
    media_->onAudioStopped = [this] {
        microphone_->reset();
        level_.store(0);
    };
    auto* timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, [this] {
        meter_->setLevel(media_->audioConnection == "Connected" ? level_.load() : 0);
    });
    timer->start(50);
}

void AudioPage::select(const QString& id) {
    // A new Start uses the Media toolbar selection; Stop uses the live session.
    if (id != media_->audioSelection()) {
        error_.clear();
        media_->selectAudio(id);
    }
}

void AudioPage::pushWebMicrophone(const std::int16_t* samples, std::size_t count) {
    if (microphone_ && microphone_->isOpen()) {
        microphone_->push(samples, count);
    }
}

void AudioPage::resetWebMicrophone() {
    if (microphone_) {
        microphone_->reset();
    }
}

void AudioPage::render() {
    const QString& connection = media_->audioConnection;
    const bool sending = media_->sendingMicrophone();
    const bool pending = media_->audioPending();
    const bool on = connection == "Connected" && !sending && !pending;
    QString state = sending ? L::f("Sending to %@", media_->sendingName()) :
        pending || connection == "Connecting" ? L::t("Connecting") : on ? L::t(media_->microphoneState) : L::t("Off");
    // Linux has its own Nexus Microphone through PipeWire: nothing to install.
    if (on && microphone_->isOpen()) {
        state += " · " + L::f("System input: %@", "Nexus Microphone");
    }
    row_.state->setText(state);
    const bool running = sending || pending || connection != "Not connected";
    start_->setVisible(!running);
    stop_->setVisible(running);
    if (running) {
        error_.clear();
    }
    const QString notice = !error_.isEmpty() ? error_ : !media_->microphoneDirectError.isEmpty() ? media_->microphoneDirectError : !media_->microphoneSendingError.isEmpty() ? media_->microphoneSendingError : media_->noticeFor == "audio" ? media_->notice : QString();
    setRowError(row_, notice.isEmpty() ? QString() : L::t(notice));
    meter_->setVisible(on);
}

}
