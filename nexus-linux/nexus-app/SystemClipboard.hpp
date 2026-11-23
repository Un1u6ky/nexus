#pragma once

#include <QMimeData>
#include <QObject>

#include <memory>

class QImage;

namespace nexus {

class XBridge;

// The desktop clipboard, for every page. With the window on X it is Qt's clipboard. With the window on Wayland
// it goes through XBridge: GNOME hides the Wayland clipboard from an app in the background.
class SystemClipboard : public QObject {
    Q_OBJECT

public:
    static SystemClipboard* instance();

    // What is on the clipboard now; valid until the clipboard changes.
    const QMimeData* mimeData();
    QString text();
    bool ownsClipboard() const;
    void setText(const QString& text);
    void setImage(const QImage& image);
    // Takes `data`.
    void setMimeData(QMimeData* data);
    void clear();

signals:
    void dataChanged();

private:
    SystemClipboard();

    XBridge* bridge_ = nullptr;
    std::unique_ptr<QMimeData> snapshot_;
};

}
