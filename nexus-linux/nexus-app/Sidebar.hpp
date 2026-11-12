#pragma once

#include "ui/Icons.hpp"

#include <QString>
#include <QWidget>

#include <vector>

class QLabel;
class QPushButton;
class QVBoxLayout;

namespace nexus {

// The menu on the left of the window: the logo, the pages in their groups, and Settings at the bottom.
class Sidebar : public QWidget {
    Q_OBJECT

public:
    explicit Sidebar(QWidget* parent = nullptr);

    void addGroup(const QString& title);
    // Pages are numbered in the order they are added.
    void addItem(const QString& title, Glyph glyph);
    // The page that is on screen, or -1 for Settings.
    void setCurrent(int index);
    void setDeviceName(const QString& name);
    // A small count next to a page, such as new notifications. Zero hides it.
    void setBadge(int index, int count);

signals:
    void chosen(int index);
    void settingsChosen();

private:
    void tint();

    QVBoxLayout* items_ = nullptr;
    QLabel* device_ = nullptr;
    QPushButton* settings_ = nullptr;
    std::vector<QPushButton*> buttons_;
    std::vector<Glyph> glyphs_;
    std::vector<QString> titles_;
    std::vector<int> badges_;
    int current_ = 0;
};

}
