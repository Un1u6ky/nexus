#include "AudioPage.hpp"

#include "PhoneMedia.hpp"
#include "Session.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QHBoxLayout>
#include <QLabel>
#include <QPainter>
#include <QPainterPath>
#include <QPushButton>
#include <QTimer>
#include <QVBoxLayout>

namespace nexus {

// The microphone level, green, red above 0.85, as on Windows.
class LevelMeter : public QWidget {
public:
    explicit LevelMeter(QWidget* parent) : QWidget(parent) {
        setFixedHeight(12);
        setMaximumWidth(360);
    }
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
        QColor track = palette().color(QPalette::WindowText);
        track.setAlphaF(0.12);
        QPainterPath back;
        back.addRoundedRect(rect(), 6, 6);
        painter.fillPath(back, track);
        if (level_ > 0) {
            QPainterPath fill;
            fill.addRoundedRect(QRectF(0, 0, width() * level_, height()), 6, 6);
            painter.fillPath(fill, level_ > 0.85 ? QColor(220, 60, 60) : QColor(60, 180, 90));
        }
    }

private:
    double level_ = 0;
};

AudioPage::AudioPage(Session* session, PhoneMedia* media, QWidget* parent) : Page(parent), session_(session), media_(media) {
    side_ = new QWidget(parent);
    auto* sideColumn = new QVBoxLayout(side_);
    sideColumn->setContentsMargins(0, 0, 0, 0);
    phones_ = new DeviceListWidget(side_);
    sideColumn->addWidget(phones_, 1);
    connect(phones_, &DeviceListWidget::picked, media_, &PhoneMedia::selectAudio);

    detail_ = new QStackedWidget(parent);
    auto* empty = new QWidget(detail_);
    auto* emptyColumn = new QVBoxLayout(empty);
    emptyColumn->addStretch();
    auto* emptyTitle = pageTitle("Remote audio", empty);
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
    meter_ = new LevelMeter(panel);
    column->addWidget(name_);
    column->addWidget(connection_);
    column->addWidget(state_);
    column->addWidget(meter_);
    column->addWidget(notice_);
    auto* buttons = new QHBoxLayout;
    start_ = accentButton("Start", panel);
    stop_ = button("Stop", panel);
    buttons->addWidget(start_);
    buttons->addWidget(stop_);
    buttons->addStretch();
    column->addLayout(buttons);
    column->addStretch();
    detail_->addWidget(panel);
    connect(start_, &QPushButton::clicked, media_, &PhoneMedia::startAudio);
    connect(stop_, &QPushButton::clicked, media_, &PhoneMedia::stopAudio);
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

void AudioPage::render() {
    std::vector<ListRow> rows;
    for (const auto* phone : media_->phones()) {
        rows.push_back({QString::fromStdString(phone->id), QString::fromStdString(phone->name), phone->platform == "ios" ? "iPhone" : "Android", QString::fromStdString(phone->platform)});
    }
    phones_->setRows(rows, media_->audioSelection());
    const auto selected = std::find_if(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == media_->audioSelection(); });
    if (selected == rows.end()) {
        detail_->setCurrentIndex(0);
        return;
    }
    detail_->setCurrentIndex(1);
    name_->setText(selected->name);
    connection_->setText(L::f("Connection: %@", L::t(media_->audioConnection)));
    QString state = L::t(media_->microphoneState);
    if (microphone_->isOpen() && media_->audioConnection == "Connected") {
        state += "\n" + L::f("System input: %@", "Nexus Microphone");
    }
    state_->setText(state);
    notice_->setText(L::t(media_->notice));
    notice_->setVisible(!media_->notice.isEmpty());
    start_->setEnabled(media_->canStartAudio());
    stop_->setEnabled(media_->audioConnection != "Not connected");
}

}
