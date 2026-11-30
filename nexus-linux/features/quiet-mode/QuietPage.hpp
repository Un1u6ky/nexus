#pragma once

#include "Page.hpp"
#include "QuietRules.hpp"

#include <QString>

class QLabel;
class QProcess;

namespace nexus {

class Session;
class Switch;

// Quiet mode: Do not disturb is kept the same on this computer and on a trusted Android phone.
// Turned on or off on either one, the other follows.
class QuietPage : public Page {
    Q_OBJECT

public:
    QuietPage(Session* session, QWidget* parent);

    QString title() const override { return "Quiet mode"; }
    // Not a tab of its own: its rows stand on Phone › Notifications.
    QString section() const override { return {}; }
    QString tab() const override { return "quiet"; }
    Glyph glyph() const override { return Glyph::Moon; }
    QWidget* detail() override { return detail_; }
    void render() override;

    // Whether GNOME tells Nexus about Do not disturb, and whether it is on.
    bool known() const { return known_; }
    bool quiet() const { return state_.on; }
    // Do not disturb from an Android phone's page under Devices: on this computer and on that phone, also
    // when Keep the same on the phone is off for the others.
    void setQuiet(bool on, const QString& phoneId);

signals:
    void changed();

private:
    void readLocal(const QString& text);
    void setLocal(bool on);
    void changedHere(bool on);
    void broadcast();
    void send(const QString& peerId);
    void receive(const QString& peerId, const QString& json);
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
