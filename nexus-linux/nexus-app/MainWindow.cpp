#include "MainWindow.hpp"

#include "Drawer.hpp"
#include "Page.hpp"
#include "Session.hpp"
#include "ui/Ui.hpp"

#include "ByteFormat.hpp"
#include "AudioPage.hpp"
#include "CameraPage.hpp"
#include "ClipboardPage.hpp"
#include "DesktopPage.hpp"
#include "Mdns.hpp"
#include "PhoneMedia.hpp"
#include "PointerPage.hpp"
#include "ConfirmDevicesPage.hpp"
#include "DevicePage.hpp"
#include "DeviceApproval.hpp"
#include "FilePage.hpp"
#include "FindPage.hpp"

#include <QCheckBox>
#include <QCoreApplication>
#include <QDialog>
#include <QDir>
#include <QFile>
#include <QFileDialog>
#include <QFileInfo>
#include <QHBoxLayout>
#include <QLabel>
#include <QMessageBox>
#include <QPushButton>
#include <QScrollArea>
#include <QSplitter>
#include <QStackedWidget>
#include <QStandardPaths>
#include <QTextStream>
#include <QToolButton>
#include <QVBoxLayout>

#include <memory>

namespace nexus {
namespace {

QString autostartFile() {
    return QStandardPaths::writableLocation(QStandardPaths::ConfigLocation) + "/autostart/nexus.desktop";
}

bool autostartOn() {
    return QFile::exists(autostartFile());
}

void setAutostart(bool on) {
    const QString path = autostartFile();
    if (!on) {
        QFile::remove(path);
        return;
    }
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate | QIODevice::Text)) {
        return;
    }
    QTextStream out(&file);
    out << "[Desktop Entry]\nType=Application\nName=Nexus\nExec=\"" << QCoreApplication::applicationFilePath() << "\"\nX-GNOME-Autostart-enabled=true\n";
}

}

