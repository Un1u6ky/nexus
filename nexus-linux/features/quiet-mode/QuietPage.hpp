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
    QString group() const override { return "Phone"; }
    Glyph glyph() const override { return Glyph::Moon; }
    QWidget* side() override { return nullptr; }
    QWidget* detail() override { return detail_; }
    void render() override;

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
