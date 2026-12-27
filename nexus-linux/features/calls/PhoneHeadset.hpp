#pragma once

#include "HeadsetAudio.hpp"

#include <QMap>
#include <QObject>
#include <QString>
#include <QVector>

class QTimer;

namespace nexus {

struct HeadsetPhoneInfo {
    QString id;
    QString name;

    bool operator==(const HeadsetPhoneInfo& other) const { return id == other.id && name == other.name; }
};

// Phone › Calls & Messages: uses the computer as a Bluetooth HFP hands-free headset for a
// paired phone. BlueZ connects the phone, PipeWire's native HFP backend and Telephony D-Bus
// service provide the call state and controls, and HeadsetAudio routes call audio to the PC.
class PhoneHeadset : public QObject {
    Q_OBJECT

public:
    explicit PhoneHeadset(const QString& dataDir, QObject* parent = nullptr);
    ~PhoneHeadset() override;

    void startIfEnabled();

    bool enabled() const { return enabled_; }
    QString phoneId() const { return selectedId_; }
    const QVector<HeadsetPhoneInfo>& phones() const { return phones_; }
    QString link() const { return link_; }
    QString call() const { return call_; }
    QString caller() const { return caller_; }
    QString callerNumber() const { return callerNumber_; }
    // English keys for the UI; the panel translates them.
    QString error() const { return error_; }
    bool audio() const { return audio_; }
    bool muted() const { return muted_; }
    bool canHold() const { return canHold_; }
    bool audioFailed() const { return audioFailed_; }

    void setEnabled(bool enabled);
    void selectPhone(const QString& id);
    void refresh();
    void answer();
    void decline();
    void end();
    void hold();
    void mute(bool muted);
    void tone(const QString& digit);

signals:
    void changed();

private:
    void load();
    void save() const;
    void refreshPhones();
    void pollPhones();
    void pollTelephony();
    void start();
    void connectSelected();
    void disconnectCurrent();
    void connectFailed(const QString& error);
    void telephonyMissing();
    void connectionLost();
    bool telephonyService() const;

    QString dataDir_;
    QString dataFile_;
    bool enabled_ = false;
    QString selectedId_;
    QVector<HeadsetPhoneInfo> phones_;
    QMap<QString, QString> devicePaths_;
    QString devicePath_;
    QString agPath_;
    QString callPath_;
    QString link_ = "idle";
    QString call_ = "idle";
    QString caller_;
    QString callerNumber_;
    QString error_;
    bool audio_ = false;
    bool muted_ = false;
    bool canHold_ = false;
    bool audioFailed_ = false;
    bool connecting_ = false;
    bool audioWanted_ = false;
    int generation_ = 0;
    HeadsetAudio audioBridge_;
    QTimer* poll_ = nullptr;
    QTimer* phoneTimer_ = nullptr;
    QTimer* connectTimer_ = nullptr;
};

}
