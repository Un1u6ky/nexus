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
    /* Another device asks to pair. fingerprint is its key, message the six-digit code both screens show. */
    NEXUS_EVENT_PAIRING_REQUESTED = 5,
    NEXUS_EVENT_ERROR = 6,
    NEXUS_EVENT_OTHER = 7,
    NEXUS_EVENT_TRANSFER_REQUESTED = 8,
    NEXUS_EVENT_DEVICE_LOST = 9,
    NEXUS_EVENT_TRUST_CHANGED = 10,
    NEXUS_EVENT_PAIRING_COMPLETED = 11,
    NEXUS_EVENT_TRANSFER_CANCELLED = 12,
    NEXUS_EVENT_CLIPBOARD = 13,
    NEXUS_EVENT_CLIPBOARD_IMAGE = 14,
    NEXUS_EVENT_DEVICE_STATUS_REQUEST = 15,
    NEXUS_EVENT_DEVICE_STATUS = 16,
    /* Files dragged over with Shared pointer are stored. transfer_id is the drag, message the paths, one per line. */
    NEXUS_EVENT_DRAG_FILES = 17,
    /* A Find device packet came over the LAN. message is the 155-byte packet in hex, for nexus_find_open. */
    NEXUS_EVENT_FIND = 18,
    /* A feature message from a trusted device: name is the feature, message the JSON. */
    NEXUS_EVENT_FEATURE = 19,
    /* This device asked to pair. message is the six-digit code ("123 456") the other screen shows too. */
    NEXUS_EVENT_PAIRING_CODE = 20,
    /* A pairing this device asked for, or was asked about, ended without trust. Hide the code. */
    NEXUS_EVENT_PAIRING_REJECTED = 21,
    /* Nexus Web: a browser asked for the screen (start, stop, keyframe, quality, stats). message is JSON. */
    NEXUS_EVENT_WEB_SCREEN = 22,
    /* Nexus Web: a browser sent remote input. message is validated JSON. */
    NEXUS_EVENT_WEB_INPUT = 23,
    /* Nexus Web: a browser asked to accept or stop its camera/microphone. message is JSON. */
    NEXUS_EVENT_WEB_MEDIA = 25,
    /* Nexus Web: a browser asked to start or stop the computer's sound. message is "start" or "stop". */
    NEXUS_EVENT_WEB_SOUND = 26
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
    /* Device status. Transfer fields above stay unused for that event. battery_percent is -1 when there is no battery. */
    const char *model;
    const char *system_name;
    const char *battery_state;
    int32_t battery_percent;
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
    int32_t lan;
} NexusPeer;

typedef struct NexusPeerList {
    NexusPeer *items;
    size_t count;
} NexusPeerList;

/* Route and measured quality for one device. route uses the nexus_direct_plan codes.
   rtt_ms is -1 until a ping over an open session succeeds and while no session is open. */
typedef struct NexusQuality {
    int32_t route;
    int32_t direct;
    int32_t lan;
    int32_t bluetooth;
    int32_t online;
    int32_t session;
    int32_t rtt_ms;
    int32_t resumes;
    int32_t resume_failures;
} NexusQuality;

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

#define NEXUS_MEDIA_OPENED 1
#define NEXUS_MEDIA_READY 2
#define NEXUS_MEDIA_VIDEO 3
#define NEXUS_MEDIA_AUDIO 4
#define NEXUS_MEDIA_STOPPED 5
#define NEXUS_MEDIA_KEYFRAME 6
/* Sound from a computer played on this device (Media streaming). */
#define NEXUS_MEDIA_STREAM_OPENED 7
#define NEXUS_MEDIA_STREAM_AUDIO 8
#define NEXUS_MEDIA_STREAM_STOPPED 9

typedef struct NexusMediaC {
    int32_t kind;
    uint32_t flags;
    uint64_t timestamp_us;
    uint32_t width;
    uint32_t height;
    uint32_t fps;
    uint32_t sample_rate;
    uint32_t channels;
    /* For OPENED and STREAM_OPENED, the 16 UUID bytes of the initiating device. */
    const uint8_t *bytes;
    size_t len;
} NexusMediaC;

typedef void (*NexusMediaCallback)(const NexusMediaC *event, void *user_data);

