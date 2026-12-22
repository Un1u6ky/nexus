#include "ClipboardPage.hpp"
#include "SystemClipboard.hpp"

#include "Session.hpp"
#include "Uuid.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QApplication>
#include <QBuffer>
#include <QCheckBox>
#include <QClipboard>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHBoxLayout>
#include <QLabel>
#include <QLineEdit>
#include <QLocale>
#include <QMimeData>
#include <QPushButton>
#include <QSaveFile>
#include <QScrollArea>
#include <QStackedWidget>
#include <QTimer>
#include <QToolButton>
#include <QUrl>
#include <QUuid>
#include <QVBoxLayout>

#include <thread>

namespace nexus {
namespace {

QByteArray pngBytes(const QImage& image) {
    QByteArray bytes;
    QBuffer buffer(&bytes);
    buffer.open(QIODevice::WriteOnly);
    image.save(&buffer, "PNG");
    return bytes;
}

std::uint64_t imageHash(const QImage& image) {
    const QImage plain = image.convertToFormat(QImage::Format_ARGB32);
    return hashBytes(plain.constBits(), static_cast<std::size_t>(plain.sizeInBytes()));
}

bool retryable(const std::string& error) {
    return error.find("not connected") != std::string::npos || error.find("session closed") != std::string::npos;
}

}

ClipboardPage::ClipboardPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    states_ = new QStackedWidget(parent);
    auto* empty = new QWidget(states_);
    auto* emptyColumn = new QVBoxLayout(empty);
    emptyColumn->addStretch();
    auto* emptyTitle = sectionTitle("Clipboard sync", empty);
    emptyTitle->setAlignment(Qt::AlignCenter);
    auto* emptyHint = noteLabel("Add a device on the Devices page. A copy on this PC then goes to its clipboard.", empty);
    emptyHint->setAlignment(Qt::AlignCenter);
    emptyColumn->addWidget(emptyTitle);
    emptyColumn->addWidget(emptyHint);
    emptyColumn->addStretch();
    states_->addWidget(empty);

    auto* scroll = new QScrollArea(states_);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    auto* host = new QWidget(scroll);
    auto* column = new QVBoxLayout(host);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    toggle_ = new Switch(host);
    column->addWidget(settingRow("Sync clipboard", "", toggle_, host));
    // Who gets a copy: the confirmed devices.
    header_ = noteLabel("", host);
    column->addWidget(header_);
    note_ = noteLabel("", host);
    column->addWidget(note_);
    error_ = errorLabel(host);
    column->addWidget(error_);
    // The history, with a search over its text.
    search_ = new QLineEdit(host);
    // A placeholder is drawn by the field itself: it is translated here.
    search_->setPlaceholderText(L::t("Search history"));
    search_->setClearButtonEnabled(true);
    search_->setMaximumWidth(420);
    clear_ = button("Clear all", host);
    auto* historyActions = new QHBoxLayout();
    historyActions->addWidget(search_);
    historyActions->addStretch();
    historyActions->addWidget(clear_);
    column->addLayout(historyActions);
    connect(clear_, &QPushButton::clicked, this, [this] { saveHistory(history_.clear()); });
    connect(search_, &QLineEdit::textChanged, this, [this] {
        shownKey_.clear();
        render();
    });
    auto* listHost = new QWidget(host);
    list_ = new QVBoxLayout(listHost);
    list_->setContentsMargins(0, 0, 0, 0);
    list_->setSpacing(12);
    column->addWidget(listHost);
    column->addStretch();
    auto* holder = new QWidget(scroll);
    auto* align = new QHBoxLayout(holder);
    align->setContentsMargins(0, 0, 0, 0);
    align->addWidget(host, 1);
    scroll->setWidget(holder);
    states_->addWidget(scroll);
    detail_ = states_;

    connect(toggle_, &Switch::toggled, this, [this](bool on) {
        session_->setClipboardSync(on);
        QFile file(session_->dataDir() + "/clipboard-sync.txt");
        if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            file.write(on ? "on" : "off");
        }
        shownKey_.clear();
        render();
    });
    connect(SystemClipboard::instance(), &SystemClipboard::dataChanged, this, &ClipboardPage::copied);
    // Xwayland reports a copy from an X11 app at once, but not always one from a Wayland
    // app, so the clipboard is also read every 400 ms, as Windows polls its sequence number.
    auto* timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, &ClipboardPage::poll);
    timer->start(400);
    connect(session_, &Session::clipboardText, this, &ClipboardPage::receivedText);
    connect(session_, &Session::clipboardImage, this, &ClipboardPage::receivedImage);
}

QString ClipboardPage::historyDir() const {
    return session_->dataDir() + "/clipboard-history";
}

bool ClipboardPage::enabled() const {
    return toggle_->isChecked();
}

