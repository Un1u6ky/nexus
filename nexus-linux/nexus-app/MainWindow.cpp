#include "MainWindow.hpp"

#include "FilePage.hpp"
#include "Session.hpp"

#include "../features/clipboard-sync/Page.hpp"
#include "../features/device-context/Page.hpp"
#include "../features/find-device/Page.hpp"
#include "../features/remote-audio/Page.hpp"
#include "../features/remote-camera/Page.hpp"
#include "../features/remote-desktop/Page.hpp"
#include "../features/shared-pointer/Page.hpp"

#include <QAction>
#include <QDialog>
#include <QDialogButtonBox>
#include <QFileDialog>
#include <QFormLayout>
#include <QHBoxLayout>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMessageBox>
#include <QPushButton>
#include <QSplitter>
#include <QStackedWidget>
#include <QStatusBar>
#include <QToolBar>
#include <QVBoxLayout>

namespace nexus {

MainWindow::MainWindow(Session* session, QWidget* parent) : QMainWindow(parent), session_(session) {
    setWindowTitle("Nexus");
    resize(960, 640);

    auto* toolbar = addToolBar("Main");
    toolbar->setMovable(false);
    toolbar->setFloatable(false);
    auto* title = new QLabel("Nexus", this);
    auto font = title->font();
    font.setBold(true);
    font.setPointSize(font.pointSize() + 2);
    title->setFont(font);
    title->setContentsMargins(12, 0, 12, 0);
    toolbar->addWidget(title);
    auto* spacer = new QWidget(this);
    spacer->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
    toolbar->addWidget(spacer);
    auto* refresh = toolbar->addAction("Refresh");
    auto* settings = toolbar->addAction("Settings");
    connect(refresh, &QAction::triggered, session_, &Session::refresh);
    connect(settings, &QAction::triggered, this, &MainWindow::showSettings);

    files_ = new FilePage(this);
    auto* pages = new QStackedWidget(this);
    pages->addWidget(files_);
    pages->addWidget(makeRemoteDesktopPage(this));
    pages->addWidget(makeClipboardPage(this));
    pages->addWidget(makePointerPage(this));
    pages->addWidget(makeCameraPage(this));
    pages->addWidget(makeAudioPage(this));
    pages->addWidget(makeDevicePage(this));
    pages->addWidget(makeFindPage(this));

    auto* menu = new QListWidget(this);
    const char* names[] = {"File transfer", "Remote desktop", "Clipboard sync", "Shared pointer", "Remote camera", "Remote audio", "Device", "Find device"};
    for (const char* name : names) {
        menu->addItem(name);
    }
    menu->setCurrentRow(0);
    menu->setFixedWidth(220);
    connect(menu, &QListWidget::currentRowChanged, pages, &QStackedWidget::setCurrentIndex);

    auto* splitter = new QSplitter(this);
    splitter->addWidget(menu);
    splitter->addWidget(pages);
    splitter->setStretchFactor(1, 1);
    setCentralWidget(splitter);

    connect(files_, &FilePage::deviceSelected, session_, &Session::select);
    connect(files_, &FilePage::sendFilesRequested, this, [this] {
        const auto paths = QFileDialog::getOpenFileNames(this, "Send files");
        if (!paths.isEmpty()) {
            session_->sendFiles(paths);
        }
    });
    connect(files_, &FilePage::sendFolderRequested, this, [this] {
        const auto path = QFileDialog::getExistingDirectory(this, "Send folder");
        if (!path.isEmpty()) {
            session_->sendFolder(path);
        }
    });
    connect(files_, &FilePage::cancelRequested, session_, &Session::cancel);
    connect(session_, &Session::changed, this, &MainWindow::render);
    connect(session_, &Session::pairingRequested, this, [this](const QString& id, const QString& name, const QString& platform, const QString& fingerprint) {
        const auto answer = QMessageBox::question(
            this,
            "Allow this device?",
            name + "\n" + platform + "\n" + fingerprint,
            QMessageBox::Yes | QMessageBox::No,
            QMessageBox::No);
        session_->answerPairing(id, answer == QMessageBox::Yes);
    });
    connect(session_, &Session::transferRequested, this, [this](const QString& id, const QString& name, const QString& peerId, quint64 bytes) {
        Q_UNUSED(peerId);
        const auto answer = QMessageBox::question(
            this,
            "Incoming file",
            name + "\n" + QString::number(bytes) + " bytes\n\nSave to " + session_->saveDir(),
            QMessageBox::Yes | QMessageBox::No,
            QMessageBox::No);
        session_->answerTransfer(id, answer == QMessageBox::Yes);
    });
    render();
}

void MainWindow::showSettings() {
    QDialog dialog(this);
    dialog.setWindowTitle("Settings");
    dialog.resize(420, 220);
    auto* name = new QLineEdit(session_->deviceName(), &dialog);
    auto* folder = new QLineEdit(session_->saveDir(), &dialog);
    auto* browse = new QPushButton("Browse", &dialog);
    connect(browse, &QPushButton::clicked, &dialog, [this, folder] {
        const auto path = QFileDialog::getExistingDirectory(this, "Save folder", folder->text());
        if (!path.isEmpty()) {
            folder->setText(path);
        }
    });
    auto* folderRow = new QHBoxLayout;
    folderRow->addWidget(folder);
    folderRow->addWidget(browse);
    auto* form = new QFormLayout;
    form->addRow("Name", name);
    form->addRow("Save folder", folderRow);
    auto* buttons = new QDialogButtonBox(QDialogButtonBox::Save | QDialogButtonBox::Close, &dialog);
    connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    auto* layout = new QVBoxLayout(&dialog);
    layout->addLayout(form);
    layout->addWidget(buttons);
    if (dialog.exec() != QDialog::Accepted) {
        return;
    }
    session_->rename(name->text());
    session_->setSaveDir(folder->text());
}

void MainWindow::render() {
    const QString selected = session_->selectedId();
    files_->setDevices(session_->devices(), selected);
    files_->setTrusted(session_->trusted());
    files_->setLog(session_->log());
    files_->setTransfers(session_->transfers());
    files_->setSendEnabled(session_->canSend());
    QString detail = "Computers on this network will show up here.";
    for (const auto& device : session_->devices()) {
        if (QString::fromStdString(device.id) == selected) {
            detail = QString::fromStdString(device.name) + "\n" + QString::fromStdString(deviceDetail(device));
            break;
        }
    }
    if (!session_->status().isEmpty()) {
        detail += "\n" + session_->status();
    }
    files_->setDetail(detail);
    statusBar()->showMessage(session_->status());
}

}
