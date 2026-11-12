#include "SoundPage.hpp"

#include "L.hpp"
#include "PhoneRows.hpp"

#include <QHBoxLayout>
#include <QLabel>
#include <QMetaObject>
#include <QPushButton>
#include <QScrollArea>
#include <QVBoxLayout>

namespace nexus {

SoundPage::SoundPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    side_ = new QWidget(parent);
    auto* sideColumn = new QVBoxLayout(side_);
    sideColumn->setContentsMargins(0, 0, 0, 0);
    phones_ = new DeviceListWidget(side_);
    sideColumn->addWidget(phones_, 1);

    QScrollArea* scroll = nullptr;
    auto* column = scrollColumn(scroll, parent);
    detail_ = scroll;
    column->addWidget(pageTitle("Sound on phone"));

    QFrame* sendCard = nullptr;
    auto* sendColumn = cardColumn(sendCard);
    auto* sendTitle = sectionTitle("Play This PC's Sound", sendCard);
    sendTitle->setContentsMargins(0, 0, 0, 0);
    sendColumn->addWidget(sendTitle);
    sendColumn->addWidget(noteLabel("What this PC plays goes to the phone, so the phone and its headphones work as a speaker on the same network. The phone keeps playing in the background and shows play and pause on its lock screen.", sendCard));
    sendState_ = label("", sendCard);
    sendColumn->addWidget(sendState_);
    auto* buttons = new QHBoxLayout;
    start_ = accentButton("Start", sendCard);
    stop_ = button("Stop", sendCard);
    buttons->addWidget(start_);
    buttons->addWidget(stop_);
    buttons->addStretch();
    sendColumn->addLayout(buttons);
    column->addWidget(sendCard);

    QFrame* playCard = nullptr;
    auto* playColumn = cardColumn(playCard);
    auto* playTitle = sectionTitle("Phone sound on this PC", playCard);
    playTitle->setContentsMargins(0, 0, 0, 0);
    playColumn->addWidget(playTitle);
    playColumn->addWidget(noteLabel("On an iPhone or an Android phone, open the Media tab in Nexus, pick this PC, and start sending. The sound of the phone's apps plays here. iOS keeps Apple Music, Netflix, and other protected sound out of it; Android sends only apps that allow it.", playCard));
    playState_ = label("", playCard);
    playColumn->addWidget(playState_);
    stopPlaying_ = button("Stop", playCard);
    playColumn->addWidget(stopPlaying_, 0, Qt::AlignLeft);
    column->addWidget(playCard);
    column->addStretch();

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

    connect(phones_, &DeviceListWidget::picked, this, [this](const QString& id) {
        selected_ = id;
        render();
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
    player_.close();
}

void SoundPage::start() {
    const Device* phone = session_->device(selected_);
    if (phone == nullptr || !sendingTo_.isEmpty()) {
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
    render();
}

void SoundPage::stopSending(const QString& reason) {
    capture_.stop();
    sendingTo_.clear();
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
    const auto rows = phoneRows(session_, {"media-streaming"});
    keepSelection(rows, selected_);
    phones_->setRows(rows, selected_);
    const Device* phone = session_->device(selected_);
    QString send;
    if (!sendingTo_.isEmpty()) {
        send = L::f("Sending to %@.", sendingTo_);
    } else if (!sendNote_.isEmpty()) {
        send = L::t(sendNote_);
    } else if (phone == nullptr) {
        send = L::t("No trusted phone is on this network.");
    } else {
        send = L::f("Ready to play on %@.", QString::fromStdString(phone->name));
    }
    sendState_->setText(send);
    start_->setEnabled(phone != nullptr && sendingTo_.isEmpty());
    stop_->setEnabled(!sendingTo_.isEmpty());
    const QString play = !playingFrom_.isEmpty() ? L::f("Playing the sound of %@.", playingFrom_) : !playNote_.isEmpty() ? L::t(playNote_) : L::t("No phone is sending its sound.");
    playState_->setText(play);
    stopPlaying_->setVisible(!playingFrom_.isEmpty());
}

}
