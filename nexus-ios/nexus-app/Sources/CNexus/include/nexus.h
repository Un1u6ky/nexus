#ifndef NEXUS_H
#define NEXUS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct NexusCore NexusCore;

typedef enum NexusStatus {
    NEXUS_OK = 0,
    NEXUS_NOT_IMPLEMENTED = 1,
    NEXUS_UNSUPPORTED = 2,
    NEXUS_PERMISSION_REQUIRED = 3,
    NEXUS_INVALID_ARGUMENT = 4,
    NEXUS_IO = 5,
    NEXUS_PROTOCOL = 6
} NexusStatus;

typedef struct NexusResult {
    NexusStatus status;
    char *message;
} NexusResult;

typedef struct NexusUuid {
    uint8_t bytes[16];
} NexusUuid;

typedef enum NexusEventKind {
    NEXUS_EVENT_DEVICE_FOUND = 1,
    NEXUS_EVENT_TRANSFER_PROGRESS = 2,
    NEXUS_EVENT_TRANSFER_COMPLETED = 3,
    NEXUS_EVENT_TRANSFER_FAILED = 4,
    NEXUS_EVENT_PAIRING_REQUESTED = 5,
    NEXUS_EVENT_ERROR = 6,
    NEXUS_EVENT_OTHER = 7,
    NEXUS_EVENT_TRANSFER_REQUESTED = 8,
    NEXUS_EVENT_DEVICE_LOST = 9,
    NEXUS_EVENT_TRUST_CHANGED = 10,
    NEXUS_EVENT_PAIRING_COMPLETED = 11,
    NEXUS_EVENT_TRANSFER_CANCELLED = 12,
    NEXUS_EVENT_CLIPBOARD = 13,
    NEXUS_EVENT_CLIPBOARD_IMAGE = 14
} NexusEventKind;

/* String pointers are valid only for the duration of the callback. */
typedef struct NexusEvent {
    NexusEventKind kind;
    NexusUuid device_id;
    NexusUuid transfer_id;
    const char *name;
    const char *platform;
    const char *fingerprint;
    const char *sha256;
    const char *message;
    uint64_t bytes_done;
    uint64_t bytes_total;
    uint64_t speed_bytes_per_second;
    int64_t eta_ms;
} NexusEvent;

typedef void (*NexusEventCallback)(const NexusEvent *event, void *user_data);

typedef struct NexusStringList {
    char **items;
    size_t count;
} NexusStringList;

typedef struct NexusPeer {
    NexusUuid device_id;
    char *name;
    char *platform;
    char *host;
    uint16_t port;
    char *fingerprint;
    char *capabilities;
    int32_t trust;
    int32_t online;
    int32_t bluetooth;
} NexusPeer;

typedef struct NexusPeerList {
    NexusPeer *items;
    size_t count;
} NexusPeerList;

NexusCore *nexus_core_create(
    const char *data_dir,
    const char *device_name,
    const char *save_dir,
    int auto_accept_pairing,
    int auto_accept_files,
    int loopback_only);
void nexus_core_destroy(NexusCore *core);
NexusResult nexus_set_listen_port(NexusCore *core, uint16_t port);
NexusResult nexus_core_start(NexusCore *core, uint16_t *out_port);
NexusResult nexus_core_stop(NexusCore *core);
uint16_t nexus_core_listening_port(const NexusCore *core);
/* Advertise this TCP port. The process keeps accepting on its own port. */
NexusResult nexus_set_service_port(NexusCore *core, uint16_t port);
void nexus_set_event_callback(NexusCore *core, NexusEventCallback callback, void *user_data);
void nexus_string_free(char *value);
void nexus_string_list_free(NexusStringList list);

NexusResult nexus_connect(NexusCore *core, const char *host, uint16_t port, NexusUuid *out_id);
NexusResult nexus_send_file(NexusCore *core, const NexusUuid *peer, const char *path, char **out_sha256);
NexusResult nexus_send_clipboard(NexusCore *core, const NexusUuid *peer, const char *text);
NexusResult nexus_send_clipboard_image(NexusCore *core, const NexusUuid *peer, const uint8_t *bytes, size_t len);
NexusResult nexus_set_capabilities(NexusCore *core, const char *names);
void nexus_cancel(NexusCore *core);
NexusResult nexus_ping(NexusCore *core, const NexusUuid *peer);
NexusResult nexus_decide_pairing(NexusCore *core, const NexusUuid *device, int accept);
NexusResult nexus_identity_text(NexusCore *core, char **out_text);
NexusResult nexus_capabilities(NexusCore *core, NexusStringList *out_list);
NexusResult nexus_trusted_text(NexusCore *core, char **out_text);
NexusResult nexus_call_feature(NexusCore *core, const char *name);
NexusResult nexus_remove_trust(NexusCore *core, const NexusUuid *device);
NexusResult nexus_block(NexusCore *core, const NexusUuid *device);
NexusResult nexus_discover(NexusCore *core, NexusPeerList *out_list);
void nexus_peer_list_free(NexusPeerList list);
NexusResult nexus_decide_transfer(NexusCore *core, const NexusUuid *transfer, int accept);
NexusResult nexus_rename(NexusCore *core, const char *name);
NexusResult nexus_set_save_dir(NexusCore *core, const char *path);
NexusResult nexus_set_relay(NexusCore *core, const char *addr);
NexusResult nexus_host_relay(NexusCore *core, uint16_t port, uint16_t *out_port);
NexusResult nexus_stop_hosted_relay(NexusCore *core);
uint16_t nexus_hosted_relay_port(const NexusCore *core);
NexusResult nexus_note_nearby(NexusCore *core, const NexusUuid *device, const char *name, const char *platform, const char *fingerprint);
NexusResult nexus_connect_device(NexusCore *core, const NexusUuid *device, NexusUuid *out_id);
uint16_t nexus_relay_port(const NexusCore *core);
NexusResult nexus_note_nearby_at(NexusCore *core, const NexusUuid *device, const char *name, const char *platform, const char *fingerprint, const char *hosts, uint16_t listen_port, uint16_t relay_port);
void nexus_cancel_transfer(NexusCore *core, const NexusUuid *transfer);

/* Shared pointer. The 40-byte packet and the edge landing. Capture and input stay on the platform. */
int nexus_pointer_step(
    int remote,
    int x,
    int y,
    int dx,
    int dy,
    int local_width,
    int local_height,
    int remote_width,
    int remote_height,
    int home_right,
    int *out_kind,
    int *out_remote,
    int *out_x,
    int *out_y);
int nexus_pointer_encode(
    int kind,
    const uint8_t *id,
    int x,
    int y,
    int width,
    int height,
    uint8_t button,
    int down,
    int scroll,
    uint8_t *out);
NexusResult nexus_device_public_key(NexusCore *core, uint8_t *out_key);
NexusResult nexus_agree(NexusCore *core, const uint8_t *peer, size_t peer_len, uint8_t *out_key);
int nexus_pointer_decode(
    const uint8_t *bytes,
    size_t len,
    int *out_kind,
    uint8_t *out_id,
    int *out_x,
    int *out_y,
    int *out_width,
    int *out_height,
    uint8_t *out_button,
    int *out_down,
    int *out_scroll);

#ifdef __cplusplus
}
#endif

#endif
