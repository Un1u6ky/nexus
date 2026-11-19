#include "DesktopNotify.hpp"

#include <QDBusConnection>
#include <QDBusMessage>
#include <QStringList>
#include <QVariantMap>

namespace nexus::notify {
namespace {

QDBusMessage call(const char* method) {
    return QDBusMessage::createMethodCall("org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", method);
}

}

quint32 show(const QString& title, const QString& body, quint32 replaces, const QStringList& actions) {
    QVariantMap hints;
    hints.insert("desktop-entry", QString("nexus"));
    QDBusMessage message = call("Notify");
    message << QString("Nexus") << replaces << QString("nexus") << title << body << actions << hints << -1;
    const QDBusMessage reply = QDBusConnection::sessionBus().call(message, QDBus::Block, 1500);
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty()) {
        return 0;
    }
    return reply.arguments().first().toUInt();
}

void close(quint32 id) {
    if (id == 0) {
        return;
    }
    QDBusMessage message = call("CloseNotification");
    message << id;
    QDBusConnection::sessionBus().call(message, QDBus::NoBlock);
}

}
