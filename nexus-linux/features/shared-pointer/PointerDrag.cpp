#include "PointerDrag.hpp"
#include "PrimaryScreen.hpp"

#include <QDragEnterEvent>
#include <QGuiApplication>
#include <QMimeData>
#include <QScreen>
#include <QUrl>

#include <cstdio>

namespace nexus {
namespace {

QStringList lastPaths;
qint64 lastSeen = 0;
qint64 enteredAt = 0;
bool hovering = false;

void remember(const QMimeData* data) {
    QStringList paths;
    if (data != nullptr) {
        for (const auto& url : data->urls()) {
            if (url.isLocalFile()) paths << url.toLocalFile();
        }
    }
    if (!paths.isEmpty()) {
        lastPaths = paths;
        lastSeen = QDateTime::currentMSecsSinceEpoch();
    }
}

}

EdgeCatcher::EdgeCatcher(bool left)
    : QWidget(nullptr, Qt::ToolTip | Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint), left_(left) {
    setAcceptDrops(true);
    setAttribute(Qt::WA_TranslucentBackground);
    setAttribute(Qt::WA_ShowWithoutActivating);
}

void EdgeCatcher::place() {
    // The primary monitor's edges, the only ones the pointer leaves by.
    QScreen* primary = nexus::primaryScreen();
    const QRect desktop = primary != nullptr ? primary->geometry() : QRect();
    setGeometry(left_ ? desktop.left() : desktop.right(), desktop.top(), 1, desktop.height());
}

QStringList EdgeCatcher::recentPaths(qint64 withinMs) {
    // A drag pressed against the edge sends no more events, so being over the column counts.
    return hovering || QDateTime::currentMSecsSinceEpoch() - lastSeen <= withinMs ? lastPaths : QStringList();
}

void EdgeCatcher::dragOver(const QStringList& paths) {
    lastPaths = paths;
    lastSeen = QDateTime::currentMSecsSinceEpoch();
    hovering = true;
}

void EdgeCatcher::dragEntered() {
    lastPaths.clear();
    enteredAt = QDateTime::currentMSecsSinceEpoch();
    hovering = true;
}

bool EdgeCatcher::dragArriving(qint64 withinMs) {
    return lastPaths.isEmpty() && enteredAt != 0 && QDateTime::currentMSecsSinceEpoch() - enteredAt <= withinMs;
}

void EdgeCatcher::dragGone() {
    hovering = false;
    lastSeen = QDateTime::currentMSecsSinceEpoch();
}

void EdgeCatcher::dragEnterEvent(QDragEnterEvent* event) {
    if (event->source() != nullptr) {
        // A drag Nexus started for files from another computer is not a drag out of here.
        event->ignore();
        return;
    }
    remember(event->mimeData());
    hovering = true;
    event->setDropAction(Qt::CopyAction);
    event->accept();
}

void EdgeCatcher::dragMoveEvent(QDragMoveEvent* event) {
    if (event->source() != nullptr) {
        event->ignore();
        return;
    }
    remember(event->mimeData());
    hovering = true;
    event->setDropAction(Qt::CopyAction);
    event->accept();
}

void EdgeCatcher::dragLeaveEvent(QDragLeaveEvent*) {
    hovering = false;
    lastSeen = QDateTime::currentMSecsSinceEpoch();
}

void EdgeCatcher::dropEvent(QDropEvent* event) {
    hovering = false;
    lastPaths.clear();
    event->setDropAction(Qt::IgnoreAction);
    event->ignore();
}

}
