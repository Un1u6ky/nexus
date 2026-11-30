#pragma once

#include <QObject>
#include <QRect>
#include <QString>
#include <QVariantMap>

#include <functional>
#include <vector>

struct ei;
class QDBusMessage;
class QSocketNotifier;

namespace nexus {

// Takes the local mouse and keyboard when the pointer pushes past the left or right edge of
// the desktop, through the InputCapture portal and libei, as Input Leap does on GNOME.
class InputCapture : public QObject {
    Q_OBJECT

public:
    explicit InputCapture(QObject* parent = nullptr);
    ~InputCapture() override;

    void start(std::function<void(bool ok, QString error)> done);
    void stop();
    bool running() const { return !session_.isEmpty(); }
    // The primary monitor, in the same coordinates as the cursor positions.
    QRect desktop() const { return desktop_; }
    // Hands the pointer back to this computer at that spot.
    void release(double x, double y);
    // Only these edges of the primary monitor lead to the other computer; set again while capturing, the barriers follow.
    void setEdges(bool left, bool right);

    // Called when the pointer hits a barrier: where it was, and which side (-1 left, 1 right).
    std::function<void(double x, double y, int side)> onActivated;
    std::function<void(double dx, double dy)> onMotion;
    std::function<void(int button, bool down)> onButton;
    std::function<void(int value120)> onWheel;
    std::function<void(double dy)> onScroll;
    std::function<void(int evdev, bool down)> onKey;
    std::function<void()> onDeactivated;

private slots:
    void response(const QDBusMessage& message);
    void activated(const QDBusMessage& message);
    void deactivated(const QDBusMessage& message);

private:
    void request(const QString& method, const QList<QVariant>& arguments, std::function<void(uint, QVariantMap)> next);
    void fail(const QString& error);
    void zones();
    void barriers(const std::vector<QRect>& zones, uint zoneSet);
    void connectEis();
    void dispatch();

    QString session_;
    QString waiting_;
    int counter_ = 0;
    std::function<void(uint, QVariantMap)> next_;
    std::function<void(bool, QString)> done_;
    QRect desktop_;
    uint activation_ = 0;
    uint leftBarrier_ = 0;
    uint rightBarrier_ = 0;
    bool edgeLeft_ = true;
    bool edgeRight_ = true;
    std::vector<QRect> zones_;
    uint zoneSet_ = 0;
    bool barriersSet_ = false;
    ei* ei_ = nullptr;
    QSocketNotifier* notifier_ = nullptr;
};

}