void nexus_set_media_callback(NexusCore *core, NexusMediaCallback callback, void *user_data);
NexusResult nexus_media_open(NexusCore *core, const char *host, uint16_t port, int video, int audio, uint16_t max_width, uint16_t max_height, uint16_t max_fps);
NexusResult nexus_media_ready(NexusCore *core, uint16_t width, uint16_t height, uint16_t fps, uint32_t sample_rate, uint16_t channels);
NexusResult nexus_media_send(NexusCore *core, int video, uint16_t flags, uint64_t timestamp_us, const uint8_t *bytes, size_t len);
void nexus_media_stop(NexusCore *core);
void nexus_media_stop_reason(NexusCore *core, const char *reason);
void nexus_string_free(char *value);
void nexus_string_list_free(NexusStringList list);

NexusResult nexus_connect(NexusCore *core, const char *host, uint16_t port, NexusUuid *out_id);
NexusResult nexus_send_file(NexusCore *core, const NexusUuid *peer, const char *path, char **out_sha256);
/* Sends files dragged across the screen edge with Shared pointer, in one transfer. */
NexusResult nexus_send_drag(NexusCore *core, const NexusUuid *peer, const NexusUuid *drag_id, const char *const *paths, size_t count);
NexusResult nexus_send_clipboard(NexusCore *core, const NexusUuid *peer, const char *text);
NexusResult nexus_request_device_status(NexusCore *core, const NexusUuid *peer);
NexusResult nexus_reply_device_status(NexusCore *core, const NexusUuid *peer, const char *model, const char *system, int percent, const char *state);
NexusResult nexus_send_clipboard_image(NexusCore *core, const NexusUuid *peer, const uint8_t *bytes, size_t len);
NexusResult nexus_set_capabilities(NexusCore *core, const char *names);
void nexus_cancel(NexusCore *core);
/* Sends a ping over the open session and records its round-trip for nexus_quality. */
NexusResult nexus_ping(NexusCore *core, const NexusUuid *peer);
/* Reads route and measured quality without blocking. */
NexusResult nexus_quality(NexusCore *core, const NexusUuid *peer, NexusQuality *out_quality);
/* Connects the session if needed, pings, and returns the updated quality. Blocks; call off the UI thread. */
NexusResult nexus_quality_measure(NexusCore *core, const NexusUuid *peer, NexusQuality *out_quality);
NexusResult nexus_decide_pairing(NexusCore *core, const NexusUuid *device, int accept);
NexusResult nexus_identity_text(NexusCore *core, char **out_text);
NexusResult nexus_capabilities(NexusCore *core, NexusStringList *out_list);
NexusResult nexus_trusted_text(NexusCore *core, char **out_text);
NexusResult nexus_call_feature(NexusCore *core, const char *name);
NexusResult nexus_remove_trust(NexusCore *core, const NexusUuid *device);
NexusResult nexus_block(NexusCore *core, const NexusUuid *device);
NexusResult nexus_discover(NexusCore *core, NexusPeerList *out_list);
/* Drop sockets that iOS closed while the app was suspended and open them again. */
NexusResult nexus_refresh_discovery(NexusCore *core);
void nexus_peer_list_free(NexusPeerList list);
NexusResult nexus_decide_transfer(NexusCore *core, const NexusUuid *transfer, int accept);
NexusResult nexus_rename(NexusCore *core, const char *name);
NexusResult nexus_set_save_dir(NexusCore *core, const char *path);
NexusResult nexus_note_nearby(NexusCore *core, const NexusUuid *device, const char *name, const char *platform, const char *fingerprint);
NexusResult nexus_connect_device(NexusCore *core, const NexusUuid *device, NexusUuid *out_id);
/* The rotating id to announce instead of the device id: Bluetooth, _nexusrd._udp, _nexusptr._udp.
   It changes every 15 minutes and when the addresses change. Ask again before each announcement. */
