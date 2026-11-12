#include "KeyStore.hpp"

#include <cstring>
#include <mutex>

#include <libsecret/secret.h>

#include "nexus.h"

namespace nexus {
namespace {

constexpr char kMarker[] = "secret-service:1";

const SecretSchema* schema() {
    static const SecretSchema value = {
        "org.nexus.DeviceKey",
        SECRET_SCHEMA_NONE,
        {
            {"account", SECRET_SCHEMA_ATTRIBUTE_STRING},
            {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING},
        },
        0, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
    };
    return &value;
}

int sealKey(void*, const char* account, const uint8_t* bytes, size_t len, void* sink, NexusKeyBytes put) {
    if (account == nullptr || bytes == nullptr || len == 0) {
        return 1;
    }
    gchar* text = g_base64_encode(bytes, len);
    GError* error = nullptr;
    const gboolean stored = secret_password_store_sync(
        schema(), SECRET_COLLECTION_DEFAULT, "Nexus device key", text, nullptr, &error, "account", account, nullptr);
    std::memset(text, 0, std::strlen(text));
    g_free(text);
    if (error != nullptr) {
        g_error_free(error);
        return 1;
    }
    if (!stored) {
        return 1;
    }
    put(sink, reinterpret_cast<const uint8_t*>(kMarker), sizeof(kMarker) - 1);
    return 0;
}

int openKey(void*, const char* account, const uint8_t* bytes, size_t len, void* sink, NexusKeyBytes put) {
    if (account == nullptr || bytes == nullptr || len != sizeof(kMarker) - 1 || std::memcmp(bytes, kMarker, len) != 0) {
        return 1;
    }
    GError* error = nullptr;
    gchar* text = secret_password_lookup_sync(schema(), nullptr, &error, "account", account, nullptr);
    if (error != nullptr) {
        g_error_free(error);
    }
    if (text == nullptr) {
        return 1;
    }
    gsize size = 0;
    guchar* key = g_base64_decode(text, &size);
    secret_password_free(text);
    int status = 1;
    if (key != nullptr && size > 0) {
        put(sink, key, size);
        status = 0;
    }
    if (key != nullptr) {
        std::memset(key, 0, size);
        g_free(key);
    }
    return status;
}

}

void installKeyStore() {
    static std::once_flag once;
    std::call_once(once, [] { nexus_set_key_store("secret-service", sealKey, openKey, nullptr); });
}

}
