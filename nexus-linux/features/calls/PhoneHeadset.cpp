#include "PhoneHeadset.hpp"

#include "HeadsetRules.hpp"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusReply>
#include <QFile>
#include <QStringList>
#include <QSaveFile>
#include <QTimer>
#include <QVariantMap>

#include <algorithm>
#include <cctype>
#include <vector>

using NexusBusInterfaces = QMap<QString, QVariantMap>;
using NexusBusObjects = QMap<QDBusObjectPath, NexusBusInterfaces>;
Q_DECLARE_METATYPE(NexusBusInterfaces)
Q_DECLARE_METATYPE(NexusBusObjects)

namespace nexus {
namespace {

constexpr const char* kBlueZService = "org.bluez";
constexpr const char* kTelephonyService = "org.pipewire.Telephony";
constexpr const char* kTelephonyManagerPath = "/org/pipewire/Telephony";
constexpr const char* kObjectManager = "org.freedesktop.DBus.ObjectManager";
constexpr const char* kDeviceInterface = "org.bluez.Device1";
constexpr const char* kHfpAgUuid = "0000111f-0000-1000-8000-00805f9b34fb";
constexpr const char* kAgInterface = "org.pipewire.Telephony.AudioGateway1";
constexpr const char* kCallInterface = "org.pipewire.Telephony.Call1";

void registerBusTypes() {
    static const bool registered = [] {
        qDBusRegisterMetaType<NexusBusInterfaces>();
        qDBusRegisterMetaType<NexusBusObjects>();
        return true;
    }();
    (void)registered;
}

QString normalizedMac(const QString& value) {
    QString out;
    for (const QChar c : value) {
        if (c != ':' && c != '-' && c != ' ') out.append(c.toLower());
    }
    return out;
}

NexusBusObjects managedObjects(const QDBusConnection& bus, const QString& service, const QString& path,
                               int timeoutMs) {
    registerBusTypes();
    QDBusMessage call = QDBusMessage::createMethodCall(service, path, kObjectManager, "GetManagedObjects");
    const QDBusMessage reply = bus.call(call, QDBus::Block, timeoutMs);
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) return {};
    const QVariant first = reply.arguments().first();
    if (!first.canConvert<QDBusArgument>()) return {};
    return qdbus_cast<NexusBusObjects>(first.value<QDBusArgument>());
}

void callNoReply(const QDBusConnection& bus, const QString& service, const QString& path,
                 const QString& interface, const QString& method, const QVariantList& args = {}) {
    QDBusMessage call = QDBusMessage::createMethodCall(service, path, interface, method);
    if (!args.isEmpty()) call.setArguments(args);
    bus.call(call, QDBus::NoBlock);
}

}

PhoneHeadset::PhoneHeadset(const QString& dataDir, QObject* parent)
    : QObject(parent), dataDir_(dataDir), dataFile_(dataDir + "/phone-headset.txt") {
    load();
    poll_ = new QTimer(this);
    poll_->setInterval(350);
    connect(poll_, &QTimer::timeout, this, &PhoneHeadset::pollTelephony);
    phoneTimer_ = new QTimer(this);
    phoneTimer_->setInterval(5000);
    connect(phoneTimer_, &QTimer::timeout, this, &PhoneHeadset::pollPhones);
    connectTimer_ = new QTimer(this);
    connectTimer_->setSingleShot(true);
    connect(connectTimer_, &QTimer::timeout, this, [this] {
        if (connecting_) connectFailed("Could not connect to the phone as a headset.");
    });
}

PhoneHeadset::~PhoneHeadset() {
    poll_->stop();
    phoneTimer_->stop();
    connectTimer_->stop();
    audioWanted_ = false;
    audioBridge_.stop();
    disconnectCurrent();
}

void PhoneHeadset::load() {
    QFile file(dataFile_);
    if (!file.open(QIODevice::ReadOnly)) return;
    const QStringList lines = QString::fromUtf8(file.readAll()).split('\n');
    enabled_ = lines.value(0).trimmed() == "on";
    selectedId_ = lines.value(1).trimmed();
}

void PhoneHeadset::save() const {
    QSaveFile file(dataFile_);
    if (!file.open(QIODevice::WriteOnly)) return;
    const QByteArray state = ((enabled_ ? "on\n" : "off\n") + selectedId_ + "\n").toUtf8();
    if (file.write(state) == state.size()) file.commit();
}

