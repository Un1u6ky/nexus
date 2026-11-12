#include "AncsClient.hpp"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusMetaType>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDateTime>
#include <QMap>
#include <QRegularExpression>
#include <QTimer>
#include <QVariantMap>

namespace nexus {
namespace {

using AncsInterfaces = QMap<QString, QVariantMap>;
using AncsObjects = QMap<QDBusObjectPath, AncsInterfaces>;

constexpr int kRetryMs = 15000;
constexpr int kAnswerMs = 6000;
constexpr const char* kWaiting = "Waiting for the iPhone. Keep its Bluetooth on and the iPhone near this PC.";
constexpr const char* kAllow = "Allow notifications on the iPhone. If it does not ask, unpair and pair the iPhone again.";

QDBusConnection bus() {
    return QDBusConnection::systemBus();
}

QDBusMessage call(const QString& path, const QString& interface, const QString& method) {
    return QDBusMessage::createMethodCall("org.bluez", path, interface, method);
}

QDBusMessage managedObjects() {
    return call("/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects");
}

AncsObjects objectsOf(const QDBusMessage& reply) {
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) {
        return {};
    }
    return qdbus_cast<AncsObjects>(reply.arguments().first().value<QDBusArgument>());
}

std::vector<std::uint8_t> bytes(const QByteArray& value) {
    return {value.begin(), value.end()};
}

}
}

Q_DECLARE_METATYPE(nexus::AncsInterfaces)
Q_DECLARE_METATYPE(nexus::AncsObjects)

namespace nexus {

AncsClient::AncsClient(QObject* parent) : QObject(parent) {
    qDBusRegisterMetaType<AncsInterfaces>();
    qDBusRegisterMetaType<AncsObjects>();
    retry_ = new QTimer(this);
    retry_->setSingleShot(true);
    connect(retry_, &QTimer::timeout, this, [this] { check(); });
    answer_ = new QTimer(this);
    answer_->setSingleShot(true);
    // The Data Source answer has no request number, so a lost one is given up after a while.
    connect(answer_, &QTimer::timeout, this, [this] { finish(); });
}

AncsClient::~AncsClient() {
    stop();
}

QList<AncsClient::Phone> AncsClient::paired() {
    qDBusRegisterMetaType<AncsInterfaces>();
    qDBusRegisterMetaType<AncsObjects>();
    QList<Phone> phones;
    const AncsObjects objects = objectsOf(bus().call(managedObjects(), QDBus::Block, 1500));
    for (auto it = objects.begin(); it != objects.end(); ++it) {
        const QVariantMap device = it.value().value("org.bluez.Device1");
        if (!device.value("Paired").toBool()) {
            continue;
        }
        const QString name = device.value("Alias").toString().isEmpty() ? device.value("Name").toString() : device.value("Alias").toString();
        if (looksLikeIphone(name.toStdString()) || device.value("UUIDs").toStringList().contains(kAncsService, Qt::CaseInsensitive)) {
            phones.push_back({it.key().path(), name.isEmpty() ? QString("iPhone") : name});
        }
    }
    return phones;
}

void AncsClient::start(const QString& path, const QString& name) {
    stop();
    path_ = path;
    name_ = name;
    bus().connect("org.bluez", "", "org.freedesktop.DBus.Properties", "PropertiesChanged", this, SLOT(propertiesChanged(QDBusMessage)));
    setStatus("Connecting to the iPhone…");
    check();
}

void AncsClient::stop() {
    if (path_.isEmpty()) {
        return;
    }
    bus().disconnect("org.bluez", "", "org.freedesktop.DBus.Properties", "PropertiesChanged", this, SLOT(propertiesChanged(QDBusMessage)));
    for (const QString& characteristic : {source_, data_}) {
        if (!characteristic.isEmpty()) {
            bus().call(call(characteristic, "org.bluez.GattCharacteristic1", "StopNotify"), QDBus::NoBlock);
        }
    }
    teardown();
    retry_->stop();
    path_.clear();
    connecting_ = false;
    settingUp_ = false;
    setStatus("Off.");
}

void AncsClient::retryLater() {
    if (!path_.isEmpty()) {
        retry_->start(kRetryMs);
    }
}

// Reads the device as BlueZ has it now and takes the next step: connect, wait, or subscribe.
void AncsClient::check() {
    if (path_.isEmpty() || connected_ || connecting_ || settingUp_) {
        return;
    }
    auto get = call(path_, "org.freedesktop.DBus.Properties", "GetAll");
    get << QString("org.bluez.Device1");
    const int generation = generation_;
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(get, 5000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, generation](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (path_.isEmpty() || generation != generation_ || connected_ || connecting_ || settingUp_) {
            return;
        }
        const QDBusMessage reply = self->reply();
        const QVariantMap device = reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty() ? qdbus_cast<QVariantMap>(reply.arguments().first().value<QDBusArgument>()) : QVariantMap();
        if (!device.value("Paired").toBool()) {
            setStatus("This iPhone is not paired with this PC. Pair it again.");
            retryLater();
            return;
        }
        if (!device.value("Connected").toBool()) {
            connectDevice();
            return;
        }
        if (!device.value("ServicesResolved").toBool()) {
            // The services come a moment after the connection; the property change brings us back.
            retryLater();
            return;
        }
        setup();
    });
}

