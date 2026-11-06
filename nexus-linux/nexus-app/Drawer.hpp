#pragma once

#include "ui/Icons.hpp"

#include <QString>
#include <QWidget>

#include <vector>

class QPropertyAnimation;
class QPushButton;
class QVBoxLayout;

namespace nexus {

// The menu that slides in from the left over a dimmed window, as on Mac and Windows.
class Drawer : public QWidget {
    Q_OBJECT

public:
    explicit Drawer(QWidget* parent);
    void addItem(const QString& title, Glyph glyph);
    void open(int current);
    void close();

signals:
    void chosen(int index);

protected:
    void paintEvent(QPaintEvent* event) override;
    void mousePressEvent(QMouseEvent* event) override;
    bool eventFilter(QObject* watched, QEvent* event) override;
    void keyPressEvent(QKeyEvent* event) override;

private:
    void fit();
    void setShade(qreal value);

    QWidget* panel_ = nullptr;
    QVBoxLayout* items_ = nullptr;
    std::vector<QPushButton*> buttons_;
    std::vector<Glyph> glyphs_;
    QPropertyAnimation* slide_ = nullptr;
    qreal shade_ = 0;
    bool closing_ = false;
};

}
