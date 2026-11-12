#pragma once

#include <QString>
#include <QStringList>

#include <string>

namespace nexus::L {

// Russian for the window, from ru.json that assets/localization/localize.py writes. Keys are the
// English text. The language follows the system; Settings › Language picks System, English, or Русский.
void load(const QString& dataDir);
// "system", "en", or "ru".
QString choice();
void setChoice(const QString& value);
bool russian();

// Fixed text. A text that is not in the table is tried line by line and part by part
// ("Mac · Offline"), and comes back as it is when nothing matches.
QString t(const QString& english);
// Puts the values into the %@ and %lld holes, in order.
QString fill(QString text, const QStringList& values);

inline QString text(const QString& value) { return value; }
inline QString text(const char* value) { return QString::fromUtf8(value); }
inline QString text(const std::string& value) { return QString::fromStdString(value); }
inline QString text(int value) { return QString::number(value); }
inline QString text(unsigned value) { return QString::number(value); }
inline QString text(long value) { return QString::number(value); }
inline QString text(long long value) { return QString::number(value); }
inline QString text(unsigned long value) { return QString::number(value); }
inline QString text(unsigned long long value) { return QString::number(value); }
inline QString text(double value) { return QString::number(value); }

// Text with values: L::f("Send to %@", name), never L::t("Send to " + name).
template <typename... Values>
QString f(const QString& english, const Values&... values) {
    return fill(t(english), QStringList{text(values)...});
}

}
