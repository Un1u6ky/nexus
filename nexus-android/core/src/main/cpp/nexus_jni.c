#include <jni.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "nexus.h"
#include "nexus_utf.h"

static JavaVM *vm;
static jobject client;
static jmethodID on_event;
static jmethodID on_media;
static jclass key_vault;
static jmethodID key_seal;
static jmethodID key_open;

static JNIEnv *env_for_thread(void);
static int key_seal_call(void *context, const char *account, const uint8_t *bytes, size_t len, void *sink, NexusKeyBytes put);
static int key_open_call(void *context, const char *account, const uint8_t *bytes, size_t len, void *sink, NexusKeyBytes put);

JNIEXPORT jint JNI_OnLoad(JavaVM *loaded, void *reserved) {
    (void)reserved;
    vm = loaded;
    JNIEnv *env = NULL;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) != JNI_OK) {
        return JNI_ERR;
    }
    jclass cls = (*env)->FindClass(env, "nexus/android/core/NexusClient");
    if (!cls) {
        return JNI_ERR;
    }
    on_event = (*env)->GetMethodID(
        env,
        cls,
        "onNativeEvent",
        "(I[B[BLjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;JJJJLjava/lang/String;Ljava/lang/String;Ljava/lang/String;I)V");
    on_media = (*env)->GetMethodID(env, cls, "onNativeMedia", "(IIJIIIII[B)V");
    if (!on_event || !on_media) {
        return JNI_ERR;
    }
    jclass vault = (*env)->FindClass(env, "nexus/android/core/KeyVault");
    if (vault) {
        key_vault = (jclass)(*env)->NewGlobalRef(env, vault);
        key_seal = (*env)->GetStaticMethodID(env, vault, "seal", "(Ljava/lang/String;[B)[B");
        key_open = (*env)->GetStaticMethodID(env, vault, "open", "(Ljava/lang/String;[B)[B");
    }
    if (key_vault && key_seal && key_open) {
        nexus_set_key_store("android-keystore", key_seal_call, key_open_call, NULL);
    } else {
        (*env)->ExceptionClear(env);
    }
    return JNI_VERSION_1_6;
}

static JNIEnv *env_for_thread(void) {
    JNIEnv *env = NULL;
    if (!vm) {
        return NULL;
    }
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) == JNI_OK) {
        return env;
    }
    if ((*vm)->AttachCurrentThread(vm, &env, NULL) != 0) {
        return NULL;
    }
    return env;
}

/* A Java string from the core's UTF-8. NewStringUTF reads modified UTF-8 and is not told about 4-byte sequences. */
static jstring jstr(JNIEnv *env, const char *text) {
    size_t count = 0;
    uint16_t *units = nexus_utf16_from_utf8(text, &count);
    jstring out = units && count <= 0x7fffffff ? (*env)->NewString(env, (const jchar *)units, (jsize)count) : NULL;
    free(units);
    if (!out) {
        (*env)->ExceptionClear(env);
        const jchar none = 0;
        out = (*env)->NewString(env, &none, 0);
    }
    return out;
}

static jbyteArray jbytes(JNIEnv *env, const uint8_t *bytes, size_t len) {
    if (len > 0x7fffffff) {
        len = 0;
    }
    jbyteArray out = (*env)->NewByteArray(env, (jsize)len);
    if (out && len && bytes) {
        (*env)->SetByteArrayRegion(env, out, 0, (jsize)len, (const jbyte *)bytes);
    }
    return out;
}

static int failed(JNIEnv *env, NexusResult result) {
    if (result.status == NEXUS_OK) {
        if (result.message) {
            nexus_string_free(result.message);
        }
        return 0;
    }
    const char *text = result.message ? result.message : "";
    jclass cls = (*env)->FindClass(env, "nexus/android/core/NexusException");
    jmethodID init = cls ? (*env)->GetMethodID(env, cls, "<init>", "(ILjava/lang/String;)V") : NULL;
    if (cls && init) {
        jstring message = jstr(env, text);
        jthrowable error = (*env)->NewObject(env, cls, init, (jint)result.status, message);
        if (error) {
            (*env)->Throw(env, error);
        }
    }
    if (result.message) {
        nexus_string_free(result.message);
    }
    return 1;
}

static void uuid_text(const uint8_t bytes[16], char out[37]) {
    snprintf(
        out,
        37,
        "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
        bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]);
}

static int read_uuid(JNIEnv *env, jbyteArray array, NexusUuid *out) {
    if (!array || (*env)->GetArrayLength(env, array) != 16) {
        jclass cls = (*env)->FindClass(env, "nexus/android/core/NexusException");
        jmethodID init = cls ? (*env)->GetMethodID(env, cls, "<init>", "(ILjava/lang/String;)V") : NULL;
        if (cls && init) {
            jstring message = jstr(env, "That request was not valid.");
            jthrowable error = (*env)->NewObject(env, cls, init, (jint)NEXUS_INVALID_ARGUMENT, message);
            if (error) {
                (*env)->Throw(env, error);
            }
        }
        return 0;
    }
    (*env)->GetByteArrayRegion(env, array, 0, 16, (jbyte *)out->bytes);
    return 1;
}

