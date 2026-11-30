#include "SoundPage.hpp"

#include "L.hpp"
#include "PhoneRows.hpp"
#include "StreamMute.hpp"

#include <QFile>
#include <QHBoxLayout>
#include <QProcess>
#include <QLabel>
#include <QMetaObject>
#include <QPushButton>
#include <QScrollArea>
#include <QVBoxLayout>

namespace nexus {

SoundPage::SoundPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    // It stands under the camera and the microphone on Phone › Camera and sound, in their scroll.
    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);

    column->setSpacing(0);
    // This computer's sound on the phone, with the switch that mutes it here meanwhile, as on the Mac.
    sendRow_ = listRow("PC sound → phone", Glyph::Speaker, QColor(0xFF, 0x9F, 0x0A), detail_);
    start_ = button("Start");
    stop_ = button("Stop");
    sendRow_.controls->addWidget(start_);
    sendRow_.controls->addWidget(stop_);
    mute_ = new Switch;
    QFile muteFile(session_->dataDir() + "/sound-on-phone.txt");
    if (muteFile.open(QIODevice::ReadOnly)) {
        muteHere_ = muteFile.readAll().trimmed() == "mute";
    }
    mute_->setChecked(muteHere_);
    auto* muteLine = new QHBoxLayout;
    muteLine->addWidget(label("Mute this PC while the phone plays", sendRow_.frame), 1);
    muteLine->addWidget(mute_);
    sendRow_.below->addLayout(muteLine);
    column->addWidget(sendRow_.frame);
    connect(mute_, &Switch::toggled, this, [this](bool on) {
        muteHere_ = on;
        QFile file(session_->dataDir() + "/sound-on-phone.txt");
        if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            file.write(on ? "mute" : "play");
        }
        applyMute();
    });

    // A phone's sound here.
    playRow_ = listRow("Phone sound → PC", Glyph::Headphones, QColor(0x7D, 0x7A, 0xFF), detail_);
    separate(playRow_.frame);
    stopPlaying_ = button("Stop");
    playRow_.controls->addWidget(stopPlaying_);
    column->addWidget(playRow_.frame);

    capture_.onSamples = [this](std::uint64_t timestampUs, const std::uint8_t* bytes, std::size_t length) {
        session_->sendStream(timestampUs, bytes, length);
    };
    session_->setStreamHandler([this](const NexusMediaC& event) {
        if (event.kind == NEXUS_MEDIA_STREAM_AUDIO) {
            // Phone sound goes straight to the player; only the start and the end touch the page.
            player_.push(event.bytes, event.len);
            return;
        }
        if (event.kind == NEXUS_MEDIA_STREAM_OPENED) {
            const int rate = static_cast<int>(event.sample_rate);
            const int channels = static_cast<int>(event.channels);
            QMetaObject::invokeMethod(this, [this, rate, channels] { opened(rate, channels); }, Qt::QueuedConnection);
        } else {
            const QString reason = QString::fromUtf8(reinterpret_cast<const char*>(event.bytes), static_cast<qsizetype>(event.len));
            QMetaObject::invokeMethod(this, [this, reason] { stopped(reason); }, Qt::QueuedConnection);
        }
    });

    connect(start_, &QPushButton::clicked, this, &SoundPage::start);
    connect(stop_, &QPushButton::clicked, this, [this] {
        session_->stopStream();
        stopSending({});
    });
    connect(stopPlaying_, &QPushButton::clicked, this, [this] {
        session_->stopStream();
        stopped({});
    });
}

SoundPage::~SoundPage() {
    session_->setStreamHandler({});
    capture_.stop();
    sendingTo_.clear();
    applyMute();
    player_.close();
}

void SoundPage::applyMute() {
    switch (nextMuteStep(!sendingTo_.isEmpty(), muteHere_, remembered_)) {
    case MuteStep::Mute: {
        QProcess get;
        get.start("wpctl", {"get-volume", "@DEFAULT_AUDIO_SINK@"});
        get.waitForFinished(1500);
        remembered_ = get.readAllStandardOutput().contains("MUTED");
        QProcess::execute("wpctl", {"set-mute", "@DEFAULT_AUDIO_SINK@", "1"});
        break;
    }
    case MuteStep::Restore:
        QProcess::execute("wpctl", {"set-mute", "@DEFAULT_AUDIO_SINK@", *remembered_ ? "1" : "0"});
        remembered_.reset();
        break;
    case MuteStep::None:
        break;
    }
}

void SoundPage::start() {
    if (!sendingTo_.isEmpty()) {
        return;
    }
    // Play is never grey: pressed while the phone is away, it says why under the row.
    const auto rows = phoneRows(session_, {"media-streaming"});
    const Device* phone = std::any_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; }) ? session_->device(selected_) : nullptr;
    if (phone == nullptr) {
        sendNote_ = selected_.isEmpty() ? "Add a device on the Devices page first." : session_->device(selected_) != nullptr && session_->device(selected_)->online
            ? "This phone does not take this PC's sound." : "The phone is not on this network.";
        render();
        return;
    }
    if (player_.playing()) {
        // One stream at a time: the phone's sound stops before this computer's starts.
        session_->stopStream();
        stopped({});
    }
    sendNote_.clear();
    if (!session_->openStream(selected_)) {
        sendNote_ = session_->status().isEmpty() ? QString("The phone did not take the sound.") : session_->status();
        render();
        return;
    }
    if (!capture_.start()) {
        session_->stopStream();
        sendNote_ = "Linux did not start sound capture.";
        render();
        return;
    }
    sendingTo_ = QString::fromStdString(phone->name);
    applyMute();
    render();
}

void SoundPage::stopSending(const QString& reason) {
    capture_.stop();
    sendingTo_.clear();
    applyMute();
    sendNote_ = reason == "stop" ? QString() : reason;
    render();
}

void SoundPage::opened(int sampleRate, int channels) {
    // The event names no device, so the sender is the phone that speaks the feature.
    const auto phones = session_->peers("media-streaming", true);
    playingFrom_ = phones.empty() ? L::t("The phone") : QString::fromStdString(phones.front()->name);
    playNote_.clear();
    if (!player_.open(sampleRate, channels)) {
        session_->stopStream();
        playingFrom_.clear();
        playNote_ = "Linux did not start the sound.";
    }
    render();
}

void SoundPage::stopped(const QString& reason) {
    if (!sendingTo_.isEmpty()) {
        stopSending(reason);
        return;
    }
    player_.close();
    playingFrom_.clear();
    playNote_ = reason == "stop" ? QString() : reason;
    render();
}

void SoundPage::render() {
    sendRow_.state->setText(!sendingTo_.isEmpty() ? L::f("Playing on %@", sendingTo_) : L::t("The phone and its headphones work as a speaker."));
    setRowError(sendRow_, sendNote_.isEmpty() ? QString() : L::t(sendNote_));
    start_->setVisible(sendingTo_.isEmpty());
    stop_->setVisible(!sendingTo_.isEmpty());
    playRow_.state->setText(!playingFrom_.isEmpty() ? L::f("Playing the sound of %@", playingFrom_) : L::t("Nothing is playing from a phone."));
    setRowError(playRow_, playNote_.isEmpty() ? QString() : L::t(playNote_));
    stopPlaying_->setVisible(!playingFrom_.isEmpty());
}

}