void PhoneHeadset::startIfEnabled() {
    if (enabled_) start();
}

void PhoneHeadset::setEnabled(bool enabled) {
    if (enabled_ == enabled) return;
    enabled_ = enabled;
    save();
    if (enabled_) {
        start();
        return;
    }
    poll_->stop();
    phoneTimer_->stop();
    disconnectCurrent();
    link_ = "idle";
    error_.clear();
    emit changed();
}

void PhoneHeadset::selectPhone(const QString& id) {
    if (id == selectedId_ || call_ != "idle") return;
    if (enabled_) disconnectCurrent();
    selectedId_ = id;
    save();
    if (enabled_) {
        if (!poll_->isActive()) poll_->start();
        if (!phoneTimer_->isActive()) phoneTimer_->start();
        if (!selectedId_.isEmpty() && devicePaths_.contains(selectedId_)) {
            connectSelected();
        } else {
            link_ = "idle";
            error_.clear();
            emit changed();
        }
    } else {
        emit changed();
    }
}

void PhoneHeadset::refresh() {
    if (!enabled_) return;
    refreshPhones();
    disconnectCurrent();
    start();
}

void PhoneHeadset::start() {
    if (!enabled_) return;
    if (!poll_->isActive()) poll_->start();
    if (!phoneTimer_->isActive()) phoneTimer_->start();
    refreshPhones();
    bool found = false;
    for (const auto& phone : phones_) {
        if (phone.id == selectedId_) {
            found = true;
            break;
        }
    }
    if (!found && !phones_.isEmpty()) {
        selectedId_ = phones_.first().id;
        save();
        emit changed();
    }
    if (selectedId_.isEmpty()) {
        link_ = "idle";
        error_.clear();
        emit changed();
        return;
    }
    if (!telephonyService()) {
        telephonyMissing();
        return;
    }
    connectSelected();
}

void PhoneHeadset::refreshPhones() {
    const NexusBusObjects objects = managedObjects(QDBusConnection::systemBus(), kBlueZService, "/", 1200);
    QVector<HeadsetPhoneInfo> phones;
    QMap<QString, QString> paths;
    for (auto it = objects.cbegin(); it != objects.cend(); ++it) {
        const NexusBusInterfaces interfaces = it.value();
        const QVariantMap device = interfaces.value(kDeviceInterface);
        if (device.isEmpty() || !device.value("Paired").toBool()) continue;
        const QString address = device.value("Address").toString();
        if (address.isEmpty()) continue;
        bool hfp = false;
        const QStringList uuids = device.value("UUIDs").toStringList();
        for (const QString& uuid : uuids) {
            if (uuid.compare(kHfpAgUuid, Qt::CaseInsensitive) == 0) {
                hfp = true;
                break;
            }
        }
        if (!hfp) {
            const unsigned int deviceClass = device.value("Class").toUInt();
            hfp = ((deviceClass >> 8) & 0x1f) == 0x02;
        }
        if (!hfp) continue;
        QString name = device.value("Alias").toString();
        if (name.isEmpty()) name = device.value("Name").toString();
        if (name.isEmpty()) name = address;
        phones.push_back({address, name});
        paths.insert(address, it.key().path());
    }
    std::sort(phones.begin(), phones.end(), [](const HeadsetPhoneInfo& a, const HeadsetPhoneInfo& b) {
        const int byName = a.name.compare(b.name, Qt::CaseInsensitive);
        return byName != 0 ? byName < 0 : a.id < b.id;
    });
    devicePaths_ = paths;
    if (phones != phones_) {
        phones_ = phones;
        emit changed();
    }
}

void PhoneHeadset::pollPhones() {
    if (!enabled_) return;
    refreshPhones();
    if (selectedId_.isEmpty() && !phones_.isEmpty()) {
        selectedId_ = phones_.first().id;
        save();
        if (telephonyService()) connectSelected();
        else telephonyMissing();
    }
}

