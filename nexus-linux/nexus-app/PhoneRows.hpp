#pragma once

#include "Session.hpp"
#include "ui/Ui.hpp"

#include <algorithm>

namespace nexus {

// The rows of a side list of trusted phones on the network that announced one of the features.
inline std::vector<ListRow> phoneRows(const Session* session, std::initializer_list<const char*> features) {
    std::vector<ListRow> rows;
    for (const char* feature : features) {
        for (const auto* phone : session->peers(feature, true)) {
            const QString id = QString::fromStdString(phone->id);
            if (std::none_of(rows.begin(), rows.end(), [&](const ListRow& row) { return row.id == id; })) {
                const std::string shown = presentationPlatform(phone->platform, phone->capabilities);
                const QString label = shown == "ipados" ? "iPadOS" : phone->platform == "ios" ? "iPhone" : "Android";
                rows.push_back({id, QString::fromStdString(phone->name), label, QString::fromStdString(shown)});
            }
        }
    }
    std::sort(rows.begin(), rows.end(), [](const ListRow& a, const ListRow& b) { return a.name.compare(b.name, Qt::CaseInsensitive) < 0; });
    return rows;
}

// Keeps the selection on a phone that is still there, else moves it to the first one.
inline void keepSelection(const std::vector<ListRow>& rows, QString& selected) {
    if (std::none_of(rows.begin(), rows.end(), [&](const ListRow& row) { return row.id == selected; })) {
        selected = rows.empty() ? QString() : rows.front().id;
    }
}

}