void AncsClient::connectDevice() {
    connecting_ = true;
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(call(path_, "org.bluez.Device1", "Connect"), 30000), this);
    const int generation = generation_;
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, generation](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (path_.isEmpty() || generation != generation_) {
            return;
        }
        connecting_ = false;
        if (self->reply().type() != QDBusMessage::ReplyMessage) {
            if (!connected_) {
                setStatus(kWaiting);
            }
            retryLater();
            return;
        }
        check();
    });
}

// Finds the three ANCS characteristics of the iPhone and subscribes to the two that notify.
void AncsClient::setup() {
    settingUp_ = true;
    const int generation = generation_;
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(managedObjects(), 5000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, generation](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (path_.isEmpty() || generation != generation_) {
            return;
        }
        QString source;
        QString control;
        QString data;
        const AncsObjects objects = objectsOf(self->reply());
        for (auto it = objects.begin(); it != objects.end(); ++it) {
            const QString path = it.key().path();
            if (!path.startsWith(path_ + "/") || !it.value().contains("org.bluez.GattCharacteristic1")) {
                continue;
            }
            const QString uuid = it.value().value("org.bluez.GattCharacteristic1").value("UUID").toString().toLower();
            if (uuid == kAncsNotificationSource) source = path;
            if (uuid == kAncsControlPoint) control = path;
            if (uuid == kAncsDataSource) data = path;
        }
        if (source.isEmpty() || control.isEmpty() || data.isEmpty()) {
            settingUp_ = false;
            setStatus(source.isEmpty() && control.isEmpty() && data.isEmpty()
                ? "The iPhone does not share notifications with this PC yet. On the iPhone, open Settings › Bluetooth, tap ⓘ next to this PC, and turn on Share System Notifications."
                : "The iPhone's notification service is incomplete.");
            retryLater();
            return;
        }
        teardown();
        source_ = source;
        control_ = control;
        data_ = data;
        emit cleared();
        const int now = generation_;
        // The Data Source first, so no answer to an early request is lost.
        subscribe(data_, [this, now](bool dataOn) {
            if (path_.isEmpty() || now != generation_) {
                return;
            }
            if (!dataOn) {
                settingUp_ = false;
                teardown();
                setStatus(kAllow);
                retryLater();
                return;
            }
            subscribe(source_, [this, now](bool sourceOn) {
                if (path_.isEmpty() || now != generation_) {
                    return;
                }
                settingUp_ = false;
                if (!sourceOn) {
                    teardown();
                    setStatus(kAllow);
                    retryLater();
                    return;
                }
                connected_ = true;
                retry_->stop();
                setStatus("Connected to %@.", name_);
            });
        });
    });
}

void AncsClient::subscribe(const QString& characteristic, std::function<void(bool)> done) {
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(call(characteristic, "org.bluez.GattCharacteristic1", "StartNotify"), 15000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [done](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        if (self->reply().type() != QDBusMessage::ReplyMessage) {
            qWarning("ANCS: the iPhone did not take the subscription: %s", qPrintable(self->reply().errorMessage()));
        }
        done(self->reply().type() == QDBusMessage::ReplyMessage);
    });
}

// Forgets the connection's state. Answers still on their way belong to the old generation.
void AncsClient::teardown() {
    ++generation_;
    connected_ = false;
    busy_ = false;
    source_.clear();
    control_.clear();
    data_.clear();
    queue_.clear();
    live_.clear();
    event_.reset();
    response_.reset();
    assembler_.reset();
    answer_->stop();
}

