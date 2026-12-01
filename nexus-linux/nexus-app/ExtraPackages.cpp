#include "ExtraPackages.hpp"

#include "DesktopEntry.hpp"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QProcess>

namespace nexus {

CameraModule cameraModule() {
    if (QFile::exists("/sys/module/v4l2loopback")) {
        return CameraModule::Loaded;
    }
    QProcess modinfo;
    modinfo.start("modinfo", {"-n", "v4l2loopback"});
    if (modinfo.waitForFinished(2000) && modinfo.exitStatus() == QProcess::NormalExit && modinfo.exitCode() == 0) {
        return CameraModule::NotLoaded;
    }
    return CameraModule::Missing;
}

bool filesInstalled() {
    return QFile::exists("/usr/bin/nautilus");
}

bool filesExtensionInstalled() {
    // Debian and Ubuntu keep it under the multiarch folder, Fedora under lib64, Arch under lib.
    for (const QString& folder : {QString("/usr/lib/x86_64-linux-gnu"), QString("/usr/lib/aarch64-linux-gnu"), QString("/usr/lib64"), QString("/usr/lib")}) {
        if (QFile::exists(folder + "/nautilus/extensions-4/libnautilus-python.so")) {
            return true;
        }
    }
    return false;
}

namespace {

// The folder the AppImage is mounted on, empty otherwise.
QString appDir() {
    return portableApp() ? qEnvironmentVariable("APPDIR") : QString();
}

QByteArray readAll(const QString& path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray();
}

void runInstaller(const QStringList& arguments, QObject* context, std::function<void(InstallResult)> done) {
    auto* process = new QProcess(context);
    process->setProcessChannelMode(QProcess::MergedChannels);
    QObject::connect(process, &QProcess::finished, context, [process, done](int code, QProcess::ExitStatus status) {
        const InstallResult result = installResult(code, status != QProcess::NormalExit);
        if (result != InstallResult::Done) {
            // The package manager's own words stay in the log, not in the window.
            qWarning("Install extra: exit %d: %s", code, process->readAll().right(2000).constData());
        }
        process->deleteLater();
        done(result);
    });
    QObject::connect(process, &QProcess::errorOccurred, context, [process, done](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) {
            qWarning("Install extra: pkexec did not start");
            process->deleteLater();
            done(InstallResult::Failed);
        }
    });
    const QString installer = extraInstaller();
    if (!appDir().isEmpty() && installer.startsWith(appDir())) {
        // sh -c <the installer's text> install-extra <arguments>: $0 is the name, $1… the arguments.
        process->start("pkexec", QStringList{"/bin/sh", "-c", QString::fromUtf8(readAll(installer)), "install-extra"} + arguments);
    } else {
        process->start("pkexec", QStringList{installer} + arguments);
    }
}

}

QString extraInstaller() {
    if (QFile::exists("/usr/lib/nexus/install-extra")) {
        return "/usr/lib/nexus/install-extra";
    }
    if (!appDir().isEmpty() && QFile::exists(appDir() + "/usr/lib/nexus/install-extra")) {
        return appDir() + "/usr/lib/nexus/install-extra";
    }
    // A build from source runs as nexus-linux/app/Nexus.
    const QString checkout = QDir(QCoreApplication::applicationDirPath()).absoluteFilePath("../packaging/install-extra.sh");
    return QFile::exists(checkout) ? QDir::cleanPath(checkout) : QString();
}

InstallResult installResult(int exitCode, bool crashed) {
    if (crashed) {
        return InstallResult::Failed;
    }
    switch (exitCode) {
    case 0: return InstallResult::Done;
    case 3: return InstallResult::NoPackage;
    case 4: return InstallResult::NeedsRestart;
    // pkexec: 126 when the dialog was closed, 127 when the password was refused.
    case 126:
    case 127: return InstallResult::NotAuthorized;
    default: return InstallResult::Failed;
    }
}

void installExtra(const QString& what, QObject* context, std::function<void(InstallResult)> done) {
    runInstaller({what}, context, std::move(done));
}

QString bundledPairingRule() {
    if (appDir().isEmpty()) {
        return {};
    }
    const QString path = appDir() + "/usr/share/nexus/local.nexus.pair.policy";
    return QFile::exists(path) ? path : QString();
}

void installPairingRule(QObject* context, std::function<void(InstallResult)> done) {
    runInstaller({"pairing", QString::fromUtf8(readAll(bundledPairingRule()))}, context, std::move(done));
}

}
