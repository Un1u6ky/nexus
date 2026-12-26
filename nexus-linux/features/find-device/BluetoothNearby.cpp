#include "BluetoothNearby.hpp"

#include "LeAtt.hpp"
#include "Uuid.hpp"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusServiceWatcher>
#include <QDBusVariant>
#include <QCoreApplication>
#include <QPointer>
#include <QDateTime>
#include <QTimer>

#include <thread>

#include <algorithm>
#include <set>

namespace nexus {
namespace {

using InterfaceMap = QMap<QString, QVariantMap>;
using ManagedObjects = QMap<QDBusObjectPath, InterfaceMap>;
using ManufacturerMap = QMap<quint16, QDBusVariant>;

constexpr const char* kRoot = "/local/nexus";
constexpr const char* kService = "/local/nexus/service0";
constexpr const char* kInfo = "/local/nexus/service0/char0";
constexpr const char* kFind = "/local/nexus/service0/char1";
constexpr const char* kDirect = "/local/nexus/service1";
constexpr const char* kExchange = "/local/nexus/service1/char0";
constexpr const char* kAdvert = "/local/nexus/advert0";
constexpr int kScanOn = 4;
// The core forgets a Bluetooth sighting after 45 seconds: a scan once a minute let a device drop off the list.
constexpr int kScanEveryMs = 20000;
// A Mac or an iPhone advertises only the service and is read over a link. Read again once the last read is
// this old, so a read lands on every 20-second scan: every 40 seconds was too close to the core's 45, and one
// missed read made BLE blink.
constexpr qint64 kReadAgainMs = 15000;
constexpr int kSearchFor = 20;

std::int64_t now() {
    return QDateTime::currentMSecsSinceEpoch();
}

QDBusConnection bus() {
    return QDBusConnection::systemBus();
}

QDBusMessage call(const QString& path, const QString& interface, const QString& method) {
    return QDBusMessage::createMethodCall("org.bluez", path, interface, method);
}

std::vector<std::uint8_t> bytes(const QByteArray& value) {
    return {value.begin(), value.end()};
}

QByteArray array(const std::vector<std::uint8_t>& value) {
    return QByteArray(reinterpret_cast<const char*>(value.data()), static_cast<int>(value.size()));
}

}
}

Q_DECLARE_METATYPE(nexus::InterfaceMap)
Q_DECLARE_METATYPE(nexus::ManagedObjects)
Q_DECLARE_METATYPE(nexus::ManufacturerMap)

