#include "CallWindowHost.hpp"

#include "CallWindow.hpp"
#include "ChildProcess.hpp"
#include "L.hpp"
#include "Session.hpp"
#include "SystemTheme.hpp"

#include <QApplication>
#include <QCoreApplication>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QProcess>
#include <QProcessEnvironment>
#include <QSocketNotifier>

#include <cstdio>
#include <unistd.h>

namespace nexus {
namespace {

QByteArray line(const QJsonObject& object) {
    return QJsonDocument(object).toJson(QJsonDocument::Compact) + '\n';
}

}

CallWindowHost::CallWindowHost(QWidget* owner, QObject* parent) : QObject(parent), owner_(owner) {}

CallWindowHost::~CallWindowHost() {
    if (process_ != nullptr) {
        process_->closeWriteChannel();
        if (!process_->waitForFinished(500)) {
            process_->terminate();
            if (!process_->waitForFinished(500)) process_->kill();
        }
    }
    delete widget_;
}

bool CallWindowHost::useX11Helper() const {
    return QGuiApplication::platformName().startsWith("wayland") && !qEnvironmentVariableIsEmpty("DISPLAY");
}

CallWindow* CallWindowHost::directWindow() {
    if (widget_ == nullptr) {
        widget_ = new CallWindow(nullptr);
        widget_->setOwner(owner_);
        connect(widget_, &CallWindow::action, this, &CallWindowHost::action);
        connect(widget_, &CallWindow::closed, this, &CallWindowHost::closed);
    }
    return widget_;
}

bool CallWindowHost::ensureHelper() {
    if (process_ != nullptr && process_->state() != QProcess::NotRunning) return true;
    if (process_ != nullptr) {
        process_->deleteLater();
        process_ = nullptr;
    }
    auto* process = new QProcess(this);
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    environment.insert("QT_QPA_PLATFORM", "xcb");
    process->setProcessEnvironment(environment);
    process->setProcessChannelMode(QProcess::ForwardedErrorChannel);
    endWithNexus(process);
    connect(process, &QProcess::readyReadStandardOutput, this, &CallWindowHost::readEvents);
    process->start(QCoreApplication::applicationFilePath(), {"--call-window-helper"});
    if (!process->waitForStarted(1000)) {
        process->deleteLater();
        return false;
    }
    process_ = process;
    return true;
}

bool CallWindowHost::send(const QJsonObject& message) {
    if (process_ == nullptr || process_->state() != QProcess::Running) return false;
    process_->write(line(message));
    return true;
}

void CallWindowHost::readEvents() {
    if (process_ == nullptr) return;
    buffer_.append(process_->readAllStandardOutput());
    int newline;
    while ((newline = buffer_.indexOf('\n')) >= 0) {
        const QByteArray raw = buffer_.left(newline);
        buffer_.remove(0, newline + 1);
        const QJsonObject event = QJsonDocument::fromJson(raw).object();
        const QString kind = event.value("kind").toString();
        if (kind == "action") {
            emit action(event.value("callId").toString(), event.value("action").toString(), event.value("value").toString());
        } else if (kind == "closed") {
            emit closed();
        }
    }
}

void CallWindowHost::showCall(const QString& peerName, const QJsonObject& call, bool muted) {
    if (useX11Helper()) {
        if (ensureHelper()
            && send(QJsonObject{{"kind", "show"}, {"peer", peerName}, {"call", call}, {"muted", muted}})) {
            return;
        }
    }
    directWindow()->showCall(peerName, call, muted);
}

void CallWindowHost::updateCall(const QString& peerName, const QJsonObject& call, bool muted) {
    if (process_ != nullptr && process_->state() == QProcess::Running) {
        send(QJsonObject{{"kind", "update"}, {"peer", peerName}, {"call", call}, {"muted", muted}});
        return;
    }
    if (widget_ != nullptr) widget_->updateCall(peerName, call, muted);
}

void CallWindowHost::hideWindow() {
    if (process_ != nullptr && process_->state() == QProcess::Running) {
        send(QJsonObject{{"kind", "hide"}});
        return;
    }
    if (widget_ != nullptr) widget_->hideWindow();
}

void CallWindowHost::setStatus(const QString& text) {
    if (process_ != nullptr && process_->state() == QProcess::Running) {
        send(QJsonObject{{"kind", "status"}, {"text", text}});
        return;
    }
    if (widget_ != nullptr) widget_->setStatus(text);
}

int runCallWindowHelper(int argc, char** argv) {
    QApplication app(argc, argv);
    QApplication::setApplicationName("Nexus");
    QApplication::setStyle("Fusion");
    QApplication::setQuitOnLastWindowClosed(false);
    const QString dataDir = Session::dataDirectory();
    L::load(dataDir);
    new SystemTheme(app);

    CallWindow window(nullptr);
    const auto emitEvent = [](const QJsonObject& event) {
        const QByteArray bytes = line(event);
        std::fwrite(bytes.constData(), 1, static_cast<std::size_t>(bytes.size()), stdout);
        std::fflush(stdout);
    };
    QObject::connect(&window, &CallWindow::action, &app, [emitEvent](const QString& callId, const QString& action, const QString& value) {
        emitEvent(QJsonObject{{"kind", "action"}, {"callId", callId}, {"action", action}, {"value", value}});
    });
    QObject::connect(&window, &CallWindow::closed, &app, [emitEvent] {
        emitEvent(QJsonObject{{"kind", "closed"}});
    });

    QByteArray buffer;
    QSocketNotifier notifier(STDIN_FILENO, QSocketNotifier::Read);
    QObject::connect(&notifier, &QSocketNotifier::activated, &app, [&] {
        char chunk[4096];
        const ssize_t count = ::read(STDIN_FILENO, chunk, sizeof(chunk));
        if (count <= 0) {
            QApplication::quit();
            return;
        }
        buffer.append(chunk, static_cast<int>(count));
        int newline;
        while ((newline = buffer.indexOf('\n')) >= 0) {
            const QByteArray raw = buffer.left(newline);
            buffer.remove(0, newline + 1);
            const QJsonObject message = QJsonDocument::fromJson(raw).object();
            const QString kind = message.value("kind").toString();
            if (kind == "show") {
                window.showCall(message.value("peer").toString(), message.value("call").toObject(), message.value("muted").toBool());
            } else if (kind == "update") {
                window.updateCall(message.value("peer").toString(), message.value("call").toObject(), message.value("muted").toBool());
            } else if (kind == "hide") {
                window.hideWindow();
            } else if (kind == "status") {
                window.setStatus(message.value("text").toString());
            }
        }
    });
    return app.exec();
}

}