MainWindow::MainWindow(Session* session, QWidget* parent) : QMainWindow(parent), session_(session) {
    setWindowTitle("Nexus");
    setWindowIcon(QIcon(":/nexus/logo.png"));
    resize(1180, 760);

    auto* root = new QWidget(this);
    setCentralWidget(root);
    auto* rootLayout = new QHBoxLayout(root);
    rootLayout->setContentsMargins(0, 0, 0, 0);
    auto* splitter = new QSplitter(root);
    splitter->setHandleWidth(8);
    splitter->setChildrenCollapsible(false);
    rootLayout->addWidget(splitter);

    // Left column: menu, logo, title and the page's own list.
    auto* left = new QWidget(splitter);
    left->setMinimumWidth(260);
    auto* leftColumn = new QVBoxLayout(left);
    leftColumn->setContentsMargins(16, 16, 12, 16);
    leftColumn->setSpacing(12);
    auto* header = new QHBoxLayout;
    header->setSpacing(12);
    auto* menu = iconButton(Glyph::Menu, "Menu", left);
    menu->setAutoRaise(false);
    header->addWidget(menu, 0, Qt::AlignVCenter);
    auto* logo = new QLabel(left);
    logo->setPixmap(QIcon(":/nexus/logo.png").pixmap(44, 44));
    logo->setFixedSize(44, 44);
    header->addWidget(logo);
    auto* titles = new QVBoxLayout;
    titles->setSpacing(0);
    titles->addWidget(pageTitle("Nexus", left));
    caption_ = noteLabel("Confirm devices", left);
    titles->addWidget(caption_);
    header->addLayout(titles, 1);
    leftColumn->addLayout(header);

    findBar_ = new QFrame(left);
    findBar_->setObjectName("infoBar");
    auto* findRow = new QHBoxLayout(findBar_);
    findRow->setContentsMargins(12, 8, 8, 8);
    findRow->addWidget(new QLabel("This PC is playing a sound.", findBar_), 1);
    auto* stopFind = new QPushButton("Stop", findBar_);
    findRow->addWidget(stopFind);
    findBar_->hide();
    leftColumn->addWidget(findBar_);
    connect(stopFind, &QPushButton::clicked, this, &MainWindow::stopFindRequested);

    sides_ = new QStackedWidget(left);
    emptySide_ = new QWidget(sides_);
    sides_->addWidget(emptySide_);
    leftColumn->addWidget(sides_, 1);

    // Right column: the gear at the top and the page itself.
    auto* right = new QWidget(splitter);
    auto* rightColumn = new QVBoxLayout(right);
    rightColumn->setContentsMargins(28, 12, 28, 28);
    rightColumn->setSpacing(0);
    auto* top = new QHBoxLayout;
    top->addStretch();
    gear_ = new QPushButton(right);
    gear_->setIcon(glyphIcon(Glyph::Gear, palette().color(QPalette::ButtonText)));
    gear_->setIconSize(QSize(20, 20));
    gear_->setToolTip("Settings");
    gear_->setAccessibleName("Settings");
    gear_->setCheckable(true);
    gear_->setFlat(true);
    top->addWidget(gear_);
    rightColumn->addLayout(top);
    details_ = new QStackedWidget(right);
    rightColumn->addWidget(details_, 1);

    splitter->addWidget(left);
    splitter->addWidget(right);
    splitter->setStretchFactor(1, 1);
    splitter->setSizes({360, 820});

    settings_ = buildSettings();
    details_->addWidget(settings_);
    settingsSide_ = noteLabel("Computers on this network, and computers that share an address over Bluetooth, connect by themselves.", sides_);
    settingsSide_->setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Maximum);
    auto* settingsSideHost = new QWidget(sides_);
    auto* settingsSideColumn = new QVBoxLayout(settingsSideHost);
    settingsSideColumn->setContentsMargins(0, 0, 0, 0);
    settingsSideColumn->addWidget(settingsSide_);
    settingsSideColumn->addStretch();
    settingsSide_ = settingsSideHost;
    sides_->addWidget(settingsSide_);

    // The menu order follows Windows.
    addPage(new ConfirmDevicesPage(session_, this));
    addPage(new FilePage(session_, this));
    auto* mdns = new Mdns(this);
    addPage(new DesktopPage(session_, mdns, this));
    addPage(new ClipboardPage(session_, this));
    addPage(new PointerPage(session_, mdns, this));
    auto* media = new PhoneMedia(session_, this);
    addPage(new CameraPage(session_, media, this));
    addPage(new AudioPage(session_, media, this));
    addPage(new DevicePage(session_, this));
    auto* find = new FindPage(session_, this);
    addPage(find);
    connect(find, &FindPage::playingChanged, this, &MainWindow::setFindPlaying);
    connect(this, &MainWindow::stopFindRequested, find, &FindPage::stopHere);

    drawer_ = new Drawer(root);
    for (auto* page : pages_) {
        drawer_->addItem(page->title(), page->glyph());
    }
    connect(menu, &QToolButton::clicked, this, &MainWindow::openMenu);
    connect(drawer_, &Drawer::chosen, this, &MainWindow::showPage);
    connect(gear_, &QPushButton::clicked, this, [this](bool on) {
        if (on) {
            showSettings();
        } else {
            showPage(current_);
        }
    });

    connect(session_, &Session::changed, this, &MainWindow::render);
    connect(session_, &Session::pairingRequested, this, &MainWindow::askPairing);
    connect(session_, &Session::transferRequested, this, [this](const QString& id, const QString& name, const QString&, quint64 bytes) {
        const auto answer = QMessageBox::question(
            this,
            "Incoming file",
            name + "\n" + QString::fromStdString(formatBytes(bytes)) + "\n\nSave to " + session_->saveDir(),
            QMessageBox::Yes | QMessageBox::No,
            QMessageBox::No);
        session_->answerTransfer(id, answer == QMessageBox::Yes);
    });
    showPage(0);
}

void MainWindow::addPage(Page* page) {
    pages_.push_back(page);
    QWidget* side = page->side();
    if (side != nullptr) {
        auto* host = new QWidget(sides_);
        auto* column = new QVBoxLayout(host);
        column->setContentsMargins(0, 0, 0, 0);
        column->addWidget(side, side->sizePolicy().verticalPolicy() == QSizePolicy::Maximum ? 0 : 1);
        if (side->sizePolicy().verticalPolicy() == QSizePolicy::Maximum) {
            column->addStretch();
        }
        sides_->addWidget(host);
        page->setProperty("sideIndex", sides_->indexOf(host));
    }
    details_->addWidget(page->detail());
}

void MainWindow::openMenu() {
    drawer_->open(settingsOpen_ ? -1 : current_);
}

void MainWindow::setFindPlaying(bool playing) {
    findBar_->setVisible(playing);
}

void MainWindow::showPage(int index) {
    if (index < 0 || index >= static_cast<int>(pages_.size())) {
        return;
    }
    current_ = index;
    settingsOpen_ = false;
    gear_->setChecked(false);
    Page* page = pages_[static_cast<size_t>(index)];
    caption_->setText(page->title());
    const QVariant side = page->property("sideIndex");
    sides_->setCurrentIndex(side.isValid() ? side.toInt() : sides_->indexOf(emptySide_));
    details_->setCurrentWidget(page->detail());
    page->shown();
}

