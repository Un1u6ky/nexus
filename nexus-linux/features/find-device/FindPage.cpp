#include "FindPage.hpp"
#include "Direct.hpp"

#include "BluetoothNearby.hpp"
#include "FindTone.hpp"
#include "Presence.hpp"
#include "Session.hpp"
#include "Uuid.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QDateTime>
#include <QFile>
#include <QHBoxLayout>
#include <QHostAddress>
#include <QLabel>
#include <QNetworkInterface>
#include <QPointer>
#include <QProcess>
#include <QPushButton>
#include <QStackedWidget>
#include <QVBoxLayout>

#include <algorithm>

#include <thread>

namespace nexus {

FindPage::FindPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    detail_ = new QStackedWidget(parent);
    auto* empty = new QWidget(detail_);
    auto* emptyColumn = new QVBoxLayout(empty);
    emptyColumn->setContentsMargins(0, 0, 0, 0);
    emptyColumn->addWidget(noteLabel("No trusted device is on this network.", empty));
    emptyColumn->addStretch();
    detail_->addWidget(empty);

    auto* panel = new QWidget(detail_);
    auto* column = new QVBoxLayout(panel);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    peerName_ = sectionTitle("", panel);
    column->addWidget(peerName_);
    column->addWidget(noteLabel("Play a sound on that device, or stop it. This PC plays a sound only while Nexus is open.", panel));
    auto* buttons = new QHBoxLayout;
    auto* play = accentButton("Play", panel);
    auto* stop = button("Stop", panel);
    buttons->addWidget(play);
    buttons->addWidget(stop);
    buttons->addStretch();
    column->addLayout(buttons);
    error_ = errorLabel(panel);
    column->addWidget(error_);
    column->addStretch();
    detail_->addWidget(panel);
    connect(play, &QPushButton::clicked, this, [this] { send(true); });
    connect(stop, &QPushButton::clicked, this, [this] { send(false); });

    player_ = new QProcess(this);
    connect(player_, &QProcess::stateChanged, this, [this](QProcess::ProcessState) { emit playingChanged(playing()); });
    connect(session_, &Session::findPacket, this, [this](const QString& hex) { received(bytesFromHex(hex.toStdString())); });
}

bool FindPage::playing() const {
    return player_->state() != QProcess::NotRunning;
}

void FindPage::playHere() {
    const QString file = session_->dataDir() + "/find-tone.wav";
    if (!QFile::exists(file)) {
        const auto wave = findToneWave();
        QFile out(file);
        if (out.open(QIODevice::WriteOnly)) {
            out.write(reinterpret_cast<const char*>(wave.data()), static_cast<qint64>(wave.size()));
        }
    }
    stopHere();
    player_->start("pw-play", {"--media-role", "Notification", file});
}

void FindPage::stopHere() {
    if (player_->state() != QProcess::NotRunning) {
        player_->kill();
        player_->waitForFinished(1000);
    }
}

void FindPage::stopFromHere() {
    stopHere();
    if (!ringer_.isEmpty()) {
        const QString ringer = ringer_;
        ringer_.clear();
        sendPacket(ringer, false);
    }
}

void FindPage::received(const std::vector<std::uint8_t>& packet) {
    Core* core = session_->core();
    if (core == nullptr || packet.size() < kFindPacket) {
        return;
    }
    int play = 0;
    NexusUuid from{};
    if (!core->check(nexus_find_open_from(core->raw(), packet.data(), kFindPacket, &play, &from))) {
        return;
    }
    const QString sender = QString::fromStdString(formatUuid(from.bytes));
    // A stop from a device this computer is ringing: its sound was stopped over there.
    const auto out = findsOut_.find(sender);
    if (play == 0 && out != findsOut_.end()) {
        const bool fresh = QDateTime::currentMSecsSinceEpoch() - out->second < 30000;
        findsOut_.erase(out);
        if (fresh) {
            emit answered(sender);
            return;
        }
    }
    if (play != 0) {
        ringer_ = sender;
        playHere();
    } else {
        ringer_.clear();
        stopHere();
    }
}

void FindPage::send(bool play) {
    const QString failure = ring(selected_, play);
    error_->setText(failure);
    error_->setVisible(!failure.isEmpty());
}

QString FindPage::ring(const QString& target, bool play) {
    if (play) {
        findsOut_[target] = QDateTime::currentMSecsSinceEpoch();
    } else {
        findsOut_.erase(target);
    }
    return sendPacket(target, play);
}

QString FindPage::sendPacket(const QString& target, bool play) {
    Core* core = session_->core();
    if (core == nullptr || target.isEmpty()) {
        return L::t("Nexus is not running yet.");
    }
    std::vector<std::uint8_t> packet(kFindPacket);
    if (!core->check(nexus_find_seal(core->raw(), play ? 1 : 0, packet.data(), packet.size()))) {
        return L::t(QString::fromStdString(core->error()));
    }
    // The same signed packet goes over Bluetooth and over the LAN; the second copy is dropped as a repeat.
    if (radio_ != nullptr) {
        radio_->ring(target.toStdString(), packet);
    }
    const std::string id = target.toStdString();
    // The thread holds the core, so quitting while it sends never frees the core under it.
    std::thread([core = session_->sharedCore(), id, packet] {
        NexusUuid uuid{};
        if (parseUuid(id, uuid.bytes)) {
            NexusResult result = nexus_find_send(core->raw(), &uuid, packet.data(), packet.size());
            nexus_string_free(result.message);
        }
    }).detach();
    return {};
}

