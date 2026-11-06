#pragma once

#include "Page.hpp"

#include <QString>

class QLabel;
class QVBoxLayout;
class QWidget;

namespace nexus {

class Session;

class ConfirmDevicesPage : public Page {
    Q_OBJECT

public:
    ConfirmDevicesPage(Session* session, QWidget* parent);

    QString title() const override { return "Confirm devices"; }
    Glyph glyph() const override { return Glyph::Shield; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

private:
    Session* session_;
    QWidget* side_ = nullptr;
    QWidget* detail_ = nullptr;
    QLabel* status_ = nullptr;
    QVBoxLayout* panel_ = nullptr;
    QString shownKey_;
};

}
