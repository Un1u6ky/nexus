#include "FilePage.hpp"
#include "SystemClipboard.hpp"

#include "ByteFormat.hpp"
#include "TrustSections.hpp"
#include "Session.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QApplication>
#include <QClipboard>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDesktopServices>
#include <QDragEnterEvent>
#include <QDropEvent>
#include <QFileDialog>
#include <QFileInfo>
#include <QHBoxLayout>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMimeData>
#include <QPainter>
#include <QPainterPath>
#include <QPushButton>
#include <QScrollArea>
#include <QShortcut>
#include <QStackedWidget>
#include <QToolButton>
#include <QUrl>
#include <QVBoxLayout>

#include <algorithm>
#include <functional>

namespace nexus {

// The dashed area that takes dropped files, as on Windows.
class DropZone : public QWidget {
public:
    explicit DropZone(QWidget* parent) : QWidget(parent) {
        setAcceptDrops(true);
        auto* column = new QVBoxLayout(this);
        column->addStretch();
        title_ = new QLabel(L::t("Drop files or a folder"), this);
        large_ = title_->font();
        large_.setPointSizeF(large_.pointSizeF() * 1.5);
        small_ = title_->font();
        title_->setAlignment(Qt::AlignCenter);
        column->addWidget(title_);
        hint_ = noteLabel("Drop files here or press Ctrl+V", this);
        hint_->setAlignment(Qt::AlignCenter);
        column->addWidget(hint_);
        column->addStretch();
        setCompact(false);
    }

    // Small while transfers are listed under it, so the list gets the room.
    void setCompact(bool compact) {
        title_->setFont(compact ? small_ : large_);
        hint_->setVisible(!compact);
        setMinimumHeight(compact ? 64 : 240);
        setMaximumHeight(compact ? 64 : QWIDGETSIZE_MAX);
    }

    std::function<void(const QStringList&)> dropped;

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        QColor accent = accentColor(this);
        QPainterPath path;
        path.addRoundedRect(QRectF(rect()).adjusted(1, 1, -1, -1), 16, 16);
        if (hot_) {
            QColor fill = accent;
            fill.setAlphaF(0.12);
            painter.fillPath(path, fill);
        }
        QPen pen(accent, 1.5);
        pen.setDashPattern({5, 3});
        painter.setPen(pen);
        painter.drawPath(path);
    }
    void dragEnterEvent(QDragEnterEvent* event) override {
        if (event->mimeData()->hasUrls()) {
            hot_ = true;
            update();
            event->acceptProposedAction();
        }
    }
    void dragLeaveEvent(QDragLeaveEvent*) override {
        hot_ = false;
        update();
    }
    void dropEvent(QDropEvent* event) override {
        hot_ = false;
        update();
        QStringList paths;
        for (const auto& url : event->mimeData()->urls()) {
            if (url.isLocalFile()) {
                paths << url.toLocalFile();
            }
        }
        if (!paths.isEmpty() && dropped) {
            dropped(paths);
            event->acceptProposedAction();
        }
    }

private:
    bool hot_ = false;
    QLabel* title_ = nullptr;
    QLabel* hint_ = nullptr;
    QFont large_;
    QFont small_;
};

namespace {

QString bytes(std::uint64_t value) {
    return QString::fromStdString(formatBytes(value));
}

// Only the platform, or Offline: how the device is reached is on its page under Devices.
QString subtitle(const Device& device) {
    return L::t(device.online ? QString::fromStdString(platformName(presentationPlatform(device.platform, device.capabilities))) : QString("Offline"));
}

// Opens the file manager with the file selected; a file manager without that opens the folder.
void showInFiles(const QString& path) {
    QDBusMessage show = QDBusMessage::createMethodCall("org.freedesktop.FileManager1", "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1", "ShowItems");
    show << QStringList{QUrl::fromLocalFile(path).toString()} << QString();
    if (QDBusConnection::sessionBus().call(show, QDBus::Block, 3000).type() != QDBusMessage::ReplyMessage) {
        QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(path).absolutePath()));
    }
}

}

