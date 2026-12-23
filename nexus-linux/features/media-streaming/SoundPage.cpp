#include "SoundPage.hpp"

#include "L.hpp"
#include "Session.hpp"
#include "Uuid.hpp"
#include "StreamMute.hpp"

#include <algorithm>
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
    // The Sound tab shows sending and receiving together.
    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(0);
    // This computer's sound on the selected device, with the switch that mutes it here meanwhile.
    sendRow_ = listRow("", Glyph::Speaker, QColor(0xFF, 0x9F, 0x0A), detail_);
    start_ = button("Start");
    stop_ = button("Stop");
    sendRow_.controls->addWidget(start_);
    sendRow_.controls->addWidget(stop_);
    mute_ = new Switch;
    QFile muteFile(Session::dataDirectory() + "/sound-on-phone.txt");
    if (muteFile.open(QIODevice::ReadOnly)) {
        muteHere_ = muteFile.readAll().trimmed() == "mute";
    }
    mute_->setChecked(muteHere_);
    auto* muteLine = new QHBoxLayout;
    muteTitle_ = label("", sendRow_.frame);
    muteLine->addWidget(muteTitle_, 1);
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

    // Another device's sound here.
    playRow_ = listRow("", Glyph::Headphones, QColor(0x7D, 0x7A, 0xFF), detail_);
    separate(playRow_.frame);
    stopPlaying_ = button("Stop");
    playRow_.controls->addWidget(stopPlaying_);
    column->addWidget(playRow_.frame);

    capture_.onSamples = [this](std::uint64_t timestamp, const std::uint8_t* bytes, std::size_t length) {
        dispatchSamples(timestamp, bytes, length);
    };
    capture_.onFailed = [this] {
        QMetaObject::invokeMethod(this, [this] { captureFailed(); }, Qt::QueuedConnection);
    };
    connect(session_, &Session::closing, this, [this] {
        ++captureGeneration_;
        stopWebSound();
        phoneActive_.store(false);
        sendingTo_.clear();
        capture_.stop();
        capture_.onSamples = {};
        capture_.onFailed = {};
        applyMute();
        player_.close();
        playingFrom_.clear();
    });
    session_->setStreamHandler([this](const NexusMediaC& event) {
        if (event.kind == NEXUS_MEDIA_STREAM_AUDIO) {
            // Incoming sound goes straight to the player; only the start and the end touch the page.
            player_.push(event.bytes, event.len);
            return;
        }
        if (event.kind == NEXUS_MEDIA_STREAM_OPENED) {
            const int rate = static_cast<int>(event.sample_rate);
            const int channels = static_cast<int>(event.channels);
            const QString peer = event.len == 16 ? QString::fromStdString(formatUuid(event.bytes)) : QString();
            QMetaObject::invokeMethod(this, [this, peer, rate, channels] { opened(peer, rate, channels); }, Qt::QueuedConnection);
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
    ++captureGeneration_;
    ++webGeneration_;
    capture_.stop();
    capture_.onSamples = {};
    capture_.onFailed = {};
    sendingTo_.clear();
    applyMute();
    player_.close();
}

void SoundPage::dispatchSamples(std::uint64_t timestamp, const std::uint8_t* bytes, std::size_t length) {
    if (phoneActive_.load()) {
        Session::sendStream(session_->sharedCore(), timestamp, bytes, length);
    }
    std::function<void(std::uint64_t, const std::uint8_t*, std::size_t)> web;
    {
        std::lock_guard<std::mutex> guard(webLock_);
        web = webSamples_;
    }
    if (web) {
        web(timestamp, bytes, length);
    }
}

void SoundPage::captureFailed() {
    if (phoneActive_.load()) {
        session_->stopStream();
        stopSending("Linux did not start sound capture.");
    }
    std::function<void(QString)> failed;
    if (webActive_) {
        std::lock_guard<std::mutex> guard(webLock_);
        failed = webFailed_;
    }
    stopWebSound();
    if (failed) {
        failed("Linux did not start sound capture.");
    }
}

void SoundPage::startWebSound(std::function<void(std::uint64_t, const std::uint8_t*, std::size_t)> samples, std::function<void(QString)> failed) {
    {
        std::lock_guard<std::mutex> guard(webLock_);
        webSamples_ = std::move(samples);
        webFailed_ = std::move(failed);
    }
    webActive_ = true;
    webMute_ = false;
    ++webGeneration_;
    applyMute();
    if (capture_.running()) {
        return;
    }
    if (!capture_.start()) {
        stopWebSound();
        QMetaObject::invokeMethod(this, [this] { captureFailed(); }, Qt::QueuedConnection);
    }
}

void SoundPage::stopWebSound() {
    ++webGeneration_;
    webActive_ = false;
    webMute_ = false;
    {
        std::lock_guard<std::mutex> guard(webLock_);
        webSamples_ = {};
        webFailed_ = {};
    }
    if (!phoneActive_.load()) {
        capture_.stop();
    }
    applyMute();
    render();
}

void SoundPage::setWebMute(bool on) {
    webMute_ = on;
    applyMute();
}

void SoundPage::applyMute() {
    const bool wantsMute = (!sendingTo_.isEmpty() && muteHere_) || (webActive_ && webMute_);
    switch (nextMuteStep(wantsMute, true, remembered_)) {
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
    const Device* peer = session_->device(selected_);
    if (peer == nullptr || peer->trust != 1 || !peer->online || peer->host.empty() || peer->port <= 0) {
        sendNote_ = selected_.isEmpty() ? L::t("Add a device on the Devices page first.") : L::t("The other device is not on this network.");
        render();
        return;
    }
    const auto peers = session_->peers("media-streaming");
    if (std::none_of(peers.begin(), peers.end(), [peer](const Device* candidate) { return candidate->id == peer->id; })) {
        sendNote_ = L::f("%@ cannot play this PC's sound.", QString::fromStdString(peer->name));
        render();
        return;
    }
    const QString name = QString::fromStdString(peer->name);
    if (player_.playing()) {
        // One stream at a time: incoming sound stops before this computer's starts.
        session_->stopStream();
        stopped({});
    }
    sendNote_.clear();
    if (!session_->openStream(selected_)) {
        sendNote_ = session_->status().isEmpty() ? QString("The device did not take the sound.") : session_->status();
        render();
        return;
    }
    ++captureGeneration_;
    phoneActive_.store(true);
    if (!capture_.running() && !capture_.start()) {
        phoneActive_.store(false);
        session_->stopStream();
        sendNote_ = "Linux did not start sound capture.";
        render();
        return;
    }
    sendingTo_ = name;
    applyMute();
    render();
}

void SoundPage::stopSending(const QString& reason) {
    ++captureGeneration_;
    phoneActive_.store(false);
    if (!webActive_) {
        capture_.stop();
    }
    sendingTo_.clear();
    applyMute();
    sendNote_ = reason == "stop" ? QString() : reason;
    render();
}

void SoundPage::opened(const QString& id, int sampleRate, int channels) {
    // The incoming connection names its sender, even when a different device is selected.
    if (!sendingTo_.isEmpty()) {
        stopSending("The other device started sending its own sound.");
    }
    const Device* peer = session_->device(id);
    const TrustedRecord* record = session_->trustedRecord(id);
    playingFrom_ = peer != nullptr ? QString::fromStdString(peer->name)
        : record != nullptr ? QString::fromStdString(record->name) : L::t("The other device");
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
    const Device* peer = session_->device(selected_);
    const QString name = peer != nullptr ? QString::fromStdString(peer->name) : L::t("the other device");
    sendRow_.title->setText(L::f("PC sound → %@", sendingTo_.isEmpty() ? name : sendingTo_));
    muteTitle_->setText(L::f("Mute this PC while %@ plays", sendingTo_.isEmpty() ? name : sendingTo_));
    playRow_.title->setText(L::f("%@ sound → PC", playingFrom_.isEmpty() ? name : playingFrom_));
    sendRow_.state->setText(!sendingTo_.isEmpty() ? L::f("Playing on %@", sendingTo_) : L::t("The other device and its headphones work as a speaker."));
    setRowError(sendRow_, sendNote_.isEmpty() ? QString() : L::t(sendNote_));
    start_->setVisible(sendingTo_.isEmpty());
    stop_->setVisible(!sendingTo_.isEmpty());
    playRow_.state->setText(!playingFrom_.isEmpty() ? L::f("Playing the sound of %@", playingFrom_) : L::t("Nothing is playing"));
    setRowError(playRow_, playNote_.isEmpty() ? QString() : L::t(playNote_));
    stopPlaying_->setVisible(!playingFrom_.isEmpty());
}

}
