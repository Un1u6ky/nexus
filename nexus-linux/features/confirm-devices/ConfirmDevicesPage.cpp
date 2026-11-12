#include "ConfirmDevicesPage.hpp"

#include "PresenceCenter.hpp"
#include "Session.hpp"
#include "TrustSections.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QLabel>
#include <QPushButton>
#include <QScrollArea>
#include <QVBoxLayout>

namespace nexus {

ConfirmDevicesPage::ConfirmDevicesPage(Session* session, PresenceCenter* presence, QWidget* parent) : Page(parent), session_(session), presence_(presence) {
    connect(presence_, &PresenceCenter::changed, this, &ConfirmDevicesPage::render);
    auto* scroll = new QScrollArea(parent);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setWidgetResizable(true);
    scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    auto* host = new QWidget(scroll);
    host->setMaximumWidth(640);
    auto* column = new QVBoxLayout(host);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);
    column->addWidget(pageTitle("Confirm devices", host));
    column->addWidget(noteLabel("Confirm a device here before using it from the other pages. Trust follows the key, not the display name.", host));
    status_ = noteLabel("", host);
    status_->hide();
    column->addWidget(status_);
    auto* panelHost = new QWidget(host);
    panel_ = new QVBoxLayout(panelHost);
    panel_->setContentsMargins(0, 0, 0, 0);
    panel_->setSpacing(12);
    column->addWidget(panelHost);
    column->addStretch();
    auto* holder = new QWidget(scroll);
    auto* align = new QHBoxLayout(holder);
    align->setContentsMargins(0, 0, 0, 0);
    align->addWidget(host);
    align->addStretch();
    scroll->setWidget(holder);
    detail_ = scroll;
}

void ConfirmDevicesPage::shown() {
    session_->refresh();
    shownKey_.clear();
    render();
}

void ConfirmDevicesPage::render() {
    const QString status = session_->trustStatus();
    status_->setText(L::t(status));
    status_->setVisible(!status.isEmpty());

    const auto sections = trustSections(session_->devices(), session_->trusted(), session_->localId().toStdString());
    const QString trusting = session_->trusting();
    QString key = trusting;
    for (const auto& card : sections.waiting) key += "w" + QString::fromStdString(card.id + card.title + card.caption) + (card.canConfirm ? "1" : "0");
    for (const auto& card : sections.confirmed) key += "c" + QString::fromStdString(card.id + card.title + card.caption) + presence_->label(QString::fromStdString(card.id));
    for (const auto& card : sections.blocked) key += "b" + QString::fromStdString(card.id + card.title);
    if (key == shownKey_) {
        return;
    }
    shownKey_ = key;
    clearLayout(panel_);

    auto* host = panel_->parentWidget();
    panel_->addWidget(sectionTitle("Waiting", host));
    if (sections.waiting.empty()) {
        panel_->addWidget(noteLabel("Devices on this network that still need confirmation show up here.", host));
    }
    for (const auto& item : sections.waiting) {
        const QString id = QString::fromStdString(item.id);
        auto* confirm = accentButton(trusting == id ? "Waiting" : "Confirm");
        confirm->setEnabled(item.canConfirm && trusting.isEmpty());
        connect(confirm, &QPushButton::clicked, this, [this, id] { session_->trustDevice(id); });
        panel_->addWidget(card(QString::fromStdString(item.title), QString::fromStdString(item.caption), {confirm}, QString::fromStdString(item.platform), host));
    }

    panel_->addWidget(sectionTitle("Confirmed", host));
    if (sections.confirmed.empty()) {
        panel_->addWidget(noteLabel("Confirmed devices can be used from the other pages.", host));
    }
    for (const auto& item : sections.confirmed) {
        const QString id = QString::fromStdString(item.id);
        auto* remove = button("Remove");
        connect(remove, &QPushButton::clicked, this, [this, id] { session_->removeTrusted(id); });
        auto* block = button("Block");
        connect(block, &QPushButton::clicked, this, [this, id] { session_->blockDevice(id); });
        // What the device last said about itself: Active, Idle, Locked, In background.
        QString caption = L::t(QString::fromStdString(item.caption));
        const QString state = presence_->label(id);
        if (!state.isEmpty() && item.caption.find("Offline") == std::string::npos) {
            caption += " · " + L::t(state);
        }
        panel_->addWidget(card(QString::fromStdString(item.title), caption, {remove, block}, QString::fromStdString(item.platform), host));
    }

    panel_->addWidget(sectionTitle("Blocked", host));
    if (sections.blocked.empty()) {
        panel_->addWidget(noteLabel("Blocked devices stay off the other pages.", host));
    }
    for (const auto& item : sections.blocked) {
        const QString id = QString::fromStdString(item.id);
        auto* unblock = button("Unblock");
        connect(unblock, &QPushButton::clicked, this, [this, id] { session_->removeTrusted(id); });
        panel_->addWidget(card(QString::fromStdString(item.title), QString::fromStdString(item.caption), {unblock}, QString::fromStdString(item.platform), host));
    }
}

}
