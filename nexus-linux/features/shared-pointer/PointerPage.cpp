#include "PointerPage.hpp"

#include "PointerEngine.hpp"
#include "Session.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QComboBox>
#include <QDateTime>
#include <QFile>
#include <QPainter>
#include <QHBoxLayout>
#include <QLabel>
#include <QToolButton>
#include <QVBoxLayout>

namespace nexus {
namespace {

QString statusText(const QString& name, bool announced, bool heard) {
    if (heard) {
        return L::f("Move the pointer off the left or right edge. It appears on the opposite side of %@. The far edge holds it there. Come back through the same edge.", name);
    }
    if (announced) {
        return L::f("%@ is on. Waiting for its screen size.", name);
    }
    return L::f("%@ has shared pointer turned off.", name);
}

}

// The two screens of Arrangement: this one in the accent colour, the other computer on its side,
// or faint on both sides while Nexus finds out by itself.
class ScreensPicture : public QWidget {
public:
    explicit ScreensPicture(QWidget* parent) : QWidget(parent) { setFixedSize(220, 84); }
    void setSide(PointerSide side) {
        side_ = side;
        update();
    }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        painter.setRenderHint(QPainter::Antialiasing);
        const QColor accent = accentColor(this);
        QColor other = palette().color(QPalette::WindowText);
        other.setAlphaF(0.45);
        const QRectF here(width() / 2.0 - 36, 14, 72, 46);
        const auto screen = [&](const QRectF& box, const QColor& color, bool dashed) {
            QPen pen(color, 2);
            if (dashed) pen.setStyle(Qt::DashLine);
            painter.setPen(pen);
            QColor fill = color;
            fill.setAlphaF(dashed ? 0.06 : 0.14);
            painter.setBrush(fill);
            painter.drawRoundedRect(box, 6, 6);
            painter.drawLine(QPointF(box.center().x() - 10, box.bottom() + 8), QPointF(box.center().x() + 10, box.bottom() + 8));
        };
        screen(here, accent, false);
        const QRectF left(here.left() - 64, 22, 56, 38);
        const QRectF right(here.right() + 8, 22, 56, 38);
        if (side_ != PointerSide::Right) screen(left, other, side_ == PointerSide::Automatic);
        if (side_ != PointerSide::Left) screen(right, other, side_ == PointerSide::Automatic);
    }

private:
    PointerSide side_ = PointerSide::Automatic;
};

PointerPage::PointerPage(Session* session, Mdns* mdns, QWidget* parent) : Page(parent), session_(session) {
    engine_ = new PointerEngine(session_, mdns, this);

    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    enabled_ = new Switch(detail_);
    keyboard_ = new Switch(detail_);
    offNote_ = noteLabel("Shared pointer is off. The pointer stays on this computer.", detail_);
    hint_ = noteLabel("", detail_);
    awayNote_ = new QLabel(L::t("The pointer is on the other computer."), detail_);
    error_ = errorLabel(detail_);
    column->addWidget(settingRow("Share pointer", "", enabled_, detail_));
    keyboardRow_ = settingRow("Shared Keyboard", "", keyboard_, detail_);
    column->addWidget(keyboardRow_);
    column->addWidget(offNote_);
    column->addWidget(hint_);
    column->addWidget(awayNote_);
    column->addWidget(error_);

    // Arrangement, as on the Mac and Windows: on the left or the right, the pointer leaves only by that side.
    column->addWidget(sectionTitle("Arrangement", detail_));
    sideBox_ = new QComboBox(detail_);
    sideBox_->addItem(L::t("Find out myself"), "automatic");
    sideBox_->addItem(L::t("On the left"), "left");
    sideBox_->addItem(L::t("On the right"), "right");
    sideBox_->setMinimumWidth(180);
    column->addWidget(settingRow("Other computer stands", "", sideBox_, detail_));
    picture_ = new ScreensPicture(detail_);
    column->addWidget(picture_, 0, Qt::AlignHCenter);
    sideNote_ = noteLabel("", detail_);
    column->addWidget(sideNote_);
    column->addStretch();

    QFile placeFile(session_->dataDir() + "/pointer-place.txt");
    if (placeFile.open(QIODevice::ReadOnly)) {
        place_ = PointerPlace::read(placeFile.readAll().trimmed().toStdString());
    }
    engine_->setSide(place_.side);
    connect(sideBox_, &QComboBox::activated, this, [this](int index) {
        const PointerSide side = parseSide(sideBox_->itemData(index).toString().toStdString());
        setPlace({side, static_cast<std::uint32_t>(QDateTime::currentSecsSinceEpoch())});
        emit placeChosen();
    });

    connect(enabled_, &Switch::toggled, this, [this](bool on) {
        engine_->setEnabled(on);
        engine_->setKeyboard(on && keyboard_->isChecked());
        save();
        render();
    });
    connect(keyboard_, &Switch::toggled, this, [this](bool on) {
        engine_->setKeyboard(enabled_->isChecked() && on);
        save();
    });
    connect(engine_, &PointerEngine::changed, this, &PointerPage::render);
}

