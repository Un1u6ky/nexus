#include "FilePage.hpp"

#include "ByteFormat.hpp"
#include "Session.hpp"
#include "ui/Ui.hpp"

#include <QApplication>
#include <QClipboard>
#include <QDragEnterEvent>
#include <QDropEvent>
#include <QFileDialog>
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
        setMinimumHeight(240);
        auto* column = new QVBoxLayout(this);
        column->addStretch();
        auto* title = new QLabel("Drop files or a folder", this);
        QFont font = title->font();
        font.setPointSizeF(font.pointSizeF() * 1.5);
        title->setFont(font);
        title->setAlignment(Qt::AlignCenter);
        column->addWidget(title);
        auto* hint = noteLabel("Or paste with Ctrl+V. They go to the selected computer.", this);
        hint->setAlignment(Qt::AlignCenter);
        column->addWidget(hint);
        column->addStretch();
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
};

namespace {

QString bytes(std::uint64_t value) {
    return QString::fromStdString(formatBytes(value));
}

QString subtitle(const Device& device) {
    QStringList parts{QString::fromStdString(device.platform.empty() ? "unknown" : device.platform)};
    if (device.lan) parts << "LAN";
    if (device.bluetooth) parts << "BLE";
    if (!device.host.empty() && device.port > 0) parts << QString::fromStdString(device.host) + ":" + QString::number(device.port);
    if (device.trust == 1) parts << "Trusted";
    if (device.trust == 2) parts << "Blocked";
    if (!device.online) parts << "Offline";
    return parts.join(" · ");
}

}

FilePage::FilePage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    side_ = new QWidget(parent);
    auto* sideColumn = new QVBoxLayout(side_);
    sideColumn->setContentsMargins(0, 0, 0, 0);
    sideColumn->setSpacing(8);
    auto* sendButton = new QPushButton("Send", side_);
    auto* logButton = new QPushButton("Log", side_);
    auto* refresh = iconButton(Glyph::Refresh, "Refresh", side_);
    auto* buttons = new QHBoxLayout;
    buttons->addWidget(sendButton);
    buttons->addWidget(logButton);
    buttons->addStretch();
    buttons->addWidget(refresh);
    sideColumn->addLayout(buttons);
    lists_ = new QStackedWidget(side_);
    devices_ = new DeviceListWidget(lists_);
    log_ = new QListWidget(lists_);
    log_->setFrameShape(QFrame::NoFrame);
    log_->setWordWrap(true);
    lists_->addWidget(devices_);
    lists_->addWidget(log_);
    sideColumn->addWidget(lists_, 1);
    auto* local = noteLabel("This PC", side_);
    name_ = new QLineEdit(side_);
    auto* saveName = new QPushButton("Save name", side_);
    sideColumn->addWidget(local);
    sideColumn->addWidget(name_);
    sideColumn->addWidget(saveName, 0, Qt::AlignLeft);
    connect(sendButton, &QPushButton::clicked, this, [this] { lists_->setCurrentIndex(0); });
    connect(logButton, &QPushButton::clicked, this, [this] { lists_->setCurrentIndex(1); });
    connect(refresh, &QToolButton::clicked, session_, &Session::refresh);
    connect(saveName, &QPushButton::clicked, this, [this] { session_->rename(name_->text()); });
    connect(devices_, &DeviceListWidget::picked, session_, &Session::select);

    states_ = new QStackedWidget(parent);
    auto* empty = new QWidget(states_);
    auto* emptyColumn = new QVBoxLayout(empty);
    emptyColumn->addStretch();
    emptyTitle_ = pageTitle("Confirmed devices", empty);
    emptyTitle_->setAlignment(Qt::AlignCenter);
    emptyHint_ = noteLabel("Select a computer to send files.", empty);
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
    peerName_ = pageTitle("", peer);
    peerDetail_ = noteLabel("", peer);
    heading->addWidget(peerName_);
    heading->addWidget(peerDetail_);
    peerColumn->addLayout(heading);
    auto* actions = new QHBoxLayout;
    sendFiles_ = accentButton("Send files", peer);
    sendFolder_ = new QPushButton("Send folder", peer);
    auto* block = new QPushButton("Block", peer);
    actions->addWidget(sendFiles_);
    actions->addWidget(sendFolder_);
    actions->addWidget(block);
    actions->addStretch();
    peerColumn->addLayout(actions);
    auto* drop = new DropZone(peer);
    drop->dropped = [this](const QStringList& paths) { sendPaths(paths); };
    peerColumn->addWidget(drop, 1);
    auto* progressScroll = new QScrollArea(peer);
    progressScroll->setFrameShape(QFrame::NoFrame);
    progressScroll->setWidgetResizable(true);
    progressScroll->setMaximumHeight(220);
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
        const auto paths = QFileDialog::getOpenFileNames(detail_, "Send files");
        if (!paths.isEmpty()) {
            sendPaths(paths);
        }
    });
    connect(sendFolder_, &QPushButton::clicked, this, [this] {
        const auto path = QFileDialog::getExistingDirectory(detail_, "Send folder");
        if (!path.isEmpty()) {
            sendPaths({path});
        }
    });
    connect(block, &QPushButton::clicked, this, [this] {
        if (!session_->selectedId().isEmpty()) {
            session_->blockDevice(session_->selectedId());
        }
    });
    auto* paste = new QShortcut(QKeySequence::Paste, peer);
    connect(paste, &QShortcut::activated, this, [this] {
        const QMimeData* data = QApplication::clipboard()->mimeData();
        QStringList paths;
        if (data != nullptr) {
            for (const auto& url : data->urls()) {
                if (url.isLocalFile()) {
                    paths << url.toLocalFile();
                }
            }
        }
        if (!paths.isEmpty()) {
            sendPaths(paths);
        }
    });
}

