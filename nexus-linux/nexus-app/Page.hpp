#pragma once

#include "ui/Icons.hpp"

#include <QObject>
#include <QString>

class QWidget;

namespace nexus {

// Which of the person's devices a section's one device menu lists for a page.
enum class Pick {
    // The page has no device menu: Clipboard, Notifications, and the pages under Devices.
    None,
    // Every confirmed device: Files and Handoff.
    Any,
    // Mac, Windows, and Linux computers: the Screen section.
    Computers,
    // iPhone and Android phones: the Phone section.
    Phones,
    // Phones and computers that announced camera, microphone, or media streaming.
    Media,
};

// One tab of a section. The window shows the section's title, its device menu, and its tabs above detail().
class Page : public QObject {
    Q_OBJECT

public:
    using QObject::QObject;
    ~Page() override = default;

    // The English name of the tab; the bar shows it through L::t.
    virtual QString title() const = 0;
    // The key of the section it sits in: devices, share, screen, phone, or media.
    virtual QString section() const { return "share"; }
    // The key of its tab, stored between runs. Phone data pages share the tab "data" and differ by dataTab().
    virtual QString tab() const = 0;
    // Photos, contacts, or calendar for the second row of tabs under Phone › Phone data; empty elsewhere.
    virtual QString dataTab() const { return {}; }
    // A visibility key for an individual feature within a tab.
    virtual QString featureKey() const { return dataTab().isEmpty() ? tab() : dataTab(); }
    virtual Glyph glyph() const = 0;
    virtual Pick pick() const { return Pick::None; }
    // The device the section's menu chose, or empty when there is none. Called before render().
    virtual void select(const QString& id) { (void)id; }
    virtual QWidget* detail() = 0;
    // The window calls this when the page comes on screen.
    virtual void shown() {}
    // The window calls this whenever the session changes.
    virtual void render() {}
};

}
