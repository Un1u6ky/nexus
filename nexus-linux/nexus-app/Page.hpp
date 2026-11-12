#pragma once

#include "ui/Icons.hpp"

#include <QObject>
#include <QString>

class QWidget;

namespace nexus {

// One entry of the side menu. The window shows side() in the list column and detail() on the right.
class Page : public QObject {
    Q_OBJECT

public:
    using QObject::QObject;
    ~Page() override = default;

    // The English name; the menu shows it through L::t.
    virtual QString title() const = 0;
    // The menu group it sits under: Devices, Share, or Phone.
    virtual QString group() const { return "Share"; }
    virtual Glyph glyph() const = 0;
    // The list column between the menu and the page. Null hides that column.
    virtual QWidget* side() = 0;
    virtual QWidget* detail() = 0;
    // The window calls this when the page comes on screen.
    virtual void shown() {}
    // The window calls this whenever the session changes.
    virtual void render() {}
};

}
