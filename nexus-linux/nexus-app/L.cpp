#include "L.hpp"

#include <QFile>
#include <QHash>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocale>

namespace nexus::L {
namespace {

QHash<QString, QString> table;
QString settingFile;
QString chosen = "system";
bool active = false;

void apply() {
    const bool wanted = chosen == "ru" || (chosen == "system" && QLocale::system().language() == QLocale::Russian);
    table.clear();
    active = false;
    if (!wanted) {
        return;
    }
    QFile file(":/nexus/ru.json");
    if (!file.open(QIODevice::ReadOnly)) {
        return;
    }
    const QJsonObject object = QJsonDocument::fromJson(file.readAll()).object();
    for (auto entry = object.begin(); entry != object.end(); ++entry) {
        table.insert(entry.key(), entry.value().toString());
    }
    active = !table.isEmpty();
}

QString lookup(const QString& english, bool& found) {
    const auto entry = table.constFind(english);
    found = entry != table.constEnd();
    return found ? entry.value() : english;
}

QString parts(const QString& english, const QString& separator) {
    QStringList pieces = english.split(separator);
    for (QString& piece : pieces) {
        bool found = false;
        piece = lookup(piece, found);
    }
    return pieces.join(separator);
}

}

void load(const QString& dataDir) {
    settingFile = dataDir + "/language.txt";
    QFile file(settingFile);
    if (file.open(QIODevice::ReadOnly)) {
        const QString saved = QString::fromUtf8(file.readAll()).trimmed();
        if (saved == "en" || saved == "ru") {
            chosen = saved;
        }
    }
    apply();
}

QString choice() {
    return chosen;
}

void setChoice(const QString& value) {
    chosen = value == "en" || value == "ru" ? value : QString("system");
    QFile file(settingFile);
    if (file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        file.write(chosen.toUtf8());
    }
    apply();
}

bool russian() {
    return active;
}

QString t(const QString& english) {
    if (!active || english.isEmpty()) {
        return english;
    }
    bool found = false;
    const QString whole = lookup(english, found);
    if (found) {
        return whole;
    }
    if (english.contains('\n')) {
        QStringList lines = english.split('\n');
        for (QString& line : lines) {
            line = t(line);
        }
        return lines.join('\n');
    }
    if (english.contains(" · ")) {
        return parts(english, " · ");
    }
    return english;
}

QString fill(QString text, const QStringList& values) {
    int next = 0;
    int at = 0;
    while (at < text.size() && next < values.size()) {
        const int object = text.indexOf("%@", at);
        const int number = text.indexOf("%lld", at);
        if (object < 0 && number < 0) {
            break;
        }
        const bool takeObject = object >= 0 && (number < 0 || object < number);
        const int where = takeObject ? object : number;
        const int length = takeObject ? 2 : 4;
        const QString& value = values.at(next++);
        text.replace(where, length, value);
        at = where + value.size();
    }
    return text;
}

}
