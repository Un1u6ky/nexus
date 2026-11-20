#include "BluetoothNearby.hpp"

#include "Uuid.hpp"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusVariant>
#include <QDateTime>
#include <QTimer>

#include <algorithm>

namespace nexus {
namespace {

using InterfaceMap = QMap<QString, QVariantMap>;
using ManagedObjects = QMap<QDBusObjectPath, InterfaceMap>;
using ManufacturerMap = QMap<quint16, QDBusVariant>;

constexpr const char* kRoot = "/local/nexus";
constexpr const char* kService = "/local/nexus/service0";
constexpr const char* kInfo = "/local/nexus/service0/char0";
constexpr const char* kFind = "/local/nexus/service0/char1";
constexpr const char* kAdvert = "/local/nexus/advert0";
constexpr int kScanOn = 4;
constexpr int kScanEveryMs = 60000;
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
    cycle_ = new QTimer(this);
    connect(cycle_, &QTimer::timeout, this, [this] { scan(watch_ ? kScanEveryMs / 1000 + 5 : kScanOn); });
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
    if (message.arguments().size() < 2 || message.arguments().at(0).toString() != "org.bluez.Device1") {
        return;
    }
    const auto changed = qdbus_cast<QVariantMap>(message.arguments().at(1).value<QDBusArgument>());
    const QString path = message.path();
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
    if (last != lastRead_.end() && now() - last->second < 60000) {
        return;
    }
    lastRead_[path] = now();
    auto connectCall = call(path, "org.bluez.Device1", "Connect");
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(connectCall, 10000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, path](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (self->reply().type() != QDBusMessage::ReplyMessage) {
            lastRead_[path] = now() - 56000;
            return;
        }
        withCharacteristic(path, kNearbyInfo, [this, path](QString characteristic) {
            if (characteristic.isEmpty()) {
                bus().call(call(path, "org.bluez.Device1", "Disconnect"), QDBus::NoBlock);
                return;
            }
            auto read = call(characteristic, "org.bluez.GattCharacteristic1", "ReadValue");
            read << QVariantMap();
            auto* reading = new QDBusPendingCallWatcher(bus().asyncCall(read, 10000), this);
            connect(reading, &QDBusPendingCallWatcher::finished, this, [this, path](QDBusPendingCallWatcher* done) {
                done->deleteLater();
                const QDBusMessage reply = done->reply();
                if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
                    if (auto presence = parsePresence(bytes(reply.arguments().first().toByteArray()))) {
                        if (resolve) {
                            resolve(*presence);
                        }
                        const QString id = QString::fromStdString(formatUuid(presence->id.data()));
                        pathOf_[id] = path;
                        if (onNearby) {
                            onNearby(*presence);
                        }
                        if (auto waiting = pending_.find(id); waiting != pending_.end()) {
                            const auto packet = waiting->second;
                            pending_.erase(waiting);
                            writeFind(path, packet);
                            return;
                        }
                    }
                }
                bus().call(call(path, "org.bluez.Device1", "Disconnect"), QDBus::NoBlock);
            });
        });
    });
}

void BluetoothNearby::withCharacteristic(const QString& devicePath, const QString& uuid, std::function<void(QString)> done, int attempts) {
    auto get = QDBusMessage::createMethodCall("org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects");
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(get), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, devicePath, uuid, done, attempts](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
            const auto objects = qdbus_cast<ManagedObjects>(reply.arguments().first().value<QDBusArgument>());
            for (auto it = objects.begin(); it != objects.end(); ++it) {
                const QString path = it.key().path();
                if (!path.startsWith(devicePath + "/") || !it.value().contains("org.bluez.GattCharacteristic1")) {
                    continue;
                }
                if (it.value().value("org.bluez.GattCharacteristic1").value("UUID").toString().compare(uuid, Qt::CaseInsensitive) == 0) {
                    done(path);
                    return;
                }
            }
        }
        // Services resolve a moment after the connection.
        if (attempts <= 0) {
            done({});
            return;
        }
        QTimer::singleShot(250, this, [this, devicePath, uuid, done, attempts] { withCharacteristic(devicePath, uuid, done, attempts - 1); });
    });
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
    auto connectCall = call(path, "org.bluez.Device1", "Connect");
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(connectCall, 10000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, path, packet](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        withCharacteristic(path, kNearbyFind, [this, path, packet](QString characteristic) {
            if (characteristic.isEmpty()) {
                return;
            }
            auto write = call(characteristic, "org.bluez.GattCharacteristic1", "WriteValue");
            QVariantMap options;
            options.insert("type", "request");
            write << array(packet) << options;
            auto* writing = new QDBusPendingCallWatcher(bus().asyncCall(write, 10000), this);
            connect(writing, &QDBusPendingCallWatcher::finished, this, [path](QDBusPendingCallWatcher* done) {
                done->deleteLater();
                bus().call(call(path, "org.bluez.Device1", "Disconnect"), QDBus::NoBlock);
            });
        });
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
    } else if (path == kAdvert) {
        // Only the service, as on Windows: the 31 bytes of a classic advertisement hold
        // no room for the payload, so others read the Info characteristic.
        values.insert("Type", QString("peripheral"));
        values.insert("ServiceUUIDs", QStringList{kNearbyService});
    }
    return values;
}

QString BluetoothNearby::interfaceOf(const QString& path) {
    if (path == kService) return "org.bluez.GattService1";
    if (path == kInfo || path == kFind) return "org.bluez.GattCharacteristic1";
    if (path == kAdvert) return "org.bluez.LEAdvertisement1";
    return {};
}

QDBusMessage BluetoothNearby::managedObjects(const QDBusMessage& message) const {
    ManagedObjects objects;
    for (const char* path : {kService, kInfo, kFind}) {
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
    if (member == "ReadValue" && path == kInfo) {
        const auto value = payload_ ? payload_() : std::vector<std::uint8_t>();
        const QByteArray whole = array(value);
        connection.send(message.createReply(QVariant::fromValue(offset < static_cast<std::size_t>(whole.size()) ? whole.mid(static_cast<int>(offset)) : QByteArray())));
        return true;
    }
    if (member == "WriteValue" && path == kFind && !message.arguments().isEmpty()) {
        const QByteArray value = message.arguments().first().toByteArray();
        const QString from = options.value("device").value<QDBusObjectPath>().path();
        auto& assembler = writes_[from];
        connection.send(message.createReply());
        if (auto packet = assembler.write(offset, bytes(value)); packet && onFind) {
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