std::vector<std::uint8_t> FindPage::presence() const {
    // A rotating id from the core, never the device id: only trusted devices can read it back.
    std::array<std::uint8_t, 16> id{};
    if (Core* core = session_->core()) {
        NexusUuid announced{};
        if (core->check(nexus_presence_id(core->raw(), &announced))) {
            std::copy(std::begin(announced.bytes), std::end(announced.bytes), id.begin());
        }
    }
    std::vector<Ipv4> primary;
    std::vector<Ipv4> extra;
    for (const auto& face : QNetworkInterface::allInterfaces()) {
        if (!(face.flags() & QNetworkInterface::IsUp) || (face.flags() & QNetworkInterface::IsLoopBack)) {
            continue;
        }
        for (const auto& entry : face.addressEntries()) {
            const QHostAddress address = entry.ip();
            if (address.protocol() != QAbstractSocket::IPv4Protocol) {
                continue;
            }
            const quint32 value = address.toIPv4Address();
            const Ipv4 ip{static_cast<std::uint8_t>(value >> 24), static_cast<std::uint8_t>(value >> 16), static_cast<std::uint8_t>(value >> 8), static_cast<std::uint8_t>(value)};
            const std::string name = face.name().toStdString();
            if (!publishAddress(name, ip)) {
                continue;
            }
            (primaryAddress(name, ip) ? primary : extra).push_back(ip);
        }
    }
    primary.insert(primary.end(), extra.begin(), extra.end());
    const Core* core = session_->core();
    const std::uint16_t port = core == nullptr ? 0 : nexus_core_listening_port(core->raw());
    return encodePresence(id, port, primary, session_->deviceName().toStdString());
}

void FindPage::sendQuiet(const std::string& id, const std::vector<std::uint8_t>& packet) {
    if (radio_) radio_->sendQuiet(id, packet);
}

void FindPage::clearQuiet() {
    if (radio_) radio_->clearQuiet();
}

void FindPage::startRadio() {
    if (radioStarted_ || session_->core() == nullptr || session_->localId().isEmpty() || !session_->onNetwork()) {
        return;
    }
    radioStarted_ = true;
    radio_ = new BluetoothNearby(this);
    direct_ = new Direct(session_, radio_, this);
    direct_->busy = [this] { return directBusy && directBusy(); };
    session_->sendDirect = [link = QPointer<Direct>(direct_)](const QString& id, const QStringList& paths) {
        if (link) link->send(id, paths);
    };
    direct_->changed = [this] { emit directChanged(); };
    radio_->onFind = [this](const std::vector<std::uint8_t>& packet) {
        if (!receiveQuiet || !receiveQuiet(packet)) received(packet);
    };
    radio_->resolve = [this](Presence& found) {
        Core* core = session_->core();
        if (core == nullptr) {
            return;
        }
        NexusUuid seen{};
        std::copy(found.id.begin(), found.id.end(), seen.bytes);
        NexusUuid owner{};
        if (core->check(nexus_resolve_presence(core->raw(), &seen, &owner))) {
            std::copy(std::begin(owner.bytes), std::end(owner.bytes), found.id.begin());
        }
    };
    radio_->onNearby = [this](const Presence& found) {
        Core* core = session_->core();
        if (core == nullptr) {
            return;
        }
        NexusUuid uuid{};
        std::copy(found.id.begin(), found.id.end(), uuid.bytes);
        if (QString::fromStdString(formatUuid(uuid.bytes)) == session_->localId()) {
            return;
        }
        std::string hosts;
        for (const auto& host : found.hosts) {
            hosts += (hosts.empty() ? "" : ",") + host;
        }
        NexusResult result = nexus_note_nearby_at(core->raw(), &uuid, found.name.c_str(), found.platform.c_str(), "", hosts.c_str(), found.port, 2);
        nexus_string_free(result.message);
    };
    radio_->onSignal = [this](const QString& id, int rssi) {
        if (onSignal) {
            onSignal(id, rssi);
        }
    };
    radio_->signalOwner = [this](const QString& path) { return signalOwner ? signalOwner(path) : QString(); };
    radio_->trustedName = [this](const QString& name) {
        // BlueZ keeps the name macOS sends, with a no-break space where the core may have a plain one.
        const auto plain = [](QString text) { return text.replace(QChar(0x00A0), QChar(' ')).simplified(); };
        const QString wanted = plain(name);
        const auto& trusted = session_->trusted();
        return std::any_of(trusted.begin(), trusted.end(), [&](const TrustedRecord& record) {
            return record.trust == 1 && plain(QString::fromStdString(record.name)) == wanted;
        });
    };
    radio_->start([this] { return presence(); });
    radio_->setWatch(watch_);
}

void FindPage::setWatch(bool on) {
    watch_ = on;
    if (radio_ != nullptr) {
        radio_->setWatch(on);
    }
}

void FindPage::render() {
    startRadio();
    std::vector<ListRow> rows;
    for (const auto& device : session_->devices()) {
        if (device.trust != 1 || !device.online || QString::fromStdString(device.id) == session_->localId()) {
            continue;
        }
        QString link = device.lan ? "On the local network" : device.bluetooth ? "Nearby via Bluetooth" : "Nearby";
        rows.push_back({QString::fromStdString(device.id), QString::fromStdString(device.name), link, QString::fromStdString(presentationPlatform(device.platform, device.capabilities))});
    }
    const bool present = std::any_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; });
    if (!present) {
        detail_->setCurrentIndex(0);
        return;
    }
    for (const auto& row : rows) {
        if (row.id == selected_) {
            peerName_->setText(row.name);
        }
    }
    detail_->setCurrentIndex(1);
}

}
