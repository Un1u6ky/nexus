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
constexpr auto wireless = "org.freedesktop.NetworkManager.Device.Wireless";

QDBusMessage request(const QString& method) {
    return QDBusMessage::createMethodCall(service, root, service, method);
}

QVariant property(const QString& path, const QString& name, const QString& interface = "org.freedesktop.NetworkManager.Device") {
    auto get = QDBusMessage::createMethodCall(service, path, "org.freedesktop.DBus.Properties", "Get");
    get << interface << name;
    QDBusReply<QDBusVariant> result = QDBusConnection::systemBus().call(get);
    return result.value().variant();
}

Address bytes(quint32 value) {
    return {std::uint8_t(value >> 24), std::uint8_t(value >> 16), std::uint8_t(value >> 8), std::uint8_t(value)};
}
}

AdapterOptions DirectNetwork::options() {
    AdapterOptions result;
    QDBusReply<QList<QDBusObjectPath>> devices = QDBusConnection::systemBus().call(request("GetDevices"));
    for (const auto& device : devices.value()) {
        const auto path = device.path();
        if (property(path, "DeviceType").toUInt() != 2) continue;
        const auto state = property(path, "State").toUInt();
        const auto mode = property(path, "Mode", wireless).toUInt();
        const auto caps = property(path, "WirelessCapabilities", wireless).toUInt();
        result.include(state, mode, caps);
    }
    return result;
}

DirectNetwork::~DirectNetwork() {
    if (device_.isEmpty()) return;
    const auto current = property(device_, "ActiveConnection").value<QDBusObjectPath>().path();
    if (current.isEmpty() || (current != active_ && current != "/")) return;
    auto bus = QDBusConnection::systemBus();
    if (!previous_.isEmpty()) {
        // Activate directly over our reservation. Never replace a third network
        // the user selected, or read the original connection's credentials.
        auto restore = request("ActivateConnection");
        restore << QVariant::fromValue(QDBusObjectPath(previous_)) << QVariant::fromValue(QDBusObjectPath(device_))
                << QVariant::fromValue(QDBusObjectPath("/"));
        if (bus.call(restore, QDBus::Block, 5000).type() == QDBusMessage::ReplyMessage) return;
    }
    if (current == active_ && !active_.isEmpty()) {
        auto release = request("DeactivateConnection");
        release << QVariant::fromValue(QDBusObjectPath(active_));
        bus.call(release, QDBus::Block, 3000);
    }
}

std::optional<Address> DirectNetwork::start(const QString& ssid, const QString& password,
                                             const std::optional<Address>& owner, const std::atomic_bool& stop) {
    static const auto registered = qDBusRegisterMetaType<Settings>();
    Q_UNUSED(registered);
    auto bus = QDBusConnection::systemBus();
    QDBusReply<QList<QDBusObjectPath>> devices = bus.call(request("GetDevices"));
    // Prefer a free radio (including a secondary interface managed by NM).
    // Borrow an active station only after explicit consent for that connection.
    for (const auto state : {30u, 100u}) for (const auto& device : devices.value()) {
        if (stop || property(device.path(), "DeviceType").toUInt() != 2 || property(device.path(), "State").toUInt() != state) continue;
        if (!canUseAdapter(state, property(device.path(), "Mode", wireless).toUInt(),
                           property(device.path(), "WirelessCapabilities", wireless).toUInt(), !owner)) continue;
        const auto name = property(device.path(), "Interface").toString();
        if (name.isEmpty()) continue;
        if (state == 100) {
            const auto prior = property(device.path(), "ActiveConnection").value<QDBusObjectPath>().path();
            if (prior.isEmpty() || prior == "/") continue;
            const auto profile = property(prior, "Connection", "org.freedesktop.NetworkManager.Connection.Active").value<QDBusObjectPath>().path();
            if (profile.isEmpty() || profile == "/") continue;
            if (!confirmSwitch || !confirmSwitch()) { failure = Failure::Cancelled; return {}; }
            if (property(device.path(), "ActiveConnection").value<QDBusObjectPath>().path() != prior) return {};
            previous_ = profile;
        }
        if (stop || property(device.path(), "State").toUInt() != state) return {};
        device_ = device.path();
        failure = Failure::Activation;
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
        failure = Failure::Address;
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