NexusResult nexus_presence_id(NexusCore *core, NexusUuid *out_id);
/* Turns an announced id into the trusted device that sent it. Any other id is copied back unchanged. */
NexusResult nexus_resolve_presence(NexusCore *core, const NexusUuid *seen, NexusUuid *out_id);
/* Trusted Nexus Direct BLE exchange. Role 0 is a temporary client, 1 the group owner, 2 a client saving Wi-Fi credentials. Keep the attempt UUID local.
   Send only nonzero packets, exactly 17 bytes. Publish the host's final reply only once Wi-Fi is up.
   Read credentials once as NUL-terminated ASCII. Wipe both buffers after use. */
NexusResult nexus_direct_begin(NexusCore *core, const NexusUuid *peer, int32_t role, NexusUuid *out_attempt, uint8_t out_packet[17]);
NexusResult nexus_direct_step(NexusCore *core, const NexusUuid *attempt, const uint8_t *input, size_t len, uint8_t out_packet[17]);
NexusResult nexus_direct_credentials(NexusCore *core, const NexusUuid *attempt, uint8_t out_ssid[33], uint8_t out_password[33]);
/* Poll for a BLE presence refresh. Nil UUID means no work. Use probe 0x18 and
   modes 2 (incoming) or 3 (outgoing); manual probe 0x17 uses 0 or 1. */
NexusResult nexus_presence_refresh_candidate(NexusCore *core, NexusUuid *seen);
/* Pass the raw rotating id. Mutually trusted peers refresh presence without a prompt;
   first pairing uses the normal prompt. Pump 0..128 bytes until out_peer is nonzero.
   Open blocks on a worker thread. IPv4 addresses are in network byte order. */
NexusResult nexus_direct_pair_begin(NexusCore *core, const NexusUuid *seen, int32_t outgoing, NexusUuid *attempt);
NexusResult nexus_direct_pair_io(NexusCore *core, const NexusUuid *attempt, const uint8_t *input, size_t len, uint8_t output[128], size_t *count, NexusUuid *out_peer);
/* As nexus_direct_pair_io, with an explicit output buffer capacity (1..512); writes at most output_len bytes. */
NexusResult nexus_direct_pair_io_limited(NexusCore *core, const NexusUuid *attempt, const uint8_t *input, size_t len, uint8_t *output, size_t output_len, size_t *count, NexusUuid *out_peer);
NexusResult nexus_direct_open(NexusCore *core, const NexusUuid *attempt, const uint8_t local[4], const uint8_t host[4], NexusUuid *peer);
#ifdef __ANDROID__
NexusResult nexus_direct_open_network(NexusCore *core, const NexusUuid *attempt, const uint8_t local[4], const uint8_t host[4], uint64_t network, NexusUuid *peer);
#endif
/* Outgoing: 0 unavailable, 1 LAN, 2 Apple P2P, 3 host, 4 join, 5 join Windows, 6 already connected. */
int32_t nexus_direct_plan(NexusCore *core, const NexusUuid *peer);
/* Android/Linux: requested is true only when answering a peer's request to host. */
int32_t nexus_direct_plan_wifi(NexusCore *core, const NexusUuid *peer, int32_t can_host, int32_t prefer_join, int32_t requested);
/* Poll temporary Wi-Fi with local activity. Release the reservation on zero. */
int32_t nexus_direct_poll(NexusCore *core, const NexusUuid *peer, int32_t busy);
int32_t nexus_direct_active(NexusCore *core, const NexusUuid *peer);
void nexus_direct_close(NexusCore *core, const NexusUuid *peer);
void nexus_direct_cancel(NexusCore *core, const NexusUuid *attempt);
/* source: 1 local network, 2 Bluetooth. A Bluetooth report does not supply the address. */
NexusResult nexus_note_nearby_at(NexusCore *core, const NexusUuid *device, const char *name, const char *platform, const char *fingerprint, const char *hosts, uint16_t listen_port, int32_t source);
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
#define NEXUS_FIND_PACKET 155
NexusResult nexus_find_seal(NexusCore *core, int play, uint8_t *out_packet, size_t out_len);
NexusResult nexus_find_open(NexusCore *core, const uint8_t *packet, size_t len, int *out_play);
/* nexus_find_open, and the trusted device that sealed the packet. A device that stops a ring sends its stop back there. */
NexusResult nexus_find_open_from(NexusCore *core, const uint8_t *packet, size_t len, int *out_play, NexusUuid *out_sender);
/* Sends a sealed Find device packet over the LAN session to peer, connecting first if needed. */
NexusResult nexus_find_send(NexusCore *core, const NexusUuid *peer, const uint8_t *packet, size_t len);
/* iPhone: keychain access group for the device key (the app group shared with the broadcast extension). Call before nexus_core_create. */
void nexus_set_keychain_group(const char *group);
/* Android and Linux: the app's key store for the device key. A call gets the key (seal) or the sealed blob (open),
   hands the result to put(sink, bytes, len), and returns 0. Call before nexus_core_create. NULL removes it.
   Windows, Mac, and iPhone keep their own store and ignore it. */
