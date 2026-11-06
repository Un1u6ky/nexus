#include "MainWindow.hpp"
#include "Session.hpp"

#include <QApplication>
#include <QColor>
#include <QPalette>
#include <QProcess>
#include <QTimer>

namespace {

// Qt 6.4 does not report the GNOME color scheme, so ask GNOME directly.
bool prefersDark() {
    QProcess gsettings;
    gsettings.start("gsettings", {"get", "org.gnome.desktop.interface", "color-scheme"});
    if (!gsettings.waitForFinished(1500)) {
        return false;
    }
    return gsettings.readAllStandardOutput().contains("dark");
}

void applyPalette(QApplication& app, bool dark) {
    QPalette palette;
    if (dark) {
        const QColor window(32, 32, 32);
        const QColor base(40, 40, 40);
        const QColor text(232, 232, 232);
        palette.setColor(QPalette::Window, window);
        palette.setColor(QPalette::WindowText, text);
        palette.setColor(QPalette::Base, base);
        palette.setColor(QPalette::AlternateBase, window);
        palette.setColor(QPalette::Text, text);
        palette.setColor(QPalette::Button, QColor(52, 52, 52));
        palette.setColor(QPalette::ButtonText, text);
        palette.setColor(QPalette::Mid, QColor(70, 70, 70));
        palette.setColor(QPalette::Highlight, QColor(76, 160, 255));
        palette.setColor(QPalette::HighlightedText, QColor(10, 10, 10));
        palette.setColor(QPalette::PlaceholderText, QColor(160, 160, 160));
        palette.setColor(QPalette::ToolTipBase, base);
        palette.setColor(QPalette::ToolTipText, text);
    } else {
        palette = app.palette();
        palette.setColor(QPalette::Window, QColor(243, 243, 243));
        palette.setColor(QPalette::Base, QColor(255, 255, 255));
        palette.setColor(QPalette::Button, QColor(251, 251, 251));
        palette.setColor(QPalette::Mid, QColor(222, 222, 222));
        palette.setColor(QPalette::Highlight, QColor(0, 103, 192));
        palette.setColor(QPalette::HighlightedText, Qt::white);
    }
    app.setPalette(palette);

    const QColor accent = palette.color(QPalette::Highlight);
    const QColor card = dark ? QColor(44, 44, 44) : QColor(251, 251, 251);
    const QColor stroke = dark ? QColor(60, 60, 60) : QColor(229, 229, 229);
    const QColor drawer = dark ? QColor(38, 38, 38) : QColor(249, 249, 249);
    const QString selected = QString("rgba(%1,%2,%3,36)").arg(accent.red()).arg(accent.green()).arg(accent.blue());
    app.setStyleSheet(QString(
        "QFrame#card { background: %1; border: 1px solid %2; border-radius: 8px; }"
        "QFrame#infoBar { background: %6; border: 1px solid %2; border-radius: 6px; }"
        "QWidget#drawer { background: %3; }"
        "QPushButton#drawerItem { text-align: left; padding: 14px 20px; border: none; border-radius: 0; background: transparent; }"
        "QPushButton#drawerItem:hover { background: rgba(127,127,127,30); }"
        "QPushButton#drawerItem:checked { color: %4; background: %5; }"
        "QPushButton#accent { background: %4; color: %7; border: 1px solid %4; border-radius: 4px; padding: 5px 14px; }"
        "QPushButton#accent:disabled { background: %2; color: rgba(127,127,127,200); border-color: %2; }"
        "QPushButton { padding: 5px 12px; }")
        .arg(card.name(), stroke.name(), drawer.name(), accent.name(), selected, card.name(), palette.color(QPalette::HighlightedText).name()));
}

}

int main(int argc, char* argv[]) {
    // GNOME on Wayland hides the clipboard from apps in the background. Through XWayland
    // Nexus still sees copies made elsewhere, as Mac and Windows do.
    if (qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM") && !qEnvironmentVariableIsEmpty("DISPLAY")) {
        qputenv("QT_QPA_PLATFORM", "xcb");
    }
    QApplication app(argc, argv);
    QApplication::setApplicationName("Nexus");
    QApplication::setDesktopFileName("nexus");
    QApplication::setStyle("Fusion");
    applyPalette(app, prefersDark());

    nexus::Session session;
    nexus::MainWindow window(&session);
    window.show();
    session.start();

    // A picture of the window for checks over ssh: NEXUS_SNAPSHOT=/path/to.png.
    const QString snapshot = qEnvironmentVariable("NEXUS_SNAPSHOT");
    if (!snapshot.isEmpty()) {
        if (qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_PAGE")) {
            QTimer::singleShot(1500, &window, [&window] { window.showPage(qEnvironmentVariableIntValue("NEXUS_SNAPSHOT_PAGE")); });
        }
        if (qEnvironmentVariableIsSet("NEXUS_SNAPSHOT_MENU")) {
            QTimer::singleShot(2000, &window, [&window] { window.openMenu(); });
        }
        QTimer::singleShot(qEnvironmentVariableIntValue("NEXUS_SNAPSHOT_MS") > 0 ? qEnvironmentVariableIntValue("NEXUS_SNAPSHOT_MS") : 3000, &window, [&window, snapshot] {
            window.grab().save(snapshot);
        });
    }
    return app.exec();
}
