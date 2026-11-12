#include "HandoffLink.hpp"

#include <cstdlib>
#include <iostream>

namespace {

void expect(bool value, const char* what) {
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    using nexus::handoffLink;
    expect(handoffLink("https://example.com/a?b=1") == "https://example.com/a?b=1", "an https link stays as written");
    expect(handoffLink("  example.com/page ") == "https://example.com/page", "a bare host gets https");
    expect(handoffLink("example.com:8080/x") == "https://example.com:8080/x", "a host with a port is a link");
    expect(handoffLink("mailto:anna@example.com") == "mailto:anna@example.com", "mailto is a link");
    expect(handoffLink("tel:+31205550100") == "tel:+31205550100", "tel is a link");
    expect(!handoffLink("file:///etc/passwd"), "a file link is not handed over");
    expect(!handoffLink("javascript:alert(1)"), "a script is not a link");
    expect(!handoffLink("two words"), "text with a space is text");
    expect(!handoffLink("hello"), "one word is text");
    expect(!handoffLink("http:"), "a scheme alone is not a link");
    expect(!handoffLink(""), "nothing is not a link");

    expect(nexus::handoffOpens("https://example.com"), "https opens");
    expect(nexus::handoffOpens("SMS:+3120"), "the scheme is compared without case");
    expect(!nexus::handoffOpens("file:///etc/passwd"), "a file link does not open");
    expect(!nexus::handoffOpens("https://a\nb"), "a control character does not open");
    std::cout << "activity-handoff tests passed\n";
    return 0;
}