typedef void (*NexusKeyBytes)(void *sink, const uint8_t *bytes, size_t len);
typedef int (*NexusKeyStoreCall)(void *context, const char *account, const uint8_t *bytes, size_t len, void *sink, NexusKeyBytes put);
void nexus_set_key_store(const char *name, NexusKeyStoreCall seal, NexusKeyStoreCall open, void *context);
/* Settings › Uninstall Nexus: forgets this device. Removes the device key (keychain on Mac and iPhone; DPAPI on Windows,
   inside identity.json), identity.json, and the trust list (trust.json, trust-unreadable-*.json) in data_dir; other
   files stay. Destroy every core opened on data_dir first. A key sealed by nexus_set_key_store is the app's to remove. */
NexusResult nexus_forget_identity(const char *data_dir);
/* Nexus Web: the browser adapter of the desktop apps (macOS, Windows, Linux). It stays off until the person
   turns it on; the choice and the ports are kept in the node's web/ folder. Ports 0 keep the saved or default
   port. `advertise` publishes _nexus-web._tcp. A status is UTF-8 JSON: enabled, preferred, url, urls,
   bootstrapUrl, httpsPort, bootstrapPort, pairingCode, pairingCodeExpiresUnix, qrSvg, qrMatrix,
   certificateFingerprint, hostname, browsers; qrMatrix is the QR modules as rows of 0 and 1 without the quiet
   zone, for windows that draw it themselves. Free the text with nexus_string_free. */
/* kind 1: clipboard (global switch and per-device Shared clipboard).
   device is the other device's 16 UUID bytes; return nonzero when allowed. NULL allows all. */
typedef int (*NexusWebPolicyCall)(void *context, int kind, const NexusUuid *device);
void nexus_web_set_policy(NexusCore *core, NexusWebPolicyCall callback, void *context);
NexusResult nexus_web_start(NexusCore *core, uint16_t https_port, uint16_t bootstrap_port, int advertise);
NexusResult nexus_web_autostart(NexusCore *core);
NexusResult nexus_web_stop(NexusCore *core);
char *nexus_web_status(NexusCore *core);
char *nexus_web_rotate_code(NexusCore *core);
/* name: device-info, files, clipboard, handoff, screen, remote-input, media, device-control. */
NexusResult nexus_web_set_permission(NexusCore *core, const NexusUuid *device, const char *name, int allowed);
NexusResult nexus_web_disconnect(NexusCore *core, const NexusUuid *device);
NexusResult nexus_web_revoke(NexusCore *core, const NexusUuid *device);
/* Compressed H.264 Annex-B screen frame from the app to browser viewers. data is only read during the call.
   At most 4 MB, 1280x720/1920x1080/2560x1440/3840x2160 and 30/60/120 fps. Returns INVALID_ARGUMENT when
   Nexus Web is off or the frame is invalid, IO when it cannot be queued. */
NexusResult nexus_web_screen_frame(NexusCore *core, const uint8_t *data, size_t len, uint64_t timestamp_us,
                                   int keyframe, uint16_t width, uint16_t height, uint16_t fps);
/* PCM of the browser microphone, Int16 mono 48 kHz, at most 64 KB in one call. */
NexusResult nexus_web_microphone(NexusCore *core, uint64_t timestamp_us, const uint8_t *data, size_t len);
/* Compressed H.264 Annex-B frame of the browser camera, at most 2 MB and 1920x1080. */
NexusResult nexus_web_camera_frame(NexusCore *core, uint64_t timestamp_us, int keyframe, uint16_t width,
                                   uint16_t height, const uint8_t *data, size_t len);
