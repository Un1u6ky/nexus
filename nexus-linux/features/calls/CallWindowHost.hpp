#pragma once

#include <QByteArray>
#include <QJsonObject>
#include <QObject>
#include <QString>

class QProcess;
class QWidget;

namespace nexus {

class CallWindow;

// The call window of CallsPage. On an X11 session, or as a fallback when XWayland is not
// reachable, it is the CallWindow widget of this process. On a Wayland session it runs in a
// small helper process on XWayland instead, so the window can sit at the right edge of the
// screen, which a Wayland client cannot place itself.
class CallWindowHost : public QObject {
    Q_OBJECT

public:
    explicit CallWindowHost(QWidget* owner, QObject* parent = nullptr);
    ~CallWindowHost() override;

    void showCall(const QString& peerName, const QJsonObject& call, bool muted);
    void updateCall(const QString& peerName, const QJsonObject& call, bool muted);
    void hideWindow();
    void setStatus(const QString& text);

signals:
    void action(const QString& callId, const QString& action, const QString& value);
    void closed();

private:
    bool ensureHelper();
    bool send(const QJsonObject& message);
    void readEvents();
    CallWindow* directWindow();
    bool useX11Helper() const;

    QWidget* owner_ = nullptr;
    CallWindow* widget_ = nullptr;
    QProcess* process_ = nullptr;
    QByteArray buffer_;
};

// The --call-window-helper process: shows one CallWindow on X11 (or XWayland) and speaks
// JSON lines with the Nexus process over stdin and stdout.
int runCallWindowHelper(int argc, char** argv);

}