FilePage::FilePage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    states_ = new QStackedWidget(parent);
    auto* empty = new QWidget(states_);
    auto* emptyColumn = new QVBoxLayout(empty);
    emptyColumn->addStretch();
    emptyTitle_ = sectionTitle("Confirmed devices", empty);
    emptyTitle_->setAlignment(Qt::AlignCenter);
    emptyHint_ = noteLabel("", empty);
    emptyHint_->setAlignment(Qt::AlignCenter);
    emptyColumn->addWidget(emptyTitle_);
    emptyColumn->addWidget(emptyHint_);
    emptyColumn->addStretch();
    states_->addWidget(empty);

    auto* peer = new QWidget(states_);
    auto* peerColumn = new QVBoxLayout(peer);
    peerColumn->setContentsMargins(0, 0, 0, 0);
    peerColumn->setSpacing(16);
    auto* heading = new QVBoxLayout;
    heading->setSpacing(6);
    peerName_ = sectionTitle("", peer);
    peerName_->setContentsMargins(0, 0, 0, 0);
    peerDetail_ = noteLabel("", peer);
    heading->addWidget(peerName_);
    heading->addWidget(peerDetail_);
    peerColumn->addLayout(heading);
    auto* actions = new QHBoxLayout;
    sendFiles_ = accentButton("Send files…", peer);
    sendFolder_ = button("Send folder", peer);
    paste_ = button("Paste", peer);
    paste_->setToolTip(L::t("Sends the files copied in Files."));
    actions->addWidget(sendFiles_);
    actions->addWidget(sendFolder_);
    actions->addWidget(paste_);
    actions->addStretch();
    peerColumn->addLayout(actions);
    drop_ = new DropZone(peer);
    drop_->dropped = [this](const QStringList& paths) { sendPaths(paths); };
    peerColumn->addWidget(drop_, 1);
    auto* progressScroll = new QScrollArea(peer);
    progressScroll->setFrameShape(QFrame::NoFrame);
    progressScroll->setWidgetResizable(true);
    progressScroll->hide();
    transfers_ = progressScroll;
    auto* progressHost = new QWidget(progressScroll);
    progress_ = new QVBoxLayout(progressHost);
    progress_->setContentsMargins(0, 0, 0, 0);
    progress_->setSpacing(12);
    progress_->addStretch();
    progressScroll->setWidget(progressHost);
    peerColumn->addWidget(progressScroll);
    error_ = errorLabel(peer);
    peerColumn->addWidget(error_);
    states_->addWidget(peer);
    detail_ = states_;

    connect(sendFiles_, &QPushButton::clicked, this, [this] {
        const auto paths = QFileDialog::getOpenFileNames(detail_, L::t("Send files"));
        if (!paths.isEmpty()) {
            sendPaths(paths);
        }
    });
    connect(sendFolder_, &QPushButton::clicked, this, [this] {
        const auto path = QFileDialog::getExistingDirectory(detail_, L::t("Send folder"));
        if (!path.isEmpty()) {
            sendPaths({path});
        }
    });
    connect(paste_, &QPushButton::clicked, this, &FilePage::paste);
    // Ctrl+V anywhere in the window while the page is on screen, as the drop area says. A text field takes its own.
    auto* shortcut = new QShortcut(QKeySequence::Paste, peer);
    connect(shortcut, &QShortcut::activated, this, &FilePage::paste);
}

void FilePage::paste() {
    const QMimeData* data = SystemClipboard::instance()->mimeData();
    QStringList paths;
    if (data != nullptr) {
        for (const auto& url : data->urls()) {
            if (url.isLocalFile()) {
                paths << url.toLocalFile();
            }
        }
    }
    if (paths.isEmpty()) {
        error_->setText(L::t("Copy files in Files first, then paste them here."));
        error_->setVisible(true);
        return;
    }
    sendPaths(paths);
}

void FilePage::select(const QString& id) {
    if (id != session_->selectedId()) {
        session_->select(id);
    }
}

void FilePage::shown() {
    render();
}

void FilePage::sendPaths(const QStringList& paths) {
    session_->sendFiles(paths);
}

void FilePage::render() {
    const QString selected = session_->selectedId();
    const Device* peer = selected.isEmpty() ? nullptr : session_->device(selected);
    // The menu offers confirmed devices online and unconfirmed ones nearby; a blocked one never gets here.
    if (peer == nullptr || peer->trust == 2) {
        emptyTitle_->setText(L::t("No devices nearby"));
        emptyHint_->setText(L::t("Add a device on the Devices page. It shows up here when it is nearby."));
        states_->setCurrentIndex(0);
        return;
    }
    states_->setCurrentIndex(1);
    peerName_->setText(L::f("Send to %@", QString::fromStdString(peer->name)));
    peerDetail_->setText(subtitle(*peer));
    const bool canSend = session_->canSend();
    sendFiles_->setEnabled(canSend);
    sendFolder_->setEnabled(canSend);
    error_->setText(L::t(session_->status()));
    error_->setVisible(!session_->status().isEmpty());
    renderTransfers();
}

void FilePage::renderTransfers() {
    QString key;
    for (const auto& transfer : session_->transfers()) {
        key += QString::fromStdString(transfer.id + transfer.status + transfer.name + transfer.path) + QString::number(transfer.done) + "/" + QString::number(transfer.total);
    }
    if (key == transfersKey_) {
        return;
    }
    transfersKey_ = key;
    // With transfers to show, the drop area shrinks to one line and the list takes the page.
    const bool any = !session_->transfers().empty();
    drop_->setCompact(any);
    transfers_->setVisible(any);
    if (auto* column = qobject_cast<QVBoxLayout*>(drop_->parentWidget()->layout())) {
        column->setStretchFactor(drop_, any ? 0 : 1);
        column->setStretchFactor(transfers_, any ? 1 : 0);
    }
    clearLayout(progress_);
    auto* host = progress_->parentWidget();
    // The newest on top.
    const auto& all = session_->transfers();
    for (auto item = all.rbegin(); item != all.rend(); ++item) {
        const auto& transfer = *item;
        const QString name = QString::fromStdString(transfer.name);
        const QString status = L::t(QString::fromStdString(transfer.status));
        const QString line = transfer.total == 0 ? status : bytes(transfer.done) + " / " + bytes(transfer.total) + " · " + status;
        std::vector<QPushButton*> buttons;
        if (!transfer.finished) {
            auto* cancel = button("Cancel");
            const QString id = QString::fromStdString(transfer.id);
            connect(cancel, &QPushButton::clicked, this, [this, id] { session_->cancel(id); });
            buttons.push_back(cancel);
        } else if (!transfer.path.empty()) {
            auto* show = button("Show in Files");
            const QString path = QString::fromStdString(transfer.path);
            connect(show, &QPushButton::clicked, this, [path] { showInFiles(path); });
            buttons.push_back(show);
        }
        progress_->addWidget(card(name, line, buttons, {}, host));
    }
    progress_->addStretch();
}

}