void PhoneHeadset::connectSelected() {
    if (!enabled_ || selectedId_.isEmpty()) return;
    if (!telephonyService()) {
        telephonyMissing();
        return;
    }
    devicePath_ = devicePaths_.value(selectedId_);
    if (devicePath_.isEmpty()) {
        connectFailed("Turn on Bluetooth and pair the phone with this PC first.");
        return;
    }
    ++generation_;
    connecting_ = true;
    link_ = "connecting";
    error_.clear();
    call_ = "idle";
    caller_.clear();
    callerNumber_.clear();
    callPath_.clear();
    audioWanted_ = false;
    audioBridge_.stop();
    audio_ = false;
    audioFailed_ = false;
    connectTimer_->start(20000);
    emit changed();

    QDBusMessage message = QDBusMessage::createMethodCall(kBlueZService, devicePath_, kDeviceInterface, "ConnectProfile");
    message << QString::fromLatin1(kHfpAgUuid);
    auto* watcher = new QDBusPendingCallWatcher(QDBusConnection::systemBus().asyncCall(message, 20000), this);
    const int generation = generation_;
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, generation](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (generation != generation_ || !connecting_) return;
        const QDBusMessage reply = self->reply();
        if (reply.type() != QDBusMessage::ErrorMessage) return;
        const QString name = reply.errorName();
        if (name.contains("Already", Qt::CaseInsensitive) || name.contains("InProgress", Qt::CaseInsensitive)) return;
        if (name == "org.bluez.Error.NotReady" || name == "org.bluez.Error.NotPowered") {
            connectFailed("Turn on Bluetooth and pair the phone with this PC first.");
        } else {
            connectFailed("Could not connect to the phone as a headset.");
        }
    });
}

void PhoneHeadset::disconnectCurrent() {
    connectTimer_->stop();
    connecting_ = false;
    ++generation_;
    audioWanted_ = false;
    audioBridge_.stop();
    audio_ = false;
    audioFailed_ = false;
    if (!agPath_.isEmpty() && !devicePath_.isEmpty()) {
        QDBusMessage message = QDBusMessage::createMethodCall(kBlueZService, devicePath_, kDeviceInterface, "DisconnectProfile");
        message << QString::fromLatin1(kHfpAgUuid);
        QDBusConnection::systemBus().call(message, QDBus::NoBlock);
    }
    devicePath_.clear();
    agPath_.clear();
    callPath_.clear();
    call_ = "idle";
    caller_.clear();
    callerNumber_.clear();
    link_ = "idle";
    error_.clear();
}

void PhoneHeadset::connectFailed(const QString& error) {
    connectTimer_->stop();
    connecting_ = false;
    ++generation_;
    link_ = "failed";
    error_ = error;
    call_ = "idle";
    caller_.clear();
    callerNumber_.clear();
    callPath_.clear();
    audioWanted_ = false;
    audioBridge_.stop();
    audio_ = false;
    audioFailed_ = false;
    emit changed();
}

void PhoneHeadset::telephonyMissing() {
    connectTimer_->stop();
    connecting_ = false;
    ++generation_;
    link_ = "failed";
    error_ = "Phone headset mode on Linux needs PipeWire 1.4 or newer with the Telephony service.";
    call_ = "idle";
    caller_.clear();
    callerNumber_.clear();
    callPath_.clear();
    audioWanted_ = false;
    audioBridge_.stop();
    audio_ = false;
    audioFailed_ = false;
    emit changed();
}

void PhoneHeadset::connectionLost() {
    const bool hadCall = call_ != "idle";
    connectTimer_->stop();
    connecting_ = false;
    ++generation_;
    audioWanted_ = false;
    audioBridge_.stop();
    link_ = "failed";
    error_ = hadCall ? "The headset connection was lost. The call stays on the phone." : QString();
    call_ = "idle";
    caller_.clear();
    callerNumber_.clear();
    callPath_.clear();
    agPath_.clear();
    devicePath_.clear();
    audio_ = false;
    audioFailed_ = false;
    emit changed();
}

bool PhoneHeadset::telephonyService() const {
    QDBusConnectionInterface* bus = QDBusConnection::sessionBus().interface();
    return bus != nullptr && bus->isServiceRegistered(kTelephonyService).value();
}