void AncsClient::propertiesChanged(const QDBusMessage& message) {
    if (path_.isEmpty() || message.arguments().size() < 2) {
        return;
    }
    const QString path = message.path();
    const QString interface = message.arguments().at(0).toString();
    if (path == path_ && interface == "org.bluez.Device1") {
        const auto changed = qdbus_cast<QVariantMap>(message.arguments().at(1).value<QDBusArgument>());
        if (changed.contains("Connected") && !changed.value("Connected").toBool()) {
            const bool was = connected_;
            teardown();
            settingUp_ = false;
            connecting_ = false;
            setStatus(was ? "The iPhone is out of reach. Nexus reconnects when it is back." : kWaiting);
            retryLater();
        } else if (changed.value("Connected").toBool() || changed.value("ServicesResolved").toBool()) {
            check();
        }
        return;
    }
    if (interface != "org.bluez.GattCharacteristic1" || (path != source_ && path != data_)) {
        return;
    }
    const auto changed = qdbus_cast<QVariantMap>(message.arguments().at(1).value<QDBusArgument>());
    if (!changed.contains("Value")) {
        return;
    }
    const QByteArray value = changed.value("Value").toByteArray();
    if (path == source_) {
        sourceArrived(value);
    } else {
        dataArrived(value);
    }
}

void AncsClient::sourceArrived(const QByteArray& value) {
    const auto event = parseAncsEvent(bytes(value));
    if (!event) {
        return;
    }
    if (event->kind == AncsEventKind::Removed) {
        live_.erase(event->uid);
        emit removed(event->uid);
        return;
    }
    live_.insert(event->uid);
    queue_.push_back(*event);
    next();
}

// One Control Point request at a time: first the notification's texts, then the app's name when
// it is not known yet.
void AncsClient::next() {
    if (busy_ || !connected_) {
        return;
    }
    while (!queue_.empty() && live_.count(queue_.front().uid) == 0) {
        queue_.pop_front();
    }
    if (queue_.empty()) {
        return;
    }
    busy_ = true;
    event_ = queue_.front();
    queue_.pop_front();
    response_.reset();
    assembler_.expectNotification();
    answer_->start(kAnswerMs);
    const int generation = generation_;
    write(ancsGetNotificationAttributes(event_->uid), [this, generation](QString error) {
        if (generation == generation_ && !error.isEmpty()) {
            finish();
        }
    });
}

void AncsClient::dataArrived(const QByteArray& value) {
    auto done = assembler_.add(bytes(value));
    if (!done || !event_) {
        return;
    }
    if (!done->app) {
        response_ = *done;
        const std::string appId = done->get(kAncsAppIdentifier);
        if (!appId.empty() && appNames_.count(appId) == 0) {
            assembler_.expectApp();
            answer_->start(kAnswerMs);
            const int generation = generation_;
            write(ancsGetAppAttributes(appId), [this, generation](QString error) {
                if (generation == generation_ && !error.isEmpty()) {
                    finish();
                }
            });
            return;
        }
    } else if (response_) {
        appNames_[response_->get(kAncsAppIdentifier)] = done->get(0);
    }
    finish();
}

// Hands the notification to the page with what is known, and takes the next one.
void AncsClient::finish() {
    answer_->stop();
    assembler_.reset();
    if (event_ && response_ && live_.count(event_->uid) != 0) {
        const auto name = appNames_.find(response_->get(kAncsAppIdentifier));
        emit posted(iphoneNotification(*event_, *response_, name == appNames_.end() ? std::string() : name->second, static_cast<std::uint64_t>(QDateTime::currentSecsSinceEpoch())));
    }
    event_.reset();
    response_.reset();
    busy_ = false;
    next();
}

void AncsClient::perform(quint32 uid, bool positive) {
    if (!connected_) {
        emit failed("The iPhone is not connected.");
        return;
    }
    write(ancsPerformAction(uid, positive), [this](QString error) {
        if (!error.isEmpty()) {
            emit failed(error);
        }
    });
}

void AncsClient::write(const std::vector<std::uint8_t>& request, std::function<void(QString)> done) {
    auto message = call(control_, "org.bluez.GattCharacteristic1", "WriteValue");
    QVariantMap options;
    options.insert("type", "request");
    message << QByteArray(reinterpret_cast<const char*>(request.data()), static_cast<int>(request.size())) << options;
    auto* watcher = new QDBusPendingCallWatcher(bus().asyncCall(message, 10000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [done](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        const QDBusMessage reply = self->reply();
        if (reply.type() == QDBusMessage::ReplyMessage) {
            done({});
            return;
        }
        // BlueZ puts the GATT error into its text: "Operation failed with ATT error: 0xa2".
        const auto code = QRegularExpression("0x([0-9a-fA-F]{2})").match(reply.errorMessage());
        const QString known = code.hasMatch() ? QString::fromStdString(ancsErrorText(static_cast<std::uint8_t>(code.captured(1).toUInt(nullptr, 16)))) : QString();
        done(known.isEmpty() ? QString("The iPhone could not do that action.") : known);
    });
}

void AncsClient::setStatus(const QString& text, const QString& value) {
    if (status_ == text && statusValue_ == value) {
        return;
    }
    status_ = text;
    statusValue_ = value;
    emit changed();
}

}
