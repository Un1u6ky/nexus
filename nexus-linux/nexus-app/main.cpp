#include "MainWindow.hpp"
#include "Session.hpp"

#include <QApplication>
#include <QColor>
#include <QPalette>
#include <QStyleHints>

#include <QtGlobal>

namespace {

void applyPalette(QApplication& app) {
#if QT_VERSION >= QT_VERSION_CHECK(6, 5, 0)
    if (app.styleHints()->colorScheme() != Qt::ColorScheme::Dark) {
        return;
    }
    QPalette palette;
    const QColor window(32, 32, 32);
    const QColor base(24, 24, 24);
    const QColor text(230, 230, 230);
    const QColor button(48, 48, 48);
    const QColor highlight(36, 114, 200);
    palette.setColor(QPalette::Window, window);
    palette.setColor(QPalette::WindowText, text);
    palette.setColor(QPalette::Base, base);
    palette.setColor(QPalette::AlternateBase, window);
    palette.setColor(QPalette::Text, text);
    palette.setColor(QPalette::Button, button);
    palette.setColor(QPalette::ButtonText, text);
    palette.setColor(QPalette::Highlight, highlight);
    palette.setColor(QPalette::HighlightedText, Qt::white);
    palette.setColor(QPalette::PlaceholderText, QColor(160, 160, 160));
    app.setPalette(palette);
#endif
}

}

int main(int argc, char* argv[]) {
    QApplication app(argc, argv);
    QApplication::setApplicationName("Nexus");
    QApplication::setStyle("Fusion");
    applyPalette(app);

    nexus::Session session;
    nexus::MainWindow window(&session);
    window.show();
    session.start();
    return app.exec();
}