void MainWindow::showSettings() {
    settingsOpen_ = true;
    gear_->setChecked(true);
    caption_->setText("Settings");
    sides_->setCurrentWidget(settingsSide_);
    details_->setCurrentWidget(settings_);
    saveFolder_->setText(session_->saveDir());
}

QWidget* MainWindow::buildSettings() {
    auto* scroll = new QScrollArea(this);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    auto* host = new QWidget(scroll);
    host->setMaximumWidth(560);
    auto* column = new QVBoxLayout(host);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    column->addWidget(pageTitle("Settings", host));
    auto* autostart = new QCheckBox("Start with Linux", host);
    autostart->setChecked(autostartOn());
    connect(autostart, &QCheckBox::toggled, this, [](bool on) { setAutostart(on); });
    column->addWidget(autostart);
    column->addWidget(noteLabel("Nexus opens when you sign in.", host));
    column->addWidget(noteLabel("Devices are found on Wi-Fi, Ethernet, and mesh networks such as Tailscale.", host));
    column->addWidget(sectionTitle("Save folder", host));
    saveFolder_ = new QLabel(host);
    saveFolder_->setWordWrap(true);
    saveFolder_->setTextInteractionFlags(Qt::TextSelectableByMouse);
    column->addWidget(saveFolder_);
    auto* choose = new QPushButton("Choose folder", host);
    connect(choose, &QPushButton::clicked, this, [this] {
        const auto path = QFileDialog::getExistingDirectory(this, "Save folder", session_->saveDir());
        if (!path.isEmpty() && session_->setSaveDir(path)) {
            saveFolder_->setText(session_->saveDir());
        }
    });
    column->addWidget(choose, 0, Qt::AlignLeft);
    column->addWidget(noteLabel("Incoming files are saved here.", host));
    column->addStretch();
    auto* holder = new QWidget(scroll);
    auto* align = new QHBoxLayout(holder);
    align->setContentsMargins(0, 0, 0, 0);
    align->addWidget(host);
    align->addStretch();
    scroll->setWidget(holder);
    return scroll;
}

void MainWindow::askPairing(const QString& id, const QString& name, const QString& platform, const QString& fingerprint) {
    auto* dialog = new QDialog(this);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle(name + " wants to connect");
    auto* column = new QVBoxLayout(dialog);
    column->setContentsMargins(24, 24, 24, 24);
    column->setSpacing(12);
    column->addWidget(sectionTitle(name + " wants to connect", dialog));
    column->addWidget(new QLabel("Allow this " + platform + " device?\nKey fingerprint " + fingerprint + "\n\nAllow asks for your password.", dialog));
    auto* message = errorLabel(dialog);
    column->addWidget(message);
    auto* buttons = new QHBoxLayout;
    buttons->addStretch();
    auto* reject = new QPushButton("Reject", dialog);
    auto* allow = accentButton("Allow", dialog);
    reject->setDefault(true);
    buttons->addWidget(reject);
    buttons->addWidget(allow);
    column->addLayout(buttons);
    auto* approval = new DeviceApproval(dialog);
    auto answered = std::make_shared<bool>(false);
    connect(reject, &QPushButton::clicked, dialog, [this, dialog, id, answered] {
        *answered = true;
        session_->answerPairing(id, false);
        dialog->close();
    });
    connect(dialog, &QDialog::rejected, this, [this, id, answered] {
        if (!*answered) {
            *answered = true;
            session_->answerPairing(id, false);
        }
    });
    connect(allow, &QPushButton::clicked, dialog, [this, dialog, approval, allow, message, id, name, answered] {
        allow->setEnabled(false);
        approval->confirm("Allow " + name + " to pair with this PC.", [this, dialog, allow, message, id, answered](ApprovalOutcome outcome) {
            allow->setEnabled(true);
            if (outcome == ApprovalOutcome::Verified || outcome == ApprovalOutcome::NotConfigured) {
                *answered = true;
                session_->answerPairing(id, true);
                dialog->close();
                return;
            }
            const QString text = QString::fromStdString(approvalMessage(outcome));
            message->setText(text);
            message->setVisible(!text.isEmpty());
        });
    });
    dialog->open();
}

void MainWindow::render() {
    for (auto* page : pages_) {
        page->render();
    }
}

}
