#include "MainWindow.hpp"

#include "UninstallDialog.hpp"
#include "SystemClipboard.hpp"

#include "DesktopEntry.hpp"
#include "DeviceList.hpp"
#include "ExtraPackages.hpp"
#include "L.hpp"
#include "Page.hpp"
#include "SendDialog.hpp"
#include "Session.hpp"
#include "Sidebar.hpp"
#include "TrustSections.hpp"
#include "ui/Ui.hpp"
#include "ui/WindowChrome.hpp"

#include "AudioPage.hpp"
#include "ByteFormat.hpp"
#include "CalendarPage.hpp"
#include "CallsPage.hpp"
#include "CameraPage.hpp"
#include "ClipboardPage.hpp"
#include "DevicesPage.hpp"
#include "SplashView.hpp"
#include "ContactsPage.hpp"
#include "DesktopPage.hpp"
#include "Direct.hpp"
#include "DeviceApproval.hpp"
#include "DevicePage.hpp"
#include "FilePage.hpp"
#include "FindPage.hpp"
#include "HandoffPage.hpp"
#include "Mdns.hpp"
#include "NotificationsPage.hpp"
#include "AppUpdater.hpp"
#include "PhoneMedia.hpp"
#include "PhotosPage.hpp"
#include "PointerPage.hpp"
#include "PresenceCenter.hpp"
#include "QuietPage.hpp"
#include "RemotePage.hpp"
#include "SoundPage.hpp"
#include "VirtualDisplayPage.hpp"
#include "WebPage.hpp"
#include "WebRuntime.hpp"

#include <QApplication>
#include <QCloseEvent>
#include <QClipboard>
#include <QComboBox>
#include <QDesktopServices>
#include <QDialog>
#include <QFileDialog>
#include <QFile>
#include <QFileInfo>
#include <QHBoxLayout>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLabel>
#include <QMessageBox>
#include <QProgressBar>
#include <QLineEdit>
#include <QListWidget>
#include <QMenu>
#include <QProcess>
#include <QPushButton>
#include <QSaveFile>
#include <QScrollArea>
#include <QSignalBlocker>
#include <QStackedWidget>
#include <QStyle>
#include <QSysInfo>
#include <QSystemTrayIcon>
#include <QTimer>
#include <QUrl>
#include <QUrlQuery>
#include <QVBoxLayout>

#include <algorithm>
#include <cmath>
#include <memory>

