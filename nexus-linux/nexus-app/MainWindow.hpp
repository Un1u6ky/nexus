#pragma once

#include <QDialog>
#include <QMainWindow>
#include <QPointer>
#include <QStringList>

#include "DeviceMenu.hpp"
#include "OfferLine.hpp"
#include "Page.hpp"
#include "LaunchSplash.hpp"
#include "SectionState.hpp"

#include <map>
#include <vector>

class QComboBox;
class QLabel;
class QMessageBox;
class QPushButton;
class QHBoxLayout;
class QVBoxLayout;
class QStackedWidget;
class QSystemTrayIcon;
class QWidget;

namespace nexus {

class CallsPage;
class DevicePage;
class DevicesPage;
class NotificationsPage;
class Page;
class PointerPage;
class PresenceCenter;
class RemotePage;
class WebPage;
class WebRuntime;
class VirtualDisplayPage;
class Switch;
class Session;
class ResizeFrame;
class Sidebar;

class MainWindow : public QMainWindow {
    Q_OBJECT

public:
    explicit MainWindow(Session* session, QWidget* parent = nullptr);

    // The bar above the page while this computer plays the Find device sound.
    void setFindPlaying(bool playing);
    // A section key (devices, share, screen, phone, media, settings), optionally with its tab and, under Phone data,
    // the data tab: "share/files", "phone/data/contacts", "screen". For snapshots and for links between pages.
    void showPath(const QString& path);
    void showSection(const QString& section);
    void showSettings();
    // Shows the window, or with `hidden` leaves it in the tray; it opens after all when the desktop has no tray.
    // A snapshot run asks for no tray icon.
    // `quiet`: a launch that only shares files or restarts after the language changed: no launch animation.
    void start(bool hidden, bool tray = true, bool quiet = false);
    // The launch animation over the window; with `freezeAt` it stops that many seconds in, for a snapshot.
    void showSplash(double freezeAt = -1);
    // Brings the window back from the tray.
    void raiseWindow();
    // What a second start of Nexus passed on: files to share (Share with Nexus), or a tel: or sms: link.
    void open(const QStringList& arguments);

signals:
    void stopFindRequested();

protected:
    void closeEvent(QCloseEvent* event) override;
    void changeEvent(QEvent* event) override;

private:
    void addPage(Page* page);
    void render();
    // The tab bar under the title (and the Phone data row under it): one checkable button per tab.
    struct TabBar {
        QWidget* bar = nullptr;
        QHBoxLayout* row = nullptr;
        std::vector<std::pair<QString, QPushButton*>> buttons;
        QString shown = "\x01";
    };
    void fillTabs(TabBar& tabs, const std::vector<SectionTab>& list, const QString& current, bool data);
    // The tab, data tab, and page the window shows for the current section.
    QString currentTab() const;
    QString currentData() const;
    std::vector<Page*> pagesOn(const QString& section, const QString& tab, const QString& data) const;
    QWidget* hostOf(const QString& section, const QString& tab, const QString& data);
    // Draws the title, the section's device menu, the tabs, and the page again.
    void renderFrame(bool entered = true);
    void renderSidebar();
    // files: the Files tab, which also lists unconfirmed devices nearby that can take files.
    std::vector<MenuEntry> menuEntries(Pick pick, bool files) const;
    void pickDevice(const QString& id);
    bool allowsPath(const QString& path) const;
    void renderVisibility();
    void loadSections();
    void saveSections() const;
    QStackedWidget* buildSettings(RemotePage* remote);
    void buildCustomization(QVBoxLayout* column);
    void buildTray();
    void waitForTray(int attempts);
    void renderAway();
    void askPairing(const QString& id, const QString& name, const QString& platform, const QString& fingerprint, const QString& code);
    void showPairingCode(const QString& id, const QString& name, const QString& code);
    // Puts up the question for the offer at the front of the line, if none is up.
    void showOffer();
    void showLog();
    // A transfer, the shared screen, or the phone camera or microphone runs: Update asks first.
    bool updateWouldInterrupt() const;

    Session* session_ = nullptr;
    class PhoneMedia* media_ = nullptr;
    class DesktopPage* desktopPage_ = nullptr;
    VirtualDisplayPage* virtualPage_ = nullptr;
    QPointer<QDialog> codeDialog_;
    QString codeDevice_;
    OfferLine offers_;
    QPointer<QMessageBox> offerBox_;
    QPointer<QDialog> logWindow_;
    std::vector<Page*> pages_;
    // One widget in details_ per tab: the page's own detail, or a column holding the pages that share a tab.
    std::map<QString, QWidget*> hosts_;
    std::map<QString, QVBoxLayout*> columns_;
    QString section_ = "devices";
    SectionMemory memory_;
    Sidebar* sidebar_ = nullptr;
    QWidget* findBar_ = nullptr;
    QLabel* title_ = nullptr;
    DeviceMenu* menu_ = nullptr;
    TabBar tabs_;
    QHBoxLayout* frame_ = nullptr;
    ResizeFrame* edge_ = nullptr;
    TabBar dataTabs_;
    QStackedWidget* details_ = nullptr;
    DevicePage* devicePage_ = nullptr;
    DevicesPage* devicesPage_ = nullptr;
    NotificationsPage* notifications_ = nullptr;
    QStackedWidget* settings_ = nullptr;
    QWidget* webHost_ = nullptr;
    WebPage* web_ = nullptr;
    WebRuntime* webRuntime_ = nullptr;
    class AudioPage* audioPage_ = nullptr;
    std::vector<QLabel*> mediaSessionNotes_;
    QLabel* saveFolder_ = nullptr;
    PresenceCenter* presence_ = nullptr;
    Switch* awayOn_ = nullptr;
    QComboBox* awayPhone_ = nullptr;
    QLabel* awaySignal_ = nullptr;
    bool syncingAway_ = false;
    QSystemTrayIcon* tray_ = nullptr;
    bool hidden_ = false;
    bool trayWanted_ = true;
    LaunchSplash splash_;
    CallsPage* calls_ = nullptr;
    PointerPage* pointerPage_ = nullptr;
    bool quitting_ = false;
};

}
