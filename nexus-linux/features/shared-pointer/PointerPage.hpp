#pragma once

#include "Page.hpp"

class QCheckBox;
class QLabel;

namespace nexus {

class DeviceListWidget;
class Mdns;
class PointerEngine;
class Session;

class PointerPage : public Page {
    Q_OBJECT

public:
    PointerPage(Session* session, Mdns* mdns, QWidget* parent);

    QString title() const override { return "Shared pointer"; }
    Glyph glyph() const override { return Glyph::Pointer; }
    QWidget* side() override { return side_; }
    QWidget* detail() override { return detail_; }
    void render() override;

private:
    void save();

    Session* session_;
    PointerEngine* engine_ = nullptr;
    QWidget* side_ = nullptr;
    QWidget* detail_ = nullptr;
    DeviceListWidget* peers_ = nullptr;
    QCheckBox* enabled_ = nullptr;
    QCheckBox* keyboard_ = nullptr;
    QLabel* offNote_ = nullptr;
    QLabel* hint_ = nullptr;
    QLabel* awayNote_ = nullptr;
    QLabel* error_ = nullptr;
    QString selected_;
    bool loaded_ = false;
};

}
