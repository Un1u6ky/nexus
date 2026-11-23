#include "VirtualDisplayPage.hpp"
#include "PrimaryScreen.hpp"

#include "DesktopHost.hpp"
#include "DesktopProbe.hpp"
#include "DesktopViewer.hpp"
#include "DisplaySize.hpp"
#include "L.hpp"
#include "Mdns.hpp"
#include "Session.hpp"
#include "WaylandSession.hpp"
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
#include <QPushButton>
#include <QScreen>
#include <QVBoxLayout>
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

    side_ = new QWidget(parent);
    auto* column = new QVBoxLayout(side_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(8);
    computers_ = new DeviceListWidget(side_);
    column->addWidget(computers_, 1);
    column->addWidget(noteLabel("This PC", side_));
    status_ = label("", side_);
    column->addWidget(status_);
    column->addWidget(noteLabel("Refresh rate", side_));
    rate_ = new QComboBox(side_);
    rate_->addItems({L::t("60 Hz"), L::t("120 Hz")});
    rate_->setCurrentIndex(virtualDisplayRate(saved) == 120 ? 1 : 0);
    column->addWidget(rate_);
    add_ = accentButton("Add display", side_);
    stop_ = button("Stop", side_);
    column->addWidget(add_);
    column->addWidget(stop_);
    // GNOME makes a new monitor only on Wayland. In an X11 session, the person can pick Wayland
    // for the next sign-in here, also when they sign in automatically and never see the choice.
    waylandNote_ = noteLabel("", side_);
    waylandNote_->hide();
    column->addWidget(waylandNote_);
    wayland_ = button("Use Wayland from the next sign-in", side_);
    wayland_->hide();
    column->addWidget(wayland_);
    connect(wayland_, &QPushButton::clicked, this, &VirtualDisplayPage::switchToWayland);

    detail_ = new QStackedWidget(parent);
    detail_->addWidget(emptyState("Virtual display", "Select a computer that wants an extra display, or add a display to this PC.", detail_));
    auto* panel = new QWidget(detail_);
    auto* panelColumn = new QVBoxLayout(panel);
    panelColumn->setContentsMargins(0, 0, 0, 0);
    panelColumn->setSpacing(12);
    peerName_ = pageTitle("", panel);
    panelColumn->addWidget(peerName_);
    panelColumn->addWidget(noteLabel("This screen fills with the other computer's new display. Press Ctrl+Alt+Shift+D to leave.", panel));
    auto* useButton = accentButton("Use as display", panel);
    panelColumn->addWidget(useButton, 0, Qt::AlignLeft);
    error_ = errorLabel(panel);
    panelColumn->addWidget(error_);
    panelColumn->addStretch();
    detail_->addWidget(panel);

    connect(computers_, &DeviceListWidget::picked, this, [this](const QString& id) {
        selected_ = id;
        render();
    });
    connect(useButton, &QPushButton::clicked, this, &VirtualDisplayPage::use);
    connect(add_, &QPushButton::clicked, this, [this] { host_->share(rate()); });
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
        rows.push_back({offer.id, QString::fromStdString(record->name), "Wants a display", QString::fromStdString(record->platform)});
    }
    std::sort(rows.begin(), rows.end(), [](const ListRow& a, const ListRow& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; });
    if (std::none_of(rows.begin(), rows.end(), [this](const ListRow& row) { return row.id == selected_; })) {
        selected_.clear();
    }
    computers_->setRows(rows, selected_);
    detail_->setCurrentIndex(selected_.isEmpty() ? 0 : 1);
    for (const auto& row : rows) {
        if (row.id == selected_) peerName_->setText(row.name);
    }
}

}
