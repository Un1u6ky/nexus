#pragma once

#include <optional>
#include <string>

namespace nexus {

// What the other side opens: http, https, mailto, tel, sms. The same rule as Handoff.kt and Handoff.cs.

// A link the other side will open, or nothing when the text is not one. A bare host gets https.
std::optional<std::string> handoffLink(const std::string& text);

// Whether a link that arrived may be opened here: one of the five schemes and no control characters.
bool handoffOpens(const std::string& url);

}
