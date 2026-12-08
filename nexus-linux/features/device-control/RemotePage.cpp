#include "RemotePage.hpp"

#include "FeatureWire.hpp"
#include "L.hpp"
#include "PhoneTrackpad.hpp"
#include "Session.hpp"
#include "SystemControl.hpp"
#include "VolumeStep.hpp"
#include "ui/Ui.hpp"

#include <QFile>
#include <QLabel>
#include <QScrollArea>
#include <QTimer>
#include <QVBoxLayout>

namespace nexus {

RemotePage::RemotePage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    file_ = Session::dataDirectory() + "/remote-control.txt";
    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    column->addWidget(noteLabel("The Remote tab on a trusted iPhone or Android phone locks this PC, puts it or its display to sleep, controls volume and playback, and lets the phone act as a mouse and keyboard."));
    allowed_ = new Switch;
    bool on = true;
    QFile saved(file_);
    if (saved.open(QIODevice::ReadOnly)) {
        on = QString::fromUtf8(saved.readAll()).trimmed() != "off";
    }
    allowed_->setChecked(on);
    column->addWidget(settingRow("Let trusted phones control this PC", "Linux may ask for permission to control the mouse and keyboard.", allowed_));
    column->addWidget(label("Recent commands"));
    auto* host = new QWidget;
    recent_ = new QVBoxLayout(host);
    recent_->setContentsMargins(0, 0, 0, 0);
    recent_->setSpacing(8);
    column->addWidget(host);

    trackpad_ = new PhoneTrackpad(session_, [this] { return allowed_->isChecked(); }, this);
    connect(allowed_, &Switch::toggled, this, [this](bool value) {
        trackpad_->refreshAccess();
        QFile file(file_);
        if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            file.write(value ? "on" : "off");
        }
        emit enabledChanged(value);
    });
    connect(session_, &Session::featureArrived, this, &RemotePage::receive);
    fill();
}

bool RemotePage::enabled() const {
    return allowed_->isChecked();
}

void RemotePage::receive(const QString& peerId, const QString& feature, const QString& json) {
    if (feature != "device-control" && feature != "media-control") {
        return;
    }
    const QJsonObject message = wire::parse(json);
    const QString kind = message.value("kind").toString();
    if (kind != "command" && kind != "state-request") {
        return;
    }
    if (!allowed_->isChecked()) {
        session_->sendFeature(peerId, wire::error(feature, {}, "This PC does not take remote commands. Turn it on in Nexus › Settings › Phone remote."));
        return;
    }
    if (!session_->allows(DevicePermissions::Kind::Remote, peerId)) {
        session_->sendFeature(peerId, wire::error(feature, {}, L::t("This PC does not take remote commands from this phone. Turn it on in Nexus › Devices.")));
        return;
    }
    if (kind == "command") {
        const QString action = message.value("action").toString();
        const std::optional<double> value = message.contains("value") ? std::optional<double>(message.value("value").toDouble()) : std::nullopt;
        const QString failure = feature == "media-control" ? pressMediaKey(action) : runDeviceAction(action, value);
        const Device* device = session_->device(peerId);
        records_.insert(records_.begin(), {device != nullptr ? QString::fromStdString(device->name) : QString("Device"), action, failure, QDateTime::currentDateTime()});
        if (records_.size() > 30) {
            records_.resize(30);
        }
        fill();
        if (!failure.isEmpty()) {
            session_->sendFeature(peerId, wire::error(feature, {}, L::t(failure)));
        }
    }
    // The volume changes a moment after the command, so the answer waits for it.
    QTimer::singleShot(150, this, [this, peerId] { sendState(peerId); });
}

void RemotePage::sendState(const QString& peerId) {
    const SystemVolume now = readSystemVolume();
    QJsonObject state = wire::body("device-control", "state");
    if (now.volume) {
        state.insert("volume", *now.volume);
    }
    if (now.muted) {
        state.insert("muted", *now.muted);
    }
    state.insert("actions", QJsonArray{"lock", "sleep", "display-sleep", "shutdown", "volume-up", "volume-down", "mute", "set-volume", "play-pause", "next", "previous"});
    session_->sendFeature(peerId, wire::encode(state));
}

void RemotePage::fill() {
    clearLayout(recent_);
    if (records_.empty()) {
        recent_->addWidget(noteLabel("Nothing yet. Commands from a phone show up here."));
        return;
    }
    for (const auto& record : records_) {
        const QString when = QLocale().toString(record.date.time(), QLocale::ShortFormat);
        QString caption = L::f("From %@ · %@", record.peer, when);
        if (!record.failure.isEmpty()) {
            caption += "\n" + L::t(record.failure);
        }
        recent_->addWidget(card(QString::fromStdString(controlActionName(record.action.toStdString())), caption, {}));
    }
}

}
