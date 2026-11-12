#pragma once

#include "DeviceFacts.hpp"
#include "Page.hpp"

#include <QString>

#include <map>

class QTimer;
class QVBoxLayout;

namespace nexus {

class Session;

class DevicePage : public Page {
    Q_OBJECT

public:
    DevicePage(Session* session, QWidget* parent);

    QString title() const override { return "Device info"; }
    QString group() const override { return "Devices"; }
    Glyph glyph() const override { return Glyph::Info; }
    QWidget* side() override { return nullptr; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

private:
    void poll();
    void reply(const QString& peer);
    void save(const QString& peer, const QString& model, const QString& system, const QString& state, int percent);
    void store();

    Session* session_;
    QWidget* detail_ = nullptr;
    QVBoxLayout* cards_ = nullptr;
    QString shownKey_;
    std::map<std::string, DeviceDetail> details_;
    std::map<std::string, std::int64_t> asked_;
    std::int64_t pageAsked_ = 0;
};

}
