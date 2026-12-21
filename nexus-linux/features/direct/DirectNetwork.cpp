#include "DirectNetwork.hpp"
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusReply>
#include <QNetworkInterface>
#include <QThread>
#include <QUuid>

namespace nexus::direct {
namespace {
using Settings = QMap<QString, QVariantMap>;
constexpr auto service = "org.freedesktop.NetworkManager";
constexpr auto root = "/org/freedesktop/NetworkManager";

QDBusMessage request(const QString& method) {
    return QDBusMessage::createMethodCall(service, root, service, method);
}

QVariant property(const QString& path, const QString& name) {
    auto get = QDBusMessage::createMethodCall(service, path, "org.freedesktop.DBus.Properties", "Get");
    get << QString("org.freedesktop.NetworkManager.Device") << name;
    QDBusReply<QDBusVariant> result = QDBusConnection::systemBus().call(get);
    return result.value().variant();
}

Address bytes(quint32 value) {
    return {std::uint8_t(value >> 24), std::uint8_t(value >> 16), std::uint8_t(value >> 8), std::uint8_t(value)};
}
}

DirectNetwork::~DirectNetwork() {
    if (active_.isEmpty()) return;
    auto release = request("DeactivateConnection");
    release << QVariant::fromValue(QDBusObjectPath(active_));
    QDBusConnection::systemBus().call(release, QDBus::Block, 3000);
}

std::optional<Address> DirectNetwork::start(const QString& ssid, const QString& password,
                                             const std::optional<Address>& owner, const std::atomic_bool& stop) {
    static const auto registered = qDBusRegisterMetaType<Settings>();
    Q_UNUSED(registered);
    auto bus = QDBusConnection::systemBus();
    QDBusReply<QList<QDBusObjectPath>> devices = bus.call(request("GetDevices"));
    for (const auto& device : devices.value()) {
        // NM_DEVICE_TYPE_WIFI, NM_DEVICE_STATE_DISCONNECTED
        if (property(device.path(), "DeviceType").toUInt() != 2 || property(device.path(), "State").toUInt() != 30) continue;
        const auto name = property(device.path(), "Interface").toString();
        if (name.isEmpty() || stop) return {};
        Settings profile{
            {"connection", {{"id", ssid}, {"uuid", QUuid::createUuid().toString(QUuid::WithoutBraces)},
                            {"type", "802-11-wireless"}, {"autoconnect", false}, {"interface-name", name}}},
            {"802-11-wireless", {{"ssid", ssid.toUtf8()}, {"mode", QString(owner ? "infrastructure" : "ap")}}},
            {"802-11-wireless-security", {{"key-mgmt", "wpa-psk"}, {"psk", password}}},
            {"ipv4", {{"method", QString(owner ? "auto" : "shared")}, {"never-default", true}}},
            {"ipv6", {{"method", "disabled"}}}
        };
        auto activate = request("AddAndActivateConnection2");
        activate << QVariant::fromValue(profile) << QVariant::fromValue(device)
                 << QVariant::fromValue(QDBusObjectPath("/"))
                 << QVariantMap{{"persist", "volatile"}, {"bind-activation", "dbus-client"}};
        auto result = bus.call(activate, QDBus::Block, 10000);
        if (result.type() != QDBusMessage::ReplyMessage || result.arguments().size() < 2) return {};
        active_ = result.arguments()[1].value<QDBusObjectPath>().path();
        if (active_.isEmpty()) return {};
        for (int i = 0; i < 72 && !stop; ++i) {
            QThread::msleep(250);
            if (property(device.path(), "State").toUInt() != 100) continue;
            if (property(device.path(), "ActiveConnection").value<QDBusObjectPath>().path() != active_) return {};
            const auto nic = QNetworkInterface::interfaceFromName(name);
            for (const auto& entry : nic.addressEntries()) {
                if (entry.ip().protocol() != QAbstractSocket::IPv4Protocol || entry.ip().isLinkLocal()) continue;
                const auto local = bytes(entry.ip().toIPv4Address());
                if (!owner || sharesSubnet(local, bytes(entry.netmask().toIPv4Address()), *owner)) return local;
            }
        }
        return {};
    }
    return {};
}
}
