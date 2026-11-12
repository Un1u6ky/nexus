#include "PhotosPage.hpp"

#include "FeatureWire.hpp"
#include "L.hpp"
#include "PhoneRows.hpp"

#include <QHBoxLayout>
#include <QLabel>
#include <QListWidget>
#include <QPainter>
#include <QPainterPath>
#include <QPushButton>
#include <QScrollBar>
#include <QTimer>
#include <QVBoxLayout>

namespace nexus {
namespace {

constexpr int kPage = 120;
constexpr int kCell = 132;
constexpr int kIdRole = Qt::UserRole;

QString explain(const QString& reason) {
    if (reason == "disabled") return "Photos are not shared on the phone. Turn on Photos in Nexus on the phone, under Settings › Share from this phone.";
    if (reason == "denied") return "The phone has no access to Photos. Allow it on an iPhone in Settings › Nexus › Photos, on Android in Settings › Apps › Nexus › Permissions.";
    return reason;
}

// A square thumbnail with round corners. An empty picture is the grey cell shown until the thumbnail comes.
QIcon cellIcon(const QImage& picture, const QColor& empty, const QString& mark) {
    QPixmap pixmap(kCell * 2, kCell * 2);
    pixmap.fill(Qt::transparent);
    pixmap.setDevicePixelRatio(2.0);
    QPainter painter(&pixmap);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setRenderHint(QPainter::SmoothPixmapTransform);
    QPainterPath clip;
    clip.addRoundedRect(QRectF(0, 0, kCell, kCell), 10, 10);
    painter.setClipPath(clip);
    if (picture.isNull()) {
        painter.fillRect(QRect(0, 0, kCell, kCell), empty);
    } else {
        const QImage scaled = picture.scaled(kCell * 2, kCell * 2, Qt::KeepAspectRatioByExpanding, Qt::SmoothTransformation);
        const QRect source((scaled.width() - kCell * 2) / 2, (scaled.height() - kCell * 2) / 2, kCell * 2, kCell * 2);
        painter.drawImage(QRect(0, 0, kCell, kCell), scaled, source);
    }
    if (!mark.isEmpty()) {
        const QFontMetrics metrics(painter.font());
        const QRect badge(6, kCell - metrics.height() - 10, metrics.horizontalAdvance(mark) + 12, metrics.height() + 4);
        painter.setPen(Qt::NoPen);
        painter.setBrush(QColor(0, 0, 0, 150));
        painter.drawRoundedRect(badge, 6, 6);
        painter.setPen(Qt::white);
        painter.drawText(badge, Qt::AlignCenter, mark);
    }
    painter.end();
    return QIcon(pixmap);
}

QString markOf(const QString& kind, double duration) {
    if (kind == "video") {
        const int seconds = static_cast<int>(duration + 0.5);
        return QString("▶ %1:%2").arg(seconds / 60).arg(seconds % 60, 2, 10, QChar('0'));
    }
    return kind == "live" ? QString("LIVE") : QString();
}

}

PhotosPage::PhotosPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    side_ = new QWidget(parent);
    auto* sideColumn = new QVBoxLayout(side_);
    sideColumn->setContentsMargins(0, 0, 0, 0);
    phones_ = new DeviceListWidget(side_);
    sideColumn->addWidget(phones_, 1);

    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(10);
    auto* header = new QHBoxLayout;
    header->addWidget(pageTitle("Photos", detail_), 1);
    auto* reload = button("Reload", detail_);
    download_ = accentButton("Download", detail_);
    header->addWidget(reload);
    header->addWidget(download_);
    column->addLayout(header);
    status_ = noteLabel("", detail_);
    column->addWidget(status_);
    grid_ = new QListWidget(detail_);
    grid_->setViewMode(QListView::IconMode);
    grid_->setResizeMode(QListView::Adjust);
    grid_->setMovement(QListView::Static);
    grid_->setUniformItemSizes(true);
    grid_->setIconSize(QSize(kCell, kCell));
    grid_->setGridSize(QSize(kCell + 10, kCell + 10));
    grid_->setSpacing(0);
    grid_->setSelectionMode(QAbstractItemView::ExtendedSelection);
    grid_->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
    grid_->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    grid_->viewport()->setAutoFillBackground(false);
    column->addWidget(grid_, 1);

