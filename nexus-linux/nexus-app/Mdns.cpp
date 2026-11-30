#include "Mdns.hpp"

#include <avahi-client/client.h>
#include <avahi-client/lookup.h>
#include <avahi-client/publish.h>
#include <avahi-common/address.h>
#include <avahi-common/error.h>
#include <avahi-common/malloc.h>
#include <avahi-common/strlst.h>
#include <avahi-common/thread-watch.h>

#include <QMetaObject>

#include <vector>

namespace nexus {

struct Mdns::State {
    Mdns* owner = nullptr;
    AvahiThreadedPoll* poll = nullptr;
    AvahiClient* client = nullptr;
    std::map<QString, AvahiEntryGroup*> groups;
    std::vector<AvahiServiceBrowser*> browsers;
};

namespace {

void onResolved(AvahiServiceResolver* resolver, AvahiIfIndex, AvahiProtocol, AvahiResolverEvent event, const char* name, const char* type, const char*, const char*, const AvahiAddress* address, uint16_t port, AvahiStringList* txt, AvahiLookupResultFlags, void* user) {
    auto* state = static_cast<Mdns::State*>(user);
    if (event == AVAHI_RESOLVER_FOUND && address != nullptr && address->proto == AVAHI_PROTO_INET) {
        MdnsService service;
        service.name = QString::fromUtf8(name);
        char text[AVAHI_ADDRESS_STR_MAX];
        avahi_address_snprint(text, sizeof text, address);
        service.host = QString::fromUtf8(text);
        service.port = port;
        for (AvahiStringList* item = txt; item != nullptr; item = avahi_string_list_get_next(item)) {
            char* key = nullptr;
            char* value = nullptr;
            if (avahi_string_list_get_pair(item, &key, &value, nullptr) == 0) {
                service.txt[QString::fromUtf8(key)] = value == nullptr ? QString() : QString::fromUtf8(value);
                avahi_free(key);
                avahi_free(value);
            }
        }
        const QString kind = QString::fromUtf8(type);
        Mdns* owner = state->owner;
        QMetaObject::invokeMethod(owner, [owner, kind, service] { emit owner->found(kind, service); }, Qt::QueuedConnection);
    }
    avahi_service_resolver_free(resolver);
}

void onBrowse(AvahiServiceBrowser*, AvahiIfIndex interface, AvahiProtocol protocol, AvahiBrowserEvent event, const char* name, const char* type, const char* domain, AvahiLookupResultFlags, void* user) {
    auto* state = static_cast<Mdns::State*>(user);
    if (event == AVAHI_BROWSER_NEW) {
        avahi_service_resolver_new(state->client, interface, protocol, name, type, domain, AVAHI_PROTO_INET, static_cast<AvahiLookupFlags>(0), onResolved, state);
    } else if (event == AVAHI_BROWSER_REMOVE) {
        const QString kind = QString::fromUtf8(type);
        const QString lostName = QString::fromUtf8(name);
        Mdns* owner = state->owner;
        QMetaObject::invokeMethod(owner, [owner, kind, lostName] { emit owner->lost(kind, lostName); }, Qt::QueuedConnection);
    }
}

}

Mdns::Mdns(QObject* parent) : QObject(parent), state_(std::make_unique<State>()) {
    state_->owner = this;
    state_->poll = avahi_threaded_poll_new();
    if (state_->poll == nullptr) {
        return;
    }
    int error = 0;
    state_->client = avahi_client_new(avahi_threaded_poll_get(state_->poll), AVAHI_CLIENT_NO_FAIL, nullptr, nullptr, &error);
    avahi_threaded_poll_start(state_->poll);
}

Mdns::~Mdns() {
    if (state_->poll != nullptr) {
        avahi_threaded_poll_stop(state_->poll);
    }
    if (state_->client != nullptr) {
        avahi_client_free(state_->client);
    }
    if (state_->poll != nullptr) {
        avahi_threaded_poll_free(state_->poll);
    }
}

namespace {
bool silent = false;
}

void Mdns::setSilent(bool value) {
    silent = value;
}

void Mdns::publish(const QString& type, const QString& name, int port, const std::map<QString, QString>& txt) {
    if (state_->client == nullptr || silent) {
        return;
    }
    avahi_threaded_poll_lock(state_->poll);
    AvahiEntryGroup*& group = state_->groups[type];
    if (group == nullptr) {
        group = avahi_entry_group_new(state_->client, nullptr, nullptr);
    } else {
        avahi_entry_group_reset(group);
    }
    if (group != nullptr) {
        AvahiStringList* list = nullptr;
        for (const auto& [key, value] : txt) {
            list = avahi_string_list_add_pair(list, key.toUtf8().constData(), value.toUtf8().constData());
        }
        QString clean = name;
        clean.replace('.', '-');
        clean = clean.left(63);
        avahi_entry_group_add_service_strlst(group, AVAHI_IF_UNSPEC, AVAHI_PROTO_INET, static_cast<AvahiPublishFlags>(0), clean.toUtf8().constData(), type.toUtf8().constData(), nullptr, nullptr, static_cast<uint16_t>(port), list);
        avahi_string_list_free(list);
        avahi_entry_group_commit(group);
    }
    avahi_threaded_poll_unlock(state_->poll);
}

void Mdns::unpublish(const QString& type) {
    if (state_->client == nullptr) {
        return;
    }
    avahi_threaded_poll_lock(state_->poll);
    if (auto found = state_->groups.find(type); found != state_->groups.end() && found->second != nullptr) {
        avahi_entry_group_reset(found->second);
    }
    avahi_threaded_poll_unlock(state_->poll);
}

void Mdns::browse(const QString& type) {
    if (state_->client == nullptr) {
        return;
    }
    avahi_threaded_poll_lock(state_->poll);
    AvahiServiceBrowser* browser = avahi_service_browser_new(state_->client, AVAHI_IF_UNSPEC, AVAHI_PROTO_INET, type.toUtf8().constData(), nullptr, static_cast<AvahiLookupFlags>(0), onBrowse, state_.get());
    if (browser != nullptr) {
        state_->browsers.push_back(browser);
    }
    avahi_threaded_poll_unlock(state_->poll);
}

}
