#include "AppUpdater.hpp"

#include "UpdatePlan.hpp"
#include "nexus.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QProcess>
#include <QStandardPaths>

namespace nexus {

namespace {

const char* noNetwork = "Could not reach GitHub. Check the internet connection and try again.";
const char* badList = "The update list could not be read.";
const char* noList = "The newest Nexus release has no update list yet.";

// GitHub answers, but the newest release carries no latest.json.
bool missing(QNetworkReply* reply) {
    return reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt() == 404;
}
const char* installFailed = "The update could not be installed.";
const char* refused = "The password was not given. Install the update yourself:";

QString takeMessage(NexusResult result) {
    QString text = result.message ? QString::fromUtf8(result.message) : QString();
    if (result.message) {
        nexus_string_free(result.message);
    }
    return result.status == NEXUS_OK ? QString() : (text.isEmpty() ? QString(badList) : text);
}

QString osRelease() {
    QFile file("/etc/os-release");
    return file.open(QIODevice::ReadOnly) ? QString::fromUtf8(file.readAll()) : QString();
}

}

AppUpdater::AppUpdater(const QString& currentVersion, QObject* parent)
    : QObject(parent), version_(currentVersion) {
    kind_ = QString::fromStdString(updateKind(qEnvironmentVariable("APPIMAGE").toStdString(),
        QCoreApplication::applicationFilePath().toStdString(), osRelease().toStdString()));
}

void AppUpdater::get(const QString& url, std::function<void(QNetworkReply*)> done) {
    if (!network_) {
        network_ = new QNetworkAccessManager(this);
    }
    QNetworkRequest request{QUrl(url)};
    request.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("Nexus"));
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setTransferTimeout(30000);
    QNetworkReply* reply = network_->get(request);
    connect(reply, &QNetworkReply::finished, this, [reply, done] {
        reply->deleteLater();
        done(reply);
    });
}

void AppUpdater::check(std::function<void(const UpdateOffer&, const QString&)> done) {
    get(QString::fromUtf8(nexus_update_manifest_url()), [this, done](QNetworkReply* listReply) {
        if (listReply->error() != QNetworkReply::NoError) {
            done({}, missing(listReply) ? noList : noNetwork);
            return;
        }
        const QByteArray json = listReply->readAll();
        get(QString::fromUtf8(nexus_update_signature_url()), [this, done, json](QNetworkReply* sigReply) {
            if (sigReply->error() != QNetworkReply::NoError) {
                done({}, missing(sigReply) ? noList : noNetwork);
                return;
            }
            const QByteArray sig = sigReply->readAll();
            // A build from source has no file kind; the core then offers the version without a file.
            const QByteArray kind = (kind_.isEmpty() ? QStringLiteral("linux-source") : kind_).toUtf8();
            char* text = nullptr;
            const QString error = takeMessage(nexus_update_check(reinterpret_cast<const uint8_t*>(json.constData()), json.size(),
                reinterpret_cast<const uint8_t*>(sig.constData()), sig.size(), version_.toUtf8().constData(), kind.constData(), &text));
            if (!error.isEmpty() || !text) {
                done({}, error.isEmpty() ? QString(badList) : error);
                return;
            }
            const QJsonObject o = QJsonDocument::fromJson(QByteArray(text)).object();
            nexus_string_free(text);
            manifest_ = json;
            signature_ = sig;
            UpdateOffer offer;
            offer.available = o.value("available").toBool();
            offer.manual = o.value("manual").toBool();
            offer.version = o.value("version").toString();
            offer.notes = o.value("notes").toString();
            offer.releaseUrl = o.value("release_url").toString();
            const QJsonObject file = o.value("file").toObject();
            offer.fileName = file.value("name").toString();
            offer.fileSize = static_cast<qint64>(file.value("size").toDouble());
            offer.fileUrl = file.value("url").toString();
            done(offer, {});
        });
    });
}