void FilePage::shown() {
    name_->setText(session_->deviceName());
    render();
}

void FilePage::sendPaths(const QStringList& paths) {
    session_->sendFiles(paths);
}

void FilePage::render() {
    if (!name_->hasFocus() && name_->text().isEmpty()) {
        name_->setText(session_->deviceName());
    }
    std::vector<ListRow> rows;
    for (const auto& device : session_->devices()) {
        if (device.trust != 1) {
            continue;
        }
        rows.push_back({QString::fromStdString(device.id), QString::fromStdString(device.name), subtitle(device), QString::fromStdString(device.platform)});
    }
    std::sort(rows.begin(), rows.end(), [](const ListRow& left, const ListRow& right) {
        return left.name.compare(right.name, Qt::CaseInsensitive) < 0;
    });
    const QString selected = session_->selectedId();
    devices_->setRows(rows, selected);

    const auto& lines = session_->log();
    if (log_->count() != lines.size()) {
        log_->clear();
        log_->addItems(lines);
        log_->scrollToBottom();
    }

    const Device* peer = selected.isEmpty() ? nullptr : session_->device(selected);
    if (peer == nullptr || peer->trust != 1) {
        emptyTitle_->setText(rows.empty() ? "No confirmed devices" : "Confirmed devices");
        emptyHint_->setText(rows.empty() ? "Confirm a device on the Confirm devices page. It shows up here when it is nearby." : "Select a computer to send files.");
        states_->setCurrentIndex(0);
        return;
    }
    states_->setCurrentIndex(1);
    peerName_->setText(QString::fromStdString(peer->name));
    peerDetail_->setText(subtitle(*peer));
    const bool canSend = session_->canSend();
    sendFiles_->setEnabled(canSend);
    sendFolder_->setEnabled(canSend);
    error_->setText(session_->status());
    error_->setVisible(!session_->status().isEmpty());
    renderTransfers();
}

void FilePage::renderTransfers() {
    QString key;
    for (const auto& transfer : session_->transfers()) {
        key += QString::fromStdString(transfer.id + transfer.status + transfer.name) + QString::number(transfer.done) + "/" + QString::number(transfer.total);
    }
    if (key == transfersKey_) {
        return;
    }
    transfersKey_ = key;
    clearLayout(progress_);
    auto* host = progress_->parentWidget();
    for (const auto& transfer : session_->transfers()) {
        const QString name = QString::fromStdString(transfer.name);
        const QString line = transfer.total == 0 ? QString::fromStdString(transfer.status) : bytes(transfer.done) + " / " + bytes(transfer.total) + " · " + QString::fromStdString(transfer.status);
        std::vector<QPushButton*> buttons;
        if (!transfer.finished) {
            auto* cancel = new QPushButton("Cancel");
            const QString id = QString::fromStdString(transfer.id);
            connect(cancel, &QPushButton::clicked, this, [this, id] { session_->cancel(id); });
            buttons.push_back(cancel);
        }
        progress_->addWidget(card(name, line, buttons, {}, host));
    }
    progress_->addStretch();
}

}
