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
    QString section() const override { return "devices"; }
    QString tab() const override { return "info"; }
    Glyph glyph() const override { return Glyph::Info; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;
    // The model, system, and battery each trusted device last told, by id.
    const std::map<std::string, DeviceDetail>& details() const { return details_; }
    // The Devices section is on screen: the devices are asked again every 30 s, as when this page was.
    void setWatching(bool watching);

signals:
    void detailsChanged();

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
    bool watching_ = false;
};

}
