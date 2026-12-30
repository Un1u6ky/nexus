#include "Icons.hpp"

#include <QPainter>
#include <QPainterPath>
#include <QPixmap>

#include <cmath>

namespace nexus {
namespace {

struct MarkPoint {
    char kind;
    float x;
    float y;
};

// The same Linux computer mark as the Mac and Android apps, on a 24×24 grid.
const MarkPoint kLinuxMark[] = {
    {'M', 19.62f, 1.93f},
    {'L', 20.46f, 1.93f},
    {'L', 21.23f, 2.21f},
    {'L', 21.89f, 2.85f},
    {'L', 22.28f, 3.77f},
    {'L', 22.28f, 16.79f},
    {'L', 22.02f, 17.49f},
    {'L', 21.54f, 18.11f},
    {'L', 21.12f, 18.41f},
    {'L', 20.62f, 18.60f},
    {'L', 14.73f, 18.63f},
    {'L', 14.73f, 20.10f},
    {'L', 15.00f, 20.13f},
    {'L', 15.31f, 20.35f},
    {'L', 15.58f, 20.93f},
    {'L', 15.45f, 21.64f},
    {'L', 15.21f, 21.91f},
    {'L', 14.86f, 22.07f},
    {'L', 8.98f, 22.04f},
    {'L', 8.53f, 21.64f},
    {'L', 8.40f, 20.93f},
    {'L', 8.69f, 20.32f},
    {'L', 9.24f, 20.10f},
    {'L', 9.24f, 18.63f},
    {'L', 3.51f, 18.63f},
    {'L', 2.69f, 18.32f},
    {'L', 2.09f, 17.71f},
    {'L', 1.74f, 17.00f},
    {'L', 1.64f, 16.42f},
    {'L', 1.64f, 4.14f},
    {'L', 1.72f, 3.68f},
    {'L', 2.06f, 2.88f},
    {'L', 2.43f, 2.46f},
    {'L', 2.90f, 2.12f},
    {'L', 3.51f, 1.93f},
    {'L', 19.59f, 1.93f},
    {'Z', 0.00f, 0.00f},
    {'M', 14.36f, 7.67f},
    {'L', 14.63f, 8.65f},
    {'L', 14.68f, 10.77f},
    {'L', 14.89f, 12.64f},
    {'L', 15.10f, 13.44f},
    {'L', 15.52f, 14.18f},
    {'L', 13.76f, 14.18f},
    {'L', 13.25f, 12.74f},
    {'L', 13.52f, 12.18f},
    {'L', 13.60f, 11.69f},
    {'L', 13.41f, 11.14f},
    {'L', 13.10f, 10.86f},
    {'L', 13.23f, 10.28f},
    {'L', 13.20f, 9.70f},
    {'L', 13.04f, 9.27f},
    {'L', 12.51f, 8.84f},
    {'L', 12.09f, 8.84f},
    {'L', 11.78f, 8.99f},
    {'L', 11.46f, 9.48f},
    {'L', 11.38f, 10.04f},
    {'L', 10.64f, 10.04f},
    {'L', 10.46f, 9.30f},
    {'L', 9.98f, 8.93f},
    {'L', 9.61f, 8.96f},
    {'L', 9.29f, 9.24f},
    {'L', 9.14f, 9.97f},
    {'L', 9.24f, 10.50f},
    {'L', 9.50f, 11.02f},
    {'L', 9.19f, 11.48f},
    {'L', 9.14f, 12.06f},
    {'L', 9.50f, 12.80f},
    {'L', 9.50f, 13.57f},
    {'L', 9.29f, 14.18f},
    {'L', 8.45f, 14.18f},
    {'L', 8.77f, 13.78f},
    {'L', 8.92f, 13.14f},
    {'L', 8.92f, 12.09f},
    {'L', 8.69f, 9.85f},
    {'L', 8.77f, 8.56f},
    {'L', 9.16f, 7.27f},
    {'L', 9.72f, 6.51f},
    {'L', 10.30f, 6.11f},
    {'L', 10.98f, 5.89f},
    {'L', 11.88f, 5.86f},
    {'L', 12.59f, 5.98f},
    {'L', 13.15f, 6.20f},
    {'L', 13.70f, 6.60f},
    {'L', 14.13f, 7.12f},
    {'L', 14.36f, 7.64f},
    {'Z', 0.00f, 0.00f},
    {'M', 10.67f, 12.71f},
    {'L', 10.98f, 12.80f},
    {'L', 11.41f, 12.74f},
    {'L', 11.91f, 12.46f},
    {'L', 12.65f, 11.79f},
    {'L', 11.85f, 12.21f},
    {'L', 11.17f, 12.43f},
    {'L', 10.64f, 12.37f},
    {'L', 9.90f, 12.00f},
    {'L', 10.22f, 12.40f},
    {'L', 10.67f, 12.68f},
    {'Z', 0.00f, 0.00f},
    {'M', 3.33f, 13.01f},
    {'L', 3.33f, 16.30f},
    {'L', 3.64f, 16.66f},
    {'L', 20.33f, 16.66f},
    {'L', 20.65f, 16.30f},
    {'L', 20.65f, 4.27f},
    {'L', 20.33f, 3.90f},
    {'L', 3.56f, 3.93f},
    {'L', 3.33f, 4.27f},
    {'L', 3.33f, 12.98f},
    {'Z', 0.00f, 0.00f},
    {'M', 11.78f, 10.31f},
    {'L', 11.85f, 9.94f},
    {'L', 12.09f, 9.76f},
    {'L', 12.38f, 9.82f},
    {'L', 12.57f, 10.10f},
    {'L', 12.54f, 10.71f},
    {'L', 12.28f, 11.05f},
    {'L', 12.78f, 11.23f},
    {'L', 13.04f, 11.66f},
    {'L', 12.96f, 11.97f},
    {'L', 12.62f, 12.34f},
    {'L', 11.56f, 13.14f},
    {'L', 10.96f, 13.29f},
    {'L', 10.43f, 12.98f},
    {'L', 9.77f, 12.25f},
    {'L', 9.66f, 12.00f},
    {'L', 9.72f, 11.54f},
    {'L', 10.19f, 11.08f},
    {'L', 9.74f, 10.47f},
    {'L', 9.74f, 10.10f},
    {'L', 9.93f, 9.79f},
    {'L', 10.17f, 9.76f},
    {'L', 10.40f, 9.91f},
    {'L', 10.51f, 10.77f},
    {'L', 10.88f, 10.59f},
    {'L', 11.25f, 10.59f},
    {'L', 11.85f, 10.83f},
    {'L', 11.78f, 10.34f},
    {'Z', 0.00f, 0.00f},
};

QPainterPath linuxMark(const QRectF& rect) {
    QPainterPath path;
    path.setFillRule(Qt::OddEvenFill);
    const auto map = [&](float x, float y) {
        return QPointF(rect.left() + x / 24.0 * rect.width(), rect.top() + y / 24.0 * rect.height());
    };
    for (const auto& point : kLinuxMark) {
        if (point.kind == 'M') {
            path.moveTo(map(point.x, point.y));
        } else if (point.kind == 'L') {
            path.lineTo(map(point.x, point.y));
        } else {
            path.closeSubpath();
        }
    }
    return path;
}

QPen line(const QColor& color, const QRectF& rect) {
    QPen pen(color, std::max(1.4, rect.width() / 13.0));
    pen.setCapStyle(Qt::RoundCap);
    pen.setJoinStyle(Qt::RoundJoin);
    return pen;
}

// Unit helpers on a 24×24 grid.
struct Grid {
    QRectF rect;
    QPointF p(double x, double y) const { return {rect.left() + x / 24.0 * rect.width(), rect.top() + y / 24.0 * rect.height()}; }
    QRectF r(double x, double y, double w, double h) const { return {p(x, y), p(x + w, y + h)}; }
    double s(double v) const { return v / 24.0 * rect.width(); }
};

}

void paintGlyph(QPainter& painter, Glyph glyph, const QRectF& rect, const QColor& color) {
    painter.save();
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setPen(line(color, rect));
    painter.setBrush(Qt::NoBrush);
    const Grid g{rect};
    switch (glyph) {
    case Glyph::Menu:
        for (double y : {6.5, 12.0, 17.5}) {
            painter.drawLine(g.p(4, y), g.p(20, y));
        }
        break;
    case Glyph::Sidebar:
        painter.drawRoundedRect(g.r(3, 4.5, 18, 15), g.s(2), g.s(2));
        painter.drawLine(g.p(9, 4.5), g.p(9, 19.5));
        painter.drawLine(g.p(5.5, 8.5), g.p(6.5, 8.5));
        painter.drawLine(g.p(5.5, 12), g.p(6.5, 12));
        break;
    case Glyph::Lock:
        painter.drawRoundedRect(g.r(5, 10, 14, 11), g.s(2), g.s(2));
        painter.drawArc(g.r(8, 3, 8, 12), 0, 180 * 16);
        painter.drawLine(g.p(8, 9), g.p(8, 10));
        painter.drawLine(g.p(16, 9), g.p(16, 10));
        break;
    case Glyph::Plug: {
        QPainterPath path;
        path.moveTo(g.p(6, 8));
        path.lineTo(g.p(18, 8));
        path.lineTo(g.p(18, 11));
        path.cubicTo(g.p(18, 14.5), g.p(15.5, 17), g.p(12, 17));
        path.cubicTo(g.p(8.5, 17), g.p(6, 14.5), g.p(6, 11));
        path.closeSubpath();
        painter.drawPath(path);
        painter.drawLine(g.p(9, 8), g.p(9, 3));
        painter.drawLine(g.p(15, 8), g.p(15, 3));
        painter.drawLine(g.p(12, 17), g.p(12, 22));
        break;
    }
    case Glyph::Chevron:
        painter.drawLine(g.p(9, 5), g.p(16, 12));
        painter.drawLine(g.p(16, 12), g.p(9, 19));
        break;
    case Glyph::Wrench: {
        QPainterPath path;
        path.moveTo(g.p(14, 4));
        path.cubicTo(g.p(11, 5), g.p(9.5, 8), g.p(10.5, 11));
        path.lineTo(g.p(4, 17.5));
        path.cubicTo(g.p(2, 19.5), g.p(4.5, 22), g.p(6.5, 20));
        path.lineTo(g.p(13, 13.5));
        path.cubicTo(g.p(18, 15), g.p(22, 10.5), g.p(20, 6));
        path.lineTo(g.p(16.5, 9.5));
        path.lineTo(g.p(14.5, 9));
        path.lineTo(g.p(14, 7));
        path.lineTo(g.p(17.5, 3.5));
        path.cubicTo(g.p(16.3, 3.2), g.p(15, 3.5), g.p(14, 4));
        path.closeSubpath();
        painter.drawPath(path);
        break;
    }
    case Glyph::Gear: {
        QPainterPath path;
        const QPointF c = g.p(12, 12);
        for (int i = 0; i < 16; ++i) {
            const double angle = i * M_PI / 8.0;
            const double radius = (i % 2 == 0) ? g.s(9.2) : g.s(7.0);
            const QPointF point(c.x() + radius * std::cos(angle), c.y() + radius * std::sin(angle));
            i == 0 ? path.moveTo(point) : path.lineTo(point);
        }
        path.closeSubpath();
        painter.drawPath(path);
        painter.drawEllipse(c, g.s(3), g.s(3));
        break;
    }
    case Glyph::Refresh: {
        const QRectF arc = g.r(4.5, 4.5, 15, 15);
        painter.drawArc(arc, 30 * 16, 290 * 16);
        painter.drawLine(g.p(19.2, 3.5), g.p(19.2, 8.4));
        painter.drawLine(g.p(19.2, 8.4), g.p(14.4, 8.4));
        break;
    }
    case Glyph::Shield: {
        QPainterPath path;
        path.moveTo(g.p(12, 3));
        path.lineTo(g.p(19.5, 6));
        path.cubicTo(g.p(19.5, 13), g.p(16.5, 18.5), g.p(12, 21));
        path.cubicTo(g.p(7.5, 18.5), g.p(4.5, 13), g.p(4.5, 6));
        path.closeSubpath();
        painter.drawPath(path);
        painter.drawPolyline(QPolygonF({g.p(8.5, 12), g.p(11, 14.5), g.p(15.5, 9.5)}));
        break;
    }
    case Glyph::Transfer:
        painter.drawLine(g.p(4, 8), g.p(19, 8));
        painter.drawPolyline(QPolygonF({g.p(15, 4), g.p(19, 8), g.p(15, 12)}));
        painter.drawLine(g.p(20, 16), g.p(5, 16));
        painter.drawPolyline(QPolygonF({g.p(9, 12), g.p(5, 16), g.p(9, 20)}));
        break;
    case Glyph::Display:
        painter.drawRoundedRect(g.r(3, 4, 18, 12), g.s(1.5), g.s(1.5));
        painter.drawLine(g.p(12, 16), g.p(12, 19.5));
        painter.drawLine(g.p(8, 20), g.p(16, 20));
        break;
    case Glyph::Clipboard:
        painter.drawRoundedRect(g.r(5, 5, 14, 16), g.s(2), g.s(2));
        painter.drawRoundedRect(g.r(9, 3, 6, 4), g.s(1), g.s(1));
        painter.drawLine(g.p(8.5, 12), g.p(15.5, 12));
        painter.drawLine(g.p(8.5, 16), g.p(13.5, 16));
        break;
    case Glyph::Pointer: {
        QPainterPath path;
        path.moveTo(g.p(6, 3.5));
        path.lineTo(g.p(18, 13.5));
        path.lineTo(g.p(12.5, 14));
        path.lineTo(g.p(15.5, 20));
        path.lineTo(g.p(13, 21));
        path.lineTo(g.p(10, 15));
        path.lineTo(g.p(6, 18.5));
        path.closeSubpath();
        painter.drawPath(path);
        break;
    }
    case Glyph::Camera:
        painter.drawRoundedRect(g.r(3, 7, 18, 13), g.s(2), g.s(2));
        painter.drawPolyline(QPolygonF({g.p(8, 7), g.p(9.5, 4.5), g.p(14.5, 4.5), g.p(16, 7)}));
        painter.drawEllipse(g.p(12, 13.5), g.s(3.5), g.s(3.5));
        break;
    case Glyph::Microphone:
        painter.drawRoundedRect(g.r(9, 3, 6, 11), g.s(3), g.s(3));
        painter.drawArc(g.r(5.5, 6, 13, 12), 180 * 16, 180 * 16);
        painter.drawLine(g.p(12, 18), g.p(12, 21));
        painter.drawLine(g.p(8.5, 21), g.p(15.5, 21));
        break;
    case Glyph::Info:
        painter.drawEllipse(g.p(12, 12), g.s(9), g.s(9));
        painter.drawLine(g.p(12, 11), g.p(12, 17));
        painter.drawPoint(g.p(12, 7.5));
        break;
    case Glyph::Speaker: {
        QPainterPath path;
        path.moveTo(g.p(3.5, 9.5));
        path.lineTo(g.p(7, 9.5));
        path.lineTo(g.p(11.5, 5.5));
        path.lineTo(g.p(11.5, 18.5));
        path.lineTo(g.p(7, 14.5));
        path.lineTo(g.p(3.5, 14.5));
        path.closeSubpath();
        painter.drawPath(path);
        painter.drawArc(g.r(10, 8, 6, 8), -60 * 16, 120 * 16);
        painter.drawArc(g.r(9, 5, 10, 14), -60 * 16, 120 * 16);
        painter.drawArc(g.r(8, 2, 14, 20), -60 * 16, 120 * 16);
        break;
    }
    case Glyph::Remote:
        painter.drawRoundedRect(g.r(7, 2.5, 10, 19), g.s(3), g.s(3));
        painter.drawEllipse(g.p(12, 8), g.s(2.2), g.s(2.2));
        painter.drawPoint(g.p(10, 14));
        painter.drawPoint(g.p(14, 14));
        painter.drawPoint(g.p(10, 17.5));
        painter.drawPoint(g.p(14, 17.5));
        break;
    case Glyph::Link: {
        QPainterPath path;
        path.moveTo(g.p(10.5, 13.5));
        path.cubicTo(g.p(8.5, 11.5), g.p(8.5, 9), g.p(10.5, 7));
        path.lineTo(g.p(12.5, 5));
        path.cubicTo(g.p(14.5, 3), g.p(17.5, 3), g.p(19.2, 4.8));
        path.cubicTo(g.p(21, 6.5), g.p(21, 9.5), g.p(19, 11.5));
        path.lineTo(g.p(17.5, 13));
        path.moveTo(g.p(13.5, 10.5));
        path.cubicTo(g.p(15.5, 12.5), g.p(15.5, 15), g.p(13.5, 17));
        path.lineTo(g.p(11.5, 19));
        path.cubicTo(g.p(9.5, 21), g.p(6.5, 21), g.p(4.8, 19.2));
        path.cubicTo(g.p(3, 17.5), g.p(3, 14.5), g.p(5, 12.5));
        path.lineTo(g.p(6.5, 11));
        painter.drawPath(path);
        break;
    }
    case Glyph::Screens:
        painter.drawRoundedRect(g.r(2.5, 6, 12, 9), g.s(1.5), g.s(1.5));
        painter.drawRoundedRect(g.r(11, 10, 10.5, 8), g.s(1.5), g.s(1.5));
        painter.drawLine(g.p(6, 18.5), g.p(11, 18.5));
        painter.drawLine(g.p(14, 21), g.p(18.5, 21));
        break;
    case Glyph::Headphones:
        painter.drawArc(g.r(4, 4, 16, 16), 0, 180 * 16);
        painter.drawRoundedRect(g.r(3.5, 12, 4, 7.5), g.s(1.5), g.s(1.5));
        painter.drawRoundedRect(g.r(16.5, 12, 4, 7.5), g.s(1.5), g.s(1.5));
        break;
    case Glyph::Photo:
        painter.drawRoundedRect(g.r(3, 4.5, 18, 15), g.s(2), g.s(2));
        painter.drawEllipse(g.p(8.5, 9.5), g.s(1.6), g.s(1.6));
        painter.drawPolyline(QPolygonF({g.p(4, 17.5), g.p(9.5, 12.5), g.p(13, 16), g.p(16, 13.5), g.p(20.5, 17.5)}));
        break;
    case Glyph::Person:
        painter.drawEllipse(g.p(12, 8.5), g.s(4), g.s(4));
        painter.drawArc(g.r(4.5, 14, 15, 13), 0, 180 * 16);
        break;
    case Glyph::Calendar:
        painter.drawRoundedRect(g.r(3.5, 5, 17, 15.5), g.s(2), g.s(2));
        painter.drawLine(g.p(3.5, 10), g.p(20.5, 10));
        painter.drawLine(g.p(8, 3), g.p(8, 6.5));
        painter.drawLine(g.p(16, 3), g.p(16, 6.5));
        break;
    case Glyph::Phone: {
        QPainterPath path;
        path.moveTo(g.p(5, 4));
        path.lineTo(g.p(8.5, 4));
        path.lineTo(g.p(10, 8.5));
        path.lineTo(g.p(8, 10));
        path.cubicTo(g.p(9, 12.5), g.p(11.5, 15), g.p(14, 16));
        path.lineTo(g.p(15.5, 14));
        path.lineTo(g.p(20, 15.5));
        path.lineTo(g.p(20, 19));
        path.cubicTo(g.p(20, 19.8), g.p(19.4, 20.4), g.p(18.6, 20.4));
        path.cubicTo(g.p(10, 20), g.p(4, 14), g.p(3.6, 5.4));
        path.cubicTo(g.p(3.6, 4.6), g.p(4.2, 4), g.p(5, 4));
        painter.drawPath(path);
        break;
    }
    case Glyph::Bell: {
        QPainterPath path;
        path.moveTo(g.p(5, 17));
        path.cubicTo(g.p(7, 15), g.p(6.5, 12), g.p(6.5, 10));
        path.cubicTo(g.p(6.5, 6.5), g.p(9, 4), g.p(12, 4));
        path.cubicTo(g.p(15, 4), g.p(17.5, 6.5), g.p(17.5, 10));
        path.cubicTo(g.p(17.5, 12), g.p(17, 15), g.p(19, 17));
        path.closeSubpath();
        painter.drawPath(path);
        painter.drawArc(g.r(9.5, 16.5, 5, 4.5), 180 * 16, 180 * 16);
        break;
    }
    case Glyph::Moon: {
        QPainterPath path;
        path.moveTo(g.p(19.5, 14));
        path.cubicTo(g.p(14, 16), g.p(8.5, 11), g.p(10.5, 4.5));
        path.cubicTo(g.p(5.5, 6), g.p(3, 11.5), g.p(5.5, 16));
        path.cubicTo(g.p(8.5, 21), g.p(16.5, 21), g.p(19.5, 14));
        path.closeSubpath();
        painter.drawPath(path);
        break;
    }
    }
    painter.restore();
}

QIcon glyphIcon(Glyph glyph, const QColor& color, int size) {
    QPixmap pixmap(size * 2, size * 2);
    pixmap.fill(Qt::transparent);
    pixmap.setDevicePixelRatio(2.0);
    QPainter painter(&pixmap);
    paintGlyph(painter, glyph, QRectF(0, 0, size, size), color);
    painter.end();
    return QIcon(pixmap);
}

void paintPlatform(QPainter& painter, const QString& platform, const QRectF& rect, const QColor& color) {
    painter.save();
    painter.setRenderHint(QPainter::Antialiasing);
    const Grid g{rect};
    const QString name = platform.toLower();
    if (name == "linux") {
        painter.setPen(Qt::NoPen);
        painter.setBrush(color);
        painter.drawPath(linuxMark(rect));
        painter.restore();
        return;
    }
    if (name == "person") {
        painter.restore();
        paintGlyph(painter, Glyph::Person, rect, color);
        return;
    }
    painter.setPen(line(color, rect));
    painter.setBrush(Qt::NoBrush);
    if (name == "macos") {
        painter.drawRoundedRect(g.r(4.5, 5, 15, 10.5), g.s(1.5), g.s(1.5));
        painter.drawLine(g.p(2, 18.5), g.p(22, 18.5));
    } else if (name == "android") {
        // Another phone than the iPhone: a squarer body with a punch-hole camera at the top and
        // the three navigation keys at the bottom, where the iPhone has its home bar.
        painter.drawRoundedRect(g.r(6.5, 2.5, 11, 19), g.s(1.2), g.s(1.2));
        painter.setPen(Qt::NoPen);
        painter.setBrush(color);
        painter.drawEllipse(g.p(12, 4.9), g.s(0.9), g.s(0.9));
        painter.drawEllipse(g.p(9.6, 18.6), g.s(0.65), g.s(0.65));
        painter.drawEllipse(g.p(12, 18.6), g.s(0.65), g.s(0.65));
        painter.drawEllipse(g.p(14.4, 18.6), g.s(0.65), g.s(0.65));
    } else if (name == "ios") {
        painter.drawRoundedRect(g.r(7, 2.5, 10, 19), g.s(2.5), g.s(2.5));
        painter.drawLine(g.p(10.5, 18.5), g.p(13.5, 18.5));
    } else if (name == "ipados" || name == "android-tablet") {
        painter.drawRoundedRect(g.r(4.5, 2.5, 15, 19), g.s(2.2), g.s(2.2));
        painter.drawLine(g.p(10.5, 18.5), g.p(13.5, 18.5));
    } else if (name == "web") {
        painter.drawEllipse(g.p(12, 12), g.s(8.5), g.s(8.5));
        painter.drawEllipse(g.p(12, 12), g.s(4), g.s(8.5));
        painter.drawLine(g.p(3.5, 12), g.p(20.5, 12));
    } else {
        painter.drawRoundedRect(g.r(3, 4, 18, 12), g.s(1.5), g.s(1.5));
        painter.drawLine(g.p(12, 16), g.p(12, 19.5));
        painter.drawLine(g.p(8, 20), g.p(16, 20));
    }
    painter.restore();
}

QColor platformColor(const QString& platform) {
    const QString name = platform.toLower();
    if (name == "macos") return QColor(0x8E, 0x8E, 0x93);
    if (name == "windows") return QColor(0x00, 0x78, 0xD4);
    if (name == "linux") return QColor(0xE9, 0x54, 0x20);
    if (name == "ios" || name == "ipados") return QColor(0x32, 0xAD, 0xE6);
    if (name == "android" || name == "android-tablet") return QColor(0x3D, 0xDC, 0x84);
    if (name == "web") return QColor(0x30, 0x94, 0x98);
    return QColor(0x8E, 0x8E, 0x93);
}

QColor markColor(const QString& platform, const QColor& text) {
    return platform.toLower() == "macos" ? text : platformColor(platform);
}

QIcon platformIcon(const QString& platform, const QColor& color, int size) {
    QPixmap pixmap(size * 2, size * 2);
    pixmap.fill(Qt::transparent);
    pixmap.setDevicePixelRatio(2.0);
    QPainter painter(&pixmap);
    paintPlatform(painter, platform, QRectF(0, 0, size, size), color);
    painter.end();
    return QIcon(pixmap);
}

}
