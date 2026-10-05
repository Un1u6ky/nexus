#include <QAction>
#include <QActionGroup>
#include <QApplication>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFormLayout>
#include <QIcon>
#include <QLabel>
#include <QLineEdit>
#include <QMainWindow>
#include <QPainter>
#include <QPixmap>
#include <QStackedWidget>
#include <QStyle>
#include <QTabWidget>
#include <QToolBar>
#include <QVBoxLayout>
#include <QWidget>

namespace {

void drawGear(QPainter& painter)
{
    painter.drawEllipse(QPointF(12, 12), 3.6, 3.6);
    for (int tooth = 0; tooth < 8; ++tooth)
    {
        painter.save();
        painter.translate(12, 12);
        painter.rotate(tooth * 45.0);
        painter.drawLine(QPointF(0, -6.4), QPointF(0, -9.4));
        painter.restore();
    }
}

void drawRefresh(QPainter& painter)
{
    painter.drawArc(QRectF(5, 5, 14, 14), 40 * 16, 280 * 16);
    painter.drawLine(QPointF(16.5, 4.5), QPointF(19, 8));
    painter.drawLine(QPointF(19, 8), QPointF(14.5, 8.5));
}

void drawTransfer(QPainter& painter)
{
    painter.drawLine(QPointF(4, 8), QPointF(18, 8));
    painter.drawLine(QPointF(14, 5), QPointF(18, 8));
    painter.drawLine(QPointF(14, 11), QPointF(18, 8));
    painter.drawLine(QPointF(20, 16), QPointF(6, 16));
    painter.drawLine(QPointF(10, 13), QPointF(6, 16));
    painter.drawLine(QPointF(10, 19), QPointF(6, 16));
}

void drawDisplay(QPainter& painter)
{
    painter.drawRoundedRect(QRectF(3.5, 4, 17, 12), 1.5, 1.5);
    painter.drawLine(QPointF(12, 16), QPointF(12, 19));
    painter.drawLine(QPointF(8, 19), QPointF(16, 19));
}

void drawNearby(QPainter& painter)
{
    painter.drawEllipse(QPointF(12, 12), 1.6, 1.6);
    painter.drawArc(QRectF(7, 7, 10, 10), 40 * 16, 100 * 16);
    painter.drawArc(QRectF(7, 7, 10, 10), 220 * 16, 100 * 16);
    painter.drawArc(QRectF(4, 4, 16, 16), 35 * 16, 110 * 16);
    painter.drawArc(QRectF(4, 4, 16, 16), 215 * 16, 110 * 16);
}

void drawShield(QPainter& painter)
{
    QPolygonF shield;
    shield << QPointF(12, 3) << QPointF(19, 6.5) << QPointF(19, 12) << QPointF(12, 21) << QPointF(5, 12) << QPointF(5, 6.5);
    painter.drawPolygon(shield);
    painter.drawLine(QPointF(9, 12), QPointF(11.2, 14.2));
    painter.drawLine(QPointF(11.2, 14.2), QPointF(15.5, 9));
}

void drawList(QPainter& painter)
{
    painter.drawRoundedRect(QRectF(4, 3, 16, 18), 1.2, 1.2);
    painter.drawLine(QPointF(7, 8), QPointF(17, 8));
    painter.drawLine(QPointF(7, 12), QPointF(17, 12));
    painter.drawLine(QPointF(7, 16), QPointF(14, 16));
}

QIcon icon(const char* themeName, void (*draw)(QPainter&))
{
    const QIcon themed = QIcon::fromTheme(QString::fromUtf8(themeName));
    if (!themed.isNull())
    {
        return themed;
    }

    QPixmap pixmap(24, 24);
    pixmap.fill(Qt::transparent);
    QPainter painter(&pixmap);
    painter.setRenderHint(QPainter::Antialiasing);
    QPen pen(QApplication::palette().color(QPalette::WindowText));
    pen.setWidthF(1.6);
    pen.setCapStyle(Qt::RoundCap);
    pen.setJoinStyle(Qt::RoundJoin);
    painter.setPen(pen);
    painter.setBrush(Qt::NoBrush);
    draw(painter);
    return QIcon(pixmap);
}

QWidget* placeholder(const QString& title, const QString& detail)
{
    auto* page = new QWidget;
    auto* heading = new QLabel(title);
    heading->setAlignment(Qt::AlignCenter);
    auto font = heading->font();
    font.setPointSize(font.pointSize() + 6);
    font.setBold(true);
    heading->setFont(font);

    auto* body = new QLabel(detail);
    body->setAlignment(Qt::AlignCenter);
    body->setWordWrap(true);
    body->setMaximumWidth(420);

    auto* layout = new QVBoxLayout(page);
    layout->addStretch();
    layout->addWidget(heading, 0, Qt::AlignHCenter);
    layout->addSpacing(8);
    layout->addWidget(body, 0, Qt::AlignHCenter);
    layout->addStretch();
    return page;
}

void showSettings(QWidget* parent)
{
    QDialog dialog(parent);
    dialog.setWindowTitle("Settings");
    dialog.setWindowIcon(icon("preferences-system", drawGear));
    dialog.resize(420, 220);

    auto* name = new QLineEdit("Linux");
    auto* relay = new QLineEdit;
    relay->setPlaceholderText("192.168.1.2:7878");

    auto* note = new QLabel("These fields are placeholders. Nexus on Linux does not connect yet.");
    note->setWordWrap(true);

    auto* form = new QFormLayout;
    form->addRow("Name", name);
    form->addRow("Relay", relay);
    form->addRow(note);

    auto* buttons = new QDialogButtonBox(QDialogButtonBox::Close);
    QObject::connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);

