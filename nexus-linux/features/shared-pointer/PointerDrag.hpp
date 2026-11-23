#pragma once

#include <QDateTime>
#include <QStringList>
#include <QWidget>

#include <functional>

namespace nexus {

// One-pixel columns on the outer left and right edges of the desktop. A file dragged here
// from Files passes over them on its way off the screen, so its paths are known when the
// pointer crosses. They refuse the drop, so nothing moves on this computer.
class EdgeCatcher : public QWidget {
    Q_OBJECT

public:
    explicit EdgeCatcher(bool left);
    void place();
    static QStringList recentPaths(qint64 withinMs);
    // The same, told by the X edges of XBridge when the window runs on Wayland.
    static void dragOver(const QStringList& paths);
    static void dragGone();
    // A drag reached the edge; its paths are on their way.
    static void dragEntered();
    // A drag reached the edge within `withinMs` and its paths have not come yet.
    static bool dragArriving(qint64 withinMs);

protected:
    void dragEnterEvent(QDragEnterEvent* event) override;
    void dragMoveEvent(QDragMoveEvent* event) override;
    void dragLeaveEvent(QDragLeaveEvent* event) override;
    void dropEvent(QDropEvent* event) override;

private:
    bool left_;
};

}