    flushTimer_ = new QTimer(this);
    flushTimer_->setSingleShot(true);
    flushTimer_->setInterval(50);
    connect(flushTimer_, &QTimer::timeout, this, &PhotosPage::flush);
    viewTimer_ = new QTimer(this);
    viewTimer_->setSingleShot(true);
    viewTimer_->setInterval(120);
    connect(viewTimer_, &QTimer::timeout, this, &PhotosPage::wantVisible);
    connect(grid_->verticalScrollBar(), &QScrollBar::valueChanged, this, [this](int value) {
        viewTimer_->start();
        if (value >= grid_->verticalScrollBar()->maximum() - 600) {
            loadMore();
        }
    });
    connect(grid_, &QListWidget::itemSelectionChanged, this, &PhotosPage::update);
    connect(phones_, &DeviceListWidget::picked, this, [this](const QString& id) {
        selected_ = id;
        open(false);
    });
    connect(reload, &QPushButton::clicked, this, [this] { open(true); });
    connect(download_, &QPushButton::clicked, this, &PhotosPage::download);
    connect(session_, &Session::featureArrived, this, [this](const QString& peerId, const QString& feature, const QString& json) {
        if (feature == "photos") {
            receive(peerId, json);
        }
    });
    update();
}

void PhotosPage::shown() {
    render();
    if (!selected_.isEmpty() && phone_ != selected_) {
        open(false);
    }
    viewTimer_->start();
}

void PhotosPage::open(bool again) {
    if (selected_.isEmpty() || (!again && phone_ == selected_ && grid_->count() > 0)) {
        return;
    }
    phone_ = selected_;
    grid_->clear();
    cells_.clear();
    queue_.clear();
    total_ = 0;
    loading_ = false;
    statusText_.clear();
    loadMore();
}

void PhotosPage::loadMore() {
    if (phone_.isEmpty() || loading_ || (grid_->count() > 0 && grid_->count() >= total_)) {
        return;
    }
    QJsonObject message = wire::body("photos", "list");
    const QString id = wire::requestId();
    message.insert("requestId", id);
    message.insert("offset", grid_->count());
    message.insert("limit", kPage);
    listRequest_ = id;
    loading_ = true;
    session_->sendFeature(phone_, wire::encode(message));
    update();
    QTimer::singleShot(8000, this, [this, id] {
        if (listRequest_ != id || !loading_) {
            return;
        }
        loading_ = false;
        statusText_ = "The phone did not answer. Open Nexus on the phone and keep it on screen.";
        update();
    });
}

void PhotosPage::receive(const QString& peerId, const QString& json) {
    const QJsonObject message = wire::parse(json);
    const QString kind = message.value("kind").toString();
    if (kind == "list" || kind == "thumbs" || kind == "fetch") {
        session_->sendFeature(peerId, wire::error("photos", message.value("requestId").toString(), L::t("This PC does not share its photos.")));
        return;
    }
    if (peerId != phone_) {
        return;
    }
    if (kind == "items") {
        if (message.value("requestId").toString() != listRequest_) {
            return;
        }
        loading_ = false;
        total_ = message.value("total").toInt();
        QColor empty = grid_->palette().color(QPalette::WindowText);
        empty.setAlphaF(0.10);
        for (const auto& value : message.value("items").toArray()) {
            const QJsonObject entry = value.toObject();
            const QString id = entry.value("id").toString();
            if (id.isEmpty() || cells_.contains(id)) {
                continue;
            }
            const QString mark = markOf(entry.value("kind").toString(), entry.value("duration").toDouble());
            auto* cell = new QListWidgetItem(cellIcon({}, empty, mark), QString());
            cell->setData(kIdRole, id);
            cell->setData(kIdRole + 1, mark);
            cell->setSizeHint(QSize(kCell + 10, kCell + 10));
            grid_->addItem(cell);
            cells_.insert(id, cell);
        }
        statusText_ = grid_->count() == 0 ? QString("The phone has no photos to show.") : QString();
        update();
        viewTimer_->start();
    } else if (kind == "thumb") {
        const QString id = message.value("id").toString();
        const QImage picture = QImage::fromData(QByteArray::fromBase64(message.value("jpeg").toString().toLatin1()), "JPEG");
        if (QListWidgetItem* cell = cells_.value(id); cell != nullptr && !picture.isNull()) {
            queue_.arrived(id.toStdString());
            cell->setIcon(cellIcon(picture, {}, cell->data(kIdRole + 1).toString()));
        }
    } else if (kind == "error") {
        loading_ = false;
        statusText_ = explain(message.value("reason").toString());
        update();
    }
}