    auto* layout = new QVBoxLayout(&dialog);
    layout->addLayout(form);
    layout->addWidget(buttons);
    dialog.exec();
}

QWidget* fileTransferPage()
{
    auto* page = new QWidget;
    auto* stack = new QStackedWidget;
    stack->addWidget(placeholder("Nearby", "Computers on this network will show up here. Sending files is not connected yet."));
    stack->addWidget(placeholder("Trusted", "Trusted devices will show up here."));
    stack->addWidget(placeholder("Log", "Connection messages will show up here."));

    auto* bar = new QToolBar;
    bar->setMovable(false);
    bar->setFloatable(false);
    bar->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
    bar->setIconSize(QSize(18, 18));

    auto* group = new QActionGroup(page);
    group->setExclusive(true);
    const QIcon marks[] = {
        icon("network-wireless", drawNearby),
        icon("security-high", drawShield),
        icon("text-x-generic", drawList),
    };
    const char* titles[] = {"Nearby", "Trusted", "Log"};
    for (int index = 0; index < 3; ++index)
    {
        auto* action = bar->addAction(marks[index], titles[index]);
        action->setCheckable(true);
        group->addAction(action);
        QObject::connect(action, &QAction::triggered, stack, [stack, index] { stack->setCurrentIndex(index); });
    }
    group->actions().first()->setChecked(true);

    auto* layout = new QVBoxLayout(page);
    layout->setContentsMargins(0, 0, 0, 0);
    layout->setSpacing(0);
    layout->addWidget(bar);
    layout->addWidget(stack, 1);
    return page;
}

}

int main(int argc, char* argv[])
{
    QApplication app(argc, argv);
    QApplication::setApplicationName("Nexus");

    QMainWindow window;
    window.setWindowTitle("Nexus");
    window.resize(960, 640);

    auto* tabs = new QTabWidget;
    tabs->setDocumentMode(true);
    tabs->setIconSize(QSize(18, 18));
    tabs->addTab(fileTransferPage(), icon("document-send", drawTransfer), "File transfer");
    tabs->addTab(
        placeholder("Remote desktop", "A shared screen will show up here. Remote desktop is not connected yet."),
        icon("video-display", drawDisplay),
        "Remote desktop");
    window.setCentralWidget(tabs);

    auto* toolbar = window.addToolBar("Main");
    toolbar->setMovable(false);
    toolbar->setFloatable(false);
    toolbar->setIconSize(QSize(18, 18));
    auto* title = new QLabel("Nexus");
    auto titleFont = title->font();
    titleFont.setBold(true);
    titleFont.setPointSize(titleFont.pointSize() + 2);
    title->setFont(titleFont);
    title->setContentsMargins(12, 0, 12, 0);
    toolbar->addWidget(title);
    auto* spacer = new QWidget;
    spacer->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
    toolbar->addWidget(spacer);

    auto* refresh = toolbar->addAction(icon("view-refresh", drawRefresh), "Refresh");
    refresh->setToolTip("Refresh");
    auto* settings = toolbar->addAction(icon("preferences-system", drawGear), "Settings");
    settings->setToolTip("Settings");
    QObject::connect(settings, &QAction::triggered, &window, [&window] { showSettings(&window); });

    window.show();
    return app.exec();
}
