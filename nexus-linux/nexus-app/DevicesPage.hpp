#pragma once

#include "Page.hpp"

#include <QString>

#include <functional>
#include <memory>

class QLabel;
class QScrollArea;
class QStackedWidget;
class QVBoxLayout;
class QTimer;

namespace nexus {

class CardGrid;
class DevicePage;
struct DeviceView;
class ExpanderRow;
class FindPage;
class PresenceCenter;
class SearchPulse;
class Session;

// The Devices section, as on the Mac and Windows: this computer, My devices as cards, Add device with the
// devices waiting for confirmation, and Blocked. A card opens the device's own page: its details, the Find,
// Files, and Camera and Microphone (or Screen and Pointer) tiles, its permissions, Remove, and Block.
class DevicesPage : public Page {
    Q_OBJECT

public:
    DevicesPage(Session* session, PresenceCenter* presence, DevicePage* details, FindPage* find, QWidget* parent);
    ~DevicesPage() override;

    QString title() const override { return "Devices"; }
    QString section() const override { return "devices"; }
    QString tab() const override { return "home"; }
    Glyph glyph() const override { return Glyph::Screens; }
    QWidget* detail() override;
    void shown() override;
    void render() override;

    void showHome();
    void openDevice(const QString& id);
    // The device whose page is open, or empty on the home page.
    QString openId() const { return open_; }
    // The section is on screen: the search animation runs and the devices are asked for their details.
    void setOnScreen(bool on);
    // Opens Add device and Blocked, for a snapshot of both.
    void expandAll();
    std::function<bool(const QString&)> canOpenTab;

signals:
    // A tile asks for a tab of another section with this device chosen there: "share/files", "screen/pointer".
    void openTab(QString path, QString deviceId);
    // The home page or a device page came on screen; the sidebar marks it.
    void pageChanged(QString deviceId);

private:
    void renderHome();
    void renderDevice();
    void ringTile();
    void checkQuality();

    Session* session_;
    PresenceCenter* presence_;
    DevicePage* details_;
    FindPage* find_;
    QStackedWidget* stack_ = nullptr;
    // Home.
    QWidget* thisPc_ = nullptr;
    CardGrid* grid_ = nullptr;
    QLabel* noDevices_ = nullptr;
    ExpanderRow* add_ = nullptr;
    SearchPulse* pulse_ = nullptr;
    QVBoxLayout* waiting_ = nullptr;
    QLabel* trustStatus_ = nullptr;
    ExpanderRow* blocked_ = nullptr;
    QVBoxLayout* blockedRows_ = nullptr;
    // Not empty at first: an empty list must still draw its "nothing here" rows the first time.
    QString homeKey_ = "\x01";
    int waitingCount_ = -1;
    // The device page. Its widgets stay in place while only their state changes.
    QScrollArea* deviceScroll_ = nullptr;
    QVBoxLayout* device_ = nullptr;
    std::unique_ptr<DeviceView> deviceView_;
    QString deviceKey_ = "\x01";
    QString open_;
    QString ringing_;
    QString findError_;
    bool qualityChecking_ = false;
    bool qualityFailed_ = false;
    QTimer* ringReset_ = nullptr;
    bool onScreen_ = false;
};

}
