#pragma once

#include <QByteArray>
#include <QMap>
#include <QObject>
#include <QRect>
#include <QStringList>

#include <atomic>
#include <memory>
#include <mutex>
#include <thread>

namespace nexus {

// The X side of a window that runs on Wayland. GNOME hides the clipboard from a Wayland app in the background,
// and a window cannot be placed at the edge of the screen there. XWayland shares the clipboard and drags with
// Wayland apps, so a connection of its own to XWayland, with no visible window, does both: it reads and owns
// CLIPBOARD, and keeps one-pixel XDND targets on the outer edges for the shared pointer. The window itself is
// drawn on Wayland: XWayland 23 with the NVIDIA driver showed old frames of it (other pages) on hover.
class XBridge : public QObject {
    Q_OBJECT

public:
    // MIME type to bytes: "text/plain" (UTF-8), "text/uri-list", "image/png", and the private-clipboard marker.
    using Formats = QMap<QString, QByteArray>;

    // Null when the window is on X already or there is no X server to talk to.
    static XBridge* instance();
    ~XBridge() override;

    // What the clipboard held when it last changed, and every target it offered.
    Formats clipboard() const;
    QStringList targets() const;
    bool owns() const;
    // The connector of GNOME's primary monitor ("DP-3"), as XWayland reports it when Nexus started.
    QString primaryOutput() const;
    // Owns CLIPBOARD with these formats; an empty map gives it up.
    void setClipboard(const Formats& formats);
    // One-pixel XDND targets on the left and right edges of `area`, by default the primary monitor as XWayland
    // knows it, or none.
    // `left` and `right` say which of the two edges get a target: only the side the other computer stands on.
    void watchEdges(bool on, const QRect& area = QRect(), bool left = true, bool right = true);

    // The X connection and everything the X thread keeps. Defined in XBridge.cpp.
    struct State;

signals:
    void clipboardChanged();
    // Files dragged over an outer edge of the desktop, as local paths.
    void edgeDragged(const QStringList& paths);
    // A drag reached an edge; edgeDragged follows once its paths are read.
    void edgeEntered();
    // The drag left the edge, or was dropped there.
    void edgeLeft();

private:
    explicit XBridge(std::unique_ptr<State> state);
    void run();

    std::unique_ptr<State> state_;
    std::thread thread_;
};

}
