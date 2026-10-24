#pragma once

#include <QMainWindow>

namespace nexus {

class FilePage;
class Session;

class MainWindow : public QMainWindow {
    Q_OBJECT

public:
    explicit MainWindow(Session* session, QWidget* parent = nullptr);

private:
    void showSettings();
    void render();

    Session* session_ = nullptr;
    FilePage* files_ = nullptr;
};

}
