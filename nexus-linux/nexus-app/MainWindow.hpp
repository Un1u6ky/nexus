#pragma once

#include <QMainWindow>

#include <vector>

class QLabel;
class QPushButton;
class QSplitter;
class QStackedWidget;
class QWidget;

namespace nexus {

class Drawer;
class Page;
class Session;

class MainWindow : public QMainWindow {
    Q_OBJECT

public:
    explicit MainWindow(Session* session, QWidget* parent = nullptr);

    // The bar under the header while this computer plays the Find device sound.
    void setFindPlaying(bool playing);
    void showPage(int index);
    void openMenu();

signals:
    void stopFindRequested();

private:
    void addPage(Page* page);
    void showSettings();
    void render();
    QWidget* buildSettings();
    void askPairing(const QString& id, const QString& name, const QString& platform, const QString& fingerprint);

    Session* session_ = nullptr;
    std::vector<Page*> pages_;
    int current_ = 0;
    bool settingsOpen_ = false;
    Drawer* drawer_ = nullptr;
    QLabel* caption_ = nullptr;
    QWidget* findBar_ = nullptr;
    QStackedWidget* sides_ = nullptr;
    QStackedWidget* details_ = nullptr;
    QWidget* emptySide_ = nullptr;
    QWidget* settings_ = nullptr;
    QWidget* settingsSide_ = nullptr;
    QLabel* saveFolder_ = nullptr;
    QPushButton* gear_ = nullptr;
};

}