void PhoneHeadset::pollTelephony() {
    if (!enabled_) return;
    if (!telephonyService()) {
        if (link_ == "connected") telephonyMissing();
        return;
    }
    const NexusBusObjects gateways = managedObjects(QDBusConnection::sessionBus(), kTelephonyService,
                                                   kTelephonyManagerPath, 500);
    const QString wanted = normalizedMac(selectedId_);
    QString foundPath;
    for (auto it = gateways.cbegin(); it != gateways.cend(); ++it) {
        const NexusBusInterfaces interfaces = it.value();
        const QVariantMap gateway = interfaces.value(kAgInterface);
        if (gateway.isEmpty()) continue;
        if (normalizedMac(gateway.value("Address").toString()) != wanted) continue;
        foundPath = it.key().path();
        break;
    }
    if (foundPath.isEmpty()) {
        if (link_ == "connected" || !agPath_.isEmpty()) connectionLost();
        return;
    }
    bool dirty = false;
    if (agPath_ != foundPath) {
        agPath_ = foundPath;
        dirty = true;
    }
    if (link_ != "connected") {
        connectTimer_->stop();
        connecting_ = false;
        link_ = "connected";
        error_.clear();
        dirty = true;
    }
    const NexusBusObjects callObjects = managedObjects(QDBusConnection::sessionBus(), kTelephonyService,
                                                      agPath_, 500);
    std::vector<std::string> states;
    QVector<QString> paths;
    QVector<QString> names;
    QVector<QString> numbers;
    for (auto it = callObjects.cbegin(); it != callObjects.cend(); ++it) {
        const NexusBusInterfaces interfaces = it.value();
        const QVariantMap call = interfaces.value(kCallInterface);
        if (call.isEmpty()) continue;
        states.push_back(call.value("State").toString().toStdString());
        paths.append(it.key().path());
        const QString name = call.value("Name").toString().trimmed();
        const QString number = call.value("LineIdentification").toString().trimmed();
        names.append(name.isEmpty() ? number : name);
        numbers.append(number);
    }
    QString nextCall = "idle";
    QString nextCaller;
    QString nextCallerNumber;
    QString nextCallPath;
    const std::size_t index = headsetCallIndex(states);
    if (index < states.size()) {
        nextCall = QString::fromStdString(headsetCallState(states[index]));
        nextCaller = names.at(static_cast<int>(index));
        nextCallerNumber = numbers.at(static_cast<int>(index));
        nextCallPath = paths.at(static_cast<int>(index));
    }
    if (nextCall != call_ || nextCaller != caller_ || nextCallerNumber != callerNumber_ || nextCallPath != callPath_) {
        call_ = nextCall;
        caller_ = nextCaller;
        callerNumber_ = nextCallerNumber;
        callPath_ = nextCallPath;
        dirty = true;
    }
    const bool wantAudio = headsetNeedsAudio(call_.toStdString());
    if (wantAudio && !audioWanted_) {
        audioWanted_ = true;
        audioBridge_.start(selectedId_.toStdString());
    } else if (!wantAudio && audioWanted_) {
        audioWanted_ = false;
        audioBridge_.stop();
    }
    const bool nowAudio = audioWanted_ && audioBridge_.running();
    const bool nowFailed = audioWanted_ && audioBridge_.failed();
    if (nowAudio != audio_) {
        audio_ = nowAudio;
        dirty = true;
    }
    if (nowFailed != audioFailed_) {
        audioFailed_ = nowFailed;
        dirty = true;
    }
    muted_ = false;
    canHold_ = false;
    if (dirty) emit changed();
}

void PhoneHeadset::answer() {
    if (call_ == "incoming" && !callPath_.isEmpty()) {
        callNoReply(QDBusConnection::sessionBus(), kTelephonyService, callPath_, kCallInterface, "Answer");
    }
}

void PhoneHeadset::decline() {
    if (call_ == "incoming" && !callPath_.isEmpty()) {
        callNoReply(QDBusConnection::sessionBus(), kTelephonyService, callPath_, kCallInterface, "Hangup");
    }
}

void PhoneHeadset::end() {
    if (call_ != "idle" && call_ != "incoming" && !callPath_.isEmpty()) {
        callNoReply(QDBusConnection::sessionBus(), kTelephonyService, callPath_, kCallInterface, "Hangup");
    }
}

void PhoneHeadset::hold() {
    // PipeWire Telephony has no single-call hold command; the panel hides the button.
}

void PhoneHeadset::mute(bool) {
    // PipeWire Telephony has no HFP mute call; the panel hides the button.
}

void PhoneHeadset::tone(const QString& digit) {
    if (call_ != "active" || agPath_.isEmpty() || digit.size() != 1) return;
    callNoReply(QDBusConnection::sessionBus(), kTelephonyService, agPath_, kAgInterface, "SendTones",
        QVariantList{digit});
}

}