void ClipboardPage::shown() {
    shownKey_.clear();
    render();
}

std::vector<std::string> ClipboardPage::targets() const {
    std::vector<std::string> ids;
    for (const auto& record : session_->trusted()) {
        // A device whose page turned Shared clipboard off gets nothing from here.
        if (record.trust == 1 && QString::fromStdString(record.id) != session_->localId()
            && session_->allows(DevicePermissions::Kind::Clipboard, QString::fromStdString(record.id))) {
            ids.push_back(record.id);
        }
    }
    return ids;
}

void ClipboardPage::poll() {
    if (writing_ || !enabled() || session_->core() == nullptr || SystemClipboard::instance()->ownsClipboard()) {
        return;
    }
    const QMimeData* data = SystemClipboard::instance()->mimeData();
    if (data == nullptr) {
        return;
    }
    // Text is cheap to compare every time; a photo is read at most every 2 s.
    QString signature = data->formats().join(',');
    if (data->hasText()) {
        signature += QString::number(qHash(data->text()));
    }
    const bool image = data->hasImage();
    if (image && ++pollTicks_ % 5 != 0 && signature == lastSignature_.section('#', 0, 0)) {
        return;
    }
    if (image) {
        const QImage picture = qvariant_cast<QImage>(data->imageData());
        signature += "#" + QString::number(picture.isNull() ? 0 : imageHash(picture));
    }
    if (signature == lastSignature_ || (image && signature.section('#', 0, 0) == lastSignature_.section('#', 0, 0) && signature == lastSignature_)) {
        return;
    }
    const bool first = lastSignature_.isEmpty();
    lastSignature_ = signature;
    if (!first) {
        copied();
    }
}

void ClipboardPage::copied() {
    if (writing_ || !enabled() || session_->core() == nullptr) {
        return;
    }
    const QMimeData* data = SystemClipboard::instance()->mimeData();
    if (data == nullptr) {
        return;
    }
    // A one-time code from Nexus or a password from a password manager stays on this PC and out of the history.
    std::vector<std::string> formats;
    for (const QString& format : data->formats()) {
        formats.push_back(format.toStdString());
    }
    if (privateClipboard(formats)) {
        return;
    }
    // Copied files are not a photo and not text: only one picture file is sent, read from the file itself.
    // Other files go through File transfer.
    QStringList files;
    if (data->hasUrls()) {
        for (const QUrl& url : data->urls()) {
            if (url.isLocalFile()) {
                files << url.toLocalFile();
            }
        }
    }
    if (!files.isEmpty()) {
        std::vector<std::string> paths;
        for (const QString& file : files) {
            paths.push_back(file.toStdString());
        }
        if (photoFile(paths)) {
            QImage image(files.first());
            if (!image.isNull()) {
                sendImage(image);
            }
        }
        return;
    }
    if (data->hasImage()) {
        const QImage image = qvariant_cast<QImage>(data->imageData());
        if (!image.isNull()) {
            sendImage(image);
            return;
        }
    }
    if (data->hasText()) {
        sendText(data->text());
    }
}

void ClipboardPage::sendText(const QString& text) {
    // The change event and the poll both report one copy; send it once.
    if (text == lastSentText_ || !echo_.sendText(text.toStdString())) {
        return;
    }
    lastSentText_ = text;
    lastSentImage_ = 0;
    remember({false, text.toStdString(), {}, sourceName(), QDateTime::currentMSecsSinceEpoch()});
    deliverText(text);
}

void ClipboardPage::deliverText(const QString& text) {
    if (!enabled() || !sendableText(text.toStdString())) return;
    // Each thread holds the core, so quitting while one waits for a slow device never frees it under the thread.
    std::shared_ptr<Core> core = session_->sharedCore();
    if (!core) return;
    const std::string body = text.toStdString();
    for (const auto& id : targets()) {
        std::thread([core, id, body] {
            NexusUuid uuid{};
            if (!parseUuid(id, uuid.bytes)) {
                return;
            }
            NexusResult result = nexus_send_clipboard(core->raw(), &uuid, body.c_str());
            std::string error = result.message == nullptr ? "" : result.message;
            const bool failed = result.status != NEXUS_OK;
            nexus_string_free(result.message);
            if (failed && retryable(error) && core->connectDevice(id)) {
                result = nexus_send_clipboard(core->raw(), &uuid, body.c_str());
                nexus_string_free(result.message);
            }
        }).detach();
    }
}