void PointerPage::setPlace(const PointerPlace& place) {
    place_ = place;
    engine_->setSide(place_.side);
    savePlace();
    render();
}

bool PointerPage::placeReceiver(const QString& id) const {
    if (!selected_.isEmpty()) {
        return id == selected_;
    }
    const TrustedRecord* record = session_->trustedRecord(id);
    return record != nullptr && record->trust == 1 && record->platform != "ios" && record->platform != "android";
}

void PointerPage::placeHeard(const QString& peerId, const QString& side, std::uint32_t stamp) {
    if (!selected_.isEmpty() && peerId != selected_) {
        return;
    }
    if (const auto next = place_.heard(parseSide(side.toStdString()), stamp)) {
        setPlace(*next);
    }
}

void PointerPage::savePlace() const {
    QFile file(session_->dataDir() + "/pointer-place.txt");
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(QByteArray::fromStdString(place_.write()));
    }
}

void PointerPage::save() {
    QFile file(session_->dataDir() + "/shared-pointer.txt");
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(QString("%1\n%2\n%3\n").arg(enabled_->isChecked() ? "on" : "off", keyboard_->isChecked() ? "on" : "off", selected_).toUtf8());
    }
}

void PointerPage::select(const QString& id) {
    if (id.isEmpty() || id == selected_) {
        return;
    }
    selected_ = id;
    engine_->setTarget(id);
    if (loaded_) {
        save();
    }
}

void PointerPage::render() {
    if (!loaded_ && !session_->localId().isEmpty()) {
        loaded_ = true;
        QFile file(session_->dataDir() + "/shared-pointer.txt");
        if (file.open(QIODevice::ReadOnly)) {
            const QStringList lines = QString::fromUtf8(file.readAll()).split('\n');
            // The menu's choice, when it came first, wins over the one saved by an older Nexus.
            if (selected_.isEmpty()) {
                selected_ = lines.value(2).trimmed();
            }
            engine_->setTarget(selected_);
            keyboard_->blockSignals(true);
            keyboard_->setChecked(lines.value(1).trimmed() == "on");
            keyboard_->blockSignals(false);
            enabled_->setChecked(lines.value(0).trimmed() == "on");
        }
    }
    std::vector<ListRow> rows;
    for (const auto& record : session_->trusted()) {
        if (record.trust != 1 || record.platform == "ios" || record.platform == "android" || QString::fromStdString(record.id) == session_->localId()) {
            continue;
        }
        const QString id = QString::fromStdString(record.id);
        const QString state = engine_->heard(id) ? "Shared pointer on" : engine_->announced(id) ? "On the network" : "Shared pointer off";
        rows.push_back({id, QString::fromStdString(record.name), state, QString::fromStdString(record.platform)});
    }
    std::sort(rows.begin(), rows.end(), [](const ListRow& a, const ListRow& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; });

    sideBox_->setCurrentIndex(std::max(0, sideBox_->findData(QString::fromStdString(sideWire(place_.side)))));
    picture_->setSide(place_.side);
    sideNote_->setText(L::t(place_.side == PointerSide::Automatic ? "The pointer goes to the other computer from either side of this screen."
                                                                   : "The pointer goes to the other computer only from this side. The other edge stays an edge."));
    const bool on = enabled_->isChecked();
    keyboardRow_->setVisible(on);
    offNote_->setVisible(!on);
    awayNote_->setVisible(on && engine_->away());
    error_->setText(L::t(engine_->error()));
    error_->setVisible(!engine_->error().isEmpty());
    if (!on) {
        hint_->clear();
        hint_->hide();
        return;
    }
    hint_->show();
    const auto peer = std::find_if(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; });
    if (peer == rows.end()) {
        hint_->setText(L::t(rows.empty() ? "Add a device on the Devices page. The pointer can then leave this screen." : "Add a device on the Devices page first."));
        return;
    }
    hint_->setText(statusText(peer->name, engine_->announced(selected_), engine_->heard(selected_)));
}

}
