#pragma once

#include <QAbstractButton>
#include <QColor>
#include <QObject>
#include <QStringList>

class QWidget;

namespace nexus {

// On Wayland the Qt of Ubuntu 24.04 (6.4) draws the title bar and the frame itself, light whatever the system
// theme, and has no GNOME-like decoration. Nexus draws its own instead, as an Adwaita header bar does: the
// window buttons GNOME asks for (Settings › Windows › Titlebar buttons), moving by the header, and resizing by
// the edges through the compositor (startSystemMove / startSystemResize). On X11 Mutter draws them, as before.
bool ownsDecoration();

// Call before QApplication: tells Qt on Wayland to draw no decoration of its own.
void prepareDecoration();
// The window buttons GNOME shows, in order: some of "minimize", "maximize", and always "close".
QStringList windowButtons();

// Minimize, maximize or restore, and close, as round flat buttons on the right of the header.
class WindowButtons : public QWidget {
    Q_OBJECT

public:
    explicit WindowButtons(QWidget* window, QWidget* parent = nullptr);
};

// The window's own edge on Wayland: a thin band round the content, in the colours it borders, with a line
// outside. Pressing it resizes the window through the compositor. Nothing while the window is maximized.
class ResizeFrame : public QWidget {
    Q_OBJECT

public:
    static constexpr int kBand = 4;
    explicit ResizeFrame(QWidget* parent = nullptr);
    // The sidebar: the band left of its right edge takes the sidebar's colour.
    void setSplit(QWidget* left);
    // How wide the band is now: kBand, or 0 while maximized.
    int band() const;

protected:
    void mouseMoveEvent(QMouseEvent* event) override;
    void mousePressEvent(QMouseEvent* event) override;
    void paintEvent(QPaintEvent* event) override;
    void childEvent(QChildEvent* event) override;

private:
    Qt::Edges edgesAt(const QPoint& point) const;
    QWidget* left_ = nullptr;
};

// Watches the whole window: a press on an edge resizes it, a press on a widget marked windowDrag moves it,
// a double click there maximizes or restores it.
class WindowChrome : public QObject {
    Q_OBJECT

public:
    explicit WindowChrome(QWidget* window);
    // A press on this widget, not on a button in it, moves the window.
    static void markDrag(QWidget* widget);

protected:
    bool eventFilter(QObject* watched, QEvent* event) override;

private:
    QWidget* window_;
};

}
