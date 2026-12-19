#include "QuietPage.hpp"

#include "ChildProcess.hpp"
#include "FeatureWire.hpp"
#include "L.hpp"
#include "Session.hpp"
#include "ui/Ui.hpp"

#include <QDateTime>
#include <QFile>
#include <QLabel>
#include <QProcess>
#include <QScrollArea>
#include <QVBoxLayout>

#include <algorithm>
#include <limits>

namespace nexus {
namespace {

constexpr const char* kSchema = "org.gnome.desktop.notifications";
constexpr const char* kKey = "show-banners";

std::uint64_t now() {
    return static_cast<std::uint64_t>(QDateTime::currentSecsSinceEpoch());
}

}

QuietPage::QuietPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    file_ = session_->dataDir() + "/quiet-mode.txt";
    bool syncOn = true;
    QFile saved(file_);
    if (saved.open(QIODevice::ReadOnly)) {
        const QStringList parts = QString::fromUtf8(saved.readAll()).trimmed().split(' ');
        syncOn = parts.value(0) != "off";
        state_.since = parts.value(1).toULongLong();
    }

    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    column->addWidget(noteLabel("Keep Do Not Disturb in sync with trusted devices."));
    quiet_ = new Switch;
    column->addWidget(settingRow("Do not disturb", "Notifications on this PC stay silent and show no banners.", quiet_));
    sync_ = new Switch;
    sync_->setChecked(syncOn);
    column->addWidget(settingRow("Share Do Not Disturb", "Turn on Quiet mode or Share Do Not Disturb on your other devices.", sync_));
    nearby_ = noteLabel("");
    column->addWidget(nearby_);

    // GNOME keeps Do not disturb in its settings; the watcher tells when the person or the phone changed it.
    QProcess get;
    get.start("gsettings", {"get", kSchema, kKey});
    if (get.waitForFinished(1500)) {
        readLocal(QString::fromUtf8(get.readAllStandardOutput()));
    }
    quiet_->setEnabled(known_);
    watch_ = new QProcess(this);
    endWithNexus(watch_);
    connect(watch_, &QProcess::readyReadStandardOutput, this, [this] {
        const QStringList lines = QString::fromUtf8(watch_->readAllStandardOutput()).split('\n', Qt::SkipEmptyParts);
        if (lines.isEmpty()) {
            return;
        }
        const auto quiet = quietFromBanners(lines.last().toStdString());
        if (quiet && (!known_ || *quiet != state_.on)) {
            changedHere(*quiet);
        }
    });
    watch_->start("gsettings", {"monitor", kSchema, kKey});

    connect(quiet_, &Switch::clicked, this, [this](bool on) {
        setLocal(on);
        changedHere(on);
    });
    connect(sync_, &Switch::toggled, this, [this](bool on) {
        save();
        if (on) {
            broadcast();
            for (const auto* device : session_->peers("quiet-mode")) {
                session_->sendFeature(QString::fromStdString(device->id), wire::encode(wire::body("quiet-mode", "state-request")));
            }
        }
    });
    connect(session_, &Session::featureArrived, this, [this](const QString& peerId, const QString& feature, const QString& json) {
        if (feature == "quiet-mode") {
            receive(peerId, json);
        }
    });
    connect(session_, &Session::deviceAppeared, this, [this](const QString& peerId) {
        const Device* device = session_->device(peerId);
        if (sync_->isChecked() && known_ && device != nullptr && std::find(device->capabilities.begin(), device->capabilities.end(), "quiet-mode") != device->capabilities.end()) {
            send(peerId);
        }
    });
}

void QuietPage::readLocal(const QString& text) {
    if (const auto quiet = quietFromBanners(text.toStdString())) {
        state_.on = *quiet;
        known_ = true;
        quiet_->setChecked(state_.on);
    }
}

void QuietPage::setLocal(bool on) {
    QProcess::startDetached("gsettings", {"set", kSchema, kKey, on ? "false" : "true"});
}

void QuietPage::changedHere(bool on) {
    known_ = true;
    state_.on = on;
    const auto last = state_.since;
    state_.since = std::max(now(), last == std::numeric_limits<std::uint64_t>::max() ? last : last + 1);
    quiet_->setChecked(on);
    save();
    if (sync_->isChecked()) {
        broadcast();
    }
}

void QuietPage::broadcast() {
    if (!known_) {
        return;
    }
    for (const auto* device : session_->peers("quiet-mode")) {
        send(QString::fromStdString(device->id));
    }
}

void QuietPage::send(const QString& peerId) {
    QJsonObject message = wire::body("quiet-mode", "state");
    message.insert("on", state_.on);
    message.insert("since", static_cast<double>(state_.since));
    session_->sendFeature(peerId, wire::encode(message));
}

void QuietPage::receive(const QString& peerId, const QString& json) {
    const QJsonObject message = wire::parse(json);
    const QString kind = message.value("kind").toString();
    if (!sync_->isChecked()) {
        return;
    }
    if (kind == "state-request") {
        if (known_) {
            send(peerId);
        }
        return;
    }
    if (kind != "state" || !known_) {
        return;
    }
    const QuietState incoming{message.value("on").toBool(), static_cast<std::uint64_t>(message.value("since").toDouble())};
    const bool newer = incoming.since > state_.since;
    const bool differs = incoming.on != state_.on;
    if (!quietTakes(state_, incoming) && !(newer && !differs)) {
        return;
    }
    state_ = incoming;
    if (differs) {
        quiet_->setChecked(state_.on);
        setLocal(state_.on);
    }
    save();
    // Forward a newer timestamp or the active mode that won a tie.
    if (newer || differs) {
        for (const auto* device : session_->peers("quiet-mode")) {
            const QString id = QString::fromStdString(device->id);
            if (id != peerId) {
                send(id);
            }
        }
    }
}

void QuietPage::save() const {
    QFile file(file_);
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(QString("%1 %2").arg(sync_->isChecked() ? "on" : "off").arg(state_.since).toUtf8());
    }
}

void QuietPage::render() {
    QStringList names;
    for (const auto* device : session_->peers("quiet-mode")) {
        names << QString::fromStdString(device->name);
    }
    const QString text = !known_ ? L::t("This desktop does not tell Nexus about Do not disturb. Quiet mode works on GNOME.")
        : names.isEmpty() ? L::t("No trusted device with Quiet mode is nearby.") : L::f("Nearby: %@", names.join(", "));
    if (text != nearbyText_) {
        nearbyText_ = text;
        nearby_->setText(text);
    }
}

}