namespace nexus {

BluetoothNearby::BluetoothNearby(QObject* parent) : QDBusVirtualObject(parent) {
    qDBusRegisterMetaType<InterfaceMap>();
    qDBusRegisterMetaType<ManagedObjects>();
    qDBusRegisterMetaType<ManufacturerMap>();
}

BluetoothNearby::~BluetoothNearby() {
    if (!adapter_.isEmpty()) {
        if (scanning_) {
            bus().call(call(adapter_, "org.bluez.Adapter1", "StopDiscovery"), QDBus::NoBlock);
        }
        auto unadvertise = call(adapter_, "org.bluez.LEAdvertisingManager1", "UnregisterAdvertisement");
        unadvertise << QVariant::fromValue(QDBusObjectPath(kAdvert));
        bus().call(unadvertise, QDBus::NoBlock);
        auto unregister = call(adapter_, "org.bluez.GattManager1", "UnregisterApplication");
        unregister << QVariant::fromValue(QDBusObjectPath(kRoot));
        bus().call(unregister, QDBus::NoBlock);
    }
    bus().unregisterObject(kRoot, QDBusConnection::UnregisterTree);
}

void BluetoothNearby::start(std::function<std::vector<std::uint8_t>()> payload) {
    payload_ = std::move(payload);
    if (!bus().registerVirtualObject(kRoot, this, QDBusConnection::SubPath)) {
        return;
    }
    bus().connect("org.bluez", "", "org.freedesktop.DBus.ObjectManager", "InterfacesAdded", this, SLOT(interfacesAdded(QDBusMessage)));
    bus().connect("org.bluez", "", "org.freedesktop.DBus.Properties", "PropertiesChanged", this, SLOT(propertiesChanged(QDBusMessage)));
    findAdapter();
    // bluetoothd forgets this app's service and advertisement when it restarts (an update, or
    // `systemctl restart bluetooth`): this PC then stopped advertising until Nexus restarted.
    auto* watcher = new QDBusServiceWatcher("org.bluez", bus(), QDBusServiceWatcher::WatchForRegistration, this);
    connect(watcher, &QDBusServiceWatcher::serviceRegistered, this, [this] {
        adapter_.clear();
        registered_ = false;
        scanning_ = false;
        scanUntil_ = 0;
        QTimer::singleShot(1000, this, [this] { findAdapter(); });
    });
    cycle_ = new QTimer(this);
    connect(cycle_, &QTimer::timeout, this, [this] {
        scan(watch_ ? kScanEveryMs / 1000 + 5 : kScanOn);
        // A device known to be Nexus is read again by its address, whether or not its advertisement shows the
        // service: a Mac's does not. readInfo keeps to one read in 30 seconds.
        for (const auto& [id, path] : pathOf_) {
            readInfo(path);
        }
        shareIfLinked();
        if (trustedName) {
            for (const auto& [path, name] : nameOf_) {
                if (!name.isEmpty() && trustedName(name)) {
                    readInfo(path);
                }
            }
        }
    });
    cycle_->start(kScanEveryMs);
}

void BluetoothNearby::findAdapter() {
    auto pending = bus().asyncCall(QDBusMessage::createMethodCall("org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"));
    auto* watcher = new QDBusPendingCallWatcher(pending, this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) {
            return;
        }
        const auto objects = qdbus_cast<ManagedObjects>(reply.arguments().first().value<QDBusArgument>());
        for (auto it = objects.begin(); it != objects.end(); ++it) {
            if (adapter_.isEmpty() && it.value().contains("org.bluez.Adapter1") && it.value().contains("org.bluez.GattManager1")) {
                adapter_ = it.key().path();
            }
        }
        if (adapter_.isEmpty()) {
            return;
        }
        for (auto it = objects.begin(); it != objects.end(); ++it) {
            if (it.value().contains("org.bluez.Device1")) {
                seen(it.key().path(), it.value().value("org.bluez.Device1"));
            }
        }
        registerAll();
        scan(kScanOn);
    });
}

void BluetoothNearby::registerAll() {
    auto app = call(adapter_, "org.bluez.GattManager1", "RegisterApplication");
    app << QVariant::fromValue(QDBusObjectPath(kRoot)) << QVariantMap();
    auto* appWatch = new QDBusPendingCallWatcher(bus().asyncCall(app), this);
    connect(appWatch, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        registered_ = self->reply().type() == QDBusMessage::ReplyMessage;
        if (!registered_) {
            qWarning("Bluetooth service not registered: %s", qPrintable(self->reply().errorMessage()));
        }
    });
    advertise();
}

void BluetoothNearby::advertise() {
    auto advert = call(adapter_, "org.bluez.LEAdvertisingManager1", "RegisterAdvertisement");
    advert << QVariant::fromValue(QDBusObjectPath(kAdvert)) << QVariantMap();
    auto* watch = new QDBusPendingCallWatcher(bus().asyncCall(advert), this);
    connect(watch, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (self->reply().type() != QDBusMessage::ReplyMessage) {
            // The controller turns an advertisement away while it connects or scans; try again.
            QTimer::singleShot(15000, this, [this] { advertise(); });
        }
    });
}

void BluetoothNearby::scan(int seconds) {
    if (adapter_.isEmpty()) {
        return;
    }
    scanUntil_ = std::max(scanUntil_, now() + seconds * 1000);
    if (!scanning_) {
        applyFilter();
        bus().call(call(adapter_, "org.bluez.Adapter1", "StartDiscovery"), QDBus::NoBlock);
        scanning_ = true;
    }
    QTimer::singleShot(seconds * 1000 + 50, this, [this] {
        if (now() >= scanUntil_) {
            stopScan();
        }
    });
}

void BluetoothNearby::applyFilter() {
    auto filter = call(adapter_, "org.bluez.Adapter1", "SetDiscoveryFilter");
    QVariantMap options;
    // While Lock when away follows a phone, every advertisement counts: a paired iPhone keeps
    // advertising without the Nexus service while Nexus on it is in the background.
    if (!watch_) {
        options.insert("UUIDs", QStringList{kNearbyService});
    }
    options.insert("Transport", "le");
    options.insert("DuplicateData", true);
    filter << options;
    bus().call(filter, QDBus::NoBlock);
}

