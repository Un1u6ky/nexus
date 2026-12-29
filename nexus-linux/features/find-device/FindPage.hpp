#pragma once

#include "Page.hpp"

#include <QStackedWidget>
#include <QString>

#include <cstdint>
#include <functional>
#include <map>
#include <vector>

class QLabel;
class QProcess;

namespace nexus {

class BluetoothNearby;
class Direct;
class Session;

class FindPage : public Page {
    Q_OBJECT

public:
    FindPage(Session* session, QWidget* parent);

    QString title() const override { return "Find device"; }
    QString section() const override { return "devices"; }
    QString tab() const override { return "find"; }
    Glyph glyph() const override { return Glyph::Speaker; }
    Pick pick() const override { return Pick::Any; }
    void select(const QString& id) override { selected_ = id; }
    QWidget* detail() override { return detail_; }
    void render() override;

    Direct* direct() const { return direct_; }
    std::function<bool()> directBusy;
    void stopHere();
    // Stop on this computer: ends the sound and sends the stop back to the device that rang, so its Find
    // button goes back.
    void stopFromHere();
    // Plays or stops the sound on one device, as the Find tile on its page does. The answer is why it
    // could not be sent, or empty.
    QString ring(const QString& id, bool play);
    void sendQuiet(const std::string& id, const std::vector<std::uint8_t>& packet);
    void clearQuiet();
    std::function<bool(const std::vector<std::uint8_t>&)> receiveQuiet;
    bool playing() const;
    // Lock when away: how strong a known Nexus device's Bluetooth advertisement was, in dBm.
    std::function<void(const QString& deviceId, int rssi)> onSignal;
    // The trusted device behind a BlueZ device path that is not a Nexus advertisement, or empty.
    std::function<QString(const QString& path)> signalOwner;
    // Listens without the once-a-minute pause while a phone's signal is followed.
    void setWatch(bool on);

signals:
    void directChanged();
    void playingChanged(bool playing);
    // A device this computer rang stopped its sound over there.
    void answered(const QString& deviceId);

private:
    void startRadio();
    void send(bool play);
    QString sendPacket(const QString& target, bool play);
    void received(const std::vector<std::uint8_t>& packet);
    void playHere();
    std::vector<std::uint8_t> presence() const;

    Session* session_;
    QStackedWidget* detail_ = nullptr;
    QLabel* peerName_ = nullptr;
    QLabel* error_ = nullptr;
    QString selected_;
    QProcess* player_ = nullptr;
    Direct* direct_ = nullptr;
    BluetoothNearby* radio_ = nullptr;
    bool radioStarted_ = false;
    bool watch_ = false;
    // Devices this computer rang, and when (ms since epoch). A stop back from one of them is its answer.
    std::map<QString, qint64> findsOut_;
    // The device that started the sound playing here now.
    QString ringer_;
};

}
