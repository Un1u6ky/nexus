#pragma once

#include <QString>
#include <QStringList>

namespace nexus::notify {

// A desktop notification through org.freedesktop.Notifications. The answer is its id, 0 when it
// was not shown. `replaces` puts the new text into an earlier notification instead of a second one.
// `actions` are pairs of a key and a button label; a pressed button comes back as the
// ActionInvoked signal of org.freedesktop.Notifications with that key.
quint32 show(const QString& title, const QString& body, quint32 replaces = 0, const QStringList& actions = {});
void close(quint32 id);

}
