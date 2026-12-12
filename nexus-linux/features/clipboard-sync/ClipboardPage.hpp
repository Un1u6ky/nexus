#pragma once

#include "ClipboardBoard.hpp"
#include "Page.hpp"

#include <QImage>
#include <QString>

class QLineEdit;
class QLabel;
class QPushButton;
class QStackedWidget;
class QVBoxLayout;

namespace nexus {

class Switch;

class Session;

class ClipboardPage : public Page {
    Q_OBJECT

public:
    ClipboardPage(Session* session, QWidget* parent);

    QString title() const override { return "Clipboard sync"; }
    Glyph glyph() const override { return Glyph::Clipboard; }
    QString tab() const override { return "clipboard"; }
    QWidget* detail() override { return detail_; }
    void shown() override;
    void render() override;

private:
    void copied();
    void poll();
    void sendText(const QString& text);
    void deliverText(const QString& text);
    void deliverImage(const QByteArray& png);
    void sendImage(const QImage& image);
    void receivedText(const QString& peer, const QString& text);
    void receivedImage(const QString& peer, const QString& path);
    void remember(const ClipItem& item);
    void putBack(const ClipItem& item);
    void saveHistory(const std::vector<std::string>& dropped);
    std::string sourceName(const QString& peerId = {}) const;
    std::vector<std::string> targets() const;
    QString historyDir() const;
    bool enabled() const;

    Session* session_;
    QWidget* detail_ = nullptr;
    Switch* toggle_ = nullptr;
    QLineEdit* search_ = nullptr;
    QPushButton* clear_ = nullptr;
    QLabel* note_ = nullptr;
    QLabel* header_ = nullptr;
    QLabel* error_ = nullptr;
    QStackedWidget* states_ = nullptr;
    QVBoxLayout* list_ = nullptr;
    ClipHistory history_;
    EchoGuard echo_;
    QString shownKey_;
    QString lastSignature_;
    QString lastSentText_;
    std::uint64_t lastSentImage_ = 0;
    int pollTicks_ = 0;
    bool writing_ = false;
    bool loaded_ = false;
};

}
