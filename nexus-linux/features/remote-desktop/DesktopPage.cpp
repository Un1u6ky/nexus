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
#include <QTimer>
#include <QToolButton>
#include <QVBoxLayout>

namespace nexus {

DesktopPage::DesktopPage(Session* session, Mdns* mdns, QWidget* parent) : Page(parent), session_(session), mdns_(mdns) {
    host_ = new DesktopHost(session_, mdns_, session_->dataDir(), this);

    side_ = new QWidget(parent);
    auto* column = new QVBoxLayout(side_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(8);
    auto* nav = new QHBoxLayout;
    auto* refresh = iconButton(Glyph::Refresh, "Refresh", side_);
    nav->addWidget(refresh);
    nav->addStretch();
    column->addLayout(nav);
    computers_ = new DeviceListWidget(side_);
    column->addWidget(computers_, 1);
    column->addWidget(noteLabel("This PC", side_));
    status_ = new QLabel(side_);
    status_->setWordWrap(true);
    column->addWidget(status_);
    column->addWidget(noteLabel("Frame rate", side_));
    fps_ = new QComboBox(side_);
    fps_->addItems({L::t("60 fps"), L::t("120 fps")});
    column->addWidget(fps_);
    column->addWidget(noteLabel("Monitor", side_));
    monitor_ = new QComboBox(side_);
    column->addWidget(monitor_);
    share_ = button("Share screen", side_);
    stopShare_ = button("Stop sharing", side_);
    column->addWidget(share_, 0, Qt::AlignLeft);
    column->addWidget(stopShare_, 0, Qt::AlignLeft);
    fillMonitors();

    detail_ = new QStackedWidget(parent);
    auto* empty = new QWidget(detail_);
    auto* emptyColumn = new QVBoxLayout(empty);
    emptyColumn->addStretch();
    auto* emptyTitle = pageTitle("Remote desktop", empty);
    emptyTitle->setAlignment(Qt::AlignCenter);
    auto* emptyHint = noteLabel("Select a computer that is sharing its screen.", empty);
    emptyHint->setAlignment(Qt::AlignCenter);
    emptyColumn->addWidget(emptyTitle);
    emptyColumn->addWidget(emptyHint);
    emptyColumn->addStretch();
    detail_->addWidget(empty);
    auto* panel = new QWidget(detail_);
    auto* panelColumn = new QVBoxLayout(panel);
    panelColumn->setContentsMargins(0, 0, 0, 0);
    panelColumn->setSpacing(12);
    peerName_ = pageTitle("", panel);
    peerHost_ = noteLabel("", panel);
    auto* viewButton = accentButton("View desktop", panel);
    error_ = errorLabel(panel);
    panelColumn->addWidget(peerName_);
    panelColumn->addWidget(peerHost_);
    panelColumn->addWidget(viewButton, 0, Qt::AlignLeft);
    panelColumn->addWidget(error_);
    panelColumn->addStretch();
    detail_->addWidget(panel);

    connect(refresh, &QToolButton::clicked, session_, &Session::refresh);
    connect(computers_, &DeviceListWidget::picked, this, [this](const QString& id) {
        selected_ = id;
        render();
    });
    connect(viewButton, &QPushButton::clicked, this, &DesktopPage::view);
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
        const QString text = QString("%1 · %2×%3%4").arg(screen->name()).arg(size.width()).arg(size.height()).arg(screen == primary ? " · primary" : "");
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
    status_->setText(host_->status().isEmpty() ? L::t("This screen is not shared.") : host_->status() + (host_->encoder().isEmpty() ? QString() : "\n" + L::f("Encoder: %@", host_->encoder())));
    share_->setVisible(!host_->sharing());
    stopShare_->setVisible(host_->sharing());

    std::vector<ListRow> rows;
    for (const auto& [name, entry] : sharing_) {
        const TrustedRecord* record = session_->trustedRecord(entry.id);
        if (!entry.mode.isEmpty() || record == nullptr || record->trust != 1 || record->platform == "ios" || record->platform == "android" || entry.id == session_->localId()) {
            continue;
        }
        rows.push_back({entry.id, QString::fromStdString(record->name), "Sharing its screen", QString::fromStdString(record->platform)});
    }
    std::sort(rows.begin(), rows.end(), [](const ListRow& a, const ListRow& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; });
    if (std::none_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; })) {
        selected_.clear();
    }
    computers_->setRows(rows, selected_);
    if (selected_.isEmpty()) {
        detail_->setCurrentIndex(0);
        return;
    }
    detail_->setCurrentIndex(1);
    for (const auto& row : rows) {
        if (row.id == selected_) peerName_->setText(row.name);
    }
    for (const auto& [name, entry] : sharing_) {
        if (entry.id == selected_) peerHost_->setText(L::t("On the local network"));
    }
}

}
