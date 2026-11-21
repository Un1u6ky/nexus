/* Host test for nexus_utf.h. Gradle builds and runs it with the host C compiler (task nativeUtfTest). */
#include <stdio.h>
#include <string.h>

#include "../../main/cpp/nexus_utf.h"

static int failures = 0;

static void expect(int ok, const char *what) {
    if (!ok) {
        fprintf(stderr, "FAIL: %s\n", what);
        failures++;
    }
}

int main(void) {
    /* "Pixel 📱" as Java holds it: 📱 is U+1F4F1, the surrogates D83D DCF1. */
    const uint16_t pixel[] = {'P', 'i', 'x', 'e', 'l', ' ', 0xD83D, 0xDCF1};
    char *utf8 = nexus_utf8_from_utf16(pixel, 8);
    expect(utf8 && strcmp(utf8, "Pixel \xF0\x9F\x93\xB1") == 0, "an emoji becomes one 4-byte UTF-8 sequence, not two surrogates");
    size_t count = 0;
    uint16_t *back = nexus_utf16_from_utf8(utf8, &count);
    expect(back && count == 8 && memcmp(back, pixel, sizeof pixel) == 0, "and comes back as the same two UTF-16 units");
    free(utf8);
    free(back);

    const uint16_t cyrillic[] = {0x041F, 0x0440, 0x0438, 0x0432, 0x0435, 0x0442};
    utf8 = nexus_utf8_from_utf16(cyrillic, 6);
    expect(utf8 && strcmp(utf8, "\xD0\x9F\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82") == 0, "Cyrillic stays two bytes a letter");
    free(utf8);

    const uint16_t lone[] = {'a', 0xD83D, 'b', 0, 'c'};
    utf8 = nexus_utf8_from_utf16(lone, 5);
    expect(utf8 && strcmp(utf8, "a\xEF\xBF\xBD" "bc") == 0, "a lone surrogate becomes U+FFFD and a NUL is left out");
    free(utf8);

    back = nexus_utf16_from_utf8("x\xF0\x9F" "y\xC0\x80", &count);
    expect(back && count == 4 && back[0] == 'x' && back[1] == 0xFFFD && back[2] == 'y' && back[3] == 0xFFFD,
           "a cut-off or overlong sequence becomes U+FFFD");
    free(back);

    back = nexus_utf16_from_utf8("", &count);
    expect(back && count == 0, "an empty text is empty");
    free(back);

    if (failures) {
        return 1;
    }
    printf("utf tests passed\n");
    return 0;
}