namespace nexus {

namespace {

const std::map<QString, QString> kSectionTitles = {
    {"devices", "Devices"},
    {"share", "Share"},
    {"screen", "Screen"},
    {"phone", "Phone"},
    {"media", "Media"},
    {"web", "Nexus Web"},
    {"settings", "Settings"},
};

QLabel* settingsIcon(Glyph glyph, QPalette::ColorRole color, int size, QWidget* parent) {
    auto* icon = new QLabel(parent);
    icon->setFixedSize(size, size);
    icon->setAttribute(Qt::WA_TransparentForMouseEvents);
    const auto paint = [icon, glyph, color, size] {
        icon->setPixmap(glyphIcon(glyph, icon->palette().color(color), size).pixmap(size, size));
    };
    paint();
    onPaletteChange(icon, paint);
    return icon;
}

bool isPhone(const std::string& platform) {
    return platform == "ios" || platform == "android";
}

}

MainWindow::MainWindow(Session* session, QWidget* parent) : QMainWindow(parent), session_(session) {
    setWindowTitle("Nexus");
    setWindowIcon(QIcon(":/nexus/logo.png"));
    resize(1180, 800);
    setMinimumSize(880, 600);
    loadSections();

    // With our own title bar the window has its own edge, which resizes it; see changeEvent.
    ResizeFrame* edge = ownsDecoration() ? new ResizeFrame(this) : nullptr;
    QWidget* root = edge != nullptr ? edge : new QWidget(this);
    setCentralWidget(root);
    auto* rootLayout = new QHBoxLayout(root);
    const int band = edge != nullptr ? edge->band() : 0;
    rootLayout->setContentsMargins(band, band, band, band);
    frame_ = rootLayout;
    edge_ = edge;
    rootLayout->setSpacing(0);

    // The sections and My devices on the left; the page takes all the room to their right.
    sidebar_ = new Sidebar(root);
    rootLayout->addWidget(sidebar_);
    if (edge_ != nullptr) {
        edge_->setSplit(sidebar_);
    }

    auto* content = new QWidget(root);
    // Opaque, like the page behind it: with a transparent area the pixels of a page shown before came back
    // where a hover repainted only part of the window.
    content->setObjectName("detailArea");
    content->setAttribute(Qt::WA_StyledBackground);
    auto* column = new QVBoxLayout(content);
    // No top margin of the page itself: the header takes that room, so all of the top of the window moves it.
    column->setContentsMargins(28, 0, 24, 0);
    column->setSpacing(12);
    rootLayout->addWidget(content, 1);

    findBar_ = new QFrame(content);
    findBar_->setObjectName("infoBar");
    auto* findRow = new QHBoxLayout(findBar_);
    findRow->setContentsMargins(14, 8, 8, 8);
    findRow->addWidget(label("This PC is playing a sound.", findBar_), 1);
    auto* stopFind = button("Stop", findBar_);
    findRow->addWidget(stopFind);
    findBar_->hide();
    column->addWidget(findBar_);
    connect(stopFind, &QPushButton::clicked, this, &MainWindow::stopFindRequested);

    // The big title on the left, the section's one device menu on the right, and on Wayland the window buttons:
    // the header is the title bar there, and it moves the window.
    auto* headerBar = new QWidget(content);
    auto* header = new QHBoxLayout(headerBar);
    header->setContentsMargins(0, 18, 0, 4);
    header->setSpacing(12);
    title_ = pageTitle("", headerBar);
    title_->setWordWrap(false);
    header->addWidget(title_, 1);
    menu_ = new DeviceMenu(headerBar);
    header->addWidget(menu_, 0, Qt::AlignVCenter);
    column->addWidget(headerBar);
    if (ownsDecoration()) {
        new WindowChrome(this);
        header->addSpacing(6);
        header->addWidget(new WindowButtons(this, headerBar), 0, Qt::AlignVCenter);
        WindowChrome::markDrag(headerBar);
        WindowChrome::markDrag(sidebar_);
    }
    connect(menu_, &DeviceMenu::picked, this, &MainWindow::pickDevice);

    // The section's tabs as an AdwViewSwitcher, and under Phone data a second row.
    for (TabBar* tabs : {&tabs_, &dataTabs_}) {
        tabs->bar = new QWidget(content);
        tabs->row = new QHBoxLayout(tabs->bar);
        tabs->row->setContentsMargins(0, 0, 0, 0);
        tabs->row->setSpacing(4);
        tabs->row->addStretch();
        column->addWidget(tabs->bar);
    }
    tabs_.bar->setObjectName("viewSwitcher");
    if (ownsDecoration()) {
        // The free room around the tabs moves the window too; a tab itself is a button and takes the press.
        WindowChrome::markDrag(tabs_.bar);
        WindowChrome::markDrag(dataTabs_.bar);
    }
    dataTabs_.bar->setObjectName("dataSwitcher");

    details_ = new QStackedWidget(content);
    column->addWidget(details_, 1);

    presence_ = new PresenceCenter(session_, this);

    auto* mdns = new Mdns(this);
    auto* media = new PhoneMedia(session_, this);
    media_ = media;
    auto* find = new FindPage(session_, this);
    find->directBusy = [this] { return updateWouldInterrupt() || (desktopPage_ && desktopPage_->viewing()) || (virtualPage_ && virtualPage_->viewing()); };
    auto connectDirect = [find](const QString& id, std::function<void(bool)> done) {
        if (auto* link = find->direct()) link->connectRoute(id, std::move(done));
        else done(false);
    };
    auto cancelDirect = [find](const QString& id) {
        if (auto* link = find->direct()) link->cancelConnect(id);
    };
    session_->pairOverBluetooth = [find](const QString& id, bool refresh, std::function<void(bool)> done) {
        if (auto* link = find->direct()) link->pair(id, std::move(done), refresh);
        else done(false);
    };
    media->connectDirect = connectDirect;
    media->cancelDirect = cancelDirect;
    auto* contacts = new ContactsPage(session_, this);
    contacts->canOpenCalls = [this] { return allowsPath("phone/calls"); };
    auto* remote = new RemotePage(session_, this);
    auto* quiet = new QuietPage(session_, this);
    quiet->sendBluetooth = [find](const auto& id, const auto& packet) { find->sendQuiet(id, packet); };
    quiet->clearBluetooth = [find] { find->clearQuiet(); };
    find->receiveQuiet = [quiet](const auto& packet) { return quiet->receiveBluetooth(packet); };
    auto* web = new WebPage(session_, this);
    notifications_ = new NotificationsPage(session_, this);
    // Device info and Find are no pages of their own any more: the Devices section uses them.
    devicePage_ = new DevicePage(session_, this);
    devicePage_->detail()->hide();
    find->detail()->hide();
    // Find is no page now, but its render starts the Bluetooth radio: this computer's advertisement and the
    // listening that finds the others nearby. Without it Linux was seen and saw others only over the LAN.
    connect(session_, &Session::changed, find, &FindPage::render);
    devicesPage_ = new DevicesPage(session_, presence_, devicePage_, find, this);
    devicesPage_->canOpenTab = [this](const QString& path) { return allowsPath(path); };
    calls_ = new CallsPage(session_, notifications_, this);
    auto* soundPage = new SoundPage(session_, this);
    virtualPage_ = new VirtualDisplayPage(session_, mdns, this);
    const std::vector<Page*> all = {
        devicesPage_,
        new FilePage(session_, this),
        new ClipboardPage(session_, this),
        new HandoffPage(session_, this),
        desktopPage_ = new DesktopPage(session_, mdns, this),
        virtualPage_,
        pointerPage_ = new PointerPage(session_, mdns, this),
        notifications_,
        calls_,
        new CameraPage(session_, media, this),
        audioPage_ = new AudioPage(session_, media, this),
        soundPage,
        new PhotosPage(session_, this),
        contacts,
        new CalendarPage(session_, this),
    };
    for (Page* page : all) {
        addPage(page);
    }
    desktopPage_->connectDirect = connectDirect;
    desktopPage_->cancelDirect = cancelDirect;
    virtualPage_->connectDirect = connectDirect;
    virtualPage_->cancelDirect = cancelDirect;
    webRuntime_ = new WebRuntime(session_,
        [this](const std::int16_t* samples, std::size_t count) {
            if (audioPage_ != nullptr) audioPage_->pushWebMicrophone(samples, count);
        },
        [this] {
            if (audioPage_ != nullptr) audioPage_->resetWebMicrophone();
        },
        [soundPage](std::function<void(std::uint64_t, const std::uint8_t*, std::size_t)> samples, std::function<void(QString)> failed) {
            if (soundPage != nullptr) soundPage->startWebSound(std::move(samples), std::move(failed));
        },
        [soundPage](bool on) {
            if (soundPage != nullptr) soundPage->setWebMute(on);
        },
        [soundPage] {
            if (soundPage != nullptr) soundPage->stopWebSound();
        },
        this);
    // Quiet mode sits at the top of Phone › Notifications, remote control in Settings; Nexus Web has its own section above them.
    notifications_->addGroup("Quiet mode", quiet->detail());
    connect(session_, &Session::changed, quiet, &QuietPage::render);
    connect(session_, &Session::featureArrived, this, [this](const QString& peer, const QString& feature, const QString& json) {
        if (feature == "device-control" || feature == "media-control") {
            const QJsonObject message = QJsonDocument::fromJson(json.toUtf8()).object();
            if (message.value("kind").toString() == "state" && peer != session_->localId()) {
                session_->sendFeature(session_->localId(), json);
                return;
            }
        }
        if (feature != "camera" || media_ == nullptr) return;
        if (!session_->allows(DevicePermissions::Kind::Remote, peer)) return;
        const QJsonObject message = QJsonDocument::fromJson(json.toUtf8()).object();
        const QString kind = message.value("kind").toString();
        if (kind == "web-open") {
            const bool camera = message.value("camera").toBool();
            const bool microphone = message.value("microphone").toBool();
            if (!camera && !microphone) return;
            media_->receiveWeb(peer, camera, microphone);
        } else if (kind == "web-stop") {
            media_->stopWeb(peer);
        }
    });
    media_->webRelay = [this](const QString& id) { return webRuntime_ != nullptr && webRuntime_->relaysMediaTo(id); };
    settings_ = buildSettings(remote);
    details_->addWidget(settings_);
    web_ = web;
    QScrollArea* webScroll = nullptr;
    QVBoxLayout* webColumn = scrollColumn(webScroll, details_);
    webScroll->setObjectName("web");
    webColumn->addWidget(web->detail());
    webColumn->addStretch();
    details_->addWidget(webScroll);
    webHost_ = webScroll;

    connect(find, &FindPage::playingChanged, this, &MainWindow::setFindPlaying);
    // Lock when away hears the phone over Bluetooth, and an iPhone also while it is connected for its notifications.
    find->onSignal = [this](const QString& id, int rssi) { presence_->heard(id, rssi); };
    find->setWatch(presence_->awayOn());
    connect(presence_, &PresenceCenter::awayChanged, find, &FindPage::setWatch);
    presence_->connectedOtherwise = [this](const QString& phoneId) {
        const Device* device = session_->device(phoneId);
        const TrustedRecord* record = session_->trustedRecord(phoneId);
        const std::string platform = device != nullptr ? device->platform : record != nullptr ? record->platform : std::string();
        return platform == "ios" && notifications_->iphoneConnected();
    };
    // An iPhone paired for its notifications is heard under its own BlueZ path whatever address it
    // advertises from, also while Nexus on it is in the background.
    find->signalOwner = [this](const QString& path) {
        const QString phone = presence_->awayPhone();
        if (phone.isEmpty() || path.isEmpty() || path != notifications_->iphoneDevicePath()) {
            return QString();
        }
        const Device* device = session_->device(phone);
        const TrustedRecord* record = session_->trustedRecord(phone);
        const std::string platform = device != nullptr ? device->platform : record != nullptr ? record->platform : std::string();
        return platform == "ios" ? phone : QString();
    };
    presence_->beforeLock = [] {
        bool closed = false;
        for (int guard = 0; guard < 10; ++guard) {
            QWidget* popup = QApplication::activePopupWidget();
            if (popup == nullptr) {
                break;
            }
            popup->close();
            closed = true;
        }
        if (QWidget* grabber = QWidget::mouseGrabber()) {
            grabber->releaseMouse();
            closed = true;
        }
        if (QWidget* grabber = QWidget::keyboardGrabber()) {
            grabber->releaseKeyboard();
            closed = true;
        }
        return closed;
    };
    connect(presence_, &PresenceCenter::changed, this, &MainWindow::renderAway);
    // The pointer's arrangement travels in the presence message, so both computers agree on it, also while
    // the shared pointer is off. Fields pointerSide and pointerStamp, as on the Mac and Windows.
    presence_->decorate = [this](const QString& peerId, QJsonObject& message) {
        const PointerPlace place = pointerPage_->place();
        if (place.stamp > 0 && pointerPage_->placeReceiver(peerId)) {
            message.insert("pointerSide", QString::fromStdString(sideWire(place.side)));
            message.insert("pointerStamp", static_cast<double>(place.stamp));
        }
    };
    connect(presence_, &PresenceCenter::stateHeard, this, [this](const QString& peerId, const QJsonObject& message) {
        const QJsonValue stamp = message.value("pointerStamp");
        if (message.value("pointerSide").isString() && stamp.isDouble() && stamp.toDouble() > 0 && stamp.toDouble() <= 4294967295.0) {
            pointerPage_->placeHeard(peerId, message.value("pointerSide").toString(), static_cast<std::uint32_t>(stamp.toDouble()));
        }
    });
    connect(pointerPage_, &PointerPage::placeChosen, presence_, &PresenceCenter::announce);
    connect(this, &MainWindow::stopFindRequested, find, &FindPage::stopFromHere);
    connect(contacts, &ContactsPage::callRequested, this, [this](const QString& number, const QString& name) {
        if (allowsPath("phone/calls")) {
            showPath("phone/calls");
            calls_->dial(number, name);
        }
    });
    // New notifications are counted on Phone.
    connect(notifications_, &NotificationsPage::unreadChanged, this, [this](int count) { sidebar_->setBadge("phone", count); });
    connect(devicePage_, &DevicePage::detailsChanged, this, &MainWindow::renderSidebar);
    connect(sidebar_, &Sidebar::sectionChosen, this, &MainWindow::showSection);
    connect(sidebar_, &Sidebar::deviceChosen, this, [this](const QString& id) {
        showSection("devices");
        devicesPage_->openDevice(id);
    });
    connect(devicesPage_, &DevicesPage::pageChanged, this, [this](const QString& id) {
        if (section_ == "devices") {
            sidebar_->setCurrent("devices", id);
        }
    });
    // A tile on a device's page opens a tab of another section with that device chosen there.
    connect(devicesPage_, &DevicesPage::openTab, this, [this](const QString& path, const QString& id) {
        if (allowsPath(path)) {
            memory_.devices[path.section('/', 0, 0).toStdString()] = id.toStdString();
            showPath(path);
        }
    });

    connect(session_, &Session::changed, this, &MainWindow::render);
    connect(session_, &Session::pairingRequested, this, &MainWindow::askPairing);
    connect(session_, &Session::pairingCode, this, &MainWindow::showPairingCode);
    connect(session_, &Session::pairingEnded, this, [this](const QString& id) {
        if (codeDialog_ && codeDevice_ == id) {
            codeDialog_->close();
        }
    });
    connect(session_, &Session::transferRequested, this, [this](const QString& id, const QString& name, const QString&, quint64 bytes) {
        if (offers_.add({id.toStdString(), name.toStdString(), bytes})) {
            showOffer();
        }
    });
    connect(session_, &Session::transferEnded, this, [this](const QString& id) {
        // Withdrawn by the sender, or failed: its question goes, and nothing is answered for it.
        if (offers_.drop(id.toStdString()) && offerBox_) {
            offerBox_->close();
        }
        showOffer();
    });
    renderVisibility();
    renderSidebar();
    showSection("devices");
}

void MainWindow::loadSections() {
    QFile file(Session::dataDirectory() + "/window-sections.txt");
    if (file.open(QIODevice::ReadOnly)) {
        memory_ = readSections(file.readAll().toStdString());
    }
}

void MainWindow::saveSections() const {
    QSaveFile file(Session::dataDirectory() + "/window-sections.txt");
    if (file.open(QIODevice::WriteOnly)) {
        const auto state = QByteArray::fromStdString(writeSections(memory_));
        if (file.write(state) == state.size()) {
            file.commit();
        }
    }
}

void MainWindow::addPage(Page* page) {
    pages_.push_back(page);
    hostOf(page->section(), page->tab(), page->dataTab());
    QVBoxLayout* column = columns_.at(page->section() + "/" + page->tab() + "/" + page->dataTab());
    page->detail()->setParent(column->parentWidget());
    if (page->section() == "media") {
        column->addWidget(page->detail());
        return;
    }
    // A page alone fills the tab.
    column->insertWidget(column->count() - 1, page->detail(), 1);
}

QWidget* MainWindow::hostOf(const QString& section, const QString& tab, const QString& data) {
    const QString key = section + "/" + tab + "/" + data;
    const auto found = hosts_.find(key);
    if (found != hosts_.end()) {
        return found->second;
    }
    // Media tabs use the same boxed list and scroll as other grouped settings.
    QWidget* host = nullptr;
    QVBoxLayout* column = nullptr;
    if (section == "media") {
        QScrollArea* scroll = nullptr;
        QVBoxLayout* page = scrollColumn(scroll, details_);
        page->addWidget(boxedList(column));
        if (tab == "camera" || tab == "microphone") {
            auto* note = noteLabel("Camera and microphone share one session: stopping one leaves the other running.");
            mediaSessionNotes_.push_back(note);
            page->addWidget(note);
        }
        page->addStretch();
        host = scroll;
    } else {
        host = new QWidget(details_);
        column = new QVBoxLayout(host);
        column->setContentsMargins(0, 0, 0, 0);
        column->addStretch(0);
    }
    details_->addWidget(host);
    hosts_[key] = host;
    columns_[key] = column;
    return host;
}

std::vector<Page*> MainWindow::pagesOn(const QString& section, const QString& tab, const QString& data) const {
    std::vector<Page*> found;
    for (Page* page : pages_) {
        if (page->section() == section && page->tab() == tab && page->dataTab() == data && (section == "devices" || memory_.featureEnabled(page->featureKey().toStdString()))) {
            found.push_back(page);
        }
    }
    return found;
}

void MainWindow::setFindPlaying(bool playing) {
    findBar_->setVisible(playing);
}

bool MainWindow::allowsPath(const QString& path) const {
    const auto parts = path.split('/', Qt::SkipEmptyParts);
    const auto section = parts.value(0);
    if (!kSectionTitles.count(section) || !memory_.showsSection(section.toStdString())) {
        return false;
    }
    return parts.size() == 1 || section == "devices" || section == "settings"
        || memory_.allows(section.toStdString(), parts.value(1).toStdString(), parts.value(2).toStdString());
}

void MainWindow::renderVisibility() {
    for (const auto& section : {"share", "screen", "phone", "media"}) {
        sidebar_->setSectionVisible(section, memory_.showsSection(section));
    }
    for (auto* page : pages_) {
        if (page->section() == "devices") {
            continue;
        }
        const bool visible = memory_.allows(page->section().toStdString(), page->tab().toStdString(), page->featureKey().toStdString());
        page->detail()->setVisible(visible);
    }
    const bool shared = memory_.allows("media", "camera") && memory_.allows("media", "microphone");
    for (auto* note : mediaSessionNotes_) {
        note->setVisible(shared);
    }
}

void MainWindow::showPath(const QString& path) {
    const QStringList parts = path.split('/', Qt::SkipEmptyParts);
    const QString section = parts.value(0);
    if (!allowsPath(path)) {
        return;
    }
    if (section == "devices") {
        showSection(section);
        if (parts.value(1) == "+") {
            devicesPage_->showHome();
            devicesPage_->expandAll();
        } else if (parts.size() > 1) {
            devicesPage_->openDevice(parts.value(1));
        } else {
            devicesPage_->showHome();
        }
        return;
    }
    if (parts.size() > 1 && section != "settings") {
        memory_.tabs[section.toStdString()] = parts.value(1).toStdString();
        if (parts.value(1) == "data" && parts.size() > 2) {
            memory_.data = parts.value(2).toStdString();
        }
        saveSections();
    }
    showSection(section);
    if (section == "settings" && parts.size() > 1) {
        if (auto* page = settings_->findChild<QScrollArea*>(parts.value(1), Qt::FindDirectChildrenOnly)) {
            settings_->setCurrentWidget(page);
        }
    }
}

void MainWindow::showSection(const QString& section) {
    if (!kSectionTitles.count(section) || !memory_.showsSection(section.toStdString())) {
        return;
    }
    const bool again = section_ == section;
    section_ = section;
    if (section_ == "settings") {
        settings_->setCurrentIndex(0);
        saveFolder_->setText(session_->saveDir());
    }
    // The Devices section opens on its list; pressing it again from a device's page goes back too.
    if (section_ == "devices" && (!again || !devicesPage_->openId().isEmpty())) {
        devicesPage_->showHome();
    }
    devicesPage_->setOnScreen(section_ == "devices");
    renderFrame();
}

void MainWindow::showSettings() {
    showSection("settings");
}

QString MainWindow::currentTab() const {
    if (section_ == "devices") {
        return "home";
    }
    return QString::fromStdString(tabOf(memory_, section_.toStdString()));
}

QString MainWindow::currentData() const {
    return section_ == "phone" && currentTab() == "data" ? QString::fromStdString(dataOf(memory_)) : QString();
}

void MainWindow::fillTabs(TabBar& tabs, const std::vector<SectionTab>& list, const QString& current, bool data) {
    QString key = current;
    for (const auto& tab : list) {
        key += '\n' + QString::fromStdString(tab.key);
    }
    tabs.bar->setVisible(!list.empty());
    if (key == tabs.shown) {
        return;
    }
    const bool sameTabs = !tabs.shown.isEmpty() && tabs.shown.section('\n', 1) == key.section('\n', 1);
    tabs.shown = key;
    if (!sameTabs) {
        for (auto& [name, button] : tabs.buttons) {
            delete button;
        }
        tabs.buttons.clear();
        for (const auto& tab : list) {
            auto* item = new QPushButton(L::t(QString::fromStdString(tab.name)), tabs.bar);
            item->setObjectName(data ? "dataTab" : "viewTab");
            item->setCheckable(true);
            item->setCursor(Qt::PointingHandCursor);
            const QString tabKey = QString::fromStdString(tab.key);
            connect(item, &QPushButton::clicked, this, [this, tabKey, data] {
                if (data) {
                    memory_.data = tabKey.toStdString();
                    saveSections();
                } else {
                    memory_.tabs[section_.toStdString()] = tabKey.toStdString();
                    saveSections();
                }
                renderFrame();
            });
            tabs.row->insertWidget(tabs.row->count() - 1, item);
            tabs.buttons.emplace_back(tabKey, item);
        }
    }
    for (auto& [name, button] : tabs.buttons) {
        button->setChecked(name == current);
    }
}

std::vector<MenuEntry> MainWindow::menuEntries(Pick pick, bool files) const {
    std::vector<MenuEntry> entries;
    if (pick == Pick::None) {
        return entries;
    }
    // Only the confirmed devices online right now: one that goes offline leaves the menu, as on the Mac.
    const auto& devices = session_->devices();
    const auto& known = devicePage_->details();
    for (const auto& device : devices) {
        if (device.trust != 1 || !device.online) {
            continue;
        }
        const bool phone = isPhone(device.platform);
        if ((pick == Pick::Phones && !phone) || (pick == Pick::Computers && phone)) {
            continue;
        }
        if (pick == Pick::Media && !phone && std::none_of(device.capabilities.begin(), device.capabilities.end(),
                [](const std::string& feature) { return feature == "camera" || feature == "microphone" || feature == "media-streaming"; })) {
            continue;
        }
        const auto detail = known.find(device.id);
        const std::string shown = presentationPlatform(device.platform, device.capabilities, detail != known.end() ? detail->second.systemName : std::string());
        entries.push_back({QString::fromStdString(device.id), QString::fromStdString(device.name), QString::fromStdString(shown), true});
    }
    const auto byName = [](const MenuEntry& a, const MenuEntry& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; };
    std::sort(entries.begin(), entries.end(), byName);
    if (files) {
        // Files also takes unconfirmed devices nearby that can take files, after the confirmed ones.
        std::vector<MenuEntry> nearby;
        const std::string local = session_->localId().toStdString();
        for (const auto& device : devices) {
            if (device.trust == 0 && device.id != local && sendTarget(devices, device.id)) {
                const std::string shown = presentationPlatform(device.platform, device.capabilities);
                nearby.push_back({QString::fromStdString(device.id), QString::fromStdString(device.name), QString::fromStdString(shown), true});
            }
        }
        std::sort(nearby.begin(), nearby.end(), byName);
        entries.insert(entries.end(), nearby.begin(), nearby.end());
    }
    return entries;
}

void MainWindow::pickDevice(const QString& id) {
    memory_.devices[section_.toStdString()] = id.toStdString();
    saveSections();
    renderFrame();
}

void MainWindow::renderFrame(bool entered) {
    const bool settings = section_ == "settings";
    const bool web = section_ == "web";
    sidebar_->setCurrent(section_, section_ == "devices" ? devicesPage_->openId() : QString());
    title_->setText(L::t(kSectionTitles.at(section_)));
    const QString tab = currentTab();
    const QString data = currentData();
    if (desktopPage_ != nullptr && (section_ != "screen" || tab != "desktop")) desktopPage_->cancelPending();
    if (virtualPage_ != nullptr && (section_ != "screen" || tab != "display")) virtualPage_->cancelPending();
    fillTabs(tabs_, memory_.visibleTabs(section_.toStdString()), tab, false);
    fillTabs(dataTabs_, section_ == "phone" && tab == "data" ? memory_.visibleData() : std::vector<SectionTab>{}, data, true);
    if (settings || web) {
        menu_->hide();
        details_->setCurrentWidget(settings ? static_cast<QWidget*>(settings_) : webHost_);
        if (web && entered && web_ != nullptr) {
            web_->render();
            web_->shown();
        }
        update();
        return;
    }
    const std::vector<Page*> pages = pagesOn(section_, tab, data);
    // The menu lists what the tab's pages ask for; a tab whose pages need no device has none.
    Pick pick = Pick::None;
    for (Page* page : pages) {
        if (page->pick() != Pick::None) {
            pick = page->pick();
        }
    }
    const auto entries = menuEntries(pick, section_ == "share" && tab == "files");
    std::vector<MenuDevice> listed;
    for (const auto& entry : entries) {
        listed.push_back({entry.id.toStdString(), entry.online});
    }
    const auto saved = memory_.devices.find(section_.toStdString());
    const QString chosen = QString::fromStdString(chooseDevice(listed, saved == memory_.devices.end() ? std::string() : saved->second));
    // With nobody online the menu goes away.
    menu_->setVisible(pick != Pick::None && !entries.empty());
    menu_->setEntries(entries, chosen);
    details_->setCurrentWidget(hostOf(section_, tab, data));
    for (Page* page : pages) {
        page->select(page->pick() == Pick::None ? QString() : chosen);
        if (entered) {
            page->render();
            page->shown();
        }
    }
    // The tabs and the menu come and go with the section: draw the whole window again, not only what changed.
    update();
}

void MainWindow::renderSidebar() {
    sidebar_->setDeviceName(session_->deviceName());
    const TrustSections sections = trustSections(session_->devices(), session_->trusted(), session_->localId().toStdString());
    sidebar_->setBadge("devices", static_cast<int>(sections.waiting.size()));
    std::vector<SidebarDevice> rows;
    const auto& details = devicePage_->details();
    for (const auto& device : session_->devices()) {
        if (device.trust != 1) {
            continue;
        }
        const auto detail = details.find(device.id);
        const std::string shown = presentationPlatform(device.platform, device.capabilities, detail != details.end() ? detail->second.systemName : std::string());
        SidebarDevice row{QString::fromStdString(device.id), QString::fromStdString(device.name), QString::fromStdString(shown), device.online, {}};
        if (detail != details.end() && detail->second.percent >= 0) {
            row.battery = QString("%1%").arg(detail->second.percent);
        }
        rows.push_back(row);
    }
    std::sort(rows.begin(), rows.end(), [](const SidebarDevice& a, const SidebarDevice& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; });
    sidebar_->setDevices(rows);
}

void MainWindow::showOffer() {
    const auto& offer = offers_.shown();
    if (offerBox_ || !offer) {
        return;
    }
    raiseWindow();
    const QString id = QString::fromStdString(offer->id);
    auto* box = new QMessageBox(
        QMessageBox::Question,
        L::t("Incoming file"),
        QString::fromStdString(offer->name) + "\n" + QString::fromStdString(formatBytes(offer->bytes)) + "\n\n" + L::f("Save to %@", session_->saveDir()),
        QMessageBox::Yes | QMessageBox::No,
        this);
    box->setDefaultButton(QMessageBox::No);
    box->setAttribute(Qt::WA_DeleteOnClose);
    offerBox_ = box;
    connect(box, &QMessageBox::finished, this, [this, box, id](int) {
        // Only the offer still on screen is answered: a withdrawn one was dropped before its box closed.
        if (offers_.shown() && offers_.shown()->id == id.toStdString()) {
            session_->answerTransfer(id, box->clickedButton() == box->button(QMessageBox::Yes));
            offers_.drop(id.toStdString());
        }
        offerBox_ = nullptr;
        QTimer::singleShot(0, this, &MainWindow::showOffer);
    });
    box->open();
}

void MainWindow::start(bool hidden, bool tray, bool quiet) {
    hidden_ = hidden;
    trayWanted_ = tray;
    // The launch animation covers the window before it first shows, so no empty light frame comes first.
    if (splash_.take(hidden_ || !tray, quiet)) {
        showSplash();
    }
    if (!trayWanted_) {
        show();
        return;
    }
    if (!hidden_) {
        show();
    }
    waitForTray(30);
}

void MainWindow::showSplash(double freezeAt) {
    auto* splash = new SplashView(this, SplashView::animationsOff());
    if (freezeAt >= 0) {
        splash->freeze(freezeAt);
    }
    splash->show();
    splash->raise();
}

// At sign-in the tray of the desktop may come up a few seconds after Nexus.
void MainWindow::waitForTray(int attempts) {
    buildTray();
    if (tray_ != nullptr) {
        return;
    }
    if (attempts <= 0) {
        if (hidden_ && !isVisible()) {
            show();
        }
        return;
    }
    QTimer::singleShot(1000, this, [this, attempts] { waitForTray(attempts - 1); });
}

void MainWindow::renderAway() {
    if (awayOn_ == nullptr || !awayOn_->isVisible()) {
        return;
    }
    syncingAway_ = true;
    awayOn_->setChecked(presence_->awayOn());
    const auto phones = presence_->phones();
    QString chosen = presence_->awayPhone();
    if (chosen.isEmpty() && !phones.empty()) {
        chosen = phones.front().id;
    }
    awayPhone_->clear();
    for (const auto& phone : phones) {
        awayPhone_->addItem(phone.name, phone.id);
    }
    awayPhone_->setCurrentIndex(std::max(0, awayPhone_->findData(chosen)));
    awayPhone_->setEnabled(presence_->awayOn() && !phones.empty());
    syncingAway_ = false;
    QString text;
    if (phones.empty()) {
        text = L::t("Confirm a phone first.");
    } else if (presence_->awayOn()) {
        const auto signal = presence_->signal();
        const auto quiet = presence_->quiet();
        text = signal ? L::f("Signal: %@ dBm", static_cast<int>(std::lround(*signal)))
            : presence_->linked() ? L::t("Connected over Bluetooth, no signal heard")
            : quiet ? L::f("Not heard for %lld s", *quiet)
            : L::t("Not heard yet");
    }
    awaySignal_->setText(text);
    awaySignal_->setVisible(!text.isEmpty());
}

void MainWindow::raiseWindow() {
    show();
    setWindowState((windowState() & ~Qt::WindowMinimized) | Qt::WindowActive);
    raise();
    activateWindow();
}

void MainWindow::open(const QStringList& arguments) {
    QStringList files;
    for (const QString& argument : arguments) {
        if (argument.startsWith("tel:", Qt::CaseInsensitive) || argument.startsWith("sms:", Qt::CaseInsensitive)) {
            raiseWindow();
            if (allowsPath("phone/calls")) {
                showPath("phone/calls");
                calls_->openLink(argument);
            }
            return;
        }
        if (QFileInfo::exists(argument)) {
            files << QFileInfo(argument).absoluteFilePath();
        }
    }
    if (files.isEmpty()) {
        raiseWindow();
        return;
    }
    // Share with Nexus from the file manager: pick the device, the files go there.
    auto* dialog = new SendDialog(session_, files);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->show();
    dialog->raise();
    dialog->activateWindow();
}

void MainWindow::buildTray() {
    if (tray_ != nullptr || !QSystemTrayIcon::isSystemTrayAvailable()) {
        return;
    }
    tray_ = new QSystemTrayIcon(QIcon(":/nexus/tray.png"), this);
    tray_->setToolTip("Nexus");
    auto* menu = new QMenu(this);
    connect(menu->addAction(L::t("Open")), &QAction::triggered, this, &MainWindow::raiseWindow);
    connect(menu->addAction(L::t("Send files")), &QAction::triggered, this, [this] {
        const QStringList paths = QFileDialog::getOpenFileNames(nullptr, L::t("Send files"));
        if (!paths.isEmpty()) {
            open(paths);
        }
    });
    menu->addSeparator();
    connect(menu->addAction(L::t("Exit")), &QAction::triggered, this, [this] {
        quitting_ = true;
        QApplication::quit();
    });
    tray_->setContextMenu(menu);
    connect(tray_, &QSystemTrayIcon::activated, this, [this](QSystemTrayIcon::ActivationReason reason) {
        if (reason == QSystemTrayIcon::Trigger || reason == QSystemTrayIcon::DoubleClick) {
            raiseWindow();
        }
    });
    tray_->show();
}

void MainWindow::changeEvent(QEvent* event) {
    QMainWindow::changeEvent(event);
    // Our own title bar: the window edge band, none while maximized.
    if (event->type() == QEvent::WindowStateChange && edge_ != nullptr) {
        const int band = edge_->band();
        frame_->setContentsMargins(band, band, band, band);
        edge_->update();
    }
}

void MainWindow::closeEvent(QCloseEvent* event) {
    // With a tray icon the window only hides: files, the clipboard, and notifications keep coming.
    if (tray_ != nullptr && tray_->isVisible() && !quitting_) {
        hide();
        event->ignore();
        return;
    }
    QMainWindow::closeEvent(event);
    // No tray to hide into: closing the window ends Nexus.
    quitting_ = true;
    QApplication::quit();
}

QStackedWidget* MainWindow::buildSettings(RemotePage* remote) {
    auto* stack = new QStackedWidget(details_);
    QScrollArea* scroll = nullptr;
    auto* general = scrollColumn(scroll, stack);
    general->setSpacing(6);
    stack->addWidget(scroll);

    QVBoxLayout* basic = nullptr;
    general->addWidget(boxedList(basic));
    const auto addBasic = [basic](QFrame* row) {
        row->setObjectName("listRow");
        if (basic->count() > 0) {
            separate(row);
        }
        basic->addWidget(row);
    };

    const auto category = [stack](QVBoxLayout* rows, const QString& key, const QString& title, Glyph glyph,
                                  QLabel* status = nullptr, QWidget* backPage = nullptr) {
        QScrollArea* page = nullptr;
        auto* column = scrollColumn(page, stack);
        page->setObjectName(key);
        auto* back = button(backPage ? "About" : "Back to Settings");
        connect(back, &QPushButton::clicked, stack, [stack, backPage] {
            stack->setCurrentWidget(backPage ? backPage : stack->widget(0));
        });
        column->addWidget(back, 0, Qt::AlignLeft);
        column->addWidget(sectionTitle(title));
        stack->addWidget(page);

        auto* open = button("");
        open->setObjectName("settingsLink");
        open->setAccessibleName(L::t(title));
        open->setMinimumHeight(43);
        auto* line = new QHBoxLayout(open);
        line->setContentsMargins(12, 4, 12, 4);
        line->setSpacing(10);
        line->addWidget(settingsIcon(glyph, QPalette::WindowText, 20, open));
        auto* name = label(title, open);
        name->setAttribute(Qt::WA_TransparentForMouseEvents);
        QFont font = name->font();
        font.setWeight(QFont::DemiBold);
        name->setFont(font);
        line->addWidget(name, 1);
        if (status != nullptr) {
            status->setAttribute(Qt::WA_TransparentForMouseEvents);
            status->setTextInteractionFlags(Qt::NoTextInteraction);
            line->addWidget(status);
        }
        line->addWidget(settingsIcon(Glyph::Chevron, QPalette::PlaceholderText, 14, open));
        if (rows->count() > 0) {
            separate(open);
        }
        rows->addWidget(open);
        connect(open, &QPushButton::clicked, stack, [stack, page] { stack->setCurrentWidget(page); });
        return column;
    };
    auto* nameRow = new QWidget;
    auto* nameLine = new QHBoxLayout(nameRow);
    nameLine->setContentsMargins(0, 0, 0, 0);
    auto* name = new QLineEdit(session_->deviceName());
    name->setMinimumWidth(140);
    auto* saveName = button("Save name");
    nameLine->addWidget(name);
    nameLine->addWidget(saveName);
    addBasic(settingRow("Name of this PC", "", nameRow));
    connect(saveName, &QPushButton::clicked, this, [this, name] { session_->rename(name->text()); });
    connect(name, &QLineEdit::returnPressed, this, [this, name] { session_->rename(name->text()); });
    connect(session_, &Session::changed, name, [this, name] {
        if (!name->hasFocus() && name->text() != session_->deviceName()) {
            name->setText(session_->deviceName());
        }
    });

    auto* autostart = new Switch;
    autostart->setChecked(autostartOn());
    connect(autostart, &Switch::toggled, this, [](bool on) { setAutostart(on); });
    addBasic(settingRow("Start with Linux", "", autostart));

    // Long paths wrap in the row without widening the settings page.
    auto* choose = button("Choose folder");
    addBasic(settingRow("Incoming files folder", "", choose, nullptr, &saveFolder_));
    saveFolder_->setTextFormat(Qt::PlainText);
    saveFolder_->setText(session_->saveDir());
    saveFolder_->show();
    connect(choose, &QPushButton::clicked, this, [this] {
        const auto path = QFileDialog::getExistingDirectory(this, L::t("Save folder"), session_->saveDir());
        if (!path.isEmpty() && session_->setSaveDir(path)) {
            saveFolder_->setText(session_->saveDir());
        }
    });

    auto* language = new QComboBox;
    language->addItem(L::t("System"), "system");
    language->addItem(QString::fromUtf8("English"), "en");
    language->addItem("Русский", "ru");
    language->setCurrentIndex(std::max(0, language->findData(L::choice())));
    language->setMinimumWidth(160);
    auto* restart = button("Restart Nexus");
    restart->hide();
    addBasic(settingRow("Language", "Language changes after Nexus restarts.", language));
    general->addWidget(restart, 0, Qt::AlignLeft);
    connect(language, &QComboBox::currentIndexChanged, this, [language, restart](int index) {
        L::setChoice(language->itemData(index).toString());
        restart->show();
    });
    connect(restart, &QPushButton::clicked, this, [this] {
        quitting_ = true;
        QProcess::startDetached(launchPath(), {"--restarted"});
        QApplication::quit();
    });

    QVBoxLayout* links = nullptr;
    general->addWidget(boxedList(links));
    buildCustomization(category(links, "sections", "Sections in the Nexus window", Glyph::Sidebar));
    auto* remoteState = noteLabel(remote->enabled() ? "On" : "Off");
    connect(remote, &RemotePage::enabledChanged, remoteState, [remoteState](bool on) {
        remoteState->setText(L::t(on ? "On" : "Off"));
    });
    auto* remoteSettings = category(links, "remote", "Phone remote", Glyph::Remote, remoteState);
    remoteSettings->addWidget(remote->detail());
    remoteSettings->addStretch();

    auto* awayState = noteLabel(presence_->awayOn() ? "On" : "Off");
    connect(presence_, &PresenceCenter::awayChanged, awayState, [awayState](bool on) {
        awayState->setText(L::t(on ? "On" : "Off"));
    });
    auto* column = category(links, "away", "Lock when away", Glyph::Lock, awayState);
    awayOn_ = new Switch;
    column->addWidget(settingRow("Lock this PC when my phone goes away", "Like Dynamic Lock: the PC locks when the phone's Bluetooth is not heard for 45 seconds or stays weak for 25, and nobody has used the PC for 30 seconds. The phone is heard while Nexus is open on it, and an iPhone also while it is connected on the Notifications page.", awayOn_));
    awayPhone_ = new QComboBox;
    awayPhone_->setMinimumWidth(220);
    column->addWidget(settingRow("Phone", "", awayPhone_));
    awaySignal_ = noteLabel("");
    column->addWidget(awaySignal_);
    connect(awayOn_, &Switch::toggled, this, [this](bool on) {
        if (!syncingAway_) {
            presence_->setAway(on, awayPhone_->currentData().toString());
        }
    });
    connect(awayPhone_, &QComboBox::activated, this, [this](int index) {
        presence_->setAway(presence_->awayOn(), awayPhone_->itemData(index).toString());
    });

    column->addStretch();
    connect(stack, &QStackedWidget::currentChanged, this, [this] { renderAway(); });

    // What Nexus adds to the system, and what to do when it is missing.
    column = category(links, "drivers", "Drivers and plug-ins", Glyph::Plug);
    const QString installer = extraInstaller();
    // Nexus Camera: Install puts in the v4l2loopback module with the system's package manager.
    {
        auto* control = new QWidget;
        auto* line = new QHBoxLayout(control);
        line->setContentsMargins(0, 0, 0, 0);
        line->setSpacing(10);
        auto* state = label("");
        auto* install = button("Install");
        line->addWidget(state);
        line->addWidget(install);
        QLabel* note = nullptr;
        column->addWidget(settingRow("Nexus Camera", "", control, nullptr, &note));
        const auto show = [state, install, note, installer](const char* extra) {
            const CameraModule module = cameraModule();
            state->setText(L::t(module == CameraModule::Loaded ? "Installed" : module == CameraModule::NotLoaded ? "Restart needed" : "Not installed"));
            state->setVisible(module != CameraModule::Missing || installer.isEmpty());
            install->setVisible(module == CameraModule::Missing && !installer.isEmpty());
            install->setEnabled(true);
            install->setText(L::t("Install"));
            QString text = L::t(module == CameraModule::Loaded ? "The phone camera as a camera for other apps (v4l2loopback)."
                : module == CameraModule::NotLoaded ? "The v4l2loopback module is installed but not loaded. Restart the computer; with Secure Boot on, enroll the key when it asks (MOK)."
                : installer.isEmpty() ? "Run sudo Scripts/install-deps.sh once, restart, and enroll the key when the computer asks (MOK)."
                : "The phone camera as a camera for other apps. Install adds the v4l2loopback module and asks for the administrator password.");
            if (extra != nullptr) {
                text = L::t(extra) + " " + text;
            }
            note->setText(text);
            note->show();
        };
        show(nullptr);
        connect(install, &QPushButton::clicked, install, [install, show] {
            install->setEnabled(false);
            install->setText(L::t("Installing…"));
            // The button is the context: if the page goes away meanwhile, the answer is dropped.
            installExtra("camera", install, [show](InstallResult result) {
                switch (result) {
                case InstallResult::Done:
                case InstallResult::NeedsRestart: show(nullptr); break;
                case InstallResult::NoPackage: show("This system's repositories have no v4l2loopback package. On Fedora, turn on RPM Fusion first."); break;
                case InstallResult::NotAuthorized: show("The password was not entered, so nothing was installed."); break;
                case InstallResult::Failed: show("The package was not installed. Install it with the system's package manager."); break;
                }
            });
        });
    }
    column->addWidget(settingRow("Nexus Microphone", "The phone microphone as an input for other apps, through PipeWire. Nothing to install.", label("Installed")));
    // Share with Nexus: the switch writes the script and the extension; Install puts in the Python
    // extension of Files, which shows the entry in the menu itself instead of under Scripts.
    {
        auto* control = new QWidget;
        auto* line = new QHBoxLayout(control);
        line->setContentsMargins(0, 0, 0, 0);
        line->setSpacing(10);
        auto* install = button("Install");
        auto* share = new Switch;
        share->setChecked(shareMenuInstalled());
        connect(share, &Switch::toggled, this, [](bool on) { setShareMenu(on); });
        line->addWidget(install);
        line->addWidget(share);
        QLabel* note = nullptr;
        column->addWidget(settingRow("Share with Nexus in Files", "Right-click a file in Files and choose Share with Nexus. Without the python3-nautilus package it is under Scripts.", control, nullptr, &note));
        install->setVisible(!installer.isEmpty() && filesInstalled() && !filesExtensionInstalled());
        connect(install, &QPushButton::clicked, install, [install, note] {
            install->setEnabled(false);
            install->setText(L::t("Installing…"));
            installExtra("files", install, [install, note](InstallResult result) {
                install->setEnabled(true);
                install->setText(L::t("Install"));
                install->setVisible(!filesExtensionInstalled());
                switch (result) {
                case InstallResult::Done:
                case InstallResult::NeedsRestart: note->setText(L::t("Installed. Close every Files window and open Files again: Share with Nexus is then in the menu itself.")); break;
                case InstallResult::NoPackage: note->setText(L::t("This system's repositories have no Python extension for Files.")); break;
                case InstallResult::NotAuthorized: note->setText(L::t("The password was not entered, so nothing was installed.")); break;
                case InstallResult::Failed: note->setText(L::t("The package was not installed. Install it with the system's package manager.")); break;
                }
            });
        });
    }

    // An AppImage can install the bundled polkit action when the system does not have it yet.
    const QString pairingPolicy = QStringLiteral("/usr/share/polkit-1/actions/local.nexus.pair.policy");
    if (!QFile::exists(pairingPolicy) && !bundledPairingRule().isEmpty() && !installer.isEmpty()) {
        auto* install = button("Install");
        QLabel* note = nullptr;
        auto* row = settingRow("Password for new devices",
            "Install adds the polkit rule and asks for the administrator password. Until then a new device is allowed in the dialog alone.",
            install, nullptr, &note);
        column->addWidget(row);
        connect(install, &QPushButton::clicked, row, [install, note, row, pairingPolicy] {
            install->setEnabled(false);
            install->setText(L::t("Installing…"));
            installPairingRule(row, [install, note, row, pairingPolicy](InstallResult result) {
                if (QFile::exists(pairingPolicy)) {
                    row->hide();
                    return;
                }
                install->setEnabled(true);
                install->setText(L::t("Install"));
                note->setText(L::t(result == InstallResult::NotAuthorized
                    ? "The password was not entered, so nothing was installed."
                    : "The polkit rule was not installed. Until then a new device is allowed in the dialog alone."));
            });
        });
    }
    column->addStretch();

    QVBoxLayout* aboutLink = nullptr;
    general->addWidget(boxedList(aboutLink));
    const int aboutIndex = stack->count();
    column = category(aboutLink, "about", "About", Glyph::Info);
    static const QString boostyUrl = QStringLiteral("https://boosty.to/un1u6ky/donate");
    static const QString tributeUrl = QStringLiteral("https://web.tribute.tg/d/UwQ");
    QFrame* about = nullptr;
    auto* aboutColumn = cardColumn(about);
    // Each card as on Windows: the title with its note under it on the left, the buttons on the right.
    auto* donateRow = new QHBoxLayout;
    auto* donateText = new QVBoxLayout;
    donateText->setSpacing(2);
    donateText->addWidget(label("Support Nexus", about));
    donateText->addWidget(noteLabel("Nexus is free. If it helps you, you can support its development.", about));
    donateRow->addLayout(donateText, 1);
    auto* boosty = accentButton("", about);
    boosty->setText(QStringLiteral("Boosty"));
    auto* tribute = button("", about);
    tribute->setText(QStringLiteral("Tribute"));
    donateRow->addWidget(boosty);
    donateRow->addWidget(tribute);
    aboutColumn->addLayout(donateRow);
    auto* donateNote = noteLabel("", about);
    donateNote->setTextInteractionFlags(Qt::TextSelectableByMouse);
    donateNote->hide();
    aboutColumn->addWidget(donateNote);
    column->addWidget(about);

    // Settings › About › Check for updates and Update. Nexus goes to the internet only from these two buttons.
    QFrame* updates = nullptr;
    auto* updateColumn = cardColumn(updates);
    auto* updateRow = new QHBoxLayout;
    auto* versionLabel = label("", updates);
    versionLabel->setText(L::f("Version %@", QApplication::applicationVersion()));
    versionLabel->setTextInteractionFlags(Qt::TextSelectableByMouse);
    auto* updateText = new QVBoxLayout;
    updateText->setSpacing(2);
    updateText->addWidget(versionLabel);
    auto* updateNote = noteLabel("Nexus goes to the internet only when you press Check for updates or Update.", updates);
    updateNote->setWordWrap(true);
    updateText->addWidget(updateNote);
    updateRow->addLayout(updateText, 1);
    auto* checkUpdates = button("Check for updates", updates);
    auto* installUpdate = accentButton("Update", updates);
    installUpdate->hide();
    updateRow->addWidget(checkUpdates);
    updateRow->addWidget(installUpdate);
    updateColumn->addLayout(updateRow);
    auto* updateProgress = new QProgressBar(updates);
    updateProgress->setRange(0, 1000);
    updateProgress->setTextVisible(false);
    updateProgress->hide();
    updateColumn->addWidget(updateProgress);
    auto* updateStatus = noteLabel("", updates);
    updateStatus->setTextInteractionFlags(Qt::TextSelectableByMouse);
    updateStatus->setWordWrap(true);
    updateStatus->hide();
    updateColumn->addWidget(updateStatus);
    auto* updateNotes = noteLabel("", updates);
    updateNotes->setTextInteractionFlags(Qt::TextSelectableByMouse);
    updateNotes->setWordWrap(true);
    updateNotes->hide();
    updateColumn->addWidget(updateNotes);
    column->addWidget(updates);
    auto* updater = new AppUpdater(QApplication::applicationVersion(), this);
    auto offer = std::make_shared<UpdateOffer>();
    auto showStatus = [updateStatus](const QString& text) {
        updateStatus->setText(text);
        updateStatus->setVisible(!text.isEmpty());
    };
    connect(checkUpdates, &QPushButton::clicked, this, [=] {
        checkUpdates->setEnabled(false);
        installUpdate->hide();
        updateNotes->hide();
        showStatus(L::t("Checking for updates…"));
        updater->check([=](const UpdateOffer& found, const QString& error) {
            checkUpdates->setEnabled(true);
            if (!error.isEmpty()) {
                showStatus(L::t(error));
                return;
            }
            *offer = found;
            if (!found.available) {
                showStatus(L::t("You have the latest version."));
            } else if (found.manual || updater->kind().isEmpty()) {
                showStatus(L::f("Version %@ is out. Install it by hand from %@", found.version, found.releaseUrl));
            } else {
                showStatus(L::f("Version %@ is available.", found.version));
                installUpdate->show();
            }
            if (found.available && !found.notes.isEmpty()) {
                updateNotes->setText(found.notes);
                updateNotes->show();
            }
        });
    });
    connect(installUpdate, &QPushButton::clicked, this, [=] {
        if (updateWouldInterrupt()) {
            QMessageBox ask(QMessageBox::Question, L::t("Update now?"),
                L::t("Nexus restarts to update. Transfers, screen sharing, and the phone camera and microphone stop."),
                QMessageBox::NoButton, this);
            auto* yes = ask.addButton(L::t("Update"), QMessageBox::AcceptRole);
            ask.addButton(L::t("Cancel"), QMessageBox::RejectRole);
            ask.exec();
            if (ask.clickedButton() != yes) {
                return;
            }
        }
        checkUpdates->setEnabled(false);
        installUpdate->setEnabled(false);
        updateProgress->setValue(0);
        updateProgress->show();
        showStatus(L::f("Downloading Nexus %@…", offer->version));
        updater->install(*offer,
            [updateProgress](double value) { updateProgress->setValue(static_cast<int>(value * 1000)); },
            [=](const QString& error, const QString& command) {
                if (error.isEmpty()) {
                    showStatus(L::t("Installing the update. Nexus will start again."));
                    quitting_ = true;
                    QApplication::quit();
                    return;
                }
                updateProgress->hide();
                checkUpdates->setEnabled(true);
                installUpdate->setEnabled(true);
                showStatus(command.isEmpty() ? L::t(error) : L::t(error) + "\n" + command);
            });
    });

    auto openDonate = [donateNote](const QString& url) {
        if (QDesktopServices::openUrl(QUrl(url))) {
            donateNote->hide();
            return;
        }
        donateNote->setText(L::f("Couldn't open the page. The link is %@", url));
        donateNote->show();
    };
    connect(boosty, &QPushButton::clicked, this, [openDonate] { openDonate(boostyUrl); });
    connect(tribute, &QPushButton::clicked, this, [openDonate] { openDonate(tributeUrl); });

    static const QString feedbackMail = QStringLiteral("nexus_app_feedback@proton.me");
    QFrame* feedback = nullptr;
    auto* feedbackColumn = cardColumn(feedback);
    feedbackColumn->addWidget(noteLabel("Found a bug or have an idea? Write to us. Say which devices you use and what happened.", feedback));
    auto* feedbackRow = new QHBoxLayout;
    auto* address = new QLabel(feedbackMail, feedback);
    address->setTextInteractionFlags(Qt::TextSelectableByMouse);
    feedbackRow->addWidget(address, 1);
    auto* copyAddress = button("Copy address", feedback);
    auto* writeMail = accentButton("Write an email", feedback);
    feedbackRow->addWidget(copyAddress);
    feedbackRow->addWidget(writeMail);
    feedbackColumn->addLayout(feedbackRow);
    auto* feedbackNote = noteLabel("", feedback);
    feedbackNote->hide();
    feedbackColumn->addWidget(feedbackNote);
    column->addWidget(feedback);
    connect(copyAddress, &QPushButton::clicked, this, [copyAddress] {
        SystemClipboard::instance()->setText(feedbackMail);
        copyAddress->setText(L::t("Address copied"));
    });
    connect(writeMail, &QPushButton::clicked, this, [copyAddress, feedbackNote] {
        QUrl mail(QStringLiteral("mailto:") + feedbackMail);
        QUrlQuery query;
        query.addQueryItem("subject", QStringLiteral("Nexus feedback (Linux)"));
        query.addQueryItem("body", QStringLiteral("\n\n—\nNexus %1, %2").arg(QApplication::applicationVersion(), QSysInfo::prettyProductName()));
        mail.setQuery(query);
        if (!QDesktopServices::openUrl(mail)) {
            SystemClipboard::instance()->setText(feedbackMail);
            copyAddress->setText(L::t("Address copied"));
            feedbackNote->setText(L::t("No mail app opened. The address is copied, paste it into your mail."));
            feedbackNote->show();
        }
    });

    column->addWidget(sectionTitle("Maintenance"));
    QVBoxLayout* maintenanceLinks = nullptr;
    column->addWidget(boxedList(maintenanceLinks));
    auto* debug = category(maintenanceLinks, "debug", "Debug settings", Glyph::Wrench, nullptr, stack->widget(aboutIndex));
    const QString directOnlyFlag = Session::dataDirectory() + "/direct-only";
    auto* directOnly = new Switch;
    directOnly->setAccessibleName(L::t("Nexus Direct only"));
    directOnly->setChecked(QFileInfo(directOnlyFlag).isFile());
    QLabel* directOnlyNote = nullptr;
    debug->addWidget(settingRow("Nexus Direct only", "For testing. Restart Nexus on both devices to apply.",
                                directOnly, nullptr, &directOnlyNote));
    connect(directOnly, &Switch::toggled, this, [directOnly, directOnlyFlag, directOnlyNote](bool enabled) {
        QFile flag(directOnlyFlag);
        const bool saved = enabled ? flag.open(QIODevice::WriteOnly) : !flag.exists() || flag.remove();
        if (!saved) {
            const QSignalBlocker block(directOnly);
            directOnly->setChecked(QFileInfo(directOnlyFlag).isFile());
        }
        directOnlyNote->setText(L::t(saved ? "For testing. Restart Nexus on both devices to apply."
                                          : "Could not save the Nexus Direct setting."));
    });
    debug->addStretch();

    // The log opens in its own window.
    auto* showLog = button("Show log");
    column->addWidget(settingRow("Connection log", "Connections, transfers, and errors since Nexus started.", showLog));
    connect(showLog, &QPushButton::clicked, this, &MainWindow::showLog);

    // Uninstall Nexus and remove what it put on this computer.
    auto* uninstallButton = button("Uninstall Nexus…");
    uninstallButton->setStyleSheet("QPushButton { color: #c42b1c; }");
    column->addWidget(settingRow("Uninstall Nexus", "Removes the package, Nexus Camera's settings, start at sign-in, the launcher, the data, and the AppImage from this computer.", uninstallButton));
    connect(uninstallButton, &QPushButton::clicked, this, [this] {
        showUninstall(this, session_, [this] {
            quitting_ = true;
            QApplication::quit();
        });
    });

    column->addStretch();
    general->addStretch();
    return stack;
}

void MainWindow::buildCustomization(QVBoxLayout* column) {
    column->addWidget(noteLabel("Choose the pages and features shown in the Nexus window."));

    for (const auto& section : {"share", "screen", "phone", "media"}) {
        auto* group = new Switch;
        const auto title = kSectionTitles.at(section);
        group->setAccessibleName(L::t(title));
        group->setChecked(memory_.sectionEnabled(section));
        QVBoxLayout* rows = nullptr;
        column->addWidget(boxedList(rows));
        rows->addWidget(listSetting(title, group));

        std::vector<std::pair<std::string, Switch*>> switches;
        for (const auto& tab : sectionTabs(section)) {
            for (const auto& feature : tabFeatures(tab)) {
                auto* toggle = new Switch;
                const auto label = QString::fromStdString(feature.name);
                toggle->setAccessibleName(L::t(label));
                toggle->setChecked(memory_.featureEnabled(feature.key));
                toggle->setEnabled(group->isChecked());
                auto* row = listSetting(label, toggle);
                separate(row);
                rows->addWidget(row);
                switches.emplace_back(feature.key, toggle);
                connect(toggle, &Switch::toggled, this, [this, key = feature.key](bool enabled) {
                    memory_.setFeature(key, enabled);
                    saveSections();
                    renderVisibility();
                });
            }
        }
        connect(group, &Switch::toggled, this, [this, section, switches](bool enabled) {
            memory_.setSection(section, enabled);
            for (const auto& [key, toggle] : switches) {
                const QSignalBlocker block(toggle);
                toggle->setChecked(memory_.featureEnabled(key));
                toggle->setEnabled(enabled);
            }
            saveSections();
            renderVisibility();
        });
    }
    column->addStretch();
}

bool MainWindow::updateWouldInterrupt() const {
    for (const auto& transfer : session_->transfers()) {
        if (!transfer.finished) {
            return true;
        }
    }
    return (media_ != nullptr && (media_->cameraConnection != "Not connected" || media_->audioConnection != "Not connected" || media_->sendingCamera() || media_->sendingMicrophone()))
        || (desktopPage_ != nullptr && (desktopPage_->sharing() || desktopPage_->viewing()))
        || (virtualPage_ != nullptr && virtualPage_->viewing());
}

void MainWindow::showLog() {
    if (logWindow_) {
        logWindow_->raise();
        logWindow_->activateWindow();
        return;
    }
    auto* dialog = new QDialog(this);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle(L::t("Log"));
    dialog->resize(720, 480);
    auto* column = new QVBoxLayout(dialog);
    column->setContentsMargins(16, 16, 16, 16);
    // Verbose also logs every device found and lost on the network, as on Windows.
    auto* verbose = new Switch(dialog);
    verbose->setChecked(session_->verbose());
    connect(verbose, &Switch::toggled, session_, &Session::setVerbose);
    column->addWidget(settingRow("Verbose", "Devices found and lost on the network go into the log too.", verbose, dialog));
    auto* list = new QListWidget(dialog);
    list->setWordWrap(true);
    list->setSelectionMode(QAbstractItemView::ExtendedSelection);
    column->addWidget(list, 1);
    auto* empty = noteLabel("Connections, transfers, and errors show up here once Nexus finds a device.", dialog);
    column->addWidget(empty);
    const auto fill = [this, list, empty] {
        const auto& lines = session_->log();
        empty->setVisible(lines.isEmpty());
        if (list->count() != lines.size()) {
            list->clear();
            list->addItems(lines);
            list->scrollToBottom();
        }
    };
    fill();
    connect(session_, &Session::changed, list, fill);
    logWindow_ = dialog;
    dialog->show();
}

// The six pairing digits, large enough to read next to the other screen.
static QLabel* codeLabel(const QString& code, QWidget* parent) {
    auto* label = new QLabel(code, parent);
    QFont font = label->font();
    font.setFamily("monospace");
    font.setPointSizeF(font.pointSizeF() * 2.6);
    font.setWeight(QFont::DemiBold);
    label->setFont(font);
    label->setTextInteractionFlags(Qt::TextSelectableByMouse);
    return label;
}

// Shown on this PC while the device it asked to pair decides.
void MainWindow::showPairingCode(const QString& id, const QString& name, const QString& code) {
    if (codeDialog_) {
        codeDialog_->close();
    }
    raiseWindow();
    auto* dialog = new QDialog(this);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle(L::f("Pairing with %@", name));
    auto* column = new QVBoxLayout(dialog);
    column->setContentsMargins(24, 24, 24, 24);
    column->setSpacing(12);
    column->addWidget(sectionTitle(L::f("Pairing with %@", name), dialog));
    column->addWidget(codeLabel(code, dialog));
    auto* note = new QLabel(L::f("Check that %@ shows the same code, then allow it there. If the codes differ, reject it there: another device is answering in its place.", name), dialog);
    note->setWordWrap(true);
    column->addWidget(note);
    auto* buttons = new QHBoxLayout;
    buttons->addStretch();
    auto* close = button("Close", dialog);
    buttons->addWidget(close);
    column->addLayout(buttons);
    connect(close, &QPushButton::clicked, dialog, &QDialog::close);
    codeDialog_ = dialog;
    codeDevice_ = id;
    dialog->show();
}

void MainWindow::askPairing(const QString& id, const QString& name, const QString& platform, const QString& fingerprint, const QString& code) {
    raiseWindow();
    auto* dialog = new QDialog(this);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowTitle(L::f("%@ wants to connect", name));
    auto* column = new QVBoxLayout(dialog);
    column->setContentsMargins(24, 24, 24, 24);
    column->setSpacing(12);
    column->addWidget(sectionTitle(L::f("%@ wants to connect", name), dialog));
    if (!code.isEmpty()) {
        column->addWidget(codeLabel(code, dialog));
        auto* note = new QLabel(L::f("%@ shows a code too. Allow only if both codes match: another device on this network can take the same name.\nKey fingerprint %@\n\nAllow asks for your password.", name, fingerprint), dialog);
        note->setWordWrap(true);
        column->addWidget(note);
    } else {
        column->addWidget(new QLabel(L::f("Allow this %@ device?\nKey fingerprint %@\n\nAllow asks for your password.", platform, fingerprint), dialog));
    }
    auto* message = errorLabel(dialog);
    column->addWidget(message);
    auto* buttons = new QHBoxLayout;
    buttons->addStretch();
    auto* reject = button("Reject", dialog);
    auto* allow = accentButton("Allow", dialog);
    reject->setDefault(true);
    buttons->addWidget(reject);
    buttons->addWidget(allow);
    column->addLayout(buttons);
    auto* approval = new DeviceApproval(dialog);
    auto answered = std::make_shared<bool>(false);
    connect(reject, &QPushButton::clicked, dialog, [this, dialog, id, answered] {
        *answered = true;
        session_->answerPairing(id, false);
        dialog->close();
    });
    connect(dialog, &QDialog::rejected, this, [this, id, answered] {
        if (!*answered) {
            *answered = true;
            session_->answerPairing(id, false);
        }
    });
    connect(allow, &QPushButton::clicked, dialog, [this, dialog, approval, allow, message, id, name, answered] {
        allow->setEnabled(false);
        approval->confirm(L::f("Allow %@ to pair with this PC.", name), [this, dialog, allow, message, id, answered](ApprovalOutcome outcome) {
            allow->setEnabled(true);
            if (outcome == ApprovalOutcome::Verified || outcome == ApprovalOutcome::NotConfigured) {
                *answered = true;
                session_->answerPairing(id, true);
                dialog->close();
                return;
            }
            const QString text = L::t(QString::fromStdString(approvalMessage(outcome)));
            message->setText(text);
            message->setVisible(!text.isEmpty());
        });
    });
    dialog->open();
}

void MainWindow::render() {
    renderSidebar();
    if (section_ == "settings") {
        return;
    }
    // The device menu follows devices that come and go; the pages draw again below.
    renderFrame(false);
    for (auto* page : pages_) {
        page->render();
    }
}

}
