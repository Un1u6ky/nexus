#include "MainWindow.hpp"
#include "SystemClipboard.hpp"

#include "DesktopEntry.hpp"
#include "L.hpp"
#include "Page.hpp"
#include "SendDialog.hpp"
#include "Session.hpp"
#include "Sidebar.hpp"
#include "ui/Ui.hpp"

#include "AudioPage.hpp"
#include "ByteFormat.hpp"
#include "CalendarPage.hpp"
#include "CallsPage.hpp"
#include "CameraPage.hpp"
#include "ClipboardPage.hpp"
#include "ConfirmDevicesPage.hpp"
#include "ContactsPage.hpp"
#include "DesktopPage.hpp"
#include "DeviceApproval.hpp"
#include "DevicePage.hpp"
#include "FilePage.hpp"
#include "FindPage.hpp"
#include "HandoffPage.hpp"
#include "Mdns.hpp"
#include "NotificationsPage.hpp"
#include "PhoneMedia.hpp"
#include "PhotosPage.hpp"
#include "PointerPage.hpp"
#include "PresenceCenter.hpp"
#include "QuietPage.hpp"
#include "RemotePage.hpp"
#include "SoundPage.hpp"
#include "VirtualDisplayPage.hpp"

#include <QApplication>
#include <QCloseEvent>
#include <QClipboard>
#include <QComboBox>
#include <QDesktopServices>
#include <QDialog>
#include <QFileDialog>
#include <QFileInfo>
#include <QHBoxLayout>
#include <QLabel>
#include <QMenu>
#include <QMessageBox>
#include <QProcess>
#include <QPushButton>
#include <QScrollArea>
#include <QStackedWidget>
#include <QSysInfo>
#include <QSystemTrayIcon>
#include <QTimer>
#include <QUrl>
#include <QUrlQuery>
#include <QVBoxLayout>

#include <cmath>
#include <memory>