static const char empty_string[] = "";

/* Real UTF-8 of a Java string, for the core. GetStringUTFChars gave modified UTF-8, which the core refused
 * whenever the text had an emoji. Free it with release_utf. */
static const char *utf(JNIEnv *env, jstring value) {
    if (!value) {
        return empty_string;
    }
    jsize count = (*env)->GetStringLength(env, value);
    const jchar *units = (*env)->GetStringChars(env, value, NULL);
    if (!units) {
        (*env)->ExceptionClear(env);
        return empty_string;
    }
    char *text = nexus_utf8_from_utf16((const uint16_t *)units, (size_t)count);
    (*env)->ReleaseStringChars(env, value, units);
    return text ? text : empty_string;
}

static void release_utf(JNIEnv *env, jstring value, const char *text) {
    (void)env;
    (void)value;
    if (text && text != empty_string) {
        free((void *)text);
    }
}

static void on_event_callback(const NexusEvent *event, void *user) {
    (void)user;
    if (!event || !client || !on_event) {
        return;
    }
    JNIEnv *env = env_for_thread();
    if (!env || (*env)->PushLocalFrame(env, 32) < 0) {
        return;
    }
    jbyteArray device = jbytes(env, event->device_id.bytes, 16);
    jbyteArray transfer = jbytes(env, event->transfer_id.bytes, 16);
    (*env)->CallVoidMethod(
        env,
        client,
        on_event,
        (jint)event->kind,
        device,
        transfer,
        jstr(env, event->name),
        jstr(env, event->platform),
        jstr(env, event->fingerprint),
        jstr(env, event->sha256),
        jstr(env, event->message),
        (jlong)event->bytes_done,
        (jlong)event->bytes_total,
        (jlong)event->speed_bytes_per_second,
        (jlong)event->eta_ms,
        jstr(env, event->model),
        jstr(env, event->system_name),
        jstr(env, event->battery_state),
        (jint)event->battery_percent);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
    }
    (*env)->PopLocalFrame(env, NULL);
}

static void on_media_callback(const NexusMediaC *event, void *user) {
    (void)user;
    if (!event || !client || !on_media) {
        return;
    }
    JNIEnv *env = env_for_thread();
    if (!env || (*env)->PushLocalFrame(env, 16) < 0) {
        return;
    }
    jbyteArray bytes = jbytes(env, event->bytes, event->len);
    (*env)->CallVoidMethod(
        env,
        client,
        on_media,
        (jint)event->kind,
        (jint)event->flags,
        (jlong)event->timestamp_us,
        (jint)event->width,
        (jint)event->height,
        (jint)event->fps,
        (jint)event->sample_rate,
        (jint)event->channels,
        bytes);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
    }
    (*env)->PopLocalFrame(env, NULL);
}

/* Seal and open both go to KeyVault; each has its own entry because the core passes the same context to both.
 * The key bytes are wiped from the Java array after use. */
static int key_store_call(jmethodID method, const char *account, const uint8_t *bytes, size_t len, void *sink, NexusKeyBytes put) {
    JNIEnv *env = env_for_thread();
    if (!env || !key_vault || !method || len > 0x7fffffff) {
        return 1;
    }
    jstring name = jstr(env, account);
    jbyteArray input = jbytes(env, bytes, len);
    if (!name || !input) {
        (*env)->ExceptionClear(env);
        return 1;
    }
    jbyteArray output = (jbyteArray)(*env)->CallStaticObjectMethod(env, key_vault, method, name, input);
    int status = 1;
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        output = NULL;
    }
    if (output) {
        jsize count = (*env)->GetArrayLength(env, output);
        jbyte *data = (*env)->GetByteArrayElements(env, output, NULL);
        if (data && count > 0) {
            put(sink, (const uint8_t *)data, (size_t)count);
            memset(data, 0, (size_t)count);
            status = 0;
        }
        if (data) {
            (*env)->ReleaseByteArrayElements(env, output, data, 0);
        }
        (*env)->DeleteLocalRef(env, output);
    }
    jbyte *wipe = (*env)->GetByteArrayElements(env, input, NULL);
    if (wipe) {
        memset(wipe, 0, len);
        (*env)->ReleaseByteArrayElements(env, input, wipe, 0);
    }
    (*env)->DeleteLocalRef(env, input);
    (*env)->DeleteLocalRef(env, name);
    return status;
}

static int key_seal_call(void *context, const char *account, const uint8_t *bytes, size_t len, void *sink, NexusKeyBytes put) {
    (void)context;
    return key_store_call(key_seal, account, bytes, len, sink, put);
}

static int key_open_call(void *context, const char *account, const uint8_t *bytes, size_t len, void *sink, NexusKeyBytes put) {
    (void)context;
    return key_store_call(key_open, account, bytes, len, sink, put);
}

