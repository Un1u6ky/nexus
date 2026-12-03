#include "DesktopPage.hpp"
#include "PrimaryScreen.hpp"

#include "DesktopHost.hpp"
#include "DesktopProbe.hpp"
#include "DesktopViewer.hpp"
#include "Session.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QComboBox>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QLabel>
#include <QMessageBox>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QTimer>
#include <QToolButton>
#include <QVBoxLayout>

namespace nexus {

DesktopPage::DesktopPage(Session* session, Mdns* mdns, QWidget* parent) : Page(parent), session_(session), mdns_(mdns) {
    host_ = new DesktopHost(session_, mdns_, session_->dataDir(), this);

    QScrollArea* scroll = nullptr;
    auto* column = scrollColumn(scroll, parent);
    page_ = scroll;

    // View another computer, as on the Mac: one row, the computer the menu chose, with View while it shares.
    column->addWidget(sectionTitle("View another computer"));
    QVBoxLayout* viewRows = nullptr;
    column->addWidget(boxedList(viewRows));
    ActionRow view = listRow("", Glyph::Display, accentColor(nullptr));
    detail_ = view.frame;
    peerName_ = view.title;
    peerHost_ = view.state;
    viewButton_ = accentButton("View");
    view.controls->addWidget(viewButton_);
    error_ = view.error;
    viewRows->addWidget(view.frame);

    // Share this PC: its state, the rate, the monitor (Linux lets you pick which one), and Share, as one list.
    column->addWidget(sectionTitle("Share this PC"));
    QVBoxLayout* shareRows = nullptr;
    column->addWidget(boxedList(shareRows));
    status_ = noteLabel("");
    status_->setWordWrap(false);
    status_->setAlignment(Qt::AlignRight | Qt::AlignVCenter);
    shareRows->addWidget(listSetting("Status", status_));
    fps_ = new QComboBox;
    fps_->addItems({L::t("60 fps"), L::t("120 fps")});
    fps_->setMinimumWidth(150);
    QFrame* rateRow = listSetting("Frame rate", fps_);
    separate(rateRow);
    shareRows->addWidget(rateRow);
    monitor_ = new QComboBox;
    monitor_->setMinimumWidth(220);
    QFrame* monitorRow = listSetting("Monitor", monitor_);
    separate(monitorRow);
    shareRows->addWidget(monitorRow);
    auto* buttons = new QWidget;
    auto* buttonLine = new QHBoxLayout(buttons);
    buttonLine->setContentsMargins(0, 0, 0, 0);
    share_ = accentButton("Share screen");
    stopShare_ = button("Stop sharing");
    buttonLine->addWidget(share_);
    buttonLine->addWidget(stopShare_);
    QFrame* shareRow = listSetting("", buttons);
    separate(shareRow);
    shareRows->addWidget(shareRow);
    column->addWidget(noteLabel("A confirmed computer can view this screen and control the pointer."));
    column->addStretch();
    fillMonitors();
    connect(viewButton_, &QPushButton::clicked, this, &DesktopPage::view);
    connect(share_, &QPushButton::clicked, this, [this] { host_->share(fps_->currentIndex() == 1 ? 120 : 60); });
    connect(stopShare_, &QPushButton::clicked, host_, &DesktopHost::stopSharing);
    connect(fps_, &QComboBox::currentIndexChanged, this, [this](int index) {
        if (host_->sharing()) host_->share(index == 1 ? 120 : 60);
    });
    connect(monitor_, &QComboBox::currentIndexChanged, this, [this](int index) {
        host_->setMonitor(index < 0 ? QString() : monitor_->itemData(index).toString());
    });
    connect(host_, &DesktopHost::changed, this, &DesktopPage::render);
    connect(host_, &DesktopHost::askAllow, this, [this](const QString& name) {
        auto* box = new QMessageBox(QMessageBox::Question, L::f("%@ wants to view this screen", name), L::f("%@ wants to view this screen", name), QMessageBox::NoButton, detail_->window());
        auto* allow = box->addButton(L::t("Allow"), QMessageBox::AcceptRole);
        box->addButton(L::t("Reject"), QMessageBox::RejectRole);
        box->setAttribute(Qt::WA_DeleteOnClose);
        connect(box, &QMessageBox::finished, this, [this, box, allow] {
            if (box->clickedButton() == allow) host_->allow(); else host_->reject();
        });
        box->open();
    });
    connect(mdns_, &Mdns::found, this, [this](const QString& type, const MdnsService& service) {
        if (type != "_nexusrd._udp") return;
        const QString id = service.txt.count("id") ? session_->resolvePresence(service.txt.at("id")).toLower() : QString();
        if (!id.isEmpty()) {
            sharing_.erase(DesktopProbe::key(id));
            sharing_[service.name] = {id, service.host, service.txt.count("mode") ? service.txt.at("mode") : QString()};
            render();
        }
    });
    // Over a mesh network such as Tailscale no mDNS arrives: the probe asks at the file-session address.
    auto* probe = new DesktopProbe(session_, this);
    connect(probe, &DesktopProbe::answered, this, [this](const QString& id, const QString& host, const QString& mode) {
        const QString key = DesktopProbe::key(id);
        for (const auto& [name, entry] : sharing_) {
            if (entry.id == id && name != key) return;
        }
        sharing_[key] = {id, host, mode};
        render();
    });
    connect(probe, &DesktopProbe::expired, this, [this](const QString& id) {
        if (sharing_.erase(DesktopProbe::key(id)) != 0) render();
    });
    connect(mdns_, &Mdns::lost, this, [this](const QString& type, const QString& name) {
        if (type == "_nexusrd._udp") {
            sharing_.erase(name);
            render();
        }
    });
    mdns_->browse("_nexusrd._udp");
    if (qEnvironmentVariableIsSet("NEXUS_DESKTOP_SELFTEST") && !qEnvironmentVariable("NEXUS_DESKTOP_SELFTEST").contains('x')) {
        // "120,60" starts at 120 and switches to 60 after six seconds, to time a change while sharing.
        const QStringList rates = qEnvironmentVariable("NEXUS_DESKTOP_SELFTEST").split(',');
        const auto rate = [](const QString& text) { return text.toInt() >= 120 ? 120 : 60; };
        fps_->setCurrentIndex(rate(rates.value(0)) == 120 ? 1 : 0);
        QTimer::singleShot(1500, this, [this, rates, rate] { host_->share(rate(rates.value(0))); });
        if (rates.size() > 1) {
            QTimer::singleShot(7500, this, [this, rates, rate] { fps_->setCurrentIndex(rate(rates.value(1)) == 120 ? 1 : 0); });
        }
    }
}

void DesktopPage::fillMonitors() {
    monitor_->clear();
    const auto screens = QGuiApplication::screens();
    QScreen* primary = nexus::primaryScreen();
    for (QScreen* screen : screens) {
        const QSize size = screen->size() * screen->devicePixelRatio();
        const QString text = QString("%1 · %2×%3%4").arg(screen->name()).arg(size.width()).arg(size.height()).arg(screen == primary ? " · " + L::t("primary") : QString());
        if (screen == primary) monitor_->insertItem(0, text, screen->name()); else monitor_->addItem(text, screen->name());
    }
    monitor_->setCurrentIndex(0);
    host_->setMonitor(monitor_->currentData().toString());
}

void DesktopPage::view() {
    const auto found = std::find_if(sharing_.begin(), sharing_.end(), [this](const auto& entry) { return entry.second.id == selected_; });
    if (found == sharing_.end()) {
        return;
    }
    QString host = found->second.host;
    // The LAN address the core knows is the same one the host listens on.
    if (const Device* device = session_->device(selected_); device != nullptr && device->lan && !device->host.empty()) {
        host = QString::fromStdString(device->host);
    }
    if (viewer_) {
        viewer_->close();
    }
    const Device* device = session_->device(selected_);
    const QString name = device != nullptr ? QString::fromStdString(device->name) : found->first;
    viewer_ = new DesktopViewer(session_, selected_, name, host);
    connect(viewer_, &DesktopViewer::ended, this, [this](const QString& message) {
        error_->setText(L::t(message));
        error_->setVisible(!message.isEmpty());
    });
    error_->hide();
    viewer_->show();
    viewer_->activateWindow();
}

void DesktopPage::render() {
    status_->setText(host_->status().isEmpty() ? L::t("This screen is not shared.") : host_->status() + (host_->encoder().isEmpty() ? QString() : " · " + L::f("Encoder: %@", host_->encoder())));
    share_->setVisible(!host_->sharing());
    stopShare_->setVisible(host_->sharing());

    // The row stays in place whether the computer shares or not, so nothing jumps when it comes and goes.
    const TrustedRecord* record = session_->trustedRecord(selected_);
    const bool sharing = std::any_of(sharing_.begin(), sharing_.end(), [this](const auto& entry) { return entry.second.id == selected_ && entry.second.mode.isEmpty(); });
    if (record == nullptr || record->trust != 1) {
        peerName_->setText(L::t("No computer"));
        peerHost_->setText(L::t("Add a device on the Devices page. It shows up here when it is nearby."));
        viewButton_->hide();
        return;
    }
    peerName_->setText(QString::fromStdString(record->name));
    peerHost_->setText(sharing ? L::t("On the local network") : L::f("Waiting for %@ to share its screen…", QString::fromStdString(record->name)));
    viewButton_->setVisible(sharing);
}

bool DesktopPage::sharing() const {
    return host_ != nullptr && host_->sharing();
}

}
