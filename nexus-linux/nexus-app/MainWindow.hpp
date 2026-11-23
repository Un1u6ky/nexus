#pragma once

#include <QDialog>
#include <QMainWindow>
#include <QPointer>
#include <QStringList>

#include "OfferLine.hpp"

#include <vector>

class QComboBox;
class QLabel;
class QMessageBox;
class QPushButton;
class QStackedWidget;
class QSystemTrayIcon;
class QWidget;

namespace nexus {

class CallsPage;
class Page;
class PresenceCenter;
class Switch;
class Session;
class Sidebar;

class MainWindow : public QMainWindow {
    Q_OBJECT

public:
    explicit MainWindow(Session* session, QWidget* parent = nullptr);

    // The bar above the page while this computer plays the Find device sound.
    void setFindPlaying(bool playing);
    void showPage(int index);
    void showSettings();
    // Shows the window, or with `hidden` leaves it in the tray; it opens after all when the desktop has no tray.
    void start(bool hidden);
    // Brings the window back from the tray.
    void raiseWindow();
    // What a second start of Nexus passed on: files to share (Share with Nexus), or a tel: or sms: link.
    void open(const QStringList& arguments);

signals:
    void stopFindRequested();

protected:
    void closeEvent(QCloseEvent* event) override;

private:
    void addPage(Page* page);
    void render();
    QWidget* buildSettings();
    void buildTray();
    void waitForTray(int attempts);
    void renderAway();
    void askPairing(const QString& id, const QString& name, const QString& platform, const QString& fingerprint, const QString& code);
    void showPairingCode(const QString& id, const QString& name, const QString& code);
    // Puts up the question for the offer at the front of the line, if none is up.
    void showOffer();

    Session* session_ = nullptr;
    QPointer<QDialog> codeDialog_;
    QString codeDevice_;
    OfferLine offers_;
    QPointer<QMessageBox> offerBox_;
    std::vector<Page*> pages_;
    int current_ = 0;
    Sidebar* sidebar_ = nullptr;
    QWidget* findBar_ = nullptr;
    QWidget* sidePanel_ = nullptr;
    QStackedWidget* sides_ = nullptr;
    QStackedWidget* details_ = nullptr;
    QWidget* settings_ = nullptr;
    QLabel* saveFolder_ = nullptr;
    PresenceCenter* presence_ = nullptr;
    Switch* awayOn_ = nullptr;
    QComboBox* awayPhone_ = nullptr;
    QLabel* awaySignal_ = nullptr;
    bool syncingAway_ = false;
    QSystemTrayIcon* tray_ = nullptr;
    bool hidden_ = false;
    CallsPage* calls_ = nullptr;
    int callsIndex_ = -1;
    bool quitting_ = false;
};

}
