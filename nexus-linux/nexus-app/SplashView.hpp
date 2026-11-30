#pragma once

#include <QElapsedTimer>
#include <QWidget>

#include <functional>

class QTimer;

namespace nexus {

// The launch animation over the main window, as on the Mac and Windows: the deep blue background with two soft
// violet glows, the Nexus mark from assets/AppIcon.svg (a laptop above a phone and a tablet, joined by teal
// links), a light pulse along the links, the spaced name NEXUS with a bar, then a fade into the app. About a
// second in all; LaunchSplash says when it plays. It covers the window from its first frame, so the window never
// shows empty and light first, and it draws a frame only while it runs.
class SplashView : public QWidget {
    Q_OBJECT

public:
    // `still` holds the finished picture instead of animating, as when GNOME's animations are off.
    SplashView(QWidget* parent, bool still);
    // Draws the animation as it is `seconds` in and stops there: a snapshot of the middle.
    void freeze(double seconds);
    std::function<void()> finished;

    // GNOME's Settings › Accessibility › Reduce animation (enable-animations).
    static bool animationsOff();

protected:
    void paintEvent(QPaintEvent* event) override;
    bool eventFilter(QObject* watched, QEvent* event) override;

private:
    void tick();
    void paintMark(QPainter& painter, const QRectF& box, double logo, double links, double glow) const;

    QTimer* timer_ = nullptr;
    QElapsedTimer clock_;
    bool still_ = false;
    double time_ = 0;
    double frozen_ = -1;
    double opacity_ = 1;
};

}
