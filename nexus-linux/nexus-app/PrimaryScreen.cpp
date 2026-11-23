#include "PrimaryScreen.hpp"

#include "XBridge.hpp"

#include <QGuiApplication>
#include <QScreen>

namespace nexus {

QScreen* primaryScreen() {
    if (XBridge* bridge = XBridge::instance()) {
        const QString name = bridge->primaryOutput();
        for (QScreen* screen : QGuiApplication::screens()) {
            if (!name.isEmpty() && screen->name() == name) {
                return screen;
            }
        }
    }
    return QGuiApplication::primaryScreen();
}

}
