#pragma once

#include "Page.hpp"
#include "QuietRules.hpp"

#include <QString>
#include <functional>
#include <vector>

class QLabel;
class QProcess;

namespace nexus {

class Session;
class Switch;

// Shares Do Not Disturb with trusted devices.
class QuietPage : public Page {
    Q_OBJECT

public:
    QuietPage(Session* session, QWidget* parent);

    QString title() const override { return "Quiet mode"; }
    // The rows stand at the top of Phone › Notifications.
    QString section() const override { return {}; }
    QString tab() const override { return "quiet"; }
    Glyph glyph() const override { return Glyph::Moon; }
    QWidget* detail() override { return detail_; }
    void render() override;
    std::function<void(const std::string&, const std::vector<std::uint8_t>&)> sendBluetooth;
    std::function<void()> clearBluetooth;
    bool receiveBluetooth(const std::vector<std::uint8_t>& packet);

private:
    void readLocal(const QString& text);
    void setLocal(bool on);
    void changedHere(bool on);
    void broadcast();
    void broadcastBluetooth(const QString& except = {});
    void send(const QString& peerId);
    void receive(const QString& peerId, const QString& json);
    void receiveState(const QString& peerId, QuietState incoming);
    void save() const;

    Session* session_;
    QWidget* detail_ = nullptr;
    Switch* sync_ = nullptr;
    Switch* quiet_ = nullptr;
    QLabel* nearby_ = nullptr;
    QProcess* watch_ = nullptr;
    QString file_;
    QString nearbyText_;
    QuietState state_;
    bool known_ = false;
};

}