void ClipboardPage::sendImage(const QImage& image) {
    const std::uint64_t hash = imageHash(image);
    if (hash == lastSentImage_ || !echo_.sendImage(hash)) {
        return;
    }
    lastSentImage_ = hash;
    lastSentText_.clear();
    const QByteArray png = pngBytes(image);
    if (png.isEmpty() || png.size() > 200 * 1024 * 1024) {
        return;
    }
    QDir().mkpath(historyDir());
    const QString file = historyDir() + "/" + QUuid::createUuid().toString(QUuid::WithoutBraces) + ".png";
    QFile out(file);
    if (out.open(QIODevice::WriteOnly)) {
        out.write(png);
    }
    remember({true, {}, file.toStdString(), sourceName(), QDateTime::currentMSecsSinceEpoch()});
    deliverImage(png);
}

void ClipboardPage::deliverImage(const QByteArray& png) {
    if (!enabled() || png.isEmpty() || png.size() > 200 * 1024 * 1024) return;
    std::shared_ptr<Core> core = session_->sharedCore();
    if (!core) return;
    const std::string bytes = png.toStdString();
    for (const auto& id : targets()) {
        std::thread([core, id, bytes] {
            NexusUuid uuid{};
            if (!parseUuid(id, uuid.bytes)) {
                return;
            }
            const auto* data = reinterpret_cast<const std::uint8_t*>(bytes.data());
            NexusResult result = nexus_send_clipboard_image(core->raw(), &uuid, data, bytes.size());
            std::string error = result.message == nullptr ? "" : result.message;
            const bool failed = result.status != NEXUS_OK;
            nexus_string_free(result.message);
            if (failed && retryable(error) && core->connectDevice(id)) {
                result = nexus_send_clipboard_image(core->raw(), &uuid, data, bytes.size());
                nexus_string_free(result.message);
            }
        }).detach();
    }
}

void ClipboardPage::receivedText(const QString& peerId, const QString& text) {
    if (!enabled() || text.isEmpty() || !session_->allows(DevicePermissions::Kind::Clipboard, peerId)) {
        return;
    }
    echo_.receivedText(text.toStdString());
    lastSentText_.clear();
    lastSentImage_ = 0;
    writing_ = true;
    SystemClipboard::instance()->setText(text);
    writing_ = false;
    remember({false, text.toStdString(), {}, sourceName(peerId), QDateTime::currentMSecsSinceEpoch()});
}

void ClipboardPage::receivedImage(const QString& peerId, const QString& path) {
    // The core writes the photo with a .jpg name, but the bytes are PNG.
    QFile file(path);
    QByteArray bytes;
    if (file.open(QIODevice::ReadOnly)) {
        bytes = file.readAll();
        file.close();
    }
    QFile::remove(path);
    if (!enabled() || bytes.isEmpty() || !session_->allows(DevicePermissions::Kind::Clipboard, peerId)) {
        return;
    }
    QImage image;
    if (!image.loadFromData(bytes)) {
        return;
    }
    echo_.receivedImage(imageHash(image));
    lastSentText_.clear();
    lastSentImage_ = 0;
    writing_ = true;
    SystemClipboard::instance()->setImage(image);
    writing_ = false;
    QDir().mkpath(historyDir());
    const QString kept = historyDir() + "/" + QUuid::createUuid().toString(QUuid::WithoutBraces) + ".png";
    image.save(kept, "PNG");
    remember({true, {}, kept.toStdString(), sourceName(peerId), QDateTime::currentMSecsSinceEpoch()});
}

std::string ClipboardPage::sourceName(const QString& peerId) const {
    if (peerId.isEmpty()) return session_->deviceName().toStdString();
    if (const auto* device = session_->device(peerId); device && !device->name.empty()) return device->name;
    if (const auto* record = session_->trustedRecord(peerId); record && !record->name.empty()) return record->name;
    return L::t("Device").toStdString();
}

void ClipboardPage::remember(const ClipItem& item) {
    saveHistory(history_.add(item));
}

void ClipboardPage::putBack(const ClipItem& item) {
    if (item.image) {
        QFile file(QString::fromStdString(item.file));
        if (!file.open(QIODevice::ReadOnly)) return;
        const QByteArray png = file.readAll();
        const QImage image = QImage::fromData(png);
        if (image.isNull()) return;
        echo_.receivedImage(imageHash(image));
        writing_ = true;
        SystemClipboard::instance()->setImage(image);
        writing_ = false;
        deliverImage(png);
    } else {
        echo_.receivedText(item.text);
        const auto text = QString::fromStdString(item.text);
        writing_ = true;
        SystemClipboard::instance()->setText(text);
        writing_ = false;
        deliverText(text);
    }
}

void ClipboardPage::saveHistory(const std::vector<std::string>& dropped) {
    QDir().mkpath(historyDir());
    QSaveFile file(historyDir() + "/index.txt");
    const auto index = QByteArray::fromStdString(history_.write());
    if (file.open(QIODevice::WriteOnly) && file.write(index) == index.size() && file.commit()) {
        const QDir folder(historyDir());
        for (const auto& gone : dropped) {
            const QFileInfo info(QString::fromStdString(gone));
            if (info.absolutePath() == folder.absolutePath()) QFile::remove(info.absoluteFilePath());
        }
    }
    shownKey_.clear();
    render();
}

