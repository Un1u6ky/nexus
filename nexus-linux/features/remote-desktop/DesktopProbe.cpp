#include "DesktopProbe.hpp"

#include "Packet.hpp"
#include "Session.hpp"

#include <QDateTime>
#include <QHostAddress>
#include <QNetworkDatagram>
#include <QTimer>
#include <QUdpSocket>

#include <array>

namespace nexus {
namespace {

constexpr quint16 kPort = 47623;
constexpr qint64 kLifetimeMs = 15000;

}

DesktopProbe::DesktopProbe(Session* session, QObject* parent) : QObject(parent), session_(session), socket_(new QUdpSocket(this)), timer_(new QTimer(this)) {
    socket_->bind(QHostAddress::AnyIPv4, 0);
    connect(socket_, &QUdpSocket::readyRead, this, &DesktopProbe::read);
    connect(timer_, &QTimer::timeout, this, &DesktopProbe::tick);
    timer_->start(5000);
    QTimer::singleShot(1000, this, &DesktopProbe::tick);
}

void DesktopProbe::tick() {
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    for (auto entry = seen_.begin(); entry != seen_.end();) {
        if (now - entry->second >= kLifetimeMs) {
            const QString id = entry->first;
            entry = seen_.erase(entry);
            emit expired(id);
        } else {
            ++entry;
        }
    }
    if (session_->core() == nullptr) {
        return;
    }
    expected_.clear();
    const QString self = session_->localId().toLower();
    for (const Device& device : session_->devices()) {
        const QString id = QString::fromStdString(device.id).toLower();
        if (device.trust != 1 || !device.online || device.platform == "ios" || device.platform == "android" || id == self) {
            continue;
        }
        for (const std::string& host : probeHosts(device.host)) {
            expected_.emplace(QString::fromStdString(host), id);
        }
    }
    if (expected_.empty()) {
        return;
    }
    // A rotating id and no key, as in every announcement: the computer asked reads them back through its core.
    const QString announced = session_->presenceId().toLower();
    if (announced.isEmpty()) {
        return;
    }
    const std::array<std::uint8_t, 65> keyless{};
    DesktopPacket probe;
    probe.kind = DesktopKind::Probe;
    probe.payload = probeRequest(announced.toStdString(), keyless.data());
    const Bytes bytes = probe.encode();
    const QByteArray datagram(reinterpret_cast<const char*>(bytes.data()), static_cast<qsizetype>(bytes.size()));
    for (const auto& [host, id] : expected_) {
        socket_->writeDatagram(datagram, QHostAddress(host), kPort);
    }
}

void DesktopProbe::read() {
    while (socket_->hasPendingDatagrams()) {
        const QNetworkDatagram datagram = socket_->receiveDatagram();
        const QByteArray data = datagram.data();
        const auto packet = DesktopPacket::decode(reinterpret_cast<const std::uint8_t*>(data.constData()), static_cast<std::size_t>(data.size()));
        if (!packet || packet->kind != DesktopKind::Present) {
            continue;
        }
        const auto answer = probeAnswer(packet->payload);
        if (!answer) {
            continue;
        }
        QHostAddress sender = datagram.senderAddress();
        bool ok = false;
        const QHostAddress v4(sender.toIPv4Address(&ok));
        const QString host = ok ? v4.toString() : sender.toString();
        const QString id = session_->resolvePresence(QString::fromStdString(answer->first)).toLower();
        // Only the computer that was asked at this address may answer for it.
        const auto asked = expected_.find(host);
        if (asked == expected_.end() || asked->second != id) {
            continue;
        }
        seen_[id] = QDateTime::currentMSecsSinceEpoch();
        emit answered(id, host, QString::fromStdString(answer->second));
    }
}

}