void BluetoothNearby::setWatch(bool on) {
    const bool turned = on != watch_;
    watch_ = on;
    if (turned && !adapter_.isEmpty()) {
        applyFilter();
    }
    if (on) {
        scan(kScanEveryMs / 1000 + 5);
    }
}

void BluetoothNearby::stopScan() {
    if (!scanning_ || adapter_.isEmpty()) {
        return;
    }
    bus().call(call(adapter_, "org.bluez.Adapter1", "StopDiscovery"), QDBus::NoBlock);
    scanning_ = false;
}

void BluetoothNearby::interfacesAdded(const QDBusMessage& message) {
    if (message.arguments().size() < 2) {
        return;
    }
    const QString path = message.arguments().at(0).value<QDBusObjectPath>().path();
    const auto interfaces = qdbus_cast<InterfaceMap>(message.arguments().at(1).value<QDBusArgument>());
    if (interfaces.contains("org.bluez.Device1")) {
        seen(path, interfaces.value("org.bluez.Device1"));
    }
}

void BluetoothNearby::propertiesChanged(const QDBusMessage& message) {
    if (message.arguments().size() >= 2 && message.arguments().at(0).toString() == "org.bluez.GattCharacteristic1") {
        // Find device from a linked phone, notified in pieces on its link characteristic.
        const auto found = linkFinds_.find(message.path());
        if (found == linkFinds_.end()) {
            return;
        }
        const auto changed = qdbus_cast<QVariantMap>(message.arguments().at(1).value<QDBusArgument>());
        if (changed.contains("Value")) {
            if (auto packet = found->second.add(bytes(changed.value("Value").toByteArray())); packet && onFind) {
                onFind(*packet);
            }
        }
        return;
    }
    if (message.arguments().size() < 2 || message.arguments().at(0).toString() != "org.bluez.Device1") {
        return;
    }
    const auto changed = qdbus_cast<QVariantMap>(message.arguments().at(1).value<QDBusArgument>());
    const QString path = message.path();
    if (changed.contains("Connected") && !changed.value("Connected").toBool()) {
        // A half-written ring from a device that went away is not kept.
        writes_.forget(path.toStdString());
        for (auto it = linkFinds_.begin(); it != linkFinds_.end();) {
            it = it->first.startsWith(path + "/") ? linkFinds_.erase(it) : std::next(it);
        }
    }
    if (changed.contains("Connected") && changed.value("Connected").toBool()) {
        // A Mac links to this PC to read it, and its own advertisement does not show the Nexus service to
        // BlueZ (macOS puts it in Apple's overflow area). Read it back once it has let go of the link.
        QTimer::singleShot(5000, this, [this, path] { readBack(path); });
    }
    const bool withSignal = changed.contains("RSSI");
    if (withSignal) {
        signalFor(path, changed.value("RSSI").toInt());
    }
    if (!withSignal && !changed.contains("ManufacturerData") && !changed.contains("UUIDs")) {
        return;
    }
    // With the service filter BlueZ reports only Nexus devices. Without it (Lock when away) every
    // phone and watch nearby sends these, so only a Nexus device is read again.
    if (watch_) {
        bool ours = std::any_of(pathOf_.begin(), pathOf_.end(), [&path](const auto& known) { return known.second == path; });
        if (!ours && changed.contains("UUIDs")) {
            ours = changed.value("UUIDs").toStringList().contains(kNearbyService, Qt::CaseInsensitive);
        }
        if (!ours && changed.contains("ManufacturerData")) {
            ours = qdbus_cast<ManufacturerMap>(changed.value("ManufacturerData").value<QDBusArgument>()).contains(kNearbyCompany);
        }
        if (!ours) {
            return;
        }
    }
    // Read the whole device so the service list and data come together.
    auto get = QDBusMessage::createMethodCall("org.bluez", path, "org.freedesktop.DBus.Properties", "GetAll");
    get << QString("org.bluez.Device1");
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(get), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, path, withSignal](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
            seen(path, qdbus_cast<QVariantMap>(reply.arguments().first().value<QDBusArgument>()), !withSignal);
        }
    });
}

void BluetoothNearby::signalFor(const QString& path, int rssi) {
    if (!onSignal || rssi >= 0 || rssi <= -127) {
        return;
    }
    for (const auto& [id, known] : pathOf_) {
        if (known == path) {
            onSignal(id, rssi);
            return;
        }
    }
    if (signalOwner) {
        if (const QString owner = signalOwner(path); !owner.isEmpty()) {
            onSignal(owner, rssi);
        }
    }
}

