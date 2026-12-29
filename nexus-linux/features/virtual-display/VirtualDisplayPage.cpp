#include "VirtualDisplayPage.hpp"
#include "MonitorModes.hpp"
#include "PrimaryScreen.hpp"

#include "DesktopHost.hpp"
#include "DesktopProbe.hpp"
#include "DesktopViewer.hpp"
#include "DirectPolicy.hpp"
#include "DisplaySize.hpp"
#include "L.hpp"
#include "Mdns.hpp"
#include "Session.hpp"
#include "WaylandSession.hpp"
#include "ui/Icons.hpp"
#include "ui/Ui.hpp"

#include <QComboBox>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusVariant>
#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QLabel>
#include <QPainter>
#include <QPushButton>
#include <QScreen>
#include <QScrollArea>
#include <QVBoxLayout>
#include <QTimer>
#include <QWindow>

#include <unistd.h>

namespace nexus {

VirtualDisplayPage::VirtualDisplayPage(Session* session, Mdns* mdns, QWidget* parent) : Page(parent), session_(session) {
    host_ = new DesktopHost(session_, mdns, session_->dataDir(), this, true);
    rateFile_ = session_->dataDir() + "/virtual-display-rate.txt";
    int saved = 120;
    QFile file(rateFile_);
    if (file.open(QIODevice::ReadOnly)) {
        saved = QString::fromUtf8(file.readAll()).trimmed().toInt();
    }

    QScrollArea* scroll = nullptr;
    auto* column = scrollColumn(scroll, parent);
    page_ = scroll;

    // Be a display for another computer: one row, the computer the menu chose, with Use as display while it asks.
    column->addWidget(sectionTitle("Be a display for another computer"));
    QVBoxLayout* useRows = nullptr;
    column->addWidget(boxedList(useRows));
    ActionRow use = listRow("", Glyph::Screens, accentColor(nullptr));
    detail_ = use.frame;
    peerName_ = use.title;
    peerIcon_ = use.icon;
    peerState_ = use.state;
    useButton_ = accentButton("Use as display");
    use.controls->addWidget(useButton_);
    error_ = use.error;
    use.below->addWidget(noteLabel("This screen fills with the other computer's new display. Press Ctrl+Alt+Shift+D to leave."));
    useRows->addWidget(use.frame);

    // This computer as a display of another one: its state, the rate, and Add display, as one list.
    column->addWidget(sectionTitle("This PC as a display"));
    QVBoxLayout* hostRows = nullptr;
    column->addWidget(boxedList(hostRows));
    status_ = noteLabel("");
    status_->setWordWrap(false);
    status_->setAlignment(Qt::AlignRight | Qt::AlignVCenter);
    hostRows->addWidget(listSetting("Status", status_));
    rate_ = new QComboBox;
    rate_->addItems({L::t("60 Hz"), L::t("120 Hz")});
    rate_->setCurrentIndex(virtualDisplayRate(saved) == 120 ? 1 : 0);
    rate_->setMinimumWidth(150);
    QFrame* rateRow = listSetting("Refresh rate", rate_);
    separate(rateRow);
    hostRows->addWidget(rateRow);
    auto* buttons = new QWidget;
    auto* buttonLine = new QHBoxLayout(buttons);
    buttonLine->setContentsMargins(0, 0, 0, 0);
    add_ = accentButton("Add display");
    stop_ = button("Stop");
    buttonLine->addWidget(add_);
    buttonLine->addWidget(stop_);
    QFrame* addRow = listSetting("", buttons);
    separate(addRow);
    hostRows->addWidget(addRow);
    // GNOME makes a new monitor only on Wayland. In an X11 session, the person can pick Wayland
    // for the next sign-in here, also when they sign in automatically and never see the choice.
    waylandNote_ = noteLabel("");
    waylandNote_->hide();
    column->addWidget(waylandNote_);
    wayland_ = button("Use Wayland from the next sign-in");
    wayland_->hide();
    column->addWidget(wayland_, 0, Qt::AlignLeft);
    column->addStretch();
    connect(wayland_, &QPushButton::clicked, this, &VirtualDisplayPage::switchToWayland);
    connect(useButton_, &QPushButton::clicked, this, [this] {
        if (!pendingDirect_.isEmpty()) {
            cancelPending();
            render();
            return;
        }
        const bool asking = std::any_of(offers_.begin(), offers_.end(), [this](const auto& entry) {
            return entry.second.id == selected_;
        });
        if (asking) this->use();
        else requestDirect();
    });
    // GNOME has no saved layout for the monitors with the new virtual one and puts the real ones on their
    // preferred modes; MonitorModes puts the modes they had back while the virtual monitor is there.
    modes_ = new MonitorModes(this);
    connect(add_, &QPushButton::clicked, this, [this] {
        modes_->remember();
        modes_->watch(true);
        host_->share(rate());
    });
    connect(host_, &DesktopHost::changed, this, [this] {
        const bool sharing = host_->sharing();
        if (wasSharing_ && !sharing) {
            // Removing the virtual monitor changes the layout once more: watch a little longer.
            QTimer::singleShot(8000, this, [this] {
                if (!host_->sharing()) {
                    modes_->watch(false);
                }
            });
        }
        wasSharing_ = sharing;
    });
    connect(stop_, &QPushButton::clicked, host_, &DesktopHost::stopSharing);
    connect(rate_, &QComboBox::currentIndexChanged, this, [this](int) {
        QFile out(rateFile_);
        if (out.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            out.write(QByteArray::number(rate()));
        }
        if (host_->sharing()) {
            host_->share(rate());
        }
    });
    connect(host_, &DesktopHost::changed, this, &VirtualDisplayPage::render);
    connect(mdns, &Mdns::found, this, [this](const QString& type, const MdnsService& service) {
        if (type != "_nexusrd._udp") return;
        const QString id = service.txt.count("id") ? session_->resolvePresence(service.txt.at("id")).toLower() : QString();
        const QString mode = service.txt.count("mode") ? service.txt.at("mode") : QString();
        if (!id.isEmpty() && mode == "display") {
            offers_.erase(DesktopProbe::key(id));
            offers_[service.name] = {id, service.host};
        } else {
            offers_.erase(service.name);
        }
        render();
    });
    connect(mdns, &Mdns::lost, this, [this](const QString& type, const QString& name) {
        if (type == "_nexusrd._udp" && offers_.erase(name) != 0) {
            render();
        }
    });
    // Over a mesh network such as Tailscale no mDNS arrives: the probe asks at the file-session address.
    auto* probe = new DesktopProbe(session, this);
    connect(probe, &DesktopProbe::answered, this, [this](const QString& id, const QString& host, const QString& mode) {
        const QString key = DesktopProbe::key(id);
        if (mode != "display") {
            if (offers_.erase(key) != 0) render();
            return;
        }
        for (const auto& [name, offer] : offers_) {
            if (offer.id == id && name != key) return;
        }
        offers_[key] = {id, host};
        render();
    });
    connect(probe, &DesktopProbe::expired, this, [this](const QString& id) {
        if (offers_.erase(DesktopProbe::key(id)) != 0) render();
    });
}

namespace {

QDBusMessage accounts(const QString& path, const QString& interface, const QString& method) {
    return QDBusMessage::createMethodCall("org.freedesktop.Accounts", path, interface, method);
}

}

void VirtualDisplayPage::readSession() {
    // The window itself runs on XWayland, so the desktop's own session is read from the variables:
    // a Wayland desktop always sets WAYLAND_DISPLAY, an X11 one only DISPLAY.
    const bool x11 = qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY") && (qEnvironmentVariable("XDG_SESSION_TYPE") == "x11" || !qEnvironmentVariableIsEmpty("DISPLAY"));
    if (!x11) {
        waylandTarget_.clear();
        return;
    }
    if (account_.isEmpty()) {
        auto find = accounts("/org/freedesktop/Accounts", "org.freedesktop.Accounts", "FindUserById");
        find << static_cast<qint64>(getuid());
        const QDBusMessage reply = QDBusConnection::systemBus().call(find, QDBus::Block, 2000);
        if (reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty()) {
            account_ = reply.arguments().first().value<QDBusObjectPath>().path();
        }
    }
    if (account_.isEmpty()) {
        waylandTarget_.clear();
        return;
    }
    auto get = accounts(account_, "org.freedesktop.DBus.Properties", "Get");
    get << QString("org.freedesktop.Accounts.User") << QString("Session");
    const QDBusMessage reply = QDBusConnection::systemBus().call(get, QDBus::Block, 2000);
    savedSession_ = reply.type() == QDBusMessage::ReplyMessage && !reply.arguments().isEmpty() ? reply.arguments().first().value<QDBusVariant>().variant().toString() : QString();
    std::vector<std::string> sessions;
    for (const QString& folder : {QString("/usr/share/wayland-sessions"), QString("/usr/local/share/wayland-sessions")}) {
        for (const QString& file : QDir(folder).entryList({"*.desktop"}, QDir::Files)) {
            sessions.push_back(file.chopped(8).toStdString());
        }
    }
    waylandTarget_ = QString::fromStdString(waylandSessionFor(savedSession_.toStdString(), sessions));
}

void VirtualDisplayPage::switchToWayland() {
    if (account_.isEmpty() || waylandTarget_.isEmpty()) {
        return;
    }
    wayland_->setEnabled(false);
    waylandError_.clear();
    // AccountsService keeps the session GDM starts, the automatic sign-in too. A person may change
    // their own; polkit asks for the password where the system wants it.
    auto set = accounts(account_, "org.freedesktop.Accounts.User", "SetSession");
    set << waylandTarget_;
    set.setInteractiveAuthorizationAllowed(true);
    auto* watcher = new QDBusPendingCallWatcher(QDBusConnection::systemBus().asyncCall(set, 5 * 60 * 1000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher* self) {
        self->deleteLater();
        wayland_->setEnabled(true);
        if (self->reply().type() != QDBusMessage::ReplyMessage) {
            qWarning("Wayland session: %s", qPrintable(self->reply().errorMessage()));
            waylandError_ = "The session could not be changed. Sign out and pick Ubuntu on Wayland with the gear on the sign-in screen.";
        }
        readSession();
        render();
    });
}

void VirtualDisplayPage::shown() {
    readSession();
    render();
    if (qEnvironmentVariable("NEXUS_DESKTOP_SELFTEST").contains('x') && !host_->sharing()) {
        host_->share(rate());
    }
}

int VirtualDisplayPage::rate() const {
    return rate_->currentIndex() == 1 ? 120 : 60;
}

void VirtualDisplayPage::select(const QString& id) {
    if (!pendingDirect_.isEmpty() && pendingDirect_ != id) cancelPending();
    if (selected_ != id) error_->hide();
    selected_ = id;
}

void VirtualDisplayPage::cancelPending() {
    if (pendingDirect_.isEmpty()) return;
    ++directGeneration_;
    const QString id = pendingDirect_;
    pendingDirect_.clear();
    directReady_ = false;
    if (cancelDirect) cancelDirect(id);
    error_->hide();
}

bool VirtualDisplayPage::canDirect(const Device* device) const {
    if (!connectDirect || !device || device->platform == "ios" || device->platform == "android") return false;
    const bool hasRoute = !device->host.empty() && device->port > 0;
    return direct::canRouteDirect(device->platform, device->trust, device->online, device->bluetooth,
                                  device->lan, device->direct, hasRoute);
}

void VirtualDisplayPage::requestDirect() {
    if (!pendingDirect_.isEmpty() || selected_.isEmpty() || !connectDirect) return;
    const Device* device = session_->device(selected_);
    if (!canDirect(device)) return;
    pendingDirect_ = selected_;
    directReady_ = false;
    error_->hide();
    const QString id = selected_;
    const unsigned token = ++directGeneration_;
    render();
    QPointer<VirtualDisplayPage> self(this);
    connectDirect(id, [self, id, token](bool ok) {
        if (!self) return;
        QMetaObject::invokeMethod(self.data(), [self, id, token, ok] {
            if (self) self->finishDirect(id, token, ok);
        }, Qt::QueuedConnection);
    });
    QTimer::singleShot(140000, this, [this, id, token] {
        if (token == directGeneration_ && pendingDirect_ == id && !directReady_)
            failDirect("Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.");
    });
}

void VirtualDisplayPage::finishDirect(const QString& id, unsigned token, bool ok) {
    if (token != directGeneration_ || pendingDirect_ != id) return;
    if (!ok) {
        failDirect("Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.");
        return;
    }
    directReady_ = true;
    error_->hide();
    render();
    QTimer::singleShot(12000, this, [this, id, token] {
        if (token == directGeneration_ && pendingDirect_ == id && directReady_)
            failDirect("Connected. Start screen sharing or Add Display on the computer.");
    });
}

void VirtualDisplayPage::failDirect(const QString& message) {
    const QString id = pendingDirect_;
    ++directGeneration_;
    pendingDirect_.clear();
    directReady_ = false;
    if (!id.isEmpty() && cancelDirect) cancelDirect(id);
    error_->setText(L::t(message));
    error_->setVisible(!message.isEmpty());
    render();
}

void VirtualDisplayPage::use() {
    const auto found = std::find_if(offers_.begin(), offers_.end(), [this](const auto& entry) { return entry.second.id == selected_; });
    if (found == offers_.end()) {
        return;
    }
    QString host = found->second.host;
    const Device* device = session_->device(selected_);
    if (device != nullptr && device->lan && !device->host.empty()) {
        host = QString::fromStdString(device->host).section(',', 0, 0);
    }
    if (viewer_) {
        viewer_->close();
    }
    // The monitor the Nexus window is on becomes the other computer's display.
    QScreen* screen = detail_->window()->windowHandle() != nullptr ? detail_->window()->windowHandle()->screen() : nexus::primaryScreen();
    const QSize pixels = screen->size() * screen->devicePixelRatio();
    DisplaySize size;
    if (!virtualDisplaySize(pixels.width(), pixels.height(), size)) {
        return;
    }
    const QString name = device != nullptr ? QString::fromStdString(device->name) : found->first;
    viewer_ = new DesktopViewer(session_, selected_, name, host, nullptr, true, QSize(size.width, size.height));
    connect(viewer_, &DesktopViewer::ended, this, [this](const QString& message) {
        error_->setText(L::t(message));
        error_->setVisible(!message.isEmpty());
    });
    error_->hide();
    viewer_->setGeometry(screen->geometry());
    viewer_->showFullScreen();
    viewer_->activateWindow();
}

void VirtualDisplayPage::showPlatform(const QString& platform) {
    // Painted on every render: the row's own palette hook paints its glyph back when the theme changes.
    if (peerIcon_ == nullptr) {
        return;
    }
    const qreal ratio = peerIcon_->devicePixelRatioF();
    if (platform.isEmpty()) {
        peerIcon_->setFixedSize(22, 22);
        peerIcon_->setPixmap(glyphIcon(Glyph::Screens, peerIcon_->palette().color(QPalette::WindowText), 22).pixmap(22, 22));
        return;
    }
    const int size = 30;
    QPixmap tile(QSize(size, size) * ratio);
    tile.setDevicePixelRatio(ratio);
    tile.fill(Qt::transparent);
    QPainter painter(&tile);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setPen(Qt::NoPen);
    painter.setBrush(platformColor(platform));
    const QRectF circle(0, 0, size, size);
    painter.drawEllipse(circle);
    const qreal inset = size * 0.24;
    paintPlatform(painter, platform, circle.adjusted(inset, inset, -inset, -inset), Qt::white);
    painter.end();
    peerIcon_->setFixedSize(size, size);
    peerIcon_->setPixmap(tile);
}

void VirtualDisplayPage::render() {
    const bool can = host_->canAddDisplay();
    status_->setText(!can ? L::t("A virtual display needs GNOME on Wayland.") : host_->status().isEmpty() ? L::t("Not offered as a display.") : L::t(host_->status()));
    const bool offer = !can && !waylandTarget_.isEmpty();
    const bool chosen = offer && savedSession_ == waylandTarget_;
    QString note;
    if (!waylandError_.isEmpty()) {
        note = L::t(waylandError_);
    } else if (chosen) {
        note = L::t("Wayland is chosen. It starts the next time you sign in: sign out or restart.");
    } else if (offer) {
        note = L::t("This PC runs an X11 session. Wayland can start from the next sign-in, also with automatic sign-in.");
    }
    waylandNote_->setText(note);
    waylandNote_->setVisible(!note.isEmpty());
    wayland_->setVisible(offer && !chosen);
    add_->setVisible(!host_->sharing());
    add_->setEnabled(can);
    stop_->setVisible(host_->sharing());

    std::vector<ListRow> rows;
    for (const auto& [name, offer] : offers_) {
        const TrustedRecord* record = session_->trustedRecord(offer.id);
        if (record == nullptr || record->trust != 1 || offer.id == session_->localId()) {
            continue;
        }
        const Device* live = session_->device(offer.id);
        const auto shown = presentationPlatform(record->platform, live != nullptr ? live->capabilities : std::vector<std::string>{});
        rows.push_back({offer.id, QString::fromStdString(record->name), "Wants a display", QString::fromStdString(shown)});
    }
    std::sort(rows.begin(), rows.end(), [](const ListRow& a, const ListRow& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; });
    // A direct route is up: wait long enough for the NXRD probe to hear the offer.
    if (!pendingDirect_.isEmpty() && pendingDirect_ == selected_ && directReady_ &&
        std::any_of(offers_.begin(), offers_.end(), [this](const auto& entry) { return entry.second.id == selected_; })) {
        ++directGeneration_;
        pendingDirect_.clear();
        directReady_ = false;
        error_->hide();
        const QString id = selected_;
        QTimer::singleShot(0, this, [this, id] {
            if (selected_ == id) use();
        });
    }
    // The row stays in place whether the computer asks or not, so nothing jumps when it comes and goes.
    const TrustedRecord* record = session_->trustedRecord(selected_);
    const bool asking = std::any_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; });
    if (record == nullptr || record->trust != 1) {
        peerName_->setText(L::t("No computer"));
        showPlatform({});
        peerState_->setText(L::t("Add a device on the Devices page. It shows up here when it is nearby."));
        useButton_->hide();
        return;
    }
    peerName_->setText(QString::fromStdString(record->name));
    const Device* live = session_->device(selected_);
    const std::string shown = presentationPlatform(record->platform, live != nullptr ? live->capabilities : std::vector<std::string>{});
    showPlatform(QString::fromStdString(shown));
    if (record->platform == "ios" || record->platform == "android") {
        // A phone asks from its own Nexus once Add Display is pressed here; this computer never calls it.
        const Device* device = session_->device(selected_);
        const bool online = device != nullptr && device->online;
        peerState_->setText(host_->viewerId().compare(selected_, Qt::CaseInsensitive) == 0 ? L::t("This computer's display now")
                            : !online         ? L::t("Offline")
                            : host_->sharing() ? L::t("Press Use as Display in Nexus on the phone.")
                                               : L::t("Press Add Display, then Use as Display in Nexus on the phone."));
        useButton_->hide();
        return;
    }
    const QString name = QString::fromStdString(record->name);
    if (!pendingDirect_.isEmpty() && pendingDirect_ == selected_) {
        peerState_->setText(directReady_ ? L::f("Waiting for %@ to offer itself as a display…", name) : L::t("Connecting"));
        useButton_->setText(L::t("Cancel"));
        useButton_->setVisible(true);
        return;
    }
    const bool canConnect = canDirect(live);
    peerState_->setText(asking ? L::t("Wants a display") : L::f("Waiting for %@ to offer itself as a display…", name));
    useButton_->setVisible(asking || canConnect);
    if (asking) useButton_->setText(L::t("Use as display"));
    else if (canConnect) useButton_->setText(L::t("Connect"));
}

}