void AppUpdater::install(const UpdateOffer& offer, std::function<void(double)> progress, std::function<void(const QString&, const QString&)> done) {
    if (offer.fileName.isEmpty() || manifest_.isEmpty()) {
        done(badList, {});
        return;
    }
    const bool appImage = kind_ == "linux-appimage";
    const QString target = qEnvironmentVariable("APPIMAGE");
    QString folder = QStandardPaths::writableLocation(QStandardPaths::CacheLocation) + "/update";
    QDir().mkpath(folder);
    const QString path = appImage ? target + ".update" : folder + "/" + offer.fileName;
    auto* file = new QFile(path, this);
    if (!file->open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        delete file;
        done(appImage ? "Nexus cannot write next to its AppImage. Move it to a folder you can write to." : installFailed, {});
        return;
    }
    if (!network_) {
        network_ = new QNetworkAccessManager(this);
    }
    QNetworkRequest request{QUrl(offer.fileUrl)};
    request.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("Nexus"));
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    QNetworkReply* reply = network_->get(request);
    const qint64 size = offer.fileSize;
    connect(reply, &QNetworkReply::readyRead, this, [reply, file, size] {
        if (file->size() + reply->bytesAvailable() > size) {
            reply->abort();
            return;
        }
        file->write(reply->readAll());
    });
    connect(reply, &QNetworkReply::downloadProgress, this, [progress, size](qint64 received, qint64) {
        progress(size > 0 ? static_cast<double>(received) / static_cast<double>(size) : 1.0);
    });
    connect(reply, &QNetworkReply::finished, this, [this, reply, file, path, offer, appImage, target, done] {
        reply->deleteLater();
        file->write(reply->readAll());
        file->close();
        file->deleteLater();
        if (reply->error() != QNetworkReply::NoError) {
            QFile::remove(path);
            done(noNetwork, {});
            return;
        }
        const QString error = takeMessage(nexus_update_verify_file(reinterpret_cast<const uint8_t*>(manifest_.constData()), manifest_.size(),
            reinterpret_cast<const uint8_t*>(signature_.constData()), signature_.size(), offer.fileName.toUtf8().constData(), path.toUtf8().constData()));
        if (!error.isEmpty()) {
            QFile::remove(path);
            done(error, {});
            return;
        }
        if (appImage) {
            if (!swapAppImage(target.toStdString(), path.toStdString()) || !QProcess::startDetached(target, {"--restarted"})) {
                QFile::remove(path);
                done(installFailed, {});
                return;
            }
            done({}, {});
            return;
        }
        installPackage(path, done);
    });
}

void AppUpdater::installPackage(const QString& path, std::function<void(const QString&, const QString&)> done) {
    QFile list(QFileInfo(path).absolutePath() + "/latest.json");
    QFile sig(QFileInfo(path).absolutePath() + "/latest.json.sig");
    if (!list.open(QIODevice::WriteOnly | QIODevice::Truncate) || !sig.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        done(installFailed, {});
        return;
    }
    list.write(manifest_);
    sig.write(signature_);
    list.close();
    sig.close();
    auto* process = new QProcess(this);
    process->setProcessChannelMode(QProcess::MergedChannels);
    const QString command = QString::fromStdString(manualInstallCommand(kind_.toStdString(), path.toStdString()));
    connect(process, &QProcess::finished, this, [process, done, command](int code, QProcess::ExitStatus status) {
        process->deleteLater();
        if (status == QProcess::NormalExit && code == 0) {
            // The package manager does not start Nexus again; the new binary waits for this one to quit.
            QProcess::startDetached("/usr/bin/nexus", {"--restarted"});
            done({}, {});
            return;
        }
        qWarning("Update: install-update exit %d: %s", code, process->readAll().right(2000).constData());
        // pkexec: 126 when the dialog was closed, 127 when the password was refused.
        if (code == 126 || code == 127) {
            done(refused, command);
        } else if (code == 2) {
            done("The downloaded file does not match the signed update list.", {});
        } else {
            done(installFailed, command);
        }
    });
    connect(process, &QProcess::errorOccurred, this, [process, done, command](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) {
            process->deleteLater();
            done(refused, command);
        }
    });
    process->start("pkexec", {"/usr/lib/nexus/install-update", kind_, list.fileName(), sig.fileName(), path});
}

}