void ClipboardPage::render() {
    if (!loaded_ && !session_->dataDir().isEmpty()) {
        loaded_ = true;
        QFile state(session_->dataDir() + "/clipboard-sync.txt");
        const bool on = !state.open(QIODevice::ReadOnly) || state.readAll().trimmed() != "off";
        session_->setClipboardSync(on);
        toggle_->blockSignals(true);
        toggle_->setChecked(on);
        toggle_->blockSignals(false);
        QFile index(historyDir() + "/index.txt");
        if (index.open(QIODevice::ReadOnly)) {
            history_.restore(ClipHistory::read(index.readAll().toStdString()));
        }
    }

    clear_->setEnabled(!history_.items().empty());
    QStringList names;
    for (const auto& record : session_->trusted()) {
        if (record.trust != 1 || QString::fromStdString(record.id) == session_->localId()
            || !session_->allows(DevicePermissions::Kind::Clipboard, QString::fromStdString(record.id))) {
            continue;
        }
        names << QString::fromStdString(record.name);
    }
    names.sort(Qt::CaseInsensitive);

    if (names.empty() && history_.items().empty()) {
        states_->setCurrentIndex(0);
        return;
    }
    states_->setCurrentIndex(1);
    QString joined;
    if (names.size() == 1) {
        joined = names.front();
    } else if (names.size() > 1) {
        joined = L::f("%@ and %@", names.mid(0, names.size() - 1).join(", "), names.back());
    }
    header_->setText(joined.isEmpty() ? QString() : L::f("Syncs with %@", joined));
    header_->setVisible(enabled() && !joined.isEmpty());
    // Only the off state needs a line; the history speaks for itself.
    note_->setText(enabled() ? QString() : L::t("Clipboard sync is off. Copies stay on this computer."));
    note_->setVisible(!enabled());

    const QString query = search_->text().trimmed();
    QString key = (enabled() ? "on" : "off") + query;
    for (const auto& item : history_.items()) {
        key += QString::fromStdString(item.image ? item.file : item.text) + "|";
    }
    if (key == shownKey_) {
        return;
    }
    shownKey_ = key;
    clearLayout(list_);
    auto* host = list_->parentWidget();
    if (history_.items().empty()) {
        list_->addWidget(noteLabel("Nothing copied yet.", host));
        return;
    }
    int shown = 0;
    for (std::size_t index = 0; index < history_.items().size(); ++index) {
        const auto& item = history_.items()[index];
        if (!query.isEmpty() && (item.image || !QString::fromStdString(item.text).contains(query, Qt::CaseInsensitive))) {
            continue;
        }
        ++shown;
        auto* copy = button("Copy");
        connect(copy, &QPushButton::clicked, this, [this, index] { putBack(history_.items().at(index)); });
        auto* remove = button("Delete");
        connect(remove, &QPushButton::clicked, this, [this, index] { saveHistory(history_.remove(index)); });
        auto* frame = new QFrame(host);
        frame->setObjectName("card");
        auto* row = new QHBoxLayout(frame);
        row->setContentsMargins(16, 16, 16, 16);
        row->setSpacing(16);
        auto* content = new QLabel(frame);
        if (item.image) {
            const QImage image(QString::fromStdString(item.file));
            if (image.isNull()) {
                content->setText(L::t("Photo"));
            } else {
                content->setPixmap(QPixmap::fromImage(image.scaled(280, 120, Qt::KeepAspectRatio, Qt::SmoothTransformation)));
            }
        } else {
            QString text = QString::fromStdString(item.text);
            const QStringList lines = text.split('\n');
            if (lines.size() > 4) {
                text = lines.mid(0, 4).join('\n') + "…";
            }
            content->setText(text);
            content->setWordWrap(true);
            content->setTextFormat(Qt::PlainText);
        }
        auto* details = new QVBoxLayout;
        details->addWidget(content);
        QStringList metadata;
        if (!item.source.empty()) metadata << QString::fromStdString(item.source);
        if (item.time > 0) metadata << QLocale().toString(QDateTime::fromMSecsSinceEpoch(item.time), QLocale::ShortFormat);
        if (!metadata.isEmpty()) {
            auto* caption = noteLabel("", frame);
            caption->setTextFormat(Qt::PlainText);
            caption->setText(metadata.join(" · "));
            details->addWidget(caption);
        }
        row->addLayout(details, 1);
        row->addWidget(copy, 0, Qt::AlignTop);
        row->addWidget(remove, 0, Qt::AlignTop);
        list_->addWidget(frame);
    }
    if (shown == 0) {
        list_->addWidget(noteLabel("Nothing matches the search.", host));
    }
}

}
