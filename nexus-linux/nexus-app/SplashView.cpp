#include "SplashView.hpp"

#include "LaunchSplash.hpp"

#include <QEvent>
#include <QLinearGradient>
#include <QPainter>
#include <QPainterPath>
#include <QProcess>
#include <QRadialGradient>
#include <QTimer>

#include <algorithm>
#include <cmath>

namespace nexus {

namespace {

const QColor kLink(79, 242, 232);
const QColor kDetail(26, 31, 92);

// The links of the mark in the icon's 1024-point grid: laptop to phone, laptop to tablet, phone to tablet.
constexpr double kLinks[6][4] = {
    {421, 467, 358, 575}, {369, 437, 307, 545}, {603, 467, 666, 575}, {655, 437, 717, 545}, {354, 712, 630, 712}, {354, 772, 630, 772},
};

QPainterPath laptopBase(double dy) {
    QPainterPath path;
    path.moveTo(292, 360 + dy);
    path.lineTo(732, 360 + dy);
    path.quadTo(732, 410 + dy, 686, 410 + dy);
    path.lineTo(338, 410 + dy);
    path.quadTo(292, 410 + dy, 292, 360 + dy);
    path.closeSubpath();
    return path;
}

}

bool SplashView::animationsOff() {
    QProcess gsettings;
    gsettings.start("gsettings", {"get", "org.gnome.desktop.interface", "enable-animations"});
    if (!gsettings.waitForFinished(1500)) {
        return false;
    }
    return gsettings.readAllStandardOutput().trimmed() == "false";
}

SplashView::SplashView(QWidget* parent, bool still) : QWidget(parent), still_(still) {
    setAttribute(Qt::WA_OpaquePaintEvent, false);
    // It covers the whole window and follows its size.
    setGeometry(parent->rect());
    parent->installEventFilter(this);
    raise();
    timer_ = new QTimer(this);
    timer_->setTimerType(Qt::PreciseTimer);
    timer_->setInterval(16);
    connect(timer_, &QTimer::timeout, this, &SplashView::tick);
    timer_->start();
}

void SplashView::freeze(double seconds) {
    frozen_ = seconds;
    time_ = seconds;
    timer_->stop();
    update();
}

bool SplashView::eventFilter(QObject* watched, QEvent* event) {
    if (watched == parentWidget() && event->type() == QEvent::Resize) {
        setGeometry(parentWidget()->rect());
    }
    return QWidget::eventFilter(watched, event);
}

void SplashView::tick() {
    // The clock starts with the first frame on screen, not when the window was made.
    if (!clock_.isValid()) {
        clock_.start();
    }
    const double elapsed = clock_.nsecsElapsed() / 1e9;
    time_ = still_ ? LaunchSplash::kDuration : elapsed;
    const double end = still_ ? LaunchSplash::kStillHold : LaunchSplash::kDuration;
    if (elapsed >= end) {
        const double leaving = std::clamp((elapsed - end) / LaunchSplash::kFade, 0.0, 1.0);
        opacity_ = 1 - leaving * leaving * (3 - 2 * leaving);
        if (leaving >= 1) {
            timer_->stop();
            hide();
            if (finished) {
                finished();
            }
            deleteLater();
            return;
        }
    }
    update();
}

void SplashView::paintEvent(QPaintEvent*) {
    QPainter painter(this);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setOpacity(opacity_);
    const double t = time_;
    const double background = LaunchSplash::progress(t, 0, LaunchSplash::kLogoStart);
    const double logo = LaunchSplash::progress(t, LaunchSplash::kLogoStart, LaunchSplash::kPulseStart);
    const double pulse = LaunchSplash::progress(t, LaunchSplash::kPulseStart, LaunchSplash::kTextStart);
    const double text = LaunchSplash::progress(t, LaunchSplash::kTextStart, LaunchSplash::kAppStart);
    const double fill = LaunchSplash::progress(t, LaunchSplash::kTextStart, LaunchSplash::kDuration);
    // The pulse flares and settles into a steady glow.
    const double flare = pulse < 1 ? std::sin(pulse * M_PI) : 0;
    const double links = 0.25 + 0.75 * pulse;
    const double glow = 0.55 + 0.45 * pulse + 0.6 * flare;

    // The deep blue background, and the soft glows over it.
    const QRectF area = rect();
    QLinearGradient sky(area.topLeft(), area.bottomRight());
    sky.setColorAt(0, QColor(10, 18, 66));
    sky.setColorAt(0.5, QColor(18, 28, 115));
    sky.setColorAt(1, QColor(31, 26, 128));
    painter.fillRect(area, sky);
    const auto light = [&](const QColor& color, double cx, double cy, double rx, double ry) {
        const QPointF centre(area.width() * cx, area.height() * cy);
        QRadialGradient round(QPointF(0, 0), 1);
        QColor clear = color;
        clear.setAlpha(0);
        round.setColorAt(0, color);
        round.setColorAt(1, clear);
        painter.save();
        painter.setOpacity(opacity_ * background);
        painter.translate(centre);
        painter.scale(area.width() * rx, area.height() * ry);
        painter.fillRect(QRectF(-1, -1, 2, 2), round);
        painter.restore();
    };
    light(QColor(92, 77, 242, 89), 0.95, 0.1, 0.6, 0.5);
    light(QColor(56, 51, 217, 89), 0.1, 0.95, 0.55, 0.45);
    light(QColor(77, 92, 255, 89), 0.5, 0.5, 0.35, 0.45);

    // The mark, the name, and the bar, as one column in the middle.
    const QPointF middle = area.center() + QPointF(0, 6);
    const double scale = 0.9 + 0.1 * logo + 0.03 * flare;
    const QSizeF markSize(150 * scale, 160 * scale);
    const double columnHeight = 160 + 26 + 40 + 22 + 4;
    const double top = middle.y() - columnHeight / 2;
    const QRectF markBox(middle.x() - markSize.width() / 2, top + (160 - markSize.height()) / 2, markSize.width(), markSize.height());
    painter.save();
    painter.setOpacity(opacity_ * logo);
    paintMark(painter, markBox, logo, links, glow);
    painter.restore();

    QFont font = this->font();
    font.setPixelSize(30);
    font.setLetterSpacing(QFont::AbsoluteSpacing, 8);
    painter.setFont(font);
    painter.save();
    painter.setOpacity(opacity_ * text);
    painter.setPen(Qt::white);
    const QRectF nameBox(area.left(), top + 160 + 26 + 8 * (1 - text), area.width(), 40);
    painter.drawText(nameBox, Qt::AlignHCenter | Qt::AlignVCenter, QStringLiteral("NEXUS"));
    const QRectF bar(middle.x() - 70, top + 160 + 26 + 40 + 22, 140, 4);
    painter.setPen(Qt::NoPen);
    painter.setBrush(QColor(255, 255, 255, 36));
    painter.drawRoundedRect(bar, 2, 2);
    QLinearGradient barFill(bar.topLeft(), bar.topRight());
    barFill.setColorAt(0, kLink);
    barFill.setColorAt(1, QColor(kLink.red(), kLink.green(), kLink.blue(), 191));
    painter.setBrush(barFill);
    painter.drawRoundedRect(QRectF(bar.left(), bar.top(), std::max(bar.height(), bar.width() * fill), bar.height()), 2, 2);
    painter.restore();
}

// The Nexus mark from the app icon, drawn in its 1024-point grid (x 120…930, y 80…940) and scaled into `box`.
void SplashView::paintMark(QPainter& painter, const QRectF& box, double, double links, double glow) const {
    painter.save();
    painter.translate(box.topLeft());
    painter.scale(box.width() / 810.0, box.height() / 860.0);
    painter.translate(-120, -80);
    // The links: a wide faint halo, a glow, then the line itself.
    const struct {
        double width;
        double alpha;
    } layers[] = {{22 + 36 * glow, 0.14 * links}, {22 + 14 * glow, 0.35 * links}, {22, links}};
    for (const auto& layer : layers) {
        QColor color = kLink;
        color.setAlphaF(std::clamp(layer.alpha, 0.0, 1.0));
        painter.setPen(QPen(color, layer.width, Qt::SolidLine, Qt::RoundCap));
        for (const auto& link : kLinks) {
            painter.drawLine(QPointF(link[0], link[1]), QPointF(link[2], link[3]));
        }
    }
    // The devices: a shadow first, then the white bodies.
    QLinearGradient body(0, 96, 0, 920);
    body.setColorAt(0, Qt::white);
    body.setColorAt(1, QColor(219, 227, 255));
    const QBrush shade(QColor(5, 8, 41, 140));
    painter.setPen(Qt::NoPen);
    for (const auto& [brush, dy] : {std::pair<QBrush, double>{shade, 10.0}, std::pair<QBrush, double>{QBrush(body), 0.0}}) {
        painter.setBrush(brush);
        painter.drawRoundedRect(QRectF(332, 96 + dy, 360, 252), 30, 30);
        painter.drawPath(laptopBase(dy));
        painter.drawRoundedRect(QRectF(138, 600 + dy, 174, 284), 40, 40);
        painter.drawRoundedRect(QRectF(672, 600 + dy, 244, 320), 40, 40);
    }
    painter.setBrush(kDetail);
    painter.drawRoundedRect(QRectF(472, 368, 80, 13), 6.5, 6.5);
    painter.drawRoundedRect(QRectF(201, 616, 48, 10), 5, 5);
    painter.drawEllipse(QRectF(212, 843, 26, 26));
    painter.drawRoundedRect(QRectF(770, 616, 48, 10), 5, 5);
    painter.drawEllipse(QRectF(780, 876, 28, 28));
    painter.restore();
}

}
