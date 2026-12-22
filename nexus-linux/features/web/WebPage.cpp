#include "WebPage.hpp"

#include "L.hpp"
#include "Session.hpp"
#include "WebRules.hpp"
#include "ui/Ui.hpp"

#include <QClipboard>
#include <QColor>
#include <QDateTime>
#include <QFont>
#include <QFrame>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QLabel>
#include <QMessageBox>
#include <QPainter>
#include <QPaintEvent>
#include <QPixmap>
#include <QPushButton>
#include <QSignalBlocker>
#include <QVBoxLayout>

#include <algorithm>
#include <string>
#include <utility>
#include <vector>

namespace nexus {
namespace {

// Draws the QR matrix the core builds, with a four-module quiet zone on white so a phone camera reads it.
class WebQr : public QWidget {
public:
    WebQr(const std::vector<std::string>& matrix, QWidget* parent) : QWidget(parent), matrix_(matrix) {
        setFixedSize(140, 140);
        setAccessibleName(L::t("QR code for the setup address"));
    }

protected:
    void paintEvent(QPaintEvent*) override {
        QPainter painter(this);
        painter.fillRect(rect(), Qt::white);
        const int count = static_cast<int>(matrix_.size());
        if (count == 0) {
            return;
        }
        const double total = count + 8.0;
        const double module = std::min(width(), height()) / total;
        const double left = (width() - module * count) / 2.0;
        const double top = (height() - module * count) / 2.0;
        painter.setPen(Qt::NoPen);
        painter.setBrush(Qt::black);
        for (int y = 0; y < count; ++y) {
            const std::string& row = matrix_[static_cast<std::size_t>(y)];
            for (int x = 0; x < static_cast<int>(row.size()); ++x) {
                if (row[static_cast<std::size_t>(x)] == '1') {
                    painter.drawRect(QRectF(left + x * module, top + y * module, module, module));
                }
            }
        }
    }

private:
    std::vector<std::string> matrix_;
};

QWidget* addressControl(const QString& address, QWidget* parent) {
    auto* control = new QWidget(parent);
    auto* line = new QHBoxLayout(control);
    line->setContentsMargins(0, 0, 0, 0);
    line->setSpacing(8);
    auto* value = new QLabel(address, control);
    value->setTextFormat(Qt::PlainText);
    value->setTextInteractionFlags(Qt::TextSelectableByMouse);
    value->setMaximumWidth(260);
    auto* copy = button("Copy", control);
    QObject::connect(copy, &QPushButton::clicked, copy, [address] { QGuiApplication::clipboard()->setText(address); });
    line->addWidget(value);
    line->addWidget(copy);
    return control;
}

QPixmap statusDot(bool connected, QWidget* parent) {
    QPixmap pixmap(10, 10);
    pixmap.fill(Qt::transparent);
    QPainter painter(&pixmap);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setPen(Qt::NoPen);
    painter.setBrush(connected ? QColor(52, 199, 89) : secondaryColor(parent));
    painter.drawEllipse(1, 1, 8, 8);
    return pixmap;
}

}

WebPage::WebPage(Session* session, QWidget* parent) : Page(parent), session_(session) {
    detail_ = new QWidget(parent);
    auto* column = new QVBoxLayout(detail_);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(12);

    allow_ = new Switch;
    column->addWidget(settingRow("Allow web browsers on this network",
        "Nexus Web is off by default. A browser pairs with a one-time code and receives only the permissions you grant below. No account, cloud, or internet connection is used.",
        allow_));
    error_ = errorLabel(detail_);
    column->addWidget(error_);

    auto* dynamic = new QWidget(detail_);
    dynamicLayout_ = new QVBoxLayout(dynamic);
    dynamicLayout_->setContentsMargins(0, 0, 0, 0);
    dynamicLayout_->setSpacing(12);
    column->addWidget(dynamic);

    connect(allow_, &Switch::toggled, this, [this](bool on) { setEnabled(on); });
    connect(&timer_, &QTimer::timeout, this, [this] {
        if (detail_ != nullptr && detail_->isVisible()) {
            refresh();
        }
    });
    timer_.start(1000);
    refresh(true);
}

void WebPage::refresh(bool force) {
    Core* core = session_->core();
    WebStatus next;
    if (core != nullptr) {
        const std::string json = core->webStatus();
        next = json.empty() ? WebStatus::disabled() : WebStatus::parse(json);
    }
    const bool changed = !sameWebStatus(status_, next);
    status_ = std::move(next);
    if (changed || force) {
        rebuild();
    }
    updateCodeNote();
}

void WebPage::rebuild() {
    if (allow_ != nullptr) {
        const QSignalBlocker block(allow_);
        allow_->setChecked(status_.enabled);
        allow_->setEnabled(!busy_);
    }
    if (error_ != nullptr) {
        const QString text = errorText_.isEmpty() ? QString() : L::t(errorText_);
        error_->setText(text);
        error_->setVisible(!text.isEmpty());
    }
    if (dynamicLayout_ == nullptr) {
        return;
    }
    clearLayout(dynamicLayout_);
    codeNote_ = nullptr;
    if (!status_.enabled) {
        return;
    }

    dynamicLayout_->addWidget(sectionTitle("Connect a browser"));
    dynamicLayout_->addWidget(settingRow("Address", "", addressControl(QString::fromStdString(status_.url), detail_)));
    dynamicLayout_->addWidget(settingRow("Setup address", "", addressControl(QString::fromStdString(status_.bootstrapUrl), detail_)));

    auto* codeControl = new QWidget(detail_);
    auto* codeLine = new QHBoxLayout(codeControl);
    codeLine->setContentsMargins(0, 0, 0, 0);
    codeLine->setSpacing(12);
    auto* code = new QLabel(QString::fromStdString(status_.pairingCode), codeControl);
    QFont codeFont = code->font();
    codeFont.setPointSizeF(codeFont.pointSizeF() * 1.35);
    codeFont.setStyleHint(QFont::Monospace);
    code->setFont(codeFont);
    code->setTextInteractionFlags(Qt::TextSelectableByMouse);
    auto* rotate = button("New code", codeControl);
    connect(rotate, &QPushButton::clicked, this, &WebPage::rotateCode);
    codeLine->addWidget(code);
    codeLine->addWidget(rotate);
    dynamicLayout_->addWidget(settingRow("Pairing code", "", codeControl));
    codeNote_ = noteLabel("");
    dynamicLayout_->addWidget(codeNote_);

    if (!status_.qrMatrix.empty()) {
        auto* qrCard = new QFrame(detail_);
        qrCard->setObjectName("card");
        auto* qrRow = new QHBoxLayout(qrCard);
        qrRow->setContentsMargins(16, 14, 16, 14);
        qrRow->setSpacing(16);
        qrRow->addWidget(new WebQr(status_.qrMatrix, qrCard));
        auto* notes = new QVBoxLayout;
        notes->setSpacing(6);
        notes->addWidget(label("Scan with a phone or another computer on this network.", qrCard));
        notes->addWidget(noteLabel("Open the setup address once to install this computer's certificate, then open the HTTPS address and enter the pairing code.", qrCard));
        notes->addStretch();
        qrRow->addLayout(notes, 1);
        dynamicLayout_->addWidget(qrCard);
    }

    if (!status_.certificateFingerprint.empty()) {
        auto* fingerprint = new QLabel(QString::fromStdString(status_.certificateFingerprint), detail_);
        fingerprint->setTextFormat(Qt::PlainText);
        fingerprint->setTextInteractionFlags(Qt::TextSelectableByMouse);
        fingerprint->setWordWrap(true);
        QFont mono = fingerprint->font();
        mono.setStyleHint(QFont::Monospace);
        fingerprint->setFont(mono);
        dynamicLayout_->addWidget(settingRow("Certificate fingerprint", "", fingerprint));
    }

    const WebActivity& activity = status_.activity;
    if (activity.screen || activity.input || activity.camera || activity.microphone || activity.sound) {
        dynamicLayout_->addWidget(sectionTitle("Browser activity"));
        auto* card = new QFrame(detail_);
        card->setObjectName("card");
        auto* column = new QVBoxLayout(card);
        column->setContentsMargins(16, 14, 16, 14);
        column->setSpacing(8);
        if (activity.screen) {
            column->addWidget(label(L::f("Screen: %@ fps", activity.screenFps), card));
        }
        if (activity.input) {
            column->addWidget(label(L::t("Remote control: on"), card));
        }
        if (activity.camera) {
            column->addWidget(label(L::t("Camera in use by a browser"), card));
        }
        if (activity.microphone) {
            column->addWidget(label(L::t("Microphone in use by a browser"), card));
        }
        if (activity.sound) {
            column->addWidget(label(L::t("Computer sound is playing in a browser"), card));
        }
        if (activity.camera || activity.microphone || activity.sound) {
            auto* stop = button("Stop", card);
            connect(stop, &QPushButton::clicked, this, &WebPage::stopBrowserMedia);
            auto* row = new QHBoxLayout;
            row->addWidget(stop);
            row->addStretch();
            column->addLayout(row);
        }
        dynamicLayout_->addWidget(card);
    }

    dynamicLayout_->addWidget(sectionTitle("Paired browsers"));
    if (status_.browsers.empty()) {
        dynamicLayout_->addWidget(noteLabel("No browsers are paired yet. Turn Nexus Web on and enter the pairing code in a browser."));
    } else {
        for (const WebBrowser& browser : status_.browsers) {
            dynamicLayout_->addWidget(browserCard(browser));
        }
    }
}

QFrame* WebPage::browserCard(const WebBrowser& browser) {
    auto* frame = new QFrame(detail_);
    frame->setObjectName("card");
    auto* column = new QVBoxLayout(frame);
    column->setContentsMargins(16, 14, 16, 14);
    column->setSpacing(10);

    auto* header = new QHBoxLayout;
    header->setSpacing(10);
    auto* dot = new QLabel(frame);
    dot->setFixedSize(10, 10);
    dot->setPixmap(statusDot(browser.connected, frame));
    header->addWidget(dot, 0, Qt::AlignVCenter);
    auto* text = new QVBoxLayout;
    text->setSpacing(2);
    auto* name = new QLabel(QString::fromStdString(browser.name), frame);
    QFont nameFont = name->font();
    nameFont.setWeight(QFont::DemiBold);
    name->setFont(nameFont);
    name->setWordWrap(true);
    text->addWidget(name);
    text->addWidget(noteLabel(browser.connected ? "Connected" : "Disconnected", frame));
    header->addLayout(text, 1);

    const QString id = QString::fromStdString(browser.deviceId);
    if (browser.activeSessions > 0) {
        auto* disconnect = button("Disconnect", frame);
        connect(disconnect, &QPushButton::clicked, this, [this, id] { disconnectBrowser(id); });
        header->addWidget(disconnect);
    }
    auto* revoke = button("Revoke", frame);
    revoke->setObjectName("destructive");
    connect(revoke, &QPushButton::clicked, this, [this, id, browserName = QString::fromStdString(browser.name)] { revokeBrowser(id, browserName); });
    header->addWidget(revoke);
    column->addLayout(header);

    for (const WebPermission permission : allWebPermissions()) {
        auto* row = new QHBoxLayout;
        row->setSpacing(12);
        row->addWidget(label(webPermissionTitle(permission), frame), 1);
        auto* toggle = new Switch(frame);
        toggle->setChecked(webPermissionAllows(browser.permissions, permission));
        const QString key = QString::fromUtf8(webPermissionKey(permission));
        connect(toggle, &Switch::toggled, this, [this, id, key](bool on) { setPermission(id, key, on); });
        row->addWidget(toggle, 0, Qt::AlignVCenter);
        column->addLayout(row);
    }
    return frame;
}

void WebPage::setEnabled(bool on) {
    if (busy_) {
        return;
    }
    Core* core = session_->core();
    if (core == nullptr) {
        refresh(true);
        return;
    }
    busy_ = true;
    errorText_.clear();
    if (allow_ != nullptr) {
        allow_->setEnabled(false);
    }
    const bool ok = on ? core->webStart(0, 0, true) : core->webStop();
    if (!ok) {
        errorText_ = QString::fromStdString(core->error());
    }
    busy_ = false;
    refresh(true);
}

void WebPage::rotateCode() {
    Core* core = session_->core();
    if (core == nullptr) {
        return;
    }
    errorText_.clear();
    const std::string json = core->webRotateCode();
    if (json.empty()) {
        errorText_ = QString::fromStdString(core->error());
    } else {
        status_ = WebStatus::parse(json);
    }
    refresh(true);
}

void WebPage::setPermission(const QString& deviceId, const QString& key, bool allowed) {
    Core* core = session_->core();
    if (core == nullptr) {
        return;
    }
    errorText_.clear();
    if (!core->webSetPermission(deviceId.toStdString(), key.toStdString(), allowed)) {
        errorText_ = QString::fromStdString(core->error());
    }
    refresh(true);
}

void WebPage::disconnectBrowser(const QString& deviceId) {
    Core* core = session_->core();
    if (core == nullptr) {
        return;
    }
    errorText_.clear();
    if (!core->webDisconnect(deviceId.toStdString())) {
        errorText_ = QString::fromStdString(core->error());
    }
    refresh(true);
}

void WebPage::revokeBrowser(const QString& deviceId, const QString& name) {
    auto* box = new QMessageBox(QMessageBox::Warning, L::t("Revoke this browser?"),
        L::f("%@ will lose its saved trust and have to pair again.", name), QMessageBox::NoButton, detail_->window());
    auto* confirm = box->addButton(L::t("Revoke"), QMessageBox::DestructiveRole);
    box->addButton(L::t("Cancel"), QMessageBox::RejectRole);
    box->setAttribute(Qt::WA_DeleteOnClose);
    connect(box, &QMessageBox::finished, this, [this, box, confirm, deviceId] {
        if (box->clickedButton() != confirm) {
            return;
        }
        Core* core = session_->core();
        if (core == nullptr) {
            return;
        }
        errorText_.clear();
        if (!core->webRevoke(deviceId.toStdString())) {
            errorText_ = QString::fromStdString(core->error());
        }
        refresh(true);
    });
    box->open();
}

void WebPage::stopBrowserMedia() {
    Core* core = session_->core();
    if (core == nullptr) {
        return;
    }
    errorText_.clear();
    if (!core->webStopBrowserMedia()) {
        errorText_ = QString::fromStdString(core->error());
    }
    refresh(true);
}

void WebPage::updateCodeNote() {
    if (codeNote_ == nullptr) {
        return;
    }
    const std::uint64_t now = static_cast<std::uint64_t>(std::max<qint64>(0, QDateTime::currentSecsSinceEpoch()));
    const long long remaining = webCodeRemaining(status_.pairingCodeExpiresUnix, now);
    codeNote_->setText(remaining <= 0
        ? L::t("The pairing code is being renewed.")
        : L::f("The code expires in %@ and can be used once.", QString::fromStdString(webRemainingText(remaining))));
}

}