void BluetoothNearby::seen(const QString& path, const QVariantMap& device, bool withSignal) {
    if (device.contains("Address")) {
        addressOf_[path] = {device.value("Address").toString().toStdString(), device.value("AddressType").toString().toStdString()};
    }
    if (device.contains("Alias")) {
        nameOf_[path] = device.value("Alias").toString();
    }
    // BlueZ keeps the signal of a device only while it is heard in a scan.
    if (withSignal && device.contains("RSSI")) {
        signalFor(path, device.value("RSSI").toInt());
    }
    if (device.contains("ManufacturerData")) {
        const auto data = qdbus_cast<ManufacturerMap>(device.value("ManufacturerData").value<QDBusArgument>());
        if (data.contains(kNearbyCompany)) {
            const QByteArray value = data.value(kNearbyCompany).variant().toByteArray();
            if (auto presence = parsePresence(bytes(value))) {
                if (resolve) {
                    resolve(*presence);
                }
                const QString id = QString::fromStdString(formatUuid(presence->id.data()));
                pathOf_[id] = path;
                flushQuiet(id, path);
                if (onNearby) {
                    onNearby(*presence);
                }
                if (auto waiting = pending_.find(id); waiting != pending_.end()) {
                    const auto packet = waiting->second;
                    pending_.erase(waiting);
                    writeFind(path, packet);
                }
                return;
            }
        }
    }
    const QStringList uuids = device.value("UUIDs").toStringList();
    if (uuids.contains(kNearbyService, Qt::CaseInsensitive)) {
        readInfo(path);
    }
}

void BluetoothNearby::readInfo(const QString& path) {
    const auto last = lastRead_.find(path);
    if (last != lastRead_.end() && now() - last->second < kReadAgainMs) {
        return;
    }
    const auto where = addressOf_.find(path);
    if (where == addressOf_.end()) {
        return;
    }
    lastRead_[path] = now();
    // Over an LE link of our own: Device1.Connect went over classic Bluetooth to a Mac or a paired iPhone.
    QPointer<BluetoothNearby> self(this);
    std::thread([self, path, address = where->second.first, type = where->second.second, presence = payload_()] {
        std::optional<std::vector<std::uint8_t>> value;
        LeLink link;
        if (const auto info = att::uuid(kNearbyInfo); info && link.open(address, type)) {
            std::uint16_t mtu = att::kDefaultMtu;
            value = attRead(link, *info, 5000, &mtu);
            // The Mac may have a stale copy of our GATT table. Report our presence on the link
            // we already opened to read the Mac, where its own service is available.
            const auto peer = value ? parsePresence(*value) : std::nullopt;
            if (const auto writeTo = att::uuid(kNearbyLink); writeTo && peer && peer->platform == "macos") {
                attWrite(link, *writeTo, presence, 1000, mtu);
            }
        }
        QMetaObject::invokeMethod(QCoreApplication::instance(), [self, path, value] {
            if (self) {
                self->readDone(path, value, false);
            }
        }, Qt::QueuedConnection);
    }).detach();
}

void BluetoothNearby::withBlueZCharacteristic(const QString& devicePath, const QString& uuid, std::function<void(const QString&)> done) {
    auto pending = bus().asyncCall(QDBusMessage::createMethodCall("org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"));
    auto* watcher = new QDBusPendingCallWatcher(pending, this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [devicePath, uuid, done](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        QString found;
        if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
            const auto objects = qdbus_cast<ManagedObjects>(reply.arguments().first().value<QDBusArgument>());
            for (auto it = objects.begin(); it != objects.end(); ++it) {
                const auto characteristic = it.value().value("org.bluez.GattCharacteristic1");
                if (it.key().path().startsWith(devicePath + "/") && characteristic.value("UUID").toString().compare(uuid, Qt::CaseInsensitive) == 0) {
                    found = it.key().path();
                    break;
                }
            }
        }
        done(found);
    });
}

