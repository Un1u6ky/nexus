#pragma once

#include <QColor>
#include <QIcon>
#include <QRectF>
#include <QString>

class QPainter;

namespace nexus {

enum class Glyph {
    Menu,
    Gear,
    Refresh,
    Shield,
    Transfer,
    Display,
    Clipboard,
    Pointer,
    Camera,
    Microphone,
    Info,
    Speaker,
    Remote,
    Link,
    Screens,
    Headphones,
    Photo,
    Person,
    Calendar,
    Phone,
    Bell,
    Moon,
    Sidebar,
    Lock,
    Plug,
    Wrench,
    Chevron,
};

// Line icons drawn with QPainter, so they follow the palette and need no theme.
void paintGlyph(QPainter& painter, Glyph glyph, const QRectF& rect, const QColor& color);
QIcon glyphIcon(Glyph glyph, const QColor& color, int size = 20);

// The device mark for a platform name from the core: macos, windows, linux, ios, android.
void paintPlatform(QPainter& painter, const QString& platform, const QRectF& rect, const QColor& color);
QIcon platformIcon(const QString& platform, const QColor& color, int size = 28);
// The platform's own colour, as on the Mac and Windows tiles: Mac grey, Windows blue, Linux orange,
// iPhone light blue, Android green.
QColor platformColor(const QString& platform);
// The colour of a platform mark drawn on the window's own background: the platform's colour, and the text
// colour for a Mac, whose grey is lost on a dark sidebar.
QColor markColor(const QString& platform, const QColor& text);

}