static NexusCore *core_of(jlong handle) {
    return (NexusCore *)(uintptr_t)handle;
}

JNIEXPORT jlong JNICALL Java_nexus_android_core_NexusClient_nativeCreate(
    JNIEnv *env,
    jobject thiz,
    jstring data,
    jstring name,
    jstring save,
    jint pair,
    jint files,
    jint loop) {
    const char *data_dir = utf(env, data);
    const char *device = utf(env, name);
    const char *save_dir = utf(env, save);
    NexusCore *core = nexus_core_create(data_dir, device, save_dir, pair, files, loop);
    release_utf(env, data, data_dir);
    release_utf(env, name, device);
    release_utf(env, save, save_dir);
    if (!core) {
        failed(env, (NexusResult){NEXUS_IO, NULL});
        return 0;
    }
    if (client) {
        (*env)->DeleteGlobalRef(env, client);
    }
    client = (*env)->NewGlobalRef(env, thiz);
    nexus_set_event_callback(core, on_event_callback, NULL);
    nexus_set_media_callback(core, on_media_callback, NULL);
    return (jlong)(uintptr_t)core;
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeDestroy(JNIEnv *env, jobject thiz, jlong handle) {
    (void)thiz;
    if (handle) {
        nexus_core_destroy(core_of(handle));
    }
    if (client) {
        (*env)->DeleteGlobalRef(env, client);
        client = NULL;
    }
}

JNIEXPORT jint JNICALL Java_nexus_android_core_NexusClient_nativeStart(JNIEnv *env, jobject thiz, jlong handle) {
    (void)thiz;
    uint16_t port = 0;
    if (failed(env, nexus_core_start(core_of(handle), &port))) {
        return 0;
    }
    return (jint)port;
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeStop(JNIEnv *env, jobject thiz, jlong handle) {
    (void)env;
    (void)thiz;
    if (handle) {
        NexusResult result = nexus_core_stop(core_of(handle));
        if (result.message) {
            nexus_string_free(result.message);
        }
    }
}

JNIEXPORT jint JNICALL Java_nexus_android_core_NexusClient_nativePort(JNIEnv *env, jobject thiz, jlong handle) {
    (void)env;
    (void)thiz;
    if (!handle) {
        return 0;
    }
    return (jint)nexus_core_listening_port(core_of(handle));
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeSetCapabilities(JNIEnv *env, jobject thiz, jlong handle, jstring names) {
    (void)thiz;
    const char *text = utf(env, names);
    failed(env, nexus_set_capabilities(core_of(handle), text));
    release_utf(env, names, text);
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusClient_nativeIdentity(JNIEnv *env, jobject thiz, jlong handle) {
    (void)thiz;
    char *text = NULL;
    if (failed(env, nexus_identity_text(core_of(handle), &text))) {
        return NULL;
    }
    jstring out = jstr(env, text);
    nexus_string_free(text);
    return out;
}

static void add_text(char **data, size_t *len, size_t *cap, const char *text) {
    size_t extra = text ? strlen(text) : 0;
    if (*len + extra + 1 > *cap) {
        size_t next = *cap ? *cap * 2 : 256;
        while (next < *len + extra + 1) {
            next *= 2;
        }
        char *grown = realloc(*data, next);
        if (!grown) {
            return;
        }
        *data = grown;
        *cap = next;
    }
    if (text && extra) {
        memcpy(*data + *len, text, extra);
        *len += extra;
    }
    (*data)[*len] = '\0';
}

static void add_field(char **data, size_t *len, size_t *cap, const char *text) {
    if (!text) {
        return;
    }
    for (const char *cursor = text; *cursor; cursor++) {
        char one[2] = {*cursor == '\t' || *cursor == '\n' || *cursor == '\r' ? ' ' : *cursor, 0};
        add_text(data, len, cap, one);
    }
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusClient_nativeDevices(JNIEnv *env, jobject thiz, jlong handle) {
    (void)thiz;
    NexusPeerList list = {NULL, 0};
    if (failed(env, nexus_discover(core_of(handle), &list))) {
        return NULL;
    }
    char *data = NULL;
    size_t len = 0;
    size_t cap = 0;
    for (size_t index = 0; index < list.count; index++) {
        NexusPeer peer = list.items[index];
        char id[37];
        char line[64];
        uuid_text(peer.device_id.bytes, id);
        if (len) {
            add_text(&data, &len, &cap, "\n");
        }
        add_field(&data, &len, &cap, id);
        add_text(&data, &len, &cap, "\t");
        add_field(&data, &len, &cap, peer.name);
        add_text(&data, &len, &cap, "\t");
        add_field(&data, &len, &cap, peer.platform);
        add_text(&data, &len, &cap, "\t");
        add_field(&data, &len, &cap, peer.host);
        snprintf(line, sizeof(line), "\t%u\t", (unsigned)peer.port);
        add_text(&data, &len, &cap, line);
        add_field(&data, &len, &cap, peer.fingerprint);
        add_text(&data, &len, &cap, "\t");
        add_field(&data, &len, &cap, peer.capabilities);
        snprintf(line, sizeof(line), "\t%d\t%d\t%d\t%d", peer.trust, peer.online, peer.bluetooth, peer.lan);
        add_text(&data, &len, &cap, line);
    }
    nexus_peer_list_free(list);
    jstring out = jstr(env, data ? data : "");
    free(data);
    return out;
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusClient_nativeTrusted(JNIEnv *env, jobject thiz, jlong handle) {
    (void)thiz;
    char *text = NULL;
    if (failed(env, nexus_trusted_text(core_of(handle), &text))) {
        return NULL;
    }
    jstring out = jstr(env, text);
    nexus_string_free(text);
    return out;
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeNoteNearby(
    JNIEnv *env,
    jobject thiz,
    jlong handle,
    jbyteArray id,
    jstring name,
    jstring platform,
    jstring fingerprint,
    jstring hosts,
    jint port,
    jint source) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return;
    }
    const char *device_name = utf(env, name);
    const char *device_platform = utf(env, platform);
    const char *device_fingerprint = utf(env, fingerprint);
    const char *device_hosts = utf(env, hosts);
    failed(
        env,
        nexus_note_nearby_at(
            core_of(handle),
            &device,
            device_name,
            device_platform,
            device_fingerprint,
            device_hosts,
            (uint16_t)port,
            source));
    release_utf(env, name, device_name);
    release_utf(env, platform, device_platform);
    release_utf(env, fingerprint, device_fingerprint);
    release_utf(env, hosts, device_hosts);
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusClient_nativePresenceId(JNIEnv *env, jobject thiz, jlong handle) {
    (void)thiz;
    NexusUuid out_id;
    if (failed(env, nexus_presence_id(core_of(handle), &out_id))) {
        return NULL;
    }
    char text[37];
    uuid_text(out_id.bytes, text);
    return jstr(env, text);
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusClient_nativeResolvePresence(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id) {
    (void)thiz;
    NexusUuid seen;
    NexusUuid out_id;
    if (!read_uuid(env, id, &seen)) {
        return NULL;
    }
    if (failed(env, nexus_resolve_presence(core_of(handle), &seen, &out_id))) {
        return NULL;
    }
    char text[37];
    uuid_text(out_id.bytes, text);
    return jstr(env, text);
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusClient_nativeConnectDevice(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id) {
    (void)thiz;
    NexusUuid device;
    NexusUuid out_id;
    if (!read_uuid(env, id, &device)) {
        return NULL;
    }
    if (failed(env, nexus_connect_device(core_of(handle), &device, &out_id))) {
        return NULL;
    }
    char text[37];
    uuid_text(out_id.bytes, text);
    return jstr(env, text);
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusClient_nativeSendFile(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id, jstring path) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return NULL;
    }
    const char *file = utf(env, path);
    char *sha = NULL;
    NexusResult result = nexus_send_file(core_of(handle), &device, file, &sha);
    release_utf(env, path, file);
    if (failed(env, result)) {
        nexus_string_free(sha);
        return NULL;
    }
    jstring out = jstr(env, sha);
    nexus_string_free(sha);
    return out;
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeSendClipboard(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id, jstring text) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return;
    }
    const char *value = utf(env, text);
    failed(env, nexus_send_clipboard(core_of(handle), &device, value));
    release_utf(env, text, value);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeSendClipboardImage(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id, jbyteArray bytes) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return;
    }
    jsize len = bytes ? (*env)->GetArrayLength(env, bytes) : 0;
    jbyte *raw = len ? (*env)->GetByteArrayElements(env, bytes, NULL) : NULL;
    failed(env, nexus_send_clipboard_image(core_of(handle), &device, (const uint8_t *)raw, (size_t)len));
    if (raw) {
        (*env)->ReleaseByteArrayElements(env, bytes, raw, JNI_ABORT);
    }
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeRequestStatus(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return;
    }
    failed(env, nexus_request_device_status(core_of(handle), &device));
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeReplyStatus(
    JNIEnv *env,
    jobject thiz,
    jlong handle,
    jbyteArray id,
    jstring model,
    jstring system_name,
    jint percent,
    jstring state) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return;
    }
    const char *model_text = utf(env, model);
    const char *system_text = utf(env, system_name);
    const char *state_text = utf(env, state);
    failed(env, nexus_reply_device_status(core_of(handle), &device, model_text, system_text, percent, state_text));
    release_utf(env, model, model_text);
    release_utf(env, system_name, system_text);
    release_utf(env, state, state_text);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeCancel(JNIEnv *env, jobject thiz, jlong handle) {
    (void)env;
    (void)thiz;
    if (handle) {
        nexus_cancel(core_of(handle));
    }
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeCancelTransfer(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id) {
    (void)thiz;
    NexusUuid transfer;
    if (!read_uuid(env, id, &transfer)) {
        return;
    }
    nexus_cancel_transfer(core_of(handle), &transfer);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeDecidePairing(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id, jint accept) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return;
    }
    failed(env, nexus_decide_pairing(core_of(handle), &device, accept));
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeDecideTransfer(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id, jint accept) {
    (void)thiz;
    NexusUuid transfer;
    if (!read_uuid(env, id, &transfer)) {
        return;
    }
    failed(env, nexus_decide_transfer(core_of(handle), &transfer, accept));
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeRename(JNIEnv *env, jobject thiz, jlong handle, jstring name) {
    (void)thiz;
    const char *text = utf(env, name);
    failed(env, nexus_rename(core_of(handle), text));
    release_utf(env, name, text);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeSetSaveDir(JNIEnv *env, jobject thiz, jlong handle, jstring path) {
    (void)thiz;
    const char *text = utf(env, path);
    failed(env, nexus_set_save_dir(core_of(handle), text));
    release_utf(env, path, text);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeRemoveTrust(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return;
    }
    failed(env, nexus_remove_trust(core_of(handle), &device));
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeBlock(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return;
    }
    failed(env, nexus_block(core_of(handle), &device));
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeMediaReady(
    JNIEnv *env,
    jobject thiz,
    jlong handle,
    jint width,
    jint height,
    jint fps,
    jint rate,
    jint channels) {
    (void)thiz;
    failed(env, nexus_media_ready(core_of(handle), (uint16_t)width, (uint16_t)height, (uint16_t)fps, (uint32_t)rate, (uint16_t)channels));
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeSendMedia(
    JNIEnv *env,
    jobject thiz,
    jlong handle,
    jint video,
    jint flags,
    jlong timestamp,
    jbyteArray bytes) {
    (void)thiz;
    jsize len = bytes ? (*env)->GetArrayLength(env, bytes) : 0;
    jbyte *raw = len ? (*env)->GetByteArrayElements(env, bytes, NULL) : NULL;
    failed(env, nexus_media_send(core_of(handle), video, (uint16_t)flags, (uint64_t)timestamp, (const uint8_t *)raw, (size_t)len));
    if (raw) {
        (*env)->ReleaseByteArrayElements(env, bytes, raw, JNI_ABORT);
    }
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeStopMedia(JNIEnv *env, jobject thiz, jlong handle, jstring reason) {
    (void)thiz;
    if (!handle) {
        return;
    }
    const char *text = reason ? utf(env, reason) : NULL;
    nexus_media_stop_reason(core_of(handle), text);
    if (text) {
        release_utf(env, reason, text);
    }
}

JNIEXPORT jbyteArray JNICALL Java_nexus_android_core_NexusClient_nativeSealFind(JNIEnv *env, jobject thiz, jlong handle, jint play) {
    (void)thiz;
    uint8_t packet[NEXUS_FIND_PACKET];
    if (failed(env, nexus_find_seal(core_of(handle), play, packet, NEXUS_FIND_PACKET))) {
        return NULL;
    }
    return jbytes(env, packet, NEXUS_FIND_PACKET);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeSendFind(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id, jbyteArray packet) {
    (void)thiz;
    NexusUuid device;
    if (!read_uuid(env, id, &device)) {
        return;
    }
    jsize len = packet ? (*env)->GetArrayLength(env, packet) : 0;
    jbyte *raw = len ? (*env)->GetByteArrayElements(env, packet, NULL) : NULL;
    failed(env, nexus_find_send(core_of(handle), &device, (const uint8_t *)raw, (size_t)len));
    if (raw) {
        (*env)->ReleaseByteArrayElements(env, packet, raw, JNI_ABORT);
    }
}

JNIEXPORT jboolean JNICALL Java_nexus_android_core_NexusClient_nativeOpenFind(JNIEnv *env, jobject thiz, jlong handle, jbyteArray packet) {
    (void)thiz;
    jsize len = packet ? (*env)->GetArrayLength(env, packet) : 0;
    jbyte *raw = len ? (*env)->GetByteArrayElements(env, packet, NULL) : NULL;
    int play = 0;
    NexusResult result = nexus_find_open(core_of(handle), (const uint8_t *)raw, (size_t)len, &play);
    if (raw) {
        (*env)->ReleaseByteArrayElements(env, packet, raw, JNI_ABORT);
    }
    if (failed(env, result)) {
        return JNI_FALSE;
    }
    return play ? JNI_TRUE : JNI_FALSE;
}

/* 17 bytes: play (1 or 0), then the trusted device that sealed the packet. NULL when the packet does not open. */
JNIEXPORT jbyteArray JNICALL Java_nexus_android_core_NexusClient_nativeOpenFindFrom(JNIEnv *env, jobject thiz, jlong handle, jbyteArray packet) {
    (void)thiz;
    jsize len = packet ? (*env)->GetArrayLength(env, packet) : 0;
    jbyte *raw = len ? (*env)->GetByteArrayElements(env, packet, NULL) : NULL;
    int play = 0;
    NexusUuid sender;
    memset(&sender, 0, sizeof sender);
    NexusResult result = nexus_find_open_from(core_of(handle), (const uint8_t *)raw, (size_t)len, &play, &sender);
    if (raw) {
        (*env)->ReleaseByteArrayElements(env, packet, raw, JNI_ABORT);
    }
    if (failed(env, result)) {
        return NULL;
    }
    uint8_t out[17];
    out[0] = play ? 1 : 0;
    memcpy(out + 1, sender.bytes, 16);
    return jbytes(env, out, sizeof out);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeSendFeature(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id, jstring json) {
    (void)thiz;
    NexusUuid device;
    if (!handle || !read_uuid(env, id, &device)) {
        return;
    }
    const char *text = utf(env, json);
    failed(env, nexus_send_feature(core_of(handle), &device, text));
    release_utf(env, json, text);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeWriteInput(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id, jstring json) {
    (void)thiz;
    NexusUuid device;
    if (!handle || !read_uuid(env, id, &device)) {
        return;
    }
    const char *text = utf(env, json);
    failed(env, nexus_write_input(core_of(handle), &device, text));
    release_utf(env, json, text);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeStreamOpen(
    JNIEnv *env,
    jobject thiz,
    jlong handle,
    jstring host,
    jint port,
    jint rate,
    jint channels) {
    (void)thiz;
    if (!handle) {
        return;
    }
    const char *text = utf(env, host);
    failed(env, nexus_stream_open(core_of(handle), text, (uint16_t)port, (uint32_t)rate, (uint16_t)channels));
    release_utf(env, host, text);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeStreamSend(JNIEnv *env, jobject thiz, jlong handle, jlong timestamp, jbyteArray bytes) {
    (void)thiz;
    if (!handle) {
        return;
    }
    jsize len = bytes ? (*env)->GetArrayLength(env, bytes) : 0;
    jbyte *raw = len ? (*env)->GetByteArrayElements(env, bytes, NULL) : NULL;
    failed(env, nexus_stream_send(core_of(handle), (uint64_t)timestamp, (const uint8_t *)raw, (size_t)len));
    if (raw) {
        (*env)->ReleaseByteArrayElements(env, bytes, raw, JNI_ABORT);
    }
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeStreamStop(JNIEnv *env, jobject thiz, jlong handle) {
    (void)env;
    (void)thiz;
    if (handle) {
        nexus_stream_stop(core_of(handle));
    }
}

/* A 32-byte key for one screen session with a trusted computer; NULL when the core gives none (not trusted). */
JNIEXPORT jbyteArray JNICALL Java_nexus_android_core_NexusClient_nativeUdpKey(JNIEnv *env, jobject thiz, jlong handle, jbyteArray id, jbyteArray context) {
    (void)thiz;
    NexusUuid device;
    if (!handle || !read_uuid(env, id, &device)) {
        return NULL;
    }
    jsize len = context ? (*env)->GetArrayLength(env, context) : 0;
    if (len <= 0 || len > 256) {
        return NULL;
    }
    jbyte *raw = (*env)->GetByteArrayElements(env, context, NULL);
    uint8_t key[32];
    NexusResult result = nexus_udp_key(core_of(handle), &device, (const uint8_t *)raw, (size_t)len, key);
    (*env)->ReleaseByteArrayElements(env, context, raw, JNI_ABORT);
    if (result.message) {
        nexus_string_free(result.message);
    }
    if (result.status != NEXUS_OK) {
        return NULL;
    }
    return jbytes(env, key, sizeof(key));
}

/* Update from Settings › About. NexusUpdateCore holds the natives; the app downloads the files itself. */
JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusUpdateCore_nativeManifestUrl(JNIEnv *env, jclass cls) {
    (void)cls;
    return jstr(env, nexus_update_manifest_url());
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusUpdateCore_nativeSignatureUrl(JNIEnv *env, jclass cls) {
    (void)cls;
    return jstr(env, nexus_update_signature_url());
}

static const char *utf_or_null(JNIEnv *env, jstring text) {
    return text ? (*env)->GetStringUTFChars(env, text, NULL) : NULL;
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusUpdateCore_nativeCheck(JNIEnv *env, jclass cls, jbyteArray manifest, jbyteArray signature, jstring current, jstring kind) {
    (void)cls;
    if (!manifest || !signature || !current || !kind) {
        return NULL;
    }
    jsize manifest_len = (*env)->GetArrayLength(env, manifest);
    jsize signature_len = (*env)->GetArrayLength(env, signature);
    jbyte *m = (*env)->GetByteArrayElements(env, manifest, NULL);
    jbyte *s = (*env)->GetByteArrayElements(env, signature, NULL);
    const char *c = utf_or_null(env, current);
    const char *k = utf_or_null(env, kind);
    char *json = NULL;
    NexusResult result = nexus_update_check((const uint8_t *)m, (size_t)manifest_len, (const uint8_t *)s, (size_t)signature_len, c, k, &json);
    (*env)->ReleaseStringUTFChars(env, kind, k);
    (*env)->ReleaseStringUTFChars(env, current, c);
    (*env)->ReleaseByteArrayElements(env, signature, s, JNI_ABORT);
    (*env)->ReleaseByteArrayElements(env, manifest, m, JNI_ABORT);
    if (failed(env, result)) {
        return NULL;
    }
    jstring out = jstr(env, json);
    nexus_string_free(json);
    return out;
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusUpdateCore_nativeVerifyFile(JNIEnv *env, jclass cls, jbyteArray manifest, jbyteArray signature, jstring name, jstring path) {
    (void)cls;
    if (!manifest || !signature || !name || !path) {
        return;
    }
    jsize manifest_len = (*env)->GetArrayLength(env, manifest);
    jsize signature_len = (*env)->GetArrayLength(env, signature);
    jbyte *m = (*env)->GetByteArrayElements(env, manifest, NULL);
    jbyte *s = (*env)->GetByteArrayElements(env, signature, NULL);
    const char *n = utf_or_null(env, name);
    const char *p = utf_or_null(env, path);
    NexusResult result = nexus_update_verify_file((const uint8_t *)m, (size_t)manifest_len, (const uint8_t *)s, (size_t)signature_len, n, p);
    (*env)->ReleaseStringUTFChars(env, path, p);
    (*env)->ReleaseStringUTFChars(env, name, n);
    (*env)->ReleaseByteArrayElements(env, signature, s, JNI_ABORT);
    (*env)->ReleaseByteArrayElements(env, manifest, m, JNI_ABORT);
    failed(env, result);
}

JNIEXPORT jbyteArray JNICALL Java_nexus_android_core_NexusClient_nativeDirectBegin(JNIEnv *env, jobject self, jlong handle, jbyteArray id, jboolean host) {
    (void)self;
    NexusUuid peer, attempt;
    uint8_t packet[17];
    if (!read_uuid(env, id, &peer) || failed(env, nexus_direct_begin(core_of(handle), &peer, host, &attempt, packet))) return NULL;
    uint8_t result[33];
    memcpy(result, attempt.bytes, 16);
    memcpy(result + 16, packet, 17);
    return jbytes(env, result, sizeof(result));
}

JNIEXPORT jbyteArray JNICALL Java_nexus_android_core_NexusClient_nativeDirectStep(JNIEnv *env, jobject self, jlong handle, jbyteArray id, jbyteArray input) {
    (void)self;
    NexusUuid attempt;
    uint8_t packet[17], output[17];
    if (!read_uuid(env, id, &attempt) || !input || (*env)->GetArrayLength(env, input) != 17) return NULL;
    (*env)->GetByteArrayRegion(env, input, 0, 17, (jbyte *)packet);
    if (failed(env, nexus_direct_step(core_of(handle), &attempt, packet, 17, output))) return NULL;
    return jbytes(env, output, 17);
}

JNIEXPORT jbyteArray JNICALL Java_nexus_android_core_NexusClient_nativeDirectCredentials(JNIEnv *env, jobject self, jlong handle, jbyteArray id) {
    (void)self;
    NexusUuid attempt;
    uint8_t credentials[66];
    if (!read_uuid(env, id, &attempt) || failed(env, nexus_direct_credentials(core_of(handle), &attempt, credentials, credentials + 33))) return NULL;
    jbyteArray result = jbytes(env, credentials, sizeof(credentials));
    memset(credentials, 0, sizeof(credentials));
    return result;
}

JNIEXPORT jbyteArray JNICALL Java_nexus_android_core_NexusClient_nativeDirectOpen(JNIEnv *env, jobject self, jlong handle, jbyteArray id, jbyteArray local, jbyteArray host, jlong network) {
    (void)self;
    NexusUuid attempt, peer;
    uint8_t source[4], dest[4];
    if (!read_uuid(env, id, &attempt) || !local || !host || (*env)->GetArrayLength(env, local) != 4 || (*env)->GetArrayLength(env, host) != 4) return NULL;
    (*env)->GetByteArrayRegion(env, local, 0, 4, (jbyte *)source);
    (*env)->GetByteArrayRegion(env, host, 0, 4, (jbyte *)dest);
    NexusResult result = network ? nexus_direct_open_network(core_of(handle), &attempt, source, dest, (uint64_t)network, &peer)
                                 : nexus_direct_open(core_of(handle), &attempt, source, dest, &peer);
    if (failed(env, result)) return NULL;
    return jbytes(env, peer.bytes, 16);
}

JNIEXPORT void JNICALL Java_nexus_android_core_NexusClient_nativeDirectEnd(JNIEnv *env, jobject self, jlong handle, jbyteArray id, jboolean active) {
    (void)self;
    NexusUuid key;
    if (!read_uuid(env, id, &key)) return;
    if (active) nexus_direct_close(core_of(handle), &key);
    else nexus_direct_cancel(core_of(handle), &key);
}

JNIEXPORT jbyteArray JNICALL Java_nexus_android_core_NexusClient_nativePresenceRefreshCandidate(JNIEnv *env, jobject self, jlong handle) {
    (void)self;
    NexusUuid seen;
    if (failed(env, nexus_presence_refresh_candidate(core_of(handle), &seen))) return NULL;
    if (memcmp(seen.bytes, (uint8_t[16]){0}, 16) == 0) return NULL;
    return jbytes(env, seen.bytes, 16);
}

JNIEXPORT jstring JNICALL Java_nexus_android_core_NexusClient_nativeDirectPairBegin(JNIEnv *env, jobject self, jlong handle, jbyteArray seen_array, jint mode) {
    (void)self;
    NexusUuid seen, attempt;
    if (!read_uuid(env, seen_array, &seen)) return NULL;
    if (failed(env, nexus_direct_pair_begin(core_of(handle), &seen, mode, &attempt))) return NULL;
    char text[37];
    uuid_text(attempt.bytes, text);
    return jstr(env, text);
}

JNIEXPORT jbyteArray JNICALL Java_nexus_android_core_NexusClient_nativeDirectPairIo(JNIEnv *env, jobject self, jlong handle, jbyteArray id, jbyteArray input, jint limit) {
    (void)self;
    NexusUuid attempt, peer;
    memset(&peer, 0, sizeof(peer));
    if (!read_uuid(env, id, &attempt)) return NULL;
    jsize len = input ? (*env)->GetArrayLength(env, input) : 0;
    if (len < 0 || len > 512 || limit < 19 || limit > 128) return NULL;
    jbyte *in = NULL;
    if (input && len > 0) {
        in = (*env)->GetByteArrayElements(env, input, NULL);
        if (!in) return NULL;
    }
    uint8_t output[128];
    size_t count = 0;
    NexusResult result = nexus_direct_pair_io_limited(core_of(handle), &attempt, (const uint8_t *)in, (size_t)len, output, (size_t)limit, &count, &peer);
    if (in) (*env)->ReleaseByteArrayElements(env, input, in, JNI_ABORT);
    if (failed(env, result)) return NULL;
    if (count > sizeof(output)) count = sizeof(output);
    uint8_t framed[16 + sizeof(output)];
    memcpy(framed, peer.bytes, 16);
    memcpy(framed + 16, output, count);
    return jbytes(env, framed, 16 + (jsize)count);
}

JNIEXPORT jint JNICALL Java_nexus_android_core_NexusClient_nativeDirectPlan(JNIEnv *env, jobject self, jlong handle, jbyteArray id,
        jboolean can_host, jboolean prefer_join, jboolean requested) {
    (void)self;
    NexusUuid peer;
    return read_uuid(env, id, &peer) ? nexus_direct_plan_wifi(core_of(handle), &peer, can_host, prefer_join, requested) : 0;
}

JNIEXPORT jboolean JNICALL Java_nexus_android_core_NexusClient_nativeDirectPoll(JNIEnv *env, jobject self, jlong handle, jbyteArray id, jboolean busy) {
    (void)self;
    NexusUuid peer;
    return read_uuid(env, id, &peer) && nexus_direct_poll(core_of(handle), &peer, busy);
}

JNIEXPORT jboolean JNICALL Java_nexus_android_core_NexusClient_nativeDirectActive(JNIEnv *env, jobject self, jlong handle, jbyteArray id) {
    (void)self;
    NexusUuid peer;
    return read_uuid(env, id, &peer) && nexus_direct_active(core_of(handle), &peer);
}

static jintArray quality_array(JNIEnv *env, const NexusQuality *quality) {
    jint values[9] = {
        quality->route,
        quality->direct,
        quality->lan,
        quality->bluetooth,
        quality->online,
        quality->session,
        quality->rtt_ms,
        quality->resumes,
        quality->resume_failures,
    };
    jintArray array = (*env)->NewIntArray(env, 9);
    if (array != NULL) {
        (*env)->SetIntArrayRegion(env, array, 0, 9, values);
    }
    return array;
}

JNIEXPORT jintArray JNICALL Java_nexus_android_core_NexusClient_nativeQuality(JNIEnv *env, jobject self, jlong handle, jbyteArray id) {
    (void)self;
    NexusUuid peer;
    if (!read_uuid(env, id, &peer)) {
        return NULL;
    }
    NexusQuality quality;
    if (failed(env, nexus_quality(core_of(handle), &peer, &quality))) {
        return NULL;
    }
    return quality_array(env, &quality);
}

JNIEXPORT jintArray JNICALL Java_nexus_android_core_NexusClient_nativeMeasureQuality(JNIEnv *env, jobject self, jlong handle, jbyteArray id) {
    (void)self;
    NexusUuid peer;
    if (!read_uuid(env, id, &peer)) {
        return NULL;
    }
    NexusQuality quality;
    if (failed(env, nexus_quality_measure(core_of(handle), &peer, &quality))) {
        return NULL;
    }
    return quality_array(env, &quality);
}
