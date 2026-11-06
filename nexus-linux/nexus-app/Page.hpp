#pragma once

#include "ui/Icons.hpp"

#include <QObject>
#include <QString>

class QWidget;

namespace nexus {

// One entry of the side menu. The window shows side() under its header and detail() on the right.
class Page : public QObject {
    Q_OBJECT

public:
    using QObject::QObject;
    ~Page() override = default;

    virtual QString title() const = 0;
    virtual Glyph glyph() const = 0;
    // The left column under the header. Null shows nothing there.
    virtual QWidget* side() = 0;
    virtual QWidget* detail() = 0;
    // The window calls this when the page comes on screen.
    virtual void shown() {}
    // The window calls this whenever the session changes.
    virtual void render() {}
};

}
