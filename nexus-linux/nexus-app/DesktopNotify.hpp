#pragma once

#include <QString>

namespace nexus::notify {

// A desktop notification through org.freedesktop.Notifications. The answer is its id, 0 when it
// was not shown. `replaces` puts the new text into an earlier notification instead of a second one.
quint32 show(const QString& title, const QString& body, quint32 replaces = 0);
void close(quint32 id);

}
