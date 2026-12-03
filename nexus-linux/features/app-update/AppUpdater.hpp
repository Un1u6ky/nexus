#pragma once

#include <QByteArray>
#include <QObject>
#include <QString>
#include <functional>

class QNetworkAccessManager;
class QNetworkReply;

namespace nexus {

// What Check for updates found, as the core read it from the signed latest.json.
struct UpdateOffer {
    bool available = false;
    bool manual = false;
    QString version;
    QString notes;
    QString releaseUrl;
    QString fileName;
    qint64 fileSize = 0;
    QString fileUrl;
};

// Settings › About › Check for updates and Update. Nexus goes to the internet only from these two buttons:
// nothing here runs at start or on a timer. Only github.com is asked, with a plain GET and the User-Agent "Nexus".
// An AppImage replaces itself; a package goes through pkexec and /usr/lib/nexus/install-update, which checks
// the signature again as root.
class AppUpdater : public QObject {
    Q_OBJECT
public:
    explicit AppUpdater(const QString& currentVersion, QObject* parent = nullptr);

    // "" for a build from source: Check still says whether there is a newer version.
    QString kind() const { return kind_; }

    // done(offer, error): error is an English sentence for L::t, empty on success.
    void check(std::function<void(const UpdateOffer&, const QString&)> done);
    // progress(0…1); done(error, manualCommand). On success an AppImage has been started and Nexus should quit;
    // a package has been installed and the new Nexus started. Either way the caller quits. manualCommand is set when pkexec was refused.
    void install(const UpdateOffer& offer, std::function<void(double)> progress, std::function<void(const QString&, const QString&)> done);

private:
    void get(const QString& url, std::function<void(QNetworkReply*)> done);
    void installPackage(const QString& path, std::function<void(const QString&, const QString&)> done);

    QString version_;
    QString kind_;
    QNetworkAccessManager* network_ = nullptr;
    QByteArray manifest_;
    QByteArray signature_;
};

}