void BluetoothNearby::readBack(const QString& path) {
    if (addressOf_.count(path) != 0) {
        readInfo(path);
        return;
    }
    auto get = QDBusMessage::createMethodCall("org.bluez", path, "org.freedesktop.DBus.Properties", "GetAll");
    get << QString("org.bluez.Device1");
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(get), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, path](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) {
            return;
        }
        const auto device = qdbus_cast<QVariantMap>(reply.arguments().first().value<QDBusArgument>());
        if (device.contains("Address")) {
            addressOf_[path] = {device.value("Address").toString().toStdString(), device.value("AddressType").toString().toStdString()};
            readInfo(path);
        }
    });
}

void BluetoothNearby::readDone(const QString& path, const std::optional<std::vector<std::uint8_t>>& value, bool throughBlueZ) {
    if (!value && !throughBlueZ) {
        // A device BlueZ already holds a link to (a paired iPhone) refuses a second LE link of our own:
        // read it through BlueZ's GATT objects on that link instead.
        withBlueZCharacteristic(path, kNearbyInfo, [this, path](const QString& characteristic) {
            if (characteristic.isEmpty()) {
                readDone(path, std::nullopt, true);
                return;
            }
            auto read = call(characteristic, "org.bluez.GattCharacteristic1", "ReadValue");
            read << QVariantMap();
            auto* reading = new QDBusPendingCallWatcher(bus().asyncCall(read, 10000), this);
            connect(reading, &QDBusPendingCallWatcher::finished, this, [this, path](QDBusPendingCallWatcher* done) {
                done->deleteLater();
                const QDBusMessage reply = done->reply();
                std::optional<std::vector<std::uint8_t>> bytesRead;
                if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
                    bytesRead = bytes(reply.arguments().first().toByteArray());
                }
                readDone(path, bytesRead, true);
            });
        });
        return;
    }
    if (!value) {
        // Try again a few seconds later.
        lastRead_[path] = now() - (kReadAgainMs - 4000);
        return;
    }
    auto presence = parsePresence(*value);
    if (!presence) {
        return;
    }
    if (throughBlueZ && presence->platform == "macos") {
        withBlueZCharacteristic(path, kNearbyLink, [this](const QString& characteristic) {
            if (!characteristic.isEmpty()) {
                auto write = call(characteristic, "org.bluez.GattCharacteristic1", "WriteValue");
                write << array(payload_()) << QVariantMap{{"type", "request"}};
                bus().call(write, QDBus::NoBlock);
            }
        });
    }
    if (resolve) {
        resolve(*presence);
    }
    const QString id = QString::fromStdString(formatUuid(presence->id.data()));
    pathOf_[id] = path;
    flushQuiet(id, path);
    if (onNearby) {
        onNearby(*presence);
    }
    if (auto waiting = pending_.find(id); waiting != pending_.end()) {
        const auto packet = waiting->second;
        pending_.erase(waiting);
        writeFind(path, packet);
    }
}

void BluetoothNearby::sendQuiet(const std::string& deviceId, const std::vector<std::uint8_t>& packet) {
    const auto id = QString::fromStdString(deviceId);
    if (const auto known = pathOf_.find(id); known != pathOf_.end()) {
        writeFind(known->second, packet);
    } else {
        pendingQuiet_[id] = {QDeadlineTimer(120000), packet};
        scan(kSearchFor);
    }
}

void BluetoothNearby::clearQuiet() {
    pendingQuiet_.clear();
}

void BluetoothNearby::flushQuiet(const QString& id, const QString& path) {
    if (auto waiting = pendingQuiet_.find(id); waiting != pendingQuiet_.end()) {
        if (!waiting->second.first.hasExpired()) writeFind(path, waiting->second.second);
        pendingQuiet_.erase(waiting);
    }
}

void BluetoothNearby::ring(const std::string& deviceId, const std::vector<std::uint8_t>& packet) {
    const QString id = QString::fromStdString(deviceId);
    const auto known = pathOf_.find(id);
    if (known == pathOf_.end()) {
        // Not heard yet: look for it now instead of waiting for the next scan.
        pending_[id] = packet;
        scan(kSearchFor);
        return;
    }
    writeFind(known->second, packet);
}

