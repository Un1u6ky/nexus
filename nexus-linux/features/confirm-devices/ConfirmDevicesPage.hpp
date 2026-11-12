#pragma once

#include "Page.hpp"

#include <QString>

class QLabel;
class QVBoxLayout;
class QWidget;

namespace nexus {

class PresenceCenter;
class Session;

class ConfirmDevicesPage : public Page {
    Q_OBJECT

public:
    ConfirmDevicesPage(Session* session, PresenceCenter* presence, QWidget* parent);

    QString title() const override { return "Confirm devices"; }
    QString group() const override { return "Devices"; }
    Glyph glyph() const override { return Glyph::Shield; }
    QWidget* side() override { return nullptr; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

private:
    Session* session_;
    PresenceCenter* presence_;
    QWidget* detail_ = nullptr;
    QLabel* status_ = nullptr;
    QVBoxLayout* panel_ = nullptr;
    QString shownKey_;
};

}
