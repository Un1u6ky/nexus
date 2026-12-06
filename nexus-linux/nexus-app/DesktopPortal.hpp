#pragma once

#include <QDBusUnixFileDescriptor>
#include <QObject>
#include <QRect>
#include <QString>
#include <QVariantMap>

#include <functional>

class QDBusMessage;

namespace nexus {

// One xdg-desktop-portal RemoteDesktop + ScreenCast session: the shared monitor as a PipeWire
// stream, and the right to move the pointer and press keys. Remote desktop and Shared pointer
// share it, so GNOME asks once. The restore token makes later starts silent.
class DesktopPortal : public QObject {
    Q_OBJECT

public:
    explicit DesktopPortal(const QString& tokenFile, QObject* parent = nullptr);

    // Opens the session if needed. withScreen adds the monitor stream; connector names the
    // monitor (DP-3, HDMI-1) and empty means the primary one.
    void start(bool withScreen, std::function<void(bool ok, QString error)> done, const QString& connector = {});
    // GNOME only: adds a new monitor of this size that exists only as a stream (Virtual display).
    // The monitor goes away when the session stops.
    void startVirtual(std::function<void(bool ok, QString error)> done);
    // Mutter makes virtual monitors only in a Wayland session.
    bool virtualAvailable() const;
    void stop();
    bool running() const { return !session_.isEmpty(); }
    bool usesMutter() const { return mutter_; }
    bool hasScreen() const { return node_ != 0; }

    quint32 node() const { return node_; }
    QRect streamRect() const { return rect_; }
    int pipeWireFd();

    void moveTo(double x, double y);
    // The pointer moved by this much, as a mouse moves it.
    void moveBy(double dx, double dy);
    void button(int evdevButton, bool down);
    void scroll(double dx, double dy);
    void scrollSteps(int vertical);
    void key(int evdevKey, bool down);
    // A key by its X keysym, such as 0x31 for "1": GNOME finds the key in the current layout.
    void keysym(quint32 keysym, bool down);
    // On GNOME, Mutter's own remote desktop: a session starts without a dialog.
    bool mutterAvailable() const;

signals:
    void closed();

private slots:
    void response(const QDBusMessage& message);
    void sessionClosed(const QDBusMessage& message);
    void mutterStreamAdded(const QDBusMessage& message);
    void mutterClosed(const QDBusMessage& message);

private:
    // On GNOME, Mutter's own screen cast and remote desktop: no dialog, and the monitor
    // is chosen by name. Elsewhere the xdg-desktop-portal.
    void startMutter(bool withScreen, const QString& connector, bool virtualMonitor = false);
    void finishStart();
    void request(const QString& interface, const QString& method, const QList<QVariant>& arguments, std::function<void(uint, QVariantMap)> next);
    void fail(const QString& error);
    QString token() const;
    void saveToken(const QString& value);

    QString tokenFile_;
    QString session_;
    bool mutter_ = false;
    QString castSession_;
    QString stream_;
    quint32 node_ = 0;
    QRect rect_;
    bool withScreen_ = false;
    bool starting_ = false;
    QString waiting_;
    std::function<void(uint, QVariantMap)> next_;
    std::vector<std::function<void(bool, QString)>> done_;
};

}
