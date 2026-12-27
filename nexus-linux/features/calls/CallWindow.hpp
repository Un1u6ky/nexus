#pragma once

#include <QPointer>
#include <QJsonObject>
#include <QString>
#include <QWidget>

class QCloseEvent;
class QHBoxLayout;
class QLabel;
class QTimer;
class QVBoxLayout;

namespace nexus {

// The small always-on-top window for an incoming or active call. It never takes the keyboard
// focus, and closing it only hides the window: the call stays on the Calls page.
class CallWindow : public QWidget {
    Q_OBJECT

public:
    explicit CallWindow(QWidget* parent = nullptr);

    // The main window: while it is on screen the call window is its transient child, so the
    // Wayland compositor keeps the call window above it even without focusing it.
    void setOwner(QWidget* owner);

    // Shows the call, or updates a visible window without opening one when it was closed.
    void showCall(const QString& peerName, const QJsonObject& call, bool muted);
    void updateCall(const QString& peerName, const QJsonObject& call, bool muted);
    void hideWindow();
    void setStatus(const QString& text);
    QString callId() const { return callId_; }

signals:
    void action(const QString& callId, const QString& action, const QString& value);
    // The window was closed by the person: the call is still ringing and is not declined.
    void closed();

protected:
    void closeEvent(QCloseEvent* event) override;

private:
    void apply(const QString& peerName, const QJsonObject& call, bool muted);
    void fill();
    void tick();
    QString elapsedText() const;

    QString peerName_;
    QJsonObject call_;
    QString callId_;
    QPointer<QWidget> owner_;
    bool muted_ = false;
    bool keypadOpen_ = false;
    bool placed_ = false;
    QLabel* title_ = nullptr;
    QLabel* source_ = nullptr;
    QLabel* state_ = nullptr;
    QLabel* timer_ = nullptr;
    QLabel* status_ = nullptr;
    QHBoxLayout* actions_ = nullptr;
    QWidget* keypad_ = nullptr;
    QTimer* tick_ = nullptr;
};

}
