#pragma once

#include "Page.hpp"

#include <QStackedWidget>
#include <QString>

#include <cstdint>
#include <functional>
#include <vector>

class QLabel;
class QProcess;

namespace nexus {

class BluetoothNearby;
class DeviceListWidget;
class Session;

class FindPage : public Page {
    Q_OBJECT

public:
    FindPage(Session* session, QWidget* parent);

    QString title() const override { return "Find device"; }
    QString group() const override { return "Devices"; }
    Glyph glyph() const override { return Glyph::Speaker; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void render() override;

    void stopHere();
    bool playing() const;
    // Lock when away: how strong a known Nexus device's Bluetooth advertisement was, in dBm.
    std::function<void(const QString& deviceId, int rssi)> onSignal;
    // The trusted device behind a BlueZ device path that is not a Nexus advertisement, or empty.
    std::function<QString(const QString& path)> signalOwner;
    // Listens without the once-a-minute pause while a phone's signal is followed.
    void setWatch(bool on);

signals:
    void playingChanged(bool playing);

private:
    void startRadio();
    void send(bool play);
    void received(const std::vector<std::uint8_t>& packet);
    void playHere();
    std::vector<std::uint8_t> presence() const;

    Session* session_;
    QWidget* side_ = nullptr;
    QStackedWidget* detail_ = nullptr;
    DeviceListWidget* peers_ = nullptr;
    QLabel* peerName_ = nullptr;
    QLabel* error_ = nullptr;
    QString selected_;
    QProcess* player_ = nullptr;
    BluetoothNearby* radio_ = nullptr;
    bool radioStarted_ = false;
    bool watch_ = false;
};

}