void PhotosPage::wantVisible() {
    if (phone_.isEmpty() || grid_->count() == 0) {
        return;
    }
    const QRect view = grid_->viewport()->rect().adjusted(0, -kCell, 0, kCell);
    bool added = false;
    for (int index = 0; index < grid_->count(); ++index) {
        QListWidgetItem* cell = grid_->item(index);
        const std::string id = cell->data(kIdRole).toString().toStdString();
        if (grid_->visualItemRect(cell).intersects(view)) {
            added = queue_.want(id) || added;
        } else {
            queue_.unwant(id);
        }
    }
    if (added && !flushTimer_->isActive()) {
        flushTimer_->start();
    }
}

void PhotosPage::flush() {
    const auto batch = queue_.take();
    if (batch.empty() || phone_.isEmpty()) {
        return;
    }
    QJsonArray ids;
    for (const auto& id : batch) {
        ids.append(QString::fromStdString(id));
    }
    QJsonObject message = wire::body("photos", "thumbs");
    message.insert("requestId", wire::requestId());
    message.insert("ids", ids);
    session_->sendFeature(phone_, wire::encode(message));
    // A thumbnail reply can be lost when the link to the phone drops, so what did not come is asked for again.
    const QString phone = phone_;
    QTimer::singleShot(6000, this, [this, batch, phone] {
        if (phone != phone_) {
            return;
        }
        queue_.retry(batch);
        if (queue_.waiting() && !flushTimer_->isActive()) {
            flushTimer_->start();
        }
    });
    if (queue_.waiting()) {
        flushTimer_->start(20);
    }
}

void PhotosPage::download() {
    const auto chosen = grid_->selectedItems();
    if (phone_.isEmpty() || chosen.isEmpty()) {
        return;
    }
    // The originals come as an ordinary file transfer, 60 per message.
    QJsonArray ids;
    const auto send = [&] {
        QJsonObject message = wire::body("photos", "fetch");
        message.insert("requestId", wire::requestId());
        message.insert("ids", ids);
        session_->sendFeature(phone_, wire::encode(message));
        ids = QJsonArray();
    };
    for (const auto* cell : chosen) {
        ids.append(cell->data(kIdRole).toString());
        if (ids.size() == 60) {
            send();
        }
    }
    if (!ids.isEmpty()) {
        send();
    }
    session_->expectFiles(phone_, chosen.size());
    statusText_ = "Asked for %lld item(s). They arrive in the save folder.";
    statusValue_ = QString::number(chosen.size());
    grid_->clearSelection();
    update();
}

void PhotosPage::update() {
    const int chosen = grid_->selectedItems().size();
    download_->setEnabled(chosen > 0);
    download_->setText(chosen > 0 ? L::f("Download (%lld)", chosen) : L::t("Download"));
    QString text;
    if (!statusText_.isEmpty()) {
        text = statusText_.contains("%lld") ? L::f(statusText_, statusValue_) : L::t(statusText_);
    } else if (loading_ && grid_->count() == 0) {
        text = L::t("Loading…");
    } else if (phone_.isEmpty()) {
        text = L::t("Open Nexus on a trusted iPhone or Android phone, turn on Photos in its Settings, then pick the phone here.");
    } else if (total_ > 0) {
        text = L::f("%lld photos and videos. Click to select, Ctrl or Shift for more, then Download.", total_);
    }
    status_->setText(text);
    status_->setVisible(!text.isEmpty());
}

void PhotosPage::render() {
    const auto rows = phoneRows(session_, {"photos"});
    keepSelection(rows, selected_);
    phones_->setRows(rows, selected_);
    if (selected_.isEmpty() && !phone_.isEmpty() && grid_->count() == 0) {
        phone_.clear();
        update();
    }
}

}
