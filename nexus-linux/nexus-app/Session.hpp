#pragma once

#include "Core.hpp"
#include "DevicePermissions.hpp"
#include "TransferChime.hpp"

#include <QObject>
#include <QString>
#include <QStringList>
#include <atomic>
#include <cstdint>
#include <functional>
#include <mutex>
#include <map>
#include <memory>
#include <string>
#include <vector>

namespace nexus {

struct AppEvent {
    int kind = 0;
    QString deviceId;
    QString transferId;
    QString name;
    QString platform;
    QString fingerprint;
    QString message;
    std::uint64_t done = 0;
    std::uint64_t total = 0;
    QString model;
    QString systemName;
    QString batteryState;
    int batteryPercent = -1;
};

// The capabilities this app advertises, the same set as Mac and Windows.
inline constexpr const char* kCapabilities =
    "file-transfer,clipboard,device-context,battery,find-device,camera,microphone,"
    "handoff,notifications,calls,calls-remote,messages,messages-sync,device-control,media-control,photos,contacts,calendar,media-streaming,quiet-mode,presence,remote-input";

using MediaHandler = std::function<void(const NexusMediaC& event)>;

class Session : public QObject {
    Q_OBJECT

public:
    explicit Session(QObject* parent = nullptr);
    ~Session() override;
    // Settings › Uninstall Nexus: stops the camera, the microphone, and the sound, and closes the core, so the
    // device key can be forgotten. The session does nothing afterwards.
    void close();

    // Without the network the core only reads its confirmed devices: a snapshot run, not a second Nexus on the LAN.
    void start(bool network = true);
    void refresh();
    void select(const QString& id);
    void sendFiles(const QStringList& paths);
    std::function<void(const QString&, const QStringList&)> sendDirect;
    /// First-contact pairing over Bluetooth for an unconfirmed nearby device; set by the window.
    std::function<void(const QString&, bool, std::function<void(bool)>)> pairOverBluetooth;
    // Sends to a device by id, whatever is selected on the File transfer page. False when it is out of reach.
    bool sendFilesTo(const QString& id, const QStringList& paths);
    // Where Nexus keeps its files; known before the core starts.
    static QString dataDirectory();
    // The local call log / SMS copy of one trusted phone in the app data folder.
    static QString phoneDataFile(const QString& dataDir, const QString& id);
    void cancel(const QString& id);
    void answerPairing(const QString& id, bool accept);
    void answerTransfer(const QString& id, bool accept);
    bool rename(const QString& name);
    bool setSaveDir(const QString& path);
    void dispatch(const AppEvent& event);
    void trustDevice(const QString& id);
    void removeTrusted(const QString& id);
    void blockDevice(const QString& id);
    // Connects to a trusted device by its LAN address, else by id. Used before a retry.
    bool reconnect(const QString& id);
    void setStatus(const QString& text);
    // The log also takes devices found and lost on the network.
    bool verbose() const { return verbose_; }
    void setVerbose(bool on) { verbose_ = on; }
    // Called on the core's media thread; the handler copies what it keeps.
    void setMediaHandler(MediaHandler handler);
    void deliverMedia(const NexusMediaC& event);
    // Nexus Web browser camera and microphone arrive through the same media notices.
    void setWebMediaHandler(MediaHandler handler);
    // The sound stream (Sound on phone) has its own handler; it is also called on the core's media thread.
    void setStreamHandler(MediaHandler handler);

    // One feature message (JSON, see protocol.md) to a trusted device that announced the feature.
    bool sendFeature(const QString& id, const QString& json);
    // Trusted devices on the network that announced the feature. phonesOnly keeps iPhone and Android.
    std::vector<const Device*> peers(const QString& feature, bool phonesOnly = false) const;
    // The next `count` incoming files from this device were asked for here and are taken without a question.
    void expectFiles(const QString& id, int count);
    // Plays this computer's sound on a trusted device: PCM Int16 interleaved, 48 kHz stereo.
    bool openStream(const QString& id);
    static void sendStream(const std::shared_ptr<Core>& core, std::uint64_t timestampUs, const std::uint8_t* bytes, std::size_t length);
    void stopStream();

