#include "WindowChrome.hpp"

#include "L.hpp"
#include "Ui.hpp"

#include <QChildEvent>
#include <QEvent>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QLayout>
#include <QMouseEvent>
#include <QPainter>
#include <QProcess>
#include <QRegularExpression>
#include <QWidget>
#include <QWindow>

#include <vector>

namespace nexus {

namespace {

WindowChrome* chrome = nullptr;

enum class Kind { Minimize, Maximize, Close };

class ChromeButton : public QAbstractButton {
public:
    ChromeButton(Kind kind, QWidget* window, QWidget* parent) : QAbstractButton(parent), kind_(kind), window_(window) {
        setFixedSize(26, 26);
        setCursor(Qt::ArrowCursor);
        setAttribute(Qt::WA_Hover);
        setFocusPolicy(Qt::NoFocus);
        setToolTip(L::t(kind == Kind::Minimize ? "Minimize" : kind == Kind::Maximize ? "Maximize" : "Close"));
        connect(this, &QAbstractButton::clicked, this, [this] {
            switch (kind_) {
            case Kind::Minimize: window_->showMinimized(); break;
            case Kind::Maximize: window_->isMaximized() ? window_->showNormal() : window_->showMaximized(); break;
            case Kind::Close: window_->close(); break;
            }
        });
    }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        QColor text = palette().color(QPalette::WindowText);
        // Round and faint, stronger on hover and press, as the Adwaita window buttons.
        QColor fill = text;
        fill.setAlphaF(isDown() ? 0.28 : underMouse() ? 0.2 : 0.1);
        painter.setPen(Qt::NoPen);
        painter.setBrush(fill);
        painter.drawEllipse(QRectF(rect()).adjusted(1, 1, -1, -1));
        painter.setPen(QPen(text, 1.4, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        painter.setBrush(Qt::NoBrush);
        const QPointF c = QRectF(rect()).center();
        switch (kind_) {
        case Kind::Minimize:
            painter.drawLine(QPointF(c.x() - 4, c.y() + 3), QPointF(c.x() + 4, c.y() + 3));
            break;
        case Kind::Maximize:
            if (window_->isMaximized()) {
                painter.drawRect(QRectF(c.x() - 4, c.y() - 2, 6, 6));
                painter.drawPolyline(QPolygonF{QPointF(c.x() - 2, c.y() - 4), QPointF(c.x() + 4, c.y() - 4), QPointF(c.x() + 4, c.y() + 2)});
            } else {
                painter.drawRect(QRectF(c.x() - 4, c.y() - 4, 8, 8));
            }
            break;
        case Kind::Close:
            painter.drawLine(QPointF(c.x() - 3.5, c.y() - 3.5), QPointF(c.x() + 3.5, c.y() + 3.5));
            painter.drawLine(QPointF(c.x() + 3.5, c.y() - 3.5), QPointF(c.x() - 3.5, c.y() + 3.5));
            break;
        }
    }

private:
    Kind kind_;
    QWidget* window_;
};

std::vector<Kind> wantedButtons() {
    std::vector<Kind> kinds;
    for (const QString& name : windowButtons()) {
        kinds.push_back(name == "minimize" ? Kind::Minimize : name == "maximize" ? Kind::Maximize : Kind::Close);
    }
    return kinds;
}


}

// The buttons GNOME shows, right of the colon in button-layout: "appmenu:minimize,maximize,close" on Ubuntu.
QStringList windowButtons() {
    static const QStringList buttons = [] {
        QProcess gsettings;
        gsettings.start("gsettings", {"get", "org.gnome.desktop.wm.preferences", "button-layout"});
        QString layout = "appmenu:minimize,maximize,close";
        if (gsettings.waitForFinished(1500)) {
            const QString read = QString::fromUtf8(gsettings.readAllStandardOutput()).trimmed().remove('\'');
            if (!read.isEmpty()) {
                layout = read;
            }
        }
        // Buttons on the left are shown on the right too: the header has them there.
        const QStringList names = layout.split(QRegularExpression("[:,]"), Qt::SkipEmptyParts);
        QStringList kinds;
        if (names.contains("minimize")) kinds << "minimize";
        if (names.contains("maximize")) kinds << "maximize";
        kinds << "close";
        return kinds;
    }();
    return buttons;
}

bool ownsDecoration() {
    return QGuiApplication::platformName() == "wayland";
}

void prepareDecoration() {
    if (!qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY") && qEnvironmentVariable("QT_QPA_PLATFORM").startsWith("wayland")) {
        qputenv("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1");
    }
}

WindowButtons::WindowButtons(QWidget* window, QWidget* parent) : QWidget(parent) {
    auto* row = new QHBoxLayout(this);
    row->setContentsMargins(0, 0, 0, 0);
    row->setSpacing(12);
    for (Kind kind : wantedButtons()) {
        row->addWidget(new ChromeButton(kind, window, this));
    }
}

WindowChrome::WindowChrome(QWidget* window) : QObject(window), window_(window) {
    chrome = this;
    window_->installEventFilter(this);
}

ResizeFrame::ResizeFrame(QWidget* parent) : QWidget(parent) {
    setObjectName("windowFrame");
    setMouseTracking(true);
}

void ResizeFrame::setSplit(QWidget* left) {
    left_ = left;
}

int ResizeFrame::band() const {
    return window()->isMaximized() || window()->isFullScreen() ? 0 : kBand;
}

Qt::Edges ResizeFrame::edgesAt(const QPoint& point) const {
    const int b = band();
    if (b == 0) {
        return {};
    }
    // Corners are a little larger than the band, as in GNOME.
    const int corner = 16;
    Qt::Edges edges;
    if (point.x() < b || (point.x() < corner && (point.y() < b || point.y() >= height() - b))) edges |= Qt::LeftEdge;
    if (point.x() >= width() - b || (point.x() >= width() - corner && (point.y() < b || point.y() >= height() - b))) edges |= Qt::RightEdge;
    if (point.y() < b || (point.y() < corner && (point.x() < b || point.x() >= width() - b))) edges |= Qt::TopEdge;
    if (point.y() >= height() - b || (point.y() >= height() - corner && (point.x() < b || point.x() >= width() - b))) edges |= Qt::BottomEdge;
    return edges;
}

void ResizeFrame::mouseMoveEvent(QMouseEvent* event) {
    const Qt::Edges edges = edgesAt(event->position().toPoint());
    const bool horizontal = edges == Qt::LeftEdge || edges == Qt::RightEdge;
    const bool vertical = edges == Qt::TopEdge || edges == Qt::BottomEdge;
    const bool backslash = edges == (Qt::TopEdge | Qt::LeftEdge) || edges == (Qt::BottomEdge | Qt::RightEdge);
    if (edges == Qt::Edges()) {
        unsetCursor();
    } else {
        setCursor(horizontal ? Qt::SizeHorCursor : vertical ? Qt::SizeVerCursor : backslash ? Qt::SizeFDiagCursor : Qt::SizeBDiagCursor);
    }
    QWidget::mouseMoveEvent(event);
}

void ResizeFrame::mousePressEvent(QMouseEvent* event) {
    const Qt::Edges edges = edgesAt(event->position().toPoint());
    if (event->button() == Qt::LeftButton && edges != Qt::Edges() && window()->windowHandle() != nullptr) {
        window()->windowHandle()->startSystemResize(edges);
        return;
    }
    QWidget::mousePressEvent(event);
}

void ResizeFrame::childEvent(QChildEvent* event) {
    QWidget::childEvent(event);
    // A widget without a cursor of its own takes its parent's: once the edge had set a resize cursor, the whole
    // window kept it. The sidebar and the page get the plain arrow, so only the edge itself shows a resize cursor.
    if (event->type() == QEvent::ChildPolished) {
        if (auto* child = qobject_cast<QWidget*>(event->child()); child != nullptr && !child->testAttribute(Qt::WA_SetCursor)) {
            child->setCursor(Qt::ArrowCursor);
        }
    }
}

void ResizeFrame::paintEvent(QPaintEvent*) {
    QPainter painter(this);
    const ThemeColors& colors = themeColors();
    // The band takes the colour of what it borders, the sidebar on the left and the page on the right,
    // so it reads as part of the window, with a thin line outside as GNOME's window edge.
    painter.fillRect(rect(), colors.window);
    if (left_ != nullptr) {
        painter.fillRect(QRect(0, 0, left_->geometry().right() + 1, height()), colors.sidebar);
    }
    if (band() > 0) {
        painter.setPen(colors.stroke);
        painter.setBrush(Qt::NoBrush);
        painter.drawRect(QRectF(rect()).adjusted(0.5, 0.5, -0.5, -0.5));
    }
}

void WindowChrome::markDrag(QWidget* widget) {
    if (chrome != nullptr && widget != nullptr) {
        widget->installEventFilter(chrome);
    }
}

bool WindowChrome::eventFilter(QObject* watched, QEvent* event) {
    if (watched == window_) {
        if (event->type() == QEvent::WindowStateChange) {
            for (QAbstractButton* button : window_->findChildren<QAbstractButton*>()) {
                if (dynamic_cast<ChromeButton*>(button) != nullptr) button->update();
            }
        }
        return false;
    }
    auto* widget = qobject_cast<QWidget*>(watched);
    if (widget == nullptr || window_->windowHandle() == nullptr) {
        return false;
    }
    if (event->type() == QEvent::MouseButtonPress) {
        auto* mouse = static_cast<QMouseEvent*>(event);
        if (mouse->button() == Qt::LeftButton) {
            window_->windowHandle()->startSystemMove();
            return true;
        }
    } else if (event->type() == QEvent::MouseButtonDblClick) {
        auto* mouse = static_cast<QMouseEvent*>(event);
        if (mouse->button() == Qt::LeftButton) {
            window_->isMaximized() ? window_->showNormal() : window_->showMaximized();
            return true;
        }
    }
    return false;
}

}
