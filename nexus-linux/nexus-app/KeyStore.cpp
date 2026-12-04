#include "KeyStore.hpp"

#include <cstring>
#include <fstream>
#include <iterator>
#include <mutex>
#include <regex>
#include <string>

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

// The default collection, which holds the device key. Null without a Secret Service.
SecretCollection* defaultCollection(SecretService** service) {
    *service = secret_service_get_sync(SECRET_SERVICE_NONE, nullptr, nullptr);
    if (*service == nullptr) {
        return nullptr;
    }
    SecretCollection* collection = secret_collection_for_alias_sync(*service, SECRET_COLLECTION_DEFAULT, SECRET_COLLECTION_NONE, nullptr, nullptr);
    if (collection == nullptr) {
        g_object_unref(*service);
        *service = nullptr;
    }
    return collection;
}

}

bool keyringLocked(const char* dataDir) {
    std::ifstream file(std::string(dataDir) + "/identity.json");
    const std::string text((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
    if (text.find("\"privateKeyStore\": \"secret-service\"") == std::string::npos && text.find("\"privateKeyStore\":\"secret-service\"") == std::string::npos) {
        return false;
    }
    SecretService* service = nullptr;
    SecretCollection* collection = defaultCollection(&service);
    if (collection == nullptr) {
        return false;
    }
    const bool locked = secret_collection_get_locked(collection);
    g_object_unref(collection);
    g_object_unref(service);
    return locked;
}

bool unlockKeyring() {
    SecretService* service = nullptr;
    SecretCollection* collection = defaultCollection(&service);
    if (collection == nullptr) {
        return false;
    }
    GList* objects = g_list_append(nullptr, collection);
    secret_service_unlock_sync(service, objects, nullptr, nullptr, nullptr);
    g_list_free(objects);
    const bool open = !secret_collection_get_locked(collection);
    g_object_unref(collection);
    g_object_unref(service);
    return open;
}

bool forgetKeys(const char* dataDir) {
    std::ifstream file(std::string(dataDir) + "/identity.json");
    const std::string text((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
    std::smatch match;
    static const std::regex deviceId("\"deviceId\"\\s*:\\s*\"([^\"]+)\"");
    GError* error = nullptr;
    if (std::regex_search(text, match, deviceId)) {
        // The key is stored under the device id; another Nexus of this account keeps its own.
        const std::string account = match[1].str();
        secret_password_clear_sync(schema(), nullptr, &error, "account", account.c_str(), nullptr);
    } else {
        // No identity left to say which: every item of the Nexus schema.
        secret_password_clear_sync(schema(), nullptr, &error, nullptr);
    }
    if (error != nullptr) {
        g_error_free(error);
        return false;
    }
    return true;
}

void installKeyStore() {
    static std::once_flag once;
    std::call_once(once, [] { nexus_set_key_store("secret-service", sealKey, openKey, nullptr); });
}

}