    Core* core() const;
    // For a thread that may outlive the window: it keeps the core alive until it is done.
    std::shared_ptr<Core> sharedCore() const;
    const Device* device(const QString& id) const;
    const TrustedRecord* trustedRecord(const QString& id) const;
    QString localId() const;
    // The rotating id to announce instead of localId(). Ask again before each announcement.
    QString presenceId() const;
    // The trusted device behind an announced id, or the id itself.
    QString resolvePresence(const QString& id) const;
    QString dataDir() const;
    // False in a snapshot run: nothing of this Nexus goes on the LAN or over Bluetooth.
    bool onNetwork() const { return network_; }
    // What each confirmed device may do here (its page in Devices). Safe to read from any thread.
    bool allows(DevicePermissions::Kind kind, const QString& id) const { return permissions_.allows(kind, id.toStdString()); }
    bool clipboardSync() const { return clipboardSync_.load(); }
    void setClipboardSync(bool on) { clipboardSync_.store(on); }
    void setAllowed(DevicePermissions::Kind kind, const QString& id, bool allowed);
    QString trusting() const;
    QString trustStatus() const;

    const std::vector<Device>& devices() const;
    const std::vector<TrustedRecord>& trusted() const;
    const std::vector<Transfer>& transfers() const;
    const QStringList& log() const;
    QString selectedId() const;
    QString deviceName() const;
    QString saveDir() const;
    QString status() const;
    bool canSend() const;

signals:
    void closing();
    void changed();
    // code: the six digits both screens show.
    void pairingRequested(QString id, QString name, QString platform, QString fingerprint, QString code);
    // This PC asked to pair: show code until pairingEnded.
    void pairingCode(QString id, QString name, QString code);
    void pairingEnded(QString id);
    void transferRequested(QString id, QString name, QString peerId, quint64 bytes);
    // The transfer was cancelled or failed; an offer still waiting for an answer is withdrawn.
    void transferEnded(QString id);
    void clipboardText(QString peerId, QString text);
    void clipboardImage(QString peerId, QString path);
    void deviceStatusRequested(QString peerId);
    void deviceStatus(QString peerId, QString model, QString system, QString state, int percent);
    void findPacket(QString hex);
    void dragFiles(QString peerId, QString dragId, QStringList paths);
    void featureArrived(QString peerId, QString feature, QString json);
    void webScreen(QString json);
    void webInput(QString json);
    void webMedia(QString json);
    void webSound(QString action);
    // A trusted device came onto the network.
    void deviceAppeared(QString peerId);
    void deviceDisconnected(QString peerId);

private:
    TransferChime transferChime_;
    // Creates and starts the core once the device key can be read.
    void open();
    bool network_ = true;
    bool verbose_ = false;
    DevicePermissions permissions_;
    std::atomic<bool> clipboardSync_{true};
    void savePermissions() const;

    void note(const QString& line);
    void rememberTransfer(const std::string& id, const std::string& name, const std::string& status);
    std::vector<Device> withOffline(const std::vector<Device>& live) const;

    // Shared with the threads that send in the background, so quitting while one waits never frees the core under it.
    std::shared_ptr<Core> core_;
    std::atomic<bool> open_{false};
    std::map<std::string, HeldDevice> held_;
    std::vector<Device> devices_;
    std::vector<TrustedRecord> trusted_;
    std::vector<Transfer> transfers_;
    QStringList log_;
    QString selectedId_;
    QString deviceName_;
    QString localId_;
    QString saveDir_;
    QString status_;
    QString dataDir_;
    QString trusting_;
    QString trustStatus_;
    bool logDirty_ = false;
    std::mutex mediaLock_;
    MediaHandler media_;
    MediaHandler webMedia_;
    MediaHandler stream_;
    std::map<QString, std::pair<int, std::int64_t>> expected_;
};

}
