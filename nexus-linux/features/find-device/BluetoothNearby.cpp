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
constexpr const char* kLink = "/local/nexus/service0/char2";
constexpr const char* kDirect = "/local/nexus/service1";
constexpr const char* kExchange = "/local/nexus/service1/char0";
constexpr const char* kAdvert = "/local/nexus/advert0";
constexpr const char* kPresenceAdvert = "/local/nexus/advert1";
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
    retry_ = new QTimer(this);
    retry_->setSingleShot(true);
    connect(retry_, &QTimer::timeout, this, &BluetoothNearby::advertise);
}

BluetoothNearby::~BluetoothNearby() {
    if (!adapter_.isEmpty()) {
        if (scanning_) {
            bus().call(call(adapter_, "org.bluez.Adapter1", "StopDiscovery"), QDBus::NoBlock);
        }
        auto unadvertise = call(adapter_, "org.bluez.LEAdvertisingManager1", "UnregisterAdvertisement");
        unadvertise << QVariant::fromValue(QDBusObjectPath(kAdvert));
        bus().call(unadvertise, QDBus::NoBlock);
        auto stopPresence = call(adapter_, "org.bluez.LEAdvertisingManager1", "UnregisterAdvertisement");
        stopPresence << QVariant::fromValue(QDBusObjectPath(kPresenceAdvert));
        bus().call(stopPresence, QDBus::NoBlock);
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
    bus().connect("org.bluez", "", "org.freedesktop.DBus.ObjectManager", "InterfacesRemoved", this, SLOT(interfacesRemoved(QDBusMessage)));
    bus().connect("org.bluez", "", "org.freedesktop.DBus.Properties", "PropertiesChanged", this, SLOT(propertiesChanged(QDBusMessage)));
    findAdapter();
    // bluetoothd forgets this app's service and advertisement when it restarts (an update, or
    // `systemctl restart bluetooth`): this PC then stopped advertising until Nexus restarted.
    auto* watcher = new QDBusServiceWatcher("org.bluez", bus(), QDBusServiceWatcher::WatchForRegistration, this);
    connect(watcher, &QDBusServiceWatcher::serviceRegistered, this, [this] {
        resetAdapter();
        QTimer::singleShot(1000, this, [this] { findAdapter(); });
    });
    cycle_ = new QTimer(this);
    connect(cycle_, &QTimer::timeout, this, [this] {
        const auto at = now();
        const bool searching = std::any_of(knownRefresh_.begin(), knownRefresh_.end(), [this, at](const auto& entry) {
            const auto known = knownPresence_.find(entry.first);
            return known != knownPresence_.end() && searchForWindows(known->second.platform, at - entry.second);
        });
        scan(watch_ ? kScanEveryMs / 1000 + 5 : searching ? kSearchFor : kScanOn);
        // A device known to be Nexus is read again by its address, whether or not its advertisement shows the
        // service: a Mac's does not. readInfo limits repeated reads of the same address.
        for (const auto& [id, path] : pathOf_) {
            const auto known = knownPresence_.find(id);
            if (known != knownPresence_.end()) {
                // Windows may write Link from a different address than it advertises.
                // Let seen() read the current advertisement instead of dialing the central.
                if (known->second.platform == "windows") continue;
                const bool cachedPhone = known->second.platform == "ios" ||
                    (known->second.platform == "android" && !known->second.name.empty());
                if (cachedPhone) {
                    const auto refreshed = knownRefresh_.find(id);
                    // An iPhone in front reads this PC's Info every 20 seconds, and an Android phone
                    // advertises its compact presence on every scan. Both refresh the cached sighting,
                    // so this PC need not open a competing LE link to the phone.
                    if (refreshed != knownRefresh_.end() && now() - refreshed->second < 35000) continue;
                }
            }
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

void BluetoothNearby::resetAdapter() {
    adapter_.clear();
    retry_->stop();
    advertisement_.reset();
    deferredReads_.clear();
    registered_ = false;
    scanning_ = false;
    scanUntil_ = 0;
    linkFinds_.clear();
    lastRead_.clear();
    reading_.clear();
    retryable_.clear();
    defaultIntervals_ = false;
    shortPresenceUntil_ = QDeadlineTimer();
    nextPresence_ = QDeadlineTimer();
    shortPresenceDisabled_ = false;
    shortPresenceFailures_ = 0;
    addressOf_.clear();
    pathOf_.clear();
    phones_.clear();
    knownPresence_.clear();
    knownRefresh_.clear();
    macQuiet_.clear();
    nameOf_.clear();
}

void BluetoothNearby::findAdapter() {
    if (!adapter_.isEmpty()) return;
    const auto generation = advertisement_.generation();
    auto pending = bus().asyncCall(QDBusMessage::createMethodCall("org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"));
    auto* watcher = new QDBusPendingCallWatcher(pending, this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, generation](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (!adapter_.isEmpty() || generation != advertisement_.generation()) return;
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
        // Give older controllers a chance to advertise before opening outgoing links.
        registerAll();
        for (auto it = objects.begin(); it != objects.end(); ++it) {
            if (it.value().contains("org.bluez.Device1")) {
                seen(it.key().path(), it.value().value("org.bluez.Device1"));
            }
        }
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
    if (adapter_.isEmpty() || !advertisement_.begin()) return;
    const auto generation = advertisement_.generation();
    auto advert = call(adapter_, "org.bluez.LEAdvertisingManager1", "RegisterAdvertisement");
    advert << QVariant::fromValue(QDBusObjectPath(kAdvert)) << QVariantMap();
    auto* watch = new QDBusPendingCallWatcher(bus().asyncCall(advert), this);
    connect(watch, &QDBusPendingCallWatcher::finished, this, [this, generation](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const auto reply = self->reply();
        const bool active = reply.type() == QDBusMessage::ReplyMessage ||
                            reply.errorName() == "org.bluez.Error.AlreadyExists";
        if (!advertisement_.finish(generation, active)) return;
        if (!active && !defaultIntervals_) {
            // Older BlueZ/controller combinations may reject custom intervals.
            defaultIntervals_ = true;
            retry_->start(250);
        } else if (!active) {
            retry_->start(15000);
        }
        // Scanning must still work on adapters that cannot advertise at all.
        for (const auto& path : std::exchange(deferredReads_, {})) readInfo(path);
    });
}

// The service UUID and rotating presence do not fit in one legacy packet.
// BlueZ can rotate a second, short-lived advertisement alongside the service.
// Android and Windows can hear us even if their reverse GATT connection times out.
void BluetoothNearby::advertisePresence() {
    if (adapter_.isEmpty() || advertisement_.idle() || advertisement_.registering() ||
        shortPresenceDisabled_ || shortPresenceUntil_.hasExpired() || !nextPresence_.hasExpired()) return;
    // An active iPhone needs the radio for its own reads and advertisements.
    // The rotating extra advertisement is only needed for Windows and Android.
    for (const auto& [id, path] : pathOf_) {
        const auto known = knownPresence_.find(id);
        if (known == knownPresence_.end() || known->second.platform != "ios") continue;
        const auto refreshed = knownRefresh_.find(id);
        if (refreshed != knownRefresh_.end() && now() - refreshed->second < 35000) return;
    }
    nextPresence_ = QDeadlineTimer(4000);
    auto request = call(adapter_, "org.bluez.LEAdvertisingManager1", "RegisterAdvertisement");
    request << QVariant::fromValue(QDBusObjectPath(kPresenceAdvert)) << QVariantMap();
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(request), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher* result) {
        result->deleteLater();
        const bool registered = result->reply().type() == QDBusMessage::ReplyMessage;
        if (registered) shortPresenceFailures_ = 0;
        else if (++shortPresenceFailures_ >= 2) shortPresenceDisabled_ = true;
        const int delay = registered ? 13000 : 4000;
        nextPresence_ = QDeadlineTimer(delay);
        QTimer::singleShot(delay, Qt::PreciseTimer, this, &BluetoothNearby::advertisePresence);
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
    if (adapter_.isEmpty() && interfaces.contains("org.bluez.GattManager1")) {
        findAdapter();
    }
    if (interfaces.contains("org.bluez.Device1")) {
        seen(path, interfaces.value("org.bluez.Device1"));
    }
}

void BluetoothNearby::interfacesRemoved(const QDBusMessage& message) {
    const auto args = message.arguments();
    if (args.size() < 2 || adapter_.isEmpty()) return;
    const auto path = args[0].value<QDBusObjectPath>().path();
    const auto removed = args[1].toStringList();
    if (removed.contains("org.bluez.Device1")) {
        // A rotated address can otherwise occupy the controller for eight seconds on
        // every scan. Keep the peer's identity; seen() will supply the live address.
        const auto address = addressOf_.find(path);
        if (address != addressOf_.end() && address->second.second == "random") {
            for (const auto& [id, knownPath] : pathOf_) {
                if (knownPath != path) continue;
                const auto known = knownPresence_.find(id);
                if (known != knownPresence_.end() && known->second.platform != "windows") return;
            }
            for (auto it = pathOf_.begin(); it != pathOf_.end();) {
                it = it->second == path ? pathOf_.erase(it) : std::next(it);
            }
            addressOf_.erase(address);
            nameOf_.erase(path);
            deferredReads_.erase(path);
            retryable_.erase(path);
        }
        return;
    }
    if (path != adapter_) return;
    if (!removed.contains("org.bluez.Adapter1") && !removed.contains("org.bluez.GattManager1")) return;
    resetAdapter();
    QTimer::singleShot(1000, this, [this] { findAdapter(); });
}

void BluetoothNearby::propertiesChanged(const QDBusMessage& message) {
    if (message.arguments().size() >= 2 && message.arguments().at(0).toString() == "org.bluez.Adapter1") {
        const auto changed = qdbus_cast<QVariantMap>(message.arguments().at(1).value<QDBusArgument>());
        if (changed.value("Powered").toBool()) {
            if (adapter_.isEmpty()) findAdapter();
            else if (message.path() == adapter_ && advertisement_.idle()) retry_->start(250);
        }
        return;
    }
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
        if (!shortPresenceUntil_.hasExpired()) QTimer::singleShot(350, this, &BluetoothNearby::advertisePresence);
        if (advertisement_.idle() && path.startsWith(adapter_ + "/dev_") &&
            (retry_->remainingTime() < 0 || retry_->remainingTime() > 250)) {
            retry_->start(250);
        }
        // A half-written ring from a device that went away is not kept.
        writes_.forget(path.toStdString());
        if (directDisconnected) directDisconnected(path);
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
    for (const auto& [id, knownPath] : pathOf_) {
        if (knownPath != path) continue;
        const auto known = knownPresence_.find(id);
        if (known != knownPresence_.end() && known->second.platform == "ios") {
            const auto refreshed = knownRefresh_.find(id);
            if (refreshed == knownRefresh_.end() || now() - refreshed->second >= 5000) {
                knownRefresh_[id] = now();
                if (onNearby) {
                    Presence fresh = known->second;
                    onNearby(fresh);
                }
            }
        }
        break;
    }
    if (device.contains("ManufacturerData")) {
        const auto data = qdbus_cast<ManufacturerMap>(device.value("ManufacturerData").value<QDBusArgument>());
        if (data.contains(kNearbyCompany)) {
            const QByteArray value = data.value(kNearbyCompany).variant().toByteArray();
            if (auto presence = parsePresence(bytes(value))) {
                notePresence(path, *presence);
                // A new Android address can arrive just after the scan timer. Read its
                // name and return our presence now, while the phone is advertising.
                if (presence->platform == "android" && presence->name.empty()) readInfo(path);
                return;
            }
        }
    }
    const QStringList uuids = device.value("UUIDs").toStringList();
    if (uuids.contains(kNearbyService, Qt::CaseInsensitive)) {
        retryable_.insert(path);
        readInfo(path);
    }
}

void BluetoothNearby::readInfo(const QString& path) {
    if (directBusy && directBusy(path)) return;
    for (const auto& [id, knownPath] : pathOf_) {
        if (knownPath != path) continue;
        const auto known = knownPresence_.find(id);
        if (known != knownPresence_.end()) {
            const bool cachedPhone = known->second.platform == "ios" ||
                (known->second.platform == "android" && !known->second.name.empty());
            if (cachedPhone) {
                const auto refreshed = knownRefresh_.find(id);
                if (refreshed != knownRefresh_.end() && now() - refreshed->second < 35000) return;
            }
        }
        break;
    }
    if (macQuiet_.count(path) || reading_.count(path)) return;
    if (advertisement_.registering()) {
        deferredReads_.insert(path);
        return;
    }
    const auto last = lastRead_.find(path);
    if (last != lastRead_.end() && now() - last->second < kReadAgainMs) {
        return;
    }
    const auto where = addressOf_.find(path);
    if (where == addressOf_.end()) {
        return;
    }
    lastRead_[path] = now();
    reading_.insert(path);
    // Over an LE link of our own: Device1.Connect went over classic Bluetooth to a Mac or a paired iPhone.
    QPointer<BluetoothNearby> self(this);
    std::thread([self, path, address = where->second.first, type = where->second.second, presence = payload_()] {
        std::optional<std::vector<std::uint8_t>> value;
        bool replied = false;
        LeLink link;
        if (const auto info = att::uuid(kNearbyInfo); info && link.open(address, type)) {
            std::uint16_t mtu = att::kDefaultMtu;
            value = attRead(link, *info, 5000, &mtu);
            // Peers can learn our presence on this same link, even when
            // the controller cannot accept a connection in the other direction.
            const auto peer = value ? parsePresence(*value) : std::nullopt;
            if (const auto writeTo = att::uuid(kNearbyLink); writeTo && peer && acceptsPresenceWrite(peer->platform)) {
                const bool compact = usesShortPresence(peer->platform);
                const auto data = compact ? shortPresence(presence) : presence;
                if (!data.empty() && (!compact || mtu >= data.size() + 3))
                    replied = attWrite(link, *writeTo, data, 1000, mtu);
            }
        }
        QMetaObject::invokeMethod(QCoreApplication::instance(), [self, path, value, replied] {
            if (self) {
                self->readDone(path, value, false, replied);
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
            const auto device = objects.find(QDBusObjectPath(devicePath));
            const bool connected = device != objects.end() &&
                device.value().value("org.bluez.Device1").value("Connected").toBool();
            if (connected) {
                for (auto it = objects.begin(); it != objects.end(); ++it) {
                    const auto characteristic = it.value().value("org.bluez.GattCharacteristic1");
                    if (it.key().path().startsWith(devicePath + "/") && characteristic.value("UUID").toString().compare(uuid, Qt::CaseInsensitive) == 0) {
                        found = it.key().path();
                        break;
                    }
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

void BluetoothNearby::readDone(const QString& path, const std::optional<std::vector<std::uint8_t>>& value,
                               bool throughBlueZ, bool replied) {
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
    reading_.erase(path);
    if (!value) {
        // One early retry per sighting. Old random addresses must not cause
        // endless connection attempts after a phone or PC rotates its address.
        constexpr int retryMs = 4000;
        lastRead_[path] = now() - (kReadAgainMs - retryMs);
        if (retryable_.erase(path)) {
            QTimer::singleShot(retryMs, Qt::PreciseTimer, this, [this, path] { readInfo(path); });
        }
        return;
    }
    auto presence = parsePresence(*value);
    if (!presence) {
        return;
    }
    if (throughBlueZ && (presence->platform == "macos" || usesShortPresence(presence->platform))) {
        const bool compact = usesShortPresence(presence->platform);
        if (!compact && macQuiet_.insert(path).second) {
            QTimer::singleShot(macLinkQuietMs, Qt::PreciseTimer, this, [this, path] {
                if (macQuiet_.erase(path)) readInfo(path);
            });
        }
        withBlueZCharacteristic(path, kNearbyLink, [this, compact](const QString& characteristic) {
            if (!characteristic.isEmpty()) {
                auto write = call(characteristic, "org.bluez.GattCharacteristic1", "WriteValue");
                const auto payload = payload_();
                write << array(compact ? shortPresence(payload) : payload) << QVariantMap{{"type", "request"}};
                bus().call(write, QDBus::NoBlock);
            }
        });
    }
    notePresence(path, *presence, replied ? Source::Replied : Source::Discovery);
}

void BluetoothNearby::notePresence(const QString& path, Presence& presence, Source source) {
    const auto seen = presence.id;
    if (resolve) {
        resolve(presence);
    }
    if (source == Source::Link) {
        if (presence.id == seen) return;
        // The peer just provided a fresh record. Skip the delayed read on this address.
        lastRead_[path] = now();
        retryable_.erase(path);
    } else {
        retryable_.insert(path);
    }
    const QString id = QString::fromStdString(formatUuid(presence.id.data()));
    if (presence.name.empty() && presence.hosts.empty()) {
        const auto cached = knownPresence_.find(id);
        if (cached != knownPresence_.end() && !cached->second.name.empty()) {
            presence.name = cached->second.name;
            presence.hosts = cached->second.hosts;
        }
    }
    if (needsPresenceAdvertisement(presence.platform, source != Source::Discovery)) {
        shortPresenceUntil_ = QDeadlineTimer(45000);
        QTimer::singleShot(350, this, &BluetoothNearby::advertisePresence);
    }
    knownPresence_[id] = presence;
    knownRefresh_[id] = now();
    if (needsPhoneLink(presence.platform)) phones_.insert(path);
    else phones_.erase(path);
    // Keep using the address Windows advertised for outgoing requests.
    if (source != Source::Link || !pathOf_.count(id)) pathOf_[id] = path;
    const auto destination = pathOf_.at(id);
    flushQuiet(id, destination);
    if (onNearby) {
        onNearby(presence);
    }
    if (auto waiting = pending_.find(id); waiting != pending_.end()) {
        const auto packet = waiting->second;
        pending_.erase(waiting);
        writeFind(destination, packet);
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
        // Mac receives our presence on the short Info link. Subscribing to its
        // Link characteristic can keep the controller busy between scans.
        if (phones_.count(path)) devices.insert(path);
    }
    std::map<QString, QString> platforms;
    for (const auto& [id, path] : pathOf_) {
        const auto known = knownPresence_.find(id);
        if (known != knownPresence_.end()) platforms[path] = QString::fromStdString(known->second.platform);
    }
    if (devices.empty()) {
        return;
    }
    auto pending = bus().asyncCall(QDBusMessage::createMethodCall("org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"));
    auto* watcher = new QDBusPendingCallWatcher(pending, this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, devices, platforms](QDBusPendingCallWatcher* self) {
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
            const auto phone = found.value().value("org.bluez.Device1");
            const auto platform = platforms.find(device);
            if (platform != platforms.end() && platform->second == "ios" && !phone.value("Paired").toBool() && !phone.value("Bonded").toBool()) {
                continue;
            }
            for (auto it = objects.begin(); it != objects.end(); ++it) {
                const auto characteristic = it.value().value("org.bluez.GattCharacteristic1");
                if (!it.key().path().startsWith(device + "/") || characteristic.value("UUID").toString().compare(kNearbyLink, Qt::CaseInsensitive) != 0) {
                    continue;
                }
                const QString path = it.key().path();
                const auto flags = characteristic.value("Flags").toStringList();
                const bool canNotify = flags.contains("notify") || flags.contains("indicate");
                // The phone drops the subscription when it publishes its service again (a new rotating id).
                if (canNotify) linkFinds_.try_emplace(path);
                if (canNotify && !characteristic.value("Notifying").toBool()) {
                    bus().call(call(path, "org.bluez.GattCharacteristic1", "StartNotify"), QDBus::NoBlock);
                }
                auto write = call(path, "org.bluez.GattCharacteristic1", "WriteValue");
                QVariantMap options;
                options.insert("type", "request");
                const auto payload = payload_();
                write << array(canNotify ? payload : shortPresence(payload)) << options;
                bus().call(write, QDBus::NoBlock);
                break;
            }
        }
    });
}

void BluetoothNearby::directChannel(const QString& id, std::function<void(QString, std::string, std::string)> done, bool raw) {
    const auto path = pathOf_.find(id);
    if (path == pathOf_.end()) return done({}, {}, {});
    const auto address = addressOf_.find(path->second);
    if (address == addressOf_.end()) return done({}, {}, {});
    // Leave the radio free for the phone to reverse roles after the wake write.
    const QString device = path->second;
    lastRead_[path->second] = now();
    const auto known = knownPresence_.find(id);
    if (raw || (known != knownPresence_.end() && known->second.platform == "ios")) {
        return done({}, address->second.first, address->second.second);
    }
    withBlueZCharacteristic(device, "e7584e58-5553-426c-4500-4e6578757306",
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
    } else if (path == kFind || path == kLink) {
        values.insert("UUID", QString(path == kFind ? kNearbyFind : kNearbyLink));
        values.insert("Service", QVariant::fromValue(QDBusObjectPath(kService)));
        values.insert("Flags", QStringList{"write"});
    } else if (path == kDirect) {
        values.insert("UUID", QString("e7584e58-5553-426c-4500-4e6578757305"));
        values.insert("Primary", true);
    } else if (path == kExchange) {
        values.insert("UUID", QString("e7584e58-5553-426c-4500-4e6578757306"));
        values.insert("Service", QVariant::fromValue(QDBusObjectPath(kDirect)));
        values.insert("Flags", QStringList{"read", "write"});
    } else if (path == kAdvert || path == kPresenceAdvert) {
        values.insert("Type", QString("peripheral"));
        // Mark this LE advertisement discoverable even when the adapter is not discoverable.
        values.insert("Discoverable", true);
        if (path == kAdvert) {
            values.insert("ServiceUUIDs", QStringList{kNearbyService});
        } else {
            const auto data = shortPresence(payload_());
            if (data.empty()) return {};
            ManufacturerMap manufacturer;
            manufacturer.insert(kNearbyCompany, QDBusVariant(array(data)));
            values.insert("ManufacturerData", QVariant::fromValue(manufacturer));
            values.insert("Timeout", QVariant::fromValue(quint16(12)));
        }
        if (!defaultIntervals_) {
            values.insert("MinInterval", quint32(100));
            values.insert("MaxInterval", quint32(150));
        }
    }
    return values;
}

QString BluetoothNearby::interfaceOf(const QString& path) {
    if (path == kService || path == kDirect) return "org.bluez.GattService1";
    if (path == kInfo || path == kFind || path == kLink || path == kExchange) return "org.bluez.GattCharacteristic1";
    if (path == kAdvert || path == kPresenceAdvert) return "org.bluez.LEAdvertisement1";
    return {};
}

QDBusMessage BluetoothNearby::managedObjects(const QDBusMessage& message) const {
    ManagedObjects objects;
    for (const char* path : {kService, kInfo, kFind, kLink, kDirect, kExchange}) {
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
        if (path != kAdvert) return true;
        advertisement_.reset();
        retry_->start(250);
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
        // so it is read back once its own read is done and it has let go of the link. An iPhone reading
        // here already advertises its own presence: refresh it from the cached reading instead.
        bool refreshedPhone = false;
        if (const QString from = options.value("device").value<QDBusObjectPath>().path(); !from.isEmpty()) {
            for (const auto& [id, knownPath] : pathOf_) {
                if (knownPath != from) continue;
                const auto cached = knownPresence_.find(id);
                if (cached != knownPresence_.end() && cached->second.platform == "ios") {
                    knownRefresh_[id] = now();
                    if (onNearby) {
                        Presence fresh = cached->second;
                        onNearby(fresh);
                    }
                    refreshedPhone = true;
                }
                break;
            }
            if (!refreshedPhone) QTimer::singleShot(5000, this, [this, from] { readBack(from); });
        }
        const auto value = payload_ ? payload_() : std::vector<std::uint8_t>();
        const QByteArray whole = array(value);
        connection.send(message.createReply(QVariant::fromValue(offset < static_cast<std::size_t>(whole.size()) ? whole.mid(static_cast<int>(offset)) : QByteArray())));
        return true;
    }
    if (member == "WriteValue" && path == kLink && !message.arguments().isEmpty()) {
        const auto from = options.value("device").value<QDBusObjectPath>().path();
        connection.send(message.createReply());
        if (!from.isEmpty() && offset == 0) {
            if (auto peer = windowsLinkPresence(bytes(message.arguments().first().toByteArray()))) {
                notePresence(from, *peer, Source::Link);
            }
        }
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