/* One block of this computer's sound for browsers: Int16 stereo 48 kHz. */
NexusResult nexus_web_sound_audio(NexusCore *core, uint64_t timestamp_us, const uint8_t *data, size_t len);
/* Tells connected browsers why the app could not start the screen or input. code: permission, session, core,
   too_many, no_accessibility, no_screen_recording, media_busy, no_encoder, no_capture,
   sound_recording (system audio permission), sound_failed (system audio capture). */
NexusResult nexus_web_report_error(NexusCore *core, const char *code, const char *message);
/* Stops the browser camera/microphone source and browser sound capture (native panel Stop button). */
NexusResult nexus_web_stop_browser_media(NexusCore *core);
/* One feature message (UTF-8 JSON, see protocol.md) to a trusted peer that announced the feature. Returns at once. */
NexusResult nexus_send_feature(NexusCore *core, const NexusUuid *peer, const char *json);
/* Waits for the open session to write a remote-input event. Call off the UI thread. */
NexusResult nexus_write_input(NexusCore *core, const NexusUuid *peer, const char *json);
/* Waits for the open trusted session to write a handoff. Call off the UI thread. */
NexusResult nexus_write_handoff(NexusCore *core, const NexusUuid *peer, const char *json);
/* Plays this computer's sound on a phone: PCM Int16 interleaved, 44100 or 48000 Hz, 1 or 2 channels. */
NexusResult nexus_stream_open(NexusCore *core, const char *host, uint16_t port, uint32_t sample_rate, uint16_t channels);
NexusResult nexus_stream_send(NexusCore *core, uint64_t timestamp_us, const uint8_t *bytes, size_t len);
/* Ends the sound stream on either end. */
void nexus_stream_stop(NexusCore *core);
NexusResult nexus_device_public_key(NexusCore *core, uint8_t *out_key);
NexusResult nexus_agree(NexusCore *core, const uint8_t *peer, size_t peer_len, uint8_t *out_key);
/* The same 32-byte key with a trusted device, from the public key stored when it last connected.
   A pointer announcement carries no key; use this when its key bytes are all zero. */
NexusResult nexus_agree_device(NexusCore *core, const NexusUuid *device, uint8_t *out_key);
/* The same 32-byte key, only when `device` is trusted here (not blocked, not removed) and `peer` is the 65-byte
   public key it paired with. The screen and pointer use this for a hello that carries a key: the app's own list
   also holds blocked devices, and a blocked laptop kept getting the key. */
NexusResult nexus_agree_trusted(NexusCore *core, const NexusUuid *device, const uint8_t *peer, size_t peer_len, uint8_t *out_key);
/* A 32-byte key for one screen or pointer session with a trusted device (not blocked, not removed): HKDF-SHA256 of
   the pair key with `context` (1 to 256 bytes) as the salt. The screen passes the viewer's nonce and then the host's,
   the pointer "NXSE" and the receiver's nonce. See protocol.md. */
NexusResult nexus_udp_key(NexusCore *core, const NexusUuid *device, const uint8_t *context, size_t context_len, uint8_t *out_key);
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

/* Update from Settings › About. Nothing here touches the network: the app downloads latest.json and
   latest.json.sig from these two URLs only after the person presses Check for updates.
   kind: "macos-dmg", "macos-dmg-intel", "windows-setup", "windows-portable", "linux-appimage", "linux-deb", "linux-rpm",
   "linux-pacman", "android-apk", "ios-ipa". current_version: dotted numbers, such as "1.0".
   out_json: {"available","version","date","notes","release_url","manual","file":{"name","size","sha256","url"}|null},
   freed with nexus_string_free. A failure's message is one English sentence the app translates as a key. */
const char *nexus_update_manifest_url(void);
const char *nexus_update_signature_url(void);
NexusResult nexus_update_check(const uint8_t *manifest, size_t manifest_len, const uint8_t *signature, size_t signature_len,
                               const char *current_version, const char *kind, char **out_json);
/* Checks the signature again, then the size and SHA-256 of the file at path against the release file name. */
NexusResult nexus_update_verify_file(const uint8_t *manifest, size_t manifest_len, const uint8_t *signature, size_t signature_len,
                                     const char *name, const char *path);

#ifdef __cplusplus
}
#endif

#endif
