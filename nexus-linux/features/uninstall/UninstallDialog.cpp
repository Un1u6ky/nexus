#include "UninstallDialog.hpp"

#include "DesktopEntry.hpp"
#include "KeyStore.hpp"
#include "L.hpp"
#include "Session.hpp"
#include "UninstallPlan.hpp"
#include "UpdatePlan.hpp"
#include "nexus.h"

#include <QApplication>
#include <QCheckBox>
#include <QCoreApplication>
#include <QDir>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QMessageBox>
#include <QProcess>
#include <QPushButton>

#include <unistd.h>

namespace nexus {
namespace {

std::string env(const char* name) {
    return qEnvironmentVariable(name).toStdString();
}

uninstall::Places places() {
    QFile release("/etc/os-release");
    const std::string osRelease = release.open(QIODevice::ReadOnly) ? release.readAll().toStdString() : std::string();
    std::string kind = updateKind(env("APPIMAGE"), QCoreApplication::applicationFilePath().toStdString(), osRelease);
    if (kind == "linux-appimage" || !installedFromPackage()) {
        kind.clear();
    }
    return uninstall::Places::from(QDir::homePath().toStdString(), env("XDG_CONFIG_HOME"), env("XDG_DATA_HOME"),
        env("XDG_CACHE_HOME"), portableApp() ? env("APPIMAGE") : std::string(), kind);
}

bool exists(const std::string& path) {
    return QFileInfo::exists(QString::fromStdString(path));
}

QString listOf(const std::vector<uninstall::Item>& items) {
    QString text;
    for (const auto& item : items) {
        text += "• " + L::t(uninstall::title(item.kind)) + "\n";
    }
    return text.trimmed();
}

QString listOf(const std::vector<uninstall::Kind>& kinds) {
    QString text;
    for (const auto kind : kinds) {
        text += "• " + L::t(uninstall::title(kind)) + "\n";
    }
    return text.trimmed();
}

// pkexec /bin/sh -c script, waiting with the window still drawn. 0 is done; pkexec says 126 or 127 for a refusal.
int runAsRoot(const std::string& script) {
    QProcess process;
    process.setProcessChannelMode(QProcess::MergedChannels);
    QEventLoop loop;
    QObject::connect(&process, &QProcess::finished, &loop, &QEventLoop::quit);
    QObject::connect(&process, &QProcess::errorOccurred, &loop, [&loop](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) {
            loop.quit();
        }
    });
    process.start("pkexec", {"/bin/sh", "-c", QString::fromStdString("set -e\n" + script)});
    if (process.state() != QProcess::NotRunning) {
        loop.exec();
    }
    if (process.exitStatus() != QProcess::NormalExit || process.error() == QProcess::FailedToStart) {
        return -1;
    }
    if (process.exitCode() != 0) {
        qWarning("Uninstall: exit %d: %s", process.exitCode(), process.readAll().right(2000).constData());
    }
    return process.exitCode();
}

}

void showUninstall(QWidget* parent, Session* session, const std::function<void()>& quit) {
    const uninstall::Places where = places();
    QMessageBox ask(QMessageBox::Warning, L::t("Uninstall Nexus"), L::t("These are removed from this computer:"), QMessageBox::NoButton, parent);
    auto* forget = new QCheckBox(L::t("Also remove the device key and the list of trusted devices"));
    forget->setChecked(true);
    ask.setCheckBox(forget);
    const auto fill = [&ask, &where, forget] {
        const auto items = uninstall::present(where, forget->isChecked(), exists);
        QString text = listOf(items) + "\n\n" + L::t("Other devices will have to be paired with this computer again.");
        if (!uninstall::administratorScript(items, where.packageKind).empty()) {
            text += "\n" + L::t("The administrator password is asked once.");
        }
        ask.setInformativeText(text);
    };
    QObject::connect(forget, &QCheckBox::toggled, &ask, fill);
    fill();
    auto* yes = ask.addButton(L::t("Uninstall"), QMessageBox::DestructiveRole);
    ask.addButton(L::t("Cancel"), QMessageBox::RejectRole);
    ask.exec();
    if (ask.clickedButton() != yes) {
        return;
    }

    const bool forgetIdentity = forget->isChecked();
    const auto items = uninstall::present(where, forgetIdentity, exists);
    QApplication::setOverrideCursor(Qt::WaitCursor);
    // The core first: the key can go only once nothing has it open.
    session->close();
    std::vector<uninstall::Kind> left;
    if (forgetIdentity) {
        const QByteArray data = QString::fromStdString(where.dataDir()).toUtf8();
        const bool keyring = forgetKeys(data.constData());
        NexusResult result = nexus_forget_identity(data.constData());
        if (result.message != nullptr) {
            nexus_string_free(result.message);
        }
        if (!keyring || result.status != NEXUS_OK) {
            left.push_back(uninstall::Kind::Identity);
        }
    }
    QString manual;
    const std::string script = uninstall::administratorScript(items, where.packageKind);
    if (!script.empty() && runAsRoot(script) != 0) {
        for (const auto& item : items) {
            if (item.needsAdministrator) {
                left.push_back(item.kind);
            }
        }
        manual = QString::fromStdString(uninstall::manualCommand(items, where.packageKind));
    }
    const auto userLeft = uninstall::removeUserItems(items, where, !forgetIdentity);
    left.insert(left.end(), userLeft.begin(), userLeft.end());
    QApplication::restoreOverrideCursor();

    if (!left.empty()) {
        QMessageBox done(QMessageBox::Information, L::t("Uninstall Nexus"), L::t("These stay on this computer:"), QMessageBox::NoButton, parent);
        QString text = listOf(left);
        if (!manual.isEmpty()) {
            text += "\n\n" + L::t("The password was not entered. To finish, run in a terminal:") + "\n" + manual;
        }
        done.setInformativeText(text);
        done.setTextInteractionFlags(Qt::TextSelectableByMouse);
        done.addButton(L::t("Quit Nexus"), QMessageBox::AcceptRole);
        done.exec();
    }
    QProcess::startDetached("/bin/sh", {"-c", QString::fromStdString(uninstall::afterExitScript(getpid(), items, where, !forgetIdentity))});
    quit();
}

}
