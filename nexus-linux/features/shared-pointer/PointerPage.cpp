#include "PointerPage.hpp"

#include "PointerEngine.hpp"
#include "Session.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QCheckBox>
#include <QFile>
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

PointerPage::PointerPage(Session* session, Mdns* mdns, QWidget* parent) : Page(parent), session_(session) {
    engine_ = new PointerEngine(session_, mdns, this);

    side_ = new QWidget(parent);
    auto* sideColumn = new QVBoxLayout(side_);
    sideColumn->setContentsMargins(0, 0, 0, 0);
    auto* nav = new QHBoxLayout;
    auto* refresh = iconButton(Glyph::Refresh, "Refresh", side_);
    nav->addWidget(refresh);
    nav->addStretch();
    sideColumn->addLayout(nav);
    peers_ = new DeviceListWidget(side_);
    sideColumn->addWidget(peers_, 1);
    connect(refresh, &QToolButton::clicked, session_, &Session::refresh);
    connect(peers_, &DeviceListWidget::picked, this, [this](const QString& id) {
        selected_ = id;
        engine_->setTarget(id);
        save();
        render();
    });

    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    column->addWidget(pageTitle("Shared pointer", detail_));
    enabled_ = new QCheckBox(L::t("Share pointer"), detail_);
    keyboard_ = new QCheckBox(L::t("Shared Keyboard"), detail_);
    offNote_ = noteLabel("Shared pointer is off. The pointer stays on this computer.", detail_);
    hint_ = noteLabel("", detail_);
    awayNote_ = new QLabel(L::t("The pointer is on the other computer."), detail_);
    error_ = errorLabel(detail_);
    column->addWidget(enabled_);
    column->addWidget(keyboard_);
    column->addWidget(offNote_);
    column->addWidget(hint_);
    column->addWidget(awayNote_);
    column->addWidget(error_);
    column->addStretch();
    detail_->setMaximumWidth(560);

    connect(enabled_, &QCheckBox::toggled, this, [this](bool on) {
        engine_->setEnabled(on);
        engine_->setKeyboard(on && keyboard_->isChecked());
        save();
        render();
    });
    connect(keyboard_, &QCheckBox::toggled, this, [this](bool on) {
        engine_->setKeyboard(enabled_->isChecked() && on);
        save();
    });
    connect(engine_, &PointerEngine::changed, this, &PointerPage::render);
}

void PointerPage::save() {
    QFile file(session_->dataDir() + "/shared-pointer.txt");
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(QString("%1\n%2\n%3\n").arg(enabled_->isChecked() ? "on" : "off", keyboard_->isChecked() ? "on" : "off", selected_).toUtf8());
    }
}

void PointerPage::render() {
    if (!loaded_ && !session_->localId().isEmpty()) {
        loaded_ = true;
        QFile file(session_->dataDir() + "/shared-pointer.txt");
        if (file.open(QIODevice::ReadOnly)) {
            const QStringList lines = QString::fromUtf8(file.readAll()).split('\n');
            selected_ = lines.value(2).trimmed();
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
    if (std::none_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; })) {
        selected_ = rows.size() == 1 ? rows.front().id : QString();
        engine_->setTarget(selected_);
    }
    peers_->setRows(rows, selected_);

    const bool on = enabled_->isChecked();
    keyboard_->setVisible(on);
    offNote_->setVisible(!on);
    awayNote_->setVisible(on && engine_->away());
    error_->setText(L::t(engine_->error()));
    error_->setVisible(!engine_->error().isEmpty());
    if (!on) {
        hint_->clear();
        return;
    }
    const auto peer = std::find_if(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; });
    if (peer == rows.end()) {
        hint_->setText(L::t(rows.empty() ? "Confirm a device on the Confirm devices page. The pointer can then leave either side of this screen." : "Select the computer that sits to the right of this screen."));
        return;
    }
    hint_->setText(statusText(peer->name, engine_->announced(selected_), engine_->heard(selected_)));
}

}
