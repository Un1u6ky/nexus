/* UTF-16 <-> UTF-8 for the JNI bridge. JNI's own GetStringUTFChars and NewStringUTF use "modified UTF-8":
 * a character outside the BMP (most emoji) becomes two 3-byte surrogates, which is not UTF-8, and the core
 * refused every name, clipboard text, notification, and file name that had one. A lone surrogate or a broken
 * byte sequence becomes U+FFFD. No JNI here, so a host compiler can test it. */
#ifndef NEXUS_UTF_H
#define NEXUS_UTF_H

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

/* A NUL-terminated UTF-8 copy of `count` UTF-16 units, from malloc. NULL when memory runs out. */
static char *nexus_utf8_from_utf16(const uint16_t *units, size_t count) {
    char *out = malloc(count * 3 + 1);
    if (!out) {
        return NULL;
    }
    size_t at = 0;
    for (size_t i = 0; i < count; i++) {
        uint32_t code = units[i];
        if (code >= 0xD800 && code <= 0xDBFF && i + 1 < count && units[i + 1] >= 0xDC00 && units[i + 1] <= 0xDFFF) {
            code = 0x10000 + ((code - 0xD800) << 10) + (units[i + 1] - 0xDC00);
            i++;
        } else if (code >= 0xD800 && code <= 0xDFFF) {
            code = 0xFFFD;
        }
        if (code == 0) {
            continue; /* A C string ends at NUL: leave the character out, keep the rest. */
        }
        if (code < 0x80) {
            out[at++] = (char)code;
        } else if (code < 0x800) {
            out[at++] = (char)(0xC0 | (code >> 6));
            out[at++] = (char)(0x80 | (code & 0x3F));
        } else if (code < 0x10000) {
            out[at++] = (char)(0xE0 | (code >> 12));
            out[at++] = (char)(0x80 | ((code >> 6) & 0x3F));
            out[at++] = (char)(0x80 | (code & 0x3F));
        } else {
            out[at++] = (char)(0xF0 | (code >> 18));
            out[at++] = (char)(0x80 | ((code >> 12) & 0x3F));
            out[at++] = (char)(0x80 | ((code >> 6) & 0x3F));
            out[at++] = (char)(0x80 | (code & 0x3F));
        }
    }
    out[at] = 0;
    return out;
}

/* The UTF-16 units of NUL-terminated UTF-8 `text`, from malloc, with their number in `out_count`. */
static uint16_t *nexus_utf16_from_utf8(const char *text, size_t *out_count) {
    const unsigned char *in = (const unsigned char *)(text ? text : "");
    size_t len = 0;
    while (in[len]) {
        len++;
    }
    uint16_t *out = malloc((len + 1) * sizeof(uint16_t));
    if (!out) {
        *out_count = 0;
        return NULL;
    }
    size_t at = 0;
    size_t i = 0;
    while (i < len) {
        unsigned char lead = in[i];
        uint32_t code = 0xFFFD;
        size_t need = 0;
        uint32_t least = 0;
        if (lead < 0x80) {
            code = lead;
        } else if ((lead & 0xE0) == 0xC0) {
            code = lead & 0x1F;
            need = 1;
            least = 0x80;
        } else if ((lead & 0xF0) == 0xE0) {
            code = lead & 0x0F;
            need = 2;
            least = 0x800;
        } else if ((lead & 0xF8) == 0xF0) {
            code = lead & 0x07;
            need = 3;
            least = 0x10000;
        }
        i++;
        if (need) {
            size_t got = 0;
            while (got < need && i < len && (in[i] & 0xC0) == 0x80) {
                code = (code << 6) | (in[i] & 0x3F);
                i++;
                got++;
            }
            if (got < need || code < least || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) {
                code = 0xFFFD;
            }
        } else if (lead >= 0x80) {
            code = 0xFFFD;
        }
        if (code >= 0x10000) {
            code -= 0x10000;
            out[at++] = (uint16_t)(0xD800 + (code >> 10));
            out[at++] = (uint16_t)(0xDC00 + (code & 0x3FF));
        } else {
            out[at++] = (uint16_t)code;
        }
    }
    *out_count = at;
    return out;
}

#endif