void BluetoothNearby::writeFind(const QString& path, const std::vector<std::uint8_t>& packet) {
    const auto where = addressOf_.find(path);
    if (where == addressOf_.end()) {
        return;
    }
    QPointer<BluetoothNearby> self(this);
    std::thread([self, path, packet, address = where->second.first, type = where->second.second] {
        LeLink link;
        bool written = false;
        if (const auto find = att::uuid(kNearbyFind); find && link.open(address, type)) {
            written = attWrite(link, *find, packet);
        }
        if (written) {
            return;
        }
        // The link may be BlueZ's (a paired iPhone): write through its GATT objects then.
        QMetaObject::invokeMethod(QCoreApplication::instance(), [self, path, packet] {
            if (!self) {
                return;
            }
            self->withBlueZCharacteristic(path, kNearbyFind, [path, packet](const QString& characteristic) {
                if (characteristic.isEmpty()) {
                    return;
                }
                auto write = call(characteristic, "org.bluez.GattCharacteristic1", "WriteValue");
                QVariantMap options;
                options.insert("type", "request");
                write << array(packet) << options;
                bus().call(write, QDBus::NoBlock);
            });
        }, Qt::QueuedConnection);
    }).detach();
}

void BluetoothNearby::shareIfLinked() {
    if (!payload_) {
        return;
    }
    std::set<QString> devices;
    for (const auto& [id, path] : pathOf_) {
        devices.insert(path);
    }
    if (devices.empty()) {
        return;
    }
    auto pending = bus().asyncCall(QDBusMessage::createMethodCall("org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"));
    auto* watcher = new QDBusPendingCallWatcher(pending, this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, devices](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) {
            return;
        }
        const auto objects = qdbus_cast<ManagedObjects>(reply.arguments().first().value<QDBusArgument>());
        for (const QString& device : devices) {
            const auto found = objects.find(QDBusObjectPath(device));
            // Only on a link that is up: a write to a device that is away makes BlueZ connect to it.
            if (found == objects.end() || !found.value().value("org.bluez.Device1").value("Connected").toBool()) {
                continue;
            }
            for (auto it = objects.begin(); it != objects.end(); ++it) {
                const auto characteristic = it.value().value("org.bluez.GattCharacteristic1");
                if (!it.key().path().startsWith(device + "/") || characteristic.value("UUID").toString().compare(kNearbyLink, Qt::CaseInsensitive) != 0) {
                    continue;
                }
                const QString path = it.key().path();
                linkFinds_.try_emplace(path);
                // The phone drops the subscription when it publishes its service again (a new rotating id).
                if (!characteristic.value("Notifying").toBool()) {
                    bus().call(call(path, "org.bluez.GattCharacteristic1", "StartNotify"), QDBus::NoBlock);
                }
                auto write = call(path, "org.bluez.GattCharacteristic1", "WriteValue");
                QVariantMap options;
                options.insert("type", "request");
                write << array(payload_()) << options;
                bus().call(write, QDBus::NoBlock);
                break;
            }
        }
    });
}

void BluetoothNearby::directChannel(const QString& id, std::function<void(QString, std::string, std::string)> done) {
    const auto path = pathOf_.find(id);
    if (path == pathOf_.end()) return done({}, {}, {});
    const auto address = addressOf_.find(path->second);
    if (address == addressOf_.end()) return done({}, {}, {});
    withBlueZCharacteristic(path->second, "e7584e58-5553-426c-4500-4e6578757306",
        [done, radio = address->second](const QString& characteristic) {
            done(characteristic, radio.first, radio.second);
        });
}

QVariantMap BluetoothNearby::properties(const QString& path) const {
    QVariantMap values;
    if (path == kService) {
        values.insert("UUID", QString(kNearbyService));
        values.insert("Primary", true);
    } else if (path == kInfo) {
        values.insert("UUID", QString(kNearbyInfo));
        values.insert("Service", QVariant::fromValue(QDBusObjectPath(kService)));
        values.insert("Flags", QStringList{"read"});
    } else if (path == kFind) {
        values.insert("UUID", QString(kNearbyFind));
        values.insert("Service", QVariant::fromValue(QDBusObjectPath(kService)));
        values.insert("Flags", QStringList{"write"});
    } else if (path == kDirect) {
        values.insert("UUID", QString("e7584e58-5553-426c-4500-4e6578757305"));
        values.insert("Primary", true);
    } else if (path == kExchange) {
        values.insert("UUID", QString("e7584e58-5553-426c-4500-4e6578757306"));
        values.insert("Service", QVariant::fromValue(QDBusObjectPath(kDirect)));
        values.insert("Flags", QStringList{"read", "write"});
    } else if (path == kAdvert) {
        // Only the service, as on Windows: the 31 bytes of a classic advertisement hold
        // no room for the payload, so others read the Info characteristic.
        values.insert("Type", QString("peripheral"));
        // Mark this LE advertisement discoverable even when the adapter is not discoverable.
        values.insert("Discoverable", true);
        values.insert("ServiceUUIDs", QStringList{kNearbyService});
    }
    return values;
}