namespace nexus {

MainWindow::MainWindow(Session* session, QWidget* parent) : QMainWindow(parent), session_(session) {
    setWindowTitle("Nexus");
    setWindowIcon(QIcon(":/nexus/logo.png"));
    resize(1240, 840);
    setMinimumSize(920, 560);

    auto* root = new QWidget(this);
    setCentralWidget(root);
    auto* rootLayout = new QHBoxLayout(root);
    rootLayout->setContentsMargins(0, 0, 0, 0);
    rootLayout->setSpacing(0);

    // The menu, then the page's own list, then the page.
    sidebar_ = new Sidebar(root);
    rootLayout->addWidget(sidebar_);

    auto* content = new QWidget(root);
    content->setObjectName("content");
    content->setAttribute(Qt::WA_StyledBackground);
    auto* contentRow = new QHBoxLayout(content);
    contentRow->setContentsMargins(16, 16, 0, 16);
    contentRow->setSpacing(16);
    rootLayout->addWidget(content, 1);

    auto* panel = new QFrame(content);
    panel->setObjectName("sidePanel");
    panel->setFixedWidth(296);
    auto* panelColumn = new QVBoxLayout(panel);
    panelColumn->setContentsMargins(10, 10, 10, 12);
    sides_ = new QStackedWidget(panel);
    panelColumn->addWidget(sides_);
    sidePanel_ = panel;
    contentRow->addWidget(panel);

    auto* right = new QWidget(content);
    // Opaque, like the page behind it: with a transparent area the pixels of a page shown before (its side
    // panel, its rows) came back where a hover repainted only part of the window.
    right->setObjectName("detailArea");
    right->setAttribute(Qt::WA_StyledBackground);
    auto* rightColumn = new QVBoxLayout(right);
    rightColumn->setContentsMargins(8, 4, 24, 0);
    rightColumn->setSpacing(12);
    findBar_ = new QFrame(right);
    findBar_->setObjectName("infoBar");
    auto* findRow = new QHBoxLayout(findBar_);
    findRow->setContentsMargins(14, 8, 8, 8);
    findRow->addWidget(label("This PC is playing a sound.", findBar_), 1);
    auto* stopFind = button("Stop", findBar_);
    findRow->addWidget(stopFind);
    findBar_->hide();
    rightColumn->addWidget(findBar_);
    connect(stopFind, &QPushButton::clicked, this, &MainWindow::stopFindRequested);
    details_ = new QStackedWidget(right);
    rightColumn->addWidget(details_, 1);
    contentRow->addWidget(right, 1);

    presence_ = new PresenceCenter(session_, this);
    settings_ = buildSettings();
    details_->addWidget(settings_);

    // The menu order and its groups follow Windows.
    auto* mdns = new Mdns(this);
    auto* media = new PhoneMedia(session_, this);
    auto* find = new FindPage(session_, this);
    auto* contacts = new ContactsPage(session_, this);
    auto* notifications = new NotificationsPage(session_, this);
    calls_ = new CallsPage(session_, this);
    const std::vector<Page*> all = {
        new ConfirmDevicesPage(session_, presence_, this),
        new DevicePage(session_, this),
        find,
        new RemotePage(session_, this),
        new FilePage(session_, this),
        new ClipboardPage(session_, this),
        new HandoffPage(session_, this),
        new DesktopPage(session_, mdns, this),
        new VirtualDisplayPage(session_, mdns, this),
        new PointerPage(session_, mdns, this),
        new SoundPage(session_, this),
        new CameraPage(session_, media, this),
        new AudioPage(session_, media, this),
        new PhotosPage(session_, this),
        contacts,
        new CalendarPage(session_, this),
        calls_,
        notifications,
        new QuietPage(session_, this),
    };
    QString group;
    for (Page* page : all) {
        if (page->group() != group) {
            group = page->group();
            sidebar_->addGroup(group);
        }
        addPage(page);
        sidebar_->addItem(page->title(), page->glyph());
    }
    const auto indexOf = [this](Page* page) { return static_cast<int>(std::find(pages_.begin(), pages_.end(), page) - pages_.begin()); };
    callsIndex_ = indexOf(calls_);
    const int notificationsIndex = indexOf(notifications);

    connect(find, &FindPage::playingChanged, this, &MainWindow::setFindPlaying);
    // Lock when away hears the phone over Bluetooth, and an iPhone also while it is connected for its notifications.
    find->onSignal = [this](const QString& id, int rssi) { presence_->heard(id, rssi); };
    find->setWatch(presence_->awayOn());
    connect(presence_, &PresenceCenter::awayChanged, find, &FindPage::setWatch);
    presence_->connectedOtherwise = [this, notifications](const QString& phoneId) {
        const Device* device = session_->device(phoneId);
        const TrustedRecord* record = session_->trustedRecord(phoneId);
        const std::string platform = device != nullptr ? device->platform : record != nullptr ? record->platform : std::string();
        return platform == "ios" && notifications->iphoneConnected();
    };
    // An iPhone paired for its notifications is heard under its own BlueZ path whatever address it
    // advertises from, also while Nexus on it is in the background.
    find->signalOwner = [this, notifications](const QString& path) {
        const QString phone = presence_->awayPhone();
        if (phone.isEmpty() || path.isEmpty() || path != notifications->iphoneDevicePath()) {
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
    connect(this, &MainWindow::stopFindRequested, find, &FindPage::stopHere);
    connect(contacts, &ContactsPage::callRequested, this, [this](const QString& number, const QString& name) {
        showPage(callsIndex_);
        calls_->dial(number, name);
    });
    connect(notifications, &NotificationsPage::unreadChanged, this, [this, notificationsIndex](int count) { sidebar_->setBadge(notificationsIndex, count); });
    connect(sidebar_, &Sidebar::chosen, this, &MainWindow::showPage);
    connect(sidebar_, &Sidebar::settingsChosen, this, &MainWindow::showSettings);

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
    showPage(0);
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

void MainWindow::start(bool hidden) {
    hidden_ = hidden;
    if (!hidden_) {
        show();
    }
    waitForTray(30);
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

void MainWindow::addPage(Page* page) {
    pages_.push_back(page);
    if (QWidget* side = page->side()) {
        auto* host = new QWidget(sides_);
        auto* column = new QVBoxLayout(host);
        column->setContentsMargins(0, 0, 0, 0);
        const bool compact = side->sizePolicy().verticalPolicy() == QSizePolicy::Maximum;
        column->addWidget(side, compact ? 0 : 1);
        if (compact) {
            column->addStretch();
        }
        sides_->addWidget(host);
        page->setProperty("sideIndex", sides_->indexOf(host));
    }
    details_->addWidget(page->detail());
}

void MainWindow::setFindPlaying(bool playing) {
    findBar_->setVisible(playing);
}

void MainWindow::showPage(int index) {
    if (index < 0 || index >= static_cast<int>(pages_.size())) {
        return;
    }
    current_ = index;
    sidebar_->setCurrent(index);
    Page* page = pages_[static_cast<size_t>(index)];
    const QVariant side = page->property("sideIndex");
    sidePanel_->setVisible(side.isValid());
    if (side.isValid()) {
        sides_->setCurrentIndex(side.toInt());
    }
    details_->setCurrentWidget(page->detail());
    page->render();
    page->shown();
    // The side panel comes and goes with the page: draw the whole window again, not only what changed.
    update();
}

void MainWindow::showSettings() {
    sidebar_->setCurrent(-1);
    sidePanel_->hide();
    details_->setCurrentWidget(settings_);
    saveFolder_->setText(session_->saveDir());
    update();
    renderAway();
}

void MainWindow::renderAway() {
    if (awayOn_ == nullptr || !settings_->isVisible()) {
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
            showPage(callsIndex_);
            calls_->openLink(argument);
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

QWidget* MainWindow::buildSettings() {
    QScrollArea* scroll = nullptr;
    auto* column = scrollColumn(scroll, this);
    column->addWidget(pageTitle("Settings"));

    column->addWidget(sectionTitle("Startup"));
    auto* autostart = new Switch;
    autostart->setChecked(autostartOn());
    connect(autostart, &Switch::toggled, this, [](bool on) { setAutostart(on); });
    column->addWidget(settingRow("Start with Linux", "Nexus starts in the tray when you sign in.", autostart));

    column->addWidget(sectionTitle("Save folder"));
    QFrame* folder = nullptr;
    auto* folderColumn = cardColumn(folder);
    saveFolder_ = new QLabel(folder);
    saveFolder_->setWordWrap(true);
    saveFolder_->setTextInteractionFlags(Qt::TextSelectableByMouse);
    auto* folderRow = new QHBoxLayout;
    folderRow->addWidget(saveFolder_, 1);
    auto* choose = button("Choose folder", folder);
    folderRow->addWidget(choose);
    folderColumn->addLayout(folderRow);
    folderColumn->addWidget(noteLabel("Incoming files are saved here.", folder));
    column->addWidget(folder);
    connect(choose, &QPushButton::clicked, this, [this] {
        const auto path = QFileDialog::getExistingDirectory(this, L::t("Save folder"), session_->saveDir());
        if (!path.isEmpty() && session_->setSaveDir(path)) {
            saveFolder_->setText(session_->saveDir());
        }
    });

    column->addWidget(sectionTitle("Language"));
    auto* language = new QComboBox;
    language->addItem(L::t("System"), "system");
    language->addItem(QString::fromUtf8("English"), "en");
    language->addItem("Русский", "ru");
    language->setCurrentIndex(std::max(0, language->findData(L::choice())));
    language->setMinimumWidth(160);
    auto* restart = button("Restart Nexus");
    restart->hide();
    column->addWidget(settingRow("Language", "Language changes after Nexus restarts.", language));
    column->addWidget(restart, 0, Qt::AlignLeft);
    connect(language, &QComboBox::currentIndexChanged, this, [language, restart](int index) {
        L::setChoice(language->itemData(index).toString());
        restart->show();
    });
    connect(restart, &QPushButton::clicked, this, [this] {
        quitting_ = true;
        QProcess::startDetached(QApplication::applicationFilePath(), {"--restarted"});
        QApplication::quit();
    });

    column->addWidget(sectionTitle("Lock when away"));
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

    column->addWidget(sectionTitle("File manager"));
    auto* share = new Switch;
    share->setChecked(shareMenuInstalled());
    connect(share, &Switch::toggled, this, [](bool on) { setShareMenu(on); });
    column->addWidget(settingRow("Share with Nexus in the file manager", "Right-click a file in Files and choose Share with Nexus. Without the Nautilus Python package it is under Scripts.", share));

    column->addWidget(sectionTitle("Feedback"));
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

    // Settings › About: the two donation pages in the browser. When nothing opens, the link is shown to copy by hand.
    column->addWidget(sectionTitle("About"));
    static const QString boostyUrl = QStringLiteral("https://boosty.to/un1u6ky/donate");
    static const QString tributeUrl = QStringLiteral("https://web.tribute.tg/d/UwQ");
    QFrame* about = nullptr;
    auto* aboutColumn = cardColumn(about);
    aboutColumn->addWidget(noteLabel("Nexus is free. If it helps you, you can support its development.", about));
    auto* donateRow = new QHBoxLayout;
    donateRow->addWidget(label("Support Nexus", about), 1);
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

    column->addStretch();
    auto* version = noteLabel("", nullptr);
    version->setText(L::f("Version %@", QApplication::applicationVersion()));
    version->setTextInteractionFlags(Qt::TextSelectableByMouse);
    column->addWidget(version, 0, Qt::AlignHCenter);
    return scroll;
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
    sidebar_->setDeviceName(session_->deviceName());
    for (auto* page : pages_) {
        page->render();
    }
}

}
