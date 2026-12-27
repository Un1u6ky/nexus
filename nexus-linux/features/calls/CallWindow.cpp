#include "CallWindow.hpp"

#include "CallRules.hpp"
#include "L.hpp"
#include "ui/Ui.hpp"

#include <QCloseEvent>
#include <QDateTime>
#include <QGridLayout>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QJsonArray>
#include <QLabel>
#include <QPushButton>
#include <QRect>
#include <QScreen>
#include <QStringList>
#include <QTimer>
#include <QVBoxLayout>
#include <QWindow>

#include <algorithm>
#include <vector>

namespace nexus {
namespace {

QString stateLabel(const QString& state, const QString& direction) {
    if (state == "ringing") {
        return L::t(direction == "outgoing" ? "Ringing" : "Incoming call");
    }
    if (state == "dialing") return L::t("Dialing…");
    if (state == "active") return L::t("In call");
    if (state == "held") return L::t("On hold");
    return {};
}

QString clockText(qint64 seconds) {
    const qint64 hours = seconds / 3600;
    const qint64 minutes = (seconds % 3600) / 60;
    const qint64 rest = seconds % 60;
    if (hours > 0) {
        return QString("%1:%2:%3").arg(hours).arg(minutes, 2, 10, QChar('0')).arg(rest, 2, 10, QChar('0'));
    }
    return QString("%1:%2").arg(minutes).arg(rest, 2, 10, QChar('0'));
}

}

CallWindow::CallWindow(QWidget* parent) : QWidget(parent) {
    // A separate top-level window that stays over other windows and does not take focus from
    // the app the person is using. Closing it only hides it; the call is not declined.
    setWindowFlags(Qt::Window | Qt::WindowStaysOnTopHint | Qt::WindowTitleHint | Qt::WindowCloseButtonHint | Qt::WindowDoesNotAcceptFocus);
    setAttribute(Qt::WA_ShowWithoutActivating);
    setMinimumWidth(360);
    auto* column = new QVBoxLayout(this);
    column->setContentsMargins(20, 18, 20, 18);
    column->setSpacing(8);
    title_ = new QLabel(this);
    QFont titleFont = title_->font();
    titleFont.setPointSizeF(titleFont.pointSizeF() * 1.3);
    titleFont.setWeight(QFont::DemiBold);
    title_->setFont(titleFont);
    title_->setWordWrap(true);
    column->addWidget(title_);
    source_ = noteLabel("", this);
    column->addWidget(source_);
    auto* stateRow = new QHBoxLayout;
    stateRow->setSpacing(12);
    state_ = label("", this);
    timer_ = label("", this);
    stateRow->addWidget(state_);
    stateRow->addWidget(timer_);
    stateRow->addStretch();
    column->addLayout(stateRow);
    actions_ = new QHBoxLayout;
    actions_->setSpacing(8);
    column->addLayout(actions_);
    keypad_ = new QWidget(this);
    auto* keys = new QGridLayout(keypad_);
    keys->setContentsMargins(0, 4, 0, 0);
    keys->setSpacing(6);
    const QStringList digits = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"};
    for (int index = 0; index < digits.size(); ++index) {
        auto* key = button(digits.at(index), keypad_);
        key->setMinimumWidth(64);
        const QString value = digits.at(index);
        connect(key, &QPushButton::clicked, this, [this, value] {
            if (!callId_.isEmpty()) emit action(callId_, "keypad", value);
        });
        keys->addWidget(key, index / 3, index % 3);
    }
    keypad_->hide();
    column->addWidget(keypad_);
    status_ = errorLabel(this);
    column->addWidget(status_);
    column->addWidget(noteLabel("Call audio stays on the phone unless the phone is connected as a headset on Phone › Calls & Messages.", this));
    tick_ = new QTimer(this);
    connect(tick_, &QTimer::timeout, this, &CallWindow::tick);
    tick_->start(1000);
}

void CallWindow::apply(const QString& peerName, const QJsonObject& call, bool muted) {
    const QString nextId = call.value("callId").toString();
    if (nextId != callId_) {
        keypadOpen_ = false;
        status_->clear();
        status_->hide();
    }
    callId_ = nextId;
    call_ = call;
    peerName_ = peerName;
    muted_ = muted;
    fill();
}

void CallWindow::setOwner(QWidget* owner) {
    owner_ = owner;
}

void CallWindow::showCall(const QString& peerName, const QJsonObject& call, bool muted) {
    apply(peerName, call, muted);
    const bool wayland = QGuiApplication::platformName().startsWith("wayland");
    if (wayland && owner_ != nullptr) {
        QWidget* top = owner_->window();
        const bool shown = top != nullptr && top->isVisible() && !top->isMinimized();
        createWinId();
        if (QWindow* window = windowHandle()) {
            QWindow* parent = shown ? top->windowHandle() : nullptr;
            if (window->transientParent() != parent) window->setTransientParent(parent);
        }
    }
    const bool first = !placed_;
    if (first) {
        placed_ = true;
        adjustSize();
    }
    setWindowTitle(L::t(call_.value("state").toString() == "ringing" ? "Incoming call" : "Call"));
    show();
    if (first && !wayland) {
        QTimer::singleShot(0, this, [this] {
            adjustSize();
            if (const QScreen* screen = QGuiApplication::primaryScreen()) {
                const QRect area = screen->availableGeometry();
                move(area.right() - width() - 24, area.top() + (area.height() - height()) / 2);
            }
        });
    }
    raise();
}

void CallWindow::updateCall(const QString& peerName, const QJsonObject& call, bool muted) {
    apply(peerName, call, muted);
    setWindowTitle(L::t(call_.value("state").toString() == "ringing" ? "Incoming call" : "Call"));
}

void CallWindow::hideWindow() {
    hide();
}

void CallWindow::setStatus(const QString& text) {
    status_->setText(text);
    status_->setVisible(!text.isEmpty());
}

void CallWindow::closeEvent(QCloseEvent* event) {
    event->ignore();
    hide();
    emit closed();
}

void CallWindow::fill() {
    clearLayout(actions_);
    const QString state = call_.value("state").toString();
    const QString direction = call_.value("direction").toString();
    const QString number = call_.value("number").toString();
    const QString name = call_.value("name").toString();
    const QString app = call_.value("app").toString();
    title_->setText(!name.isEmpty() ? name : !number.isEmpty() ? number : L::t("Unknown caller"));
    QStringList source;
    if (!name.isEmpty() && !number.isEmpty()) source << number;
    if (!app.isEmpty()) source << app;
    if (!peerName_.isEmpty()) source << peerName_;
    source_->setText(source.join(" · "));
    source_->setVisible(!source.isEmpty());
    state_->setText(stateLabel(state, direction));

    std::vector<std::string> available;
    for (const auto& value : call_.value("actions").toArray()) {
        available.push_back(value.toString().toStdString());
    }
    const auto allowed = [&](const char* action) {
        return callActionAvailable(state.toStdString(), available, action);
    };
    const auto add = [&](const QString& text, const QString& action, const QString& value, bool accent, bool destructive = false) {
        auto* control = accent ? accentButton(text, this) : button(text, this);
        if (destructive) control->setObjectName("destructive");
        connect(control, &QPushButton::clicked, this, [this, action, value] {
            if (!callId_.isEmpty()) emit this->action(callId_, action, value);
        });
        actions_->addWidget(control);
        return control;
    };
    if (allowed("answer")) add("Answer", "answer", {}, true);
    if (allowed("decline")) add("Decline", "decline", {}, false);
    if (allowed("end")) add("End", "end", {}, true, true);
    if (allowed("hold")) add("Hold", "hold", {}, false);
    if (allowed("resume")) add("Resume", "resume", {}, true);
    if (allowed("mute")) add(muted_ ? "Unmute" : "Mute", "mute", muted_ ? "false" : "true", false);
    if (allowed("keypad")) {
        auto* pad = button("Keypad", this);
        connect(pad, &QPushButton::clicked, this, [this] {
            keypadOpen_ = !keypadOpen_;
            keypad_->setVisible(keypadOpen_);
            adjustSize();
        });
        actions_->addWidget(pad);
    }
    actions_->addStretch();
    keypad_->setVisible(keypadOpen_ && allowed("keypad"));
    timer_->setVisible(state == "active" || state == "held");
    timer_->setText(elapsedText());
    adjustSize();
}

void CallWindow::tick() {
    if (isVisible() && timer_->isVisible()) {
        timer_->setText(elapsedText());
    }
}

QString CallWindow::elapsedText() const {
    const qint64 since = static_cast<qint64>(call_.value("since").toDouble());
    if (since <= 0) return QStringLiteral("0:00");
    const qint64 seconds = std::max<qint64>(0, (QDateTime::currentMSecsSinceEpoch() - since) / 1000);
    return clockText(seconds);
}

}