QString BluetoothNearby::interfaceOf(const QString& path) {
    if (path == kService || path == kDirect) return "org.bluez.GattService1";
    if (path == kInfo || path == kFind || path == kExchange) return "org.bluez.GattCharacteristic1";
    if (path == kAdvert) return "org.bluez.LEAdvertisement1";
    return {};
}

QDBusMessage BluetoothNearby::managedObjects(const QDBusMessage& message) const {
    ManagedObjects objects;
    for (const char* path : {kService, kInfo, kFind, kDirect, kExchange}) {
        InterfaceMap interfaces;
        interfaces.insert(interfaceOf(path), properties(path));
        objects.insert(QDBusObjectPath(path), interfaces);
    }
    return message.createReply(QVariant::fromValue(objects));
}

QString BluetoothNearby::introspect(const QString&) const {
    return {};
}

bool BluetoothNearby::handleMessage(const QDBusMessage& message, const QDBusConnection& connection) {
    const QString path = message.path();
    const QString interface = message.interface();
    const QString member = message.member();
    if (interface == "org.freedesktop.DBus.ObjectManager" && member == "GetManagedObjects") {
        connection.send(managedObjects(message));
        return true;
    }
    if (interface == "org.freedesktop.DBus.Properties") {
        if (member == "GetAll") {
            connection.send(message.createReply(QVariant::fromValue(properties(path))));
            return true;
        }
        if (member == "Get" && message.arguments().size() >= 2) {
            const QVariant value = properties(path).value(message.arguments().at(1).toString());
            connection.send(message.createReply(QVariant::fromValue(QDBusVariant(value))));
            return true;
        }
        return false;
    }
    if (interface == "org.bluez.LEAdvertisement1" && member == "Release") {
        connection.send(message.createReply());
        return true;
    }
    if (interface != "org.bluez.GattCharacteristic1") {
        return false;
    }
    const QVariantMap options = message.arguments().isEmpty() ? QVariantMap() : qdbus_cast<QVariantMap>(message.arguments().last().value<QDBusArgument>());
    const std::size_t offset = options.value("offset").toUInt();
    if (path == kExchange) {
        const auto from = options.value("device").value<QDBusObjectPath>().path();
        if (member == "ReadValue" && directRead) {
            connection.send(message.createReply(QVariant::fromValue(directRead(from).mid(offset))));
        } else if (member == "WriteValue" && offset == 0 && directWrite && message.arguments().size() >= 2 &&
                   directWrite(from, message.arguments().first().toByteArray())) {
            connection.send(message.createReply());
        } else {
            connection.send(message.createErrorReply("org.bluez.Error.NotPermitted", "Not permitted"));
        }
        return true;
    }
    if (member == "ReadValue" && path == kInfo) {
        // Whoever reads this is a Nexus device. A Mac advertises its service where BlueZ does not show it,
        // so it is read back once its own read is done and it has let go of the link.
        if (const QString from = options.value("device").value<QDBusObjectPath>().path(); !from.isEmpty()) {
            QTimer::singleShot(5000, this, [this, from] { readBack(from); });
        }
        const auto value = payload_ ? payload_() : std::vector<std::uint8_t>();
        const QByteArray whole = array(value);
        connection.send(message.createReply(QVariant::fromValue(offset < static_cast<std::size_t>(whole.size()) ? whole.mid(static_cast<int>(offset)) : QByteArray())));
        return true;
    }
    if (member == "WriteValue" && path == kFind && !message.arguments().isEmpty()) {
        const QByteArray value = message.arguments().first().toByteArray();
        const QString from = options.value("device").value<QDBusObjectPath>().path();
        connection.send(message.createReply());
        const auto now = QDateTime::currentMSecsSinceEpoch();
        if (auto packet = writes_.write(from.toStdString(), offset, bytes(value), now); packet && onFind) {
            onFind(*packet);
        }
        return true;
    }
    if (member == "StartNotify" || member == "StopNotify") {
        connection.send(message.createErrorReply("org.bluez.Error.NotSupported", "Not supported"));
        return true;
    }
    connection.send(message.createErrorReply("org.bluez.Error.NotPermitted", "Not permitted"));
    return true;
}

}
