#pragma once

#include "Advertisement.hpp"
#include "Presence.hpp"

#include <QDBusVirtualObject>
#include <QDeadlineTimer>
#include <QMap>
#include <QObject>
#include <QString>
#include <QVariantMap>

#include <functional>
#include <map>
#include <optional>
#include <set>
#include <utility>

class QTimer;

namespace nexus {

// Bluetooth LE through BlueZ on D-Bus, the same radio contract as Mac, Windows, and the phones:
// the Nexus GATT service (Info to read, Find to write), its advertisement, and a short scan
// that tells the core who is nearby. File bytes never go over Bluetooth.
class BluetoothNearby : public QDBusVirtualObject {
    Q_OBJECT

public:
    explicit BluetoothNearby(QObject* parent = nullptr);
    ~BluetoothNearby() override;

    // payload is the presence this computer publishes; it is read again on every Info read.
    void start(std::function<std::vector<std::uint8_t>()> payload);
    std::function<QByteArray(const QString&)> directRead;
    std::function<bool(const QString&, const QByteArray&)> directWrite;
    std::function<void(const QString&)> directDisconnected;
    std::function<bool(const QString&)> directBusy;
    QString devicePath(const QString& id) const {
        const auto found = pathOf_.find(id);
        return found == pathOf_.end() ? QString{} : found->second;
    }
    void directChannel(const QString& id, std::function<void(QString, std::string, std::string)> done, bool raw = false);
    void ring(const std::string& deviceId, const std::vector<std::uint8_t>& packet);
    void sendQuiet(const std::string& deviceId, const std::vector<std::uint8_t>& packet);
    void clearQuiet();
    bool running() const { return registered_; }

    std::function<void(const Presence&)> onNearby;
    // Turns an advertised rotating id back into a trusted device's id before anything keys on it.
    std::function<void(Presence&)> resolve;
    std::function<void(const std::vector<std::uint8_t>&)> onFind;
    // A known Nexus device's advertisement and its signal in dBm, for Lock when away.
    std::function<void(const QString& deviceId, int rssi)> onSignal;
    // The trusted device id behind a BlueZ device that is not a Nexus advertisement, or empty: an
    // iPhone paired for its notifications is heard under its own path, whatever address it uses.
    std::function<QString(const QString& path)> signalOwner;
    // Whether a Bluetooth name is a confirmed device's. A Mac's advertisement does not show the Nexus service
    // to BlueZ, so a device known by name is read over LE without it.
    std::function<bool(const QString& name)> trustedName;
    // Scans without the once-a-minute pause while Lock when away follows a phone's signal.
    void setWatch(bool on);

    QString introspect(const QString& path) const override;
    bool handleMessage(const QDBusMessage& message, const QDBusConnection& connection) override;

private slots:
    void interfacesAdded(const QDBusMessage& message);
    void interfacesRemoved(const QDBusMessage& message);
    void propertiesChanged(const QDBusMessage& message);

private:
    void findAdapter();
    void resetAdapter();
    void registerAll();
    void advertise();
    void advertisePresence();
    void scan(int seconds);
    void stopScan();
    void applyFilter();
    void signalFor(const QString& path, int rssi);
    void seen(const QString& path, const QVariantMap& device, bool withSignal = true);
    void readInfo(const QString& path);
    enum class Source { Discovery, Replied, Link };
    void notePresence(const QString& path, Presence& presence, Source source = Source::Discovery);
    // A device that read our Nexus service: read its own back over LE.
    void readBack(const QString& path);
    void readDone(const QString& path, const std::optional<std::vector<std::uint8_t>>& value, bool throughBlueZ,
                  bool replied = false);
    // The GATT characteristic object BlueZ made for this device and UUID, or empty: for a link BlueZ holds.
    void withBlueZCharacteristic(const QString& devicePath, const QString& uuid, std::function<void(const QString&)> done);
    void writeFind(const QString& path, const std::vector<std::uint8_t>& packet);
    void flushQuiet(const QString& id, const QString& path);
    std::map<QString, std::pair<QDeadlineTimer, std::vector<std::uint8_t>>> pendingQuiet_;
    // An iPhone linked here keeps this PC's Nexus service from an old table (Windows and Ubuntu share the adapter
    // and key, not the table): its reads and Find writes to this PC failed. While it is linked, this PC writes
    // its presence into the phone's own service and subscribes there for Find device instead.
    void shareIfLinked();
    QVariantMap properties(const QString& path) const;
    static QString interfaceOf(const QString& path);
    QDBusMessage managedObjects(const QDBusMessage& message) const;

    std::function<std::vector<std::uint8_t>()> payload_;
    QString adapter_;
    Advertisement advertisement_;
    QDeadlineTimer shortPresenceUntil_;
    QDeadlineTimer nextPresence_;
    bool shortPresenceDisabled_ = false;
    int shortPresenceFailures_ = 0;
    QTimer* retry_ = nullptr;
    std::set<QString> deferredReads_;
    std::set<QString> phones_;
    std::map<QString, Presence> knownPresence_;
    std::map<QString, std::int64_t> knownRefresh_;
    std::set<QString> macQuiet_;
    bool registered_ = false;
    bool scanning_ = false;
    bool watch_ = false;
    std::int64_t scanUntil_ = 0;
    QTimer* cycle_ = nullptr;
    std::map<QString, std::int64_t> lastRead_;
    std::set<QString> reading_;
    std::set<QString> retryable_;
    bool defaultIntervals_ = false;
    // A device's Bluetooth address and its type (public or random), for the LE link.
    std::map<QString, std::pair<std::string, std::string>> addressOf_;
    std::map<QString, QString> nameOf_;
    std::map<QString, QString> pathOf_;
    std::map<QString, std::vector<std::uint8_t>> pending_;
    FindWrites writes_;
    // Link characteristics on linked phones, by BlueZ object path, each with its Find pieces.
    std::map<QString, LinkFind> linkFinds_;
};

}
