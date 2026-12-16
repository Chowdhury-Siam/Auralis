#include <jni.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "auralis_core.h"

#define JNI_METHOD(name) Java_app_auralis_core_CoreNative_##name
#define JAVA_ARGS JNIEnv *env, jclass type

static jbyteArray copy_bytes(JNIEnv *env, const void *data, size_t length) {
    if (!data || length > INT_MAX) return NULL;
    jbyteArray output = (*env)->NewByteArray(env, (jsize)length);
    if (output && length) {
        (*env)->SetByteArrayRegion(env, output, 0, (jsize)length, data);
    }
    return output;
}

static jbyteArray take_bytes(JNIEnv *env, uint8_t *data, size_t length) {
    jbyteArray output = copy_bytes(env, data, length);
    if (data) auralis_bytes_destroy(data, length);
    return output;
}

static char *cstring(JNIEnv *env, jbyteArray input) {
    if (!input) return NULL;
    jsize length = (*env)->GetArrayLength(env, input);
    if (length == 0 || length > 32768) return NULL;
    char *result = malloc((size_t)length + 1);
    if (!result) return NULL;
    (*env)->GetByteArrayRegion(env, input, 0, length, (jbyte *)result);
    if ((*env)->ExceptionCheck(env) || memchr(result, 0, (size_t)length)) {
        free(result);
        return NULL;
    }
    result[length] = 0;
    return result;
}

#define INPUT_WITH_LIMIT(input, failure, limit) \
    if (!(input)) return (failure); \
    jsize count = (*env)->GetArrayLength(env, input); \
    if (count <= 0 || count > (limit)) return (failure); \
    jbyte *bytes = (*env)->GetByteArrayElements(env, input, NULL); \
    if (!bytes) return (failure)
#define INPUT_OR_RETURN(input, failure) INPUT_WITH_LIMIT(input, failure, 16 * 1024 * 1024)
#define RELEASE(input) (*env)->ReleaseByteArrayElements(env, input, bytes, JNI_ABORT)
#define TD(handle) ((auralis_td *)(uintptr_t)(handle))

JNIEXPORT jint JNICALL JNI_METHOD(abi)(JAVA_ARGS) {
    (void)env; (void)type;
    return (jint)auralis_core_abi();
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(open)(JAVA_ARGS, jbyteArray json) {
    (void)type;
    INPUT_OR_RETURN(json, NULL);
    size_t length = 0;
    uint8_t *output = auralis_app_open((const uint8_t *)bytes, (size_t)count, &length);
    RELEASE(json);
    return take_bytes(env, output, length);
}

#define APP_JSON(name) \
    JNIEXPORT jbyteArray JNICALL JNI_METHOD(name)(JAVA_ARGS, jlong app, jbyteArray json) { \
        (void)type; \
        INPUT_WITH_LIMIT(json, NULL, 66 * 1024 * 1024); \
        size_t length = 0; \
        uint8_t *output = auralis_app_##name((uint64_t)app, (const uint8_t *)bytes, (size_t)count, &length); \
        RELEASE(json); \
        return take_bytes(env, output, length); \
    }
APP_JSON(command)
APP_JSON(query)

JNIEXPORT jint JNICALL JNI_METHOD(close)(JAVA_ARGS, jlong app) {
    (void)env; (void)type;
    return auralis_app_close((uint64_t)app);
}

JNIEXPORT jlong JNICALL JNI_METHOD(subscribe)(JAVA_ARGS, jlong app) {
    (void)env; (void)type;
    return (jlong)auralis_app_subscribe((uint64_t)app);
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(poll)(JAVA_ARGS, jlong app, jlong subscription, jint limit) {
    (void)type;
    if (limit < 1 || limit > 64) return NULL;
    size_t length = 0;
    uint8_t *output = auralis_app_poll((uint64_t)app, (uint64_t)subscription, (size_t)limit, &length);
    return take_bytes(env, output, length);
}

JNIEXPORT jint JNICALL JNI_METHOD(unsubscribe)(JAVA_ARGS, jlong app, jlong subscription) {
    (void)env; (void)type;
    return auralis_app_unsubscribe((uint64_t)app, (uint64_t)subscription);
}

JNIEXPORT jlong JNICALL JNI_METHOD(mediaOpen)(JAVA_ARGS, jlong app, jbyteArray json) {
    (void)type;
    INPUT_OR_RETURN(json, 0);
    uint64_t reader = auralis_app_media_open((uint64_t)app, (const uint8_t *)bytes, (size_t)count);
    RELEASE(json);
    return (jlong)reader;
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(mediaRead)(JAVA_ARGS, jlong app, jlong reader, jint offset, jint limit) {
    (void)type;
    if (offset < 0 || limit < 0) return NULL;
    size_t length = 0;
    uint8_t *output = auralis_app_media_read((uint64_t)app, (uint64_t)reader,
        (size_t)offset, (size_t)limit, &length);
    return take_bytes(env, output, length);
}

JNIEXPORT jint JNICALL JNI_METHOD(mediaClose)(JAVA_ARGS, jlong app, jlong reader) {
    (void)env; (void)type;
    return auralis_app_media_close((uint64_t)app, (uint64_t)reader);
}

static jbyteArray repository(JNIEnv *env, jbyteArray path, jbyteArray json,
        uint8_t *(*call)(const char *, const uint8_t *, size_t, size_t *)) {
    INPUT_OR_RETURN(json, NULL);
    char *name = cstring(env, path);
    size_t length = 0;
    uint8_t *output = name ? call(name, (const uint8_t *)bytes, (size_t)count, &length) : NULL;
    free(name);
    RELEASE(json);
    return take_bytes(env, output, length);
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(library)(JAVA_ARGS, jbyteArray path, jbyteArray json) {
    (void)type;
    return repository(env, path, json, auralis_music_query);
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(offline)(JAVA_ARGS, jbyteArray path, jbyteArray json) {
    (void)type;
    return repository(env, path, json, auralis_offline_index);
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(identify)(JAVA_ARGS, jbyteArray json) {
    (void)type;
    INPUT_OR_RETURN(json, NULL);
    size_t length = 0;
    uint8_t *output = auralis_media_identify_v2((const uint8_t *)bytes, (size_t)count, &length);
    RELEASE(json);
    return take_bytes(env, output, length);
}

JNIEXPORT jintArray JNICALL JNI_METHOD(lrcCues)(JAVA_ARGS, jcharArray text) {
    (void)type;
    if (!text) return NULL;
    jsize count = (*env)->GetArrayLength(env, text);
    if (count <= 0 || count > 256 * 1024) return NULL;
    jchar *input = (*env)->GetCharArrayElements(env, text, NULL);
    if (!input) return NULL;
    auralis_lyric_cue cues[2000];
    ptrdiff_t size = auralis_lrc_scan((const uint16_t *)input, (size_t)count, cues, 2000);
    (*env)->ReleaseCharArrayElements(env, text, input, JNI_ABORT);
    if (size < 0 || size > 2000) return NULL;
    jintArray result = (*env)->NewIntArray(env, (jsize)(size * 3));
    if (!result) return NULL;
    jint fields[6000];
    for (ptrdiff_t i = 0; i < size; ++i) {
        fields[i * 3] = (jint)cues[i].milliseconds;
        fields[i * 3 + 1] = (jint)cues[i].start;
        fields[i * 3 + 2] = (jint)cues[i].end;
    }
    (*env)->SetIntArrayRegion(env, result, 0, (jsize)(size * 3), fields);
    return result;
}

JNIEXPORT jfloatArray JNICALL JNI_METHOD(spectrum)(JAVA_ARGS, jbyteArray waveform, jint rate) {
    (void)type;
    if (rate < 8000 || rate > 192000) return NULL;
    INPUT_OR_RETURN(waveform, NULL);
    float power[512];
    int ok = auralis_spectrum_power((const uint8_t *)bytes, (size_t)count, 0, (uint32_t)rate,
        (uint32_t)rate, 1.0, power);
    RELEASE(waveform);
    if (!ok) return NULL;
    jfloatArray result = (*env)->NewFloatArray(env, 512);
    if (result) (*env)->SetFloatArrayRegion(env, result, 0, 512, power);
    return result;
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(listeningSummary)(JAVA_ARGS, jbyteArray json) {
    (void)type;
    INPUT_OR_RETURN(json, NULL);
    size_t length = 0;
    uint8_t *output = auralis_listening_summary((const uint8_t *)bytes, (size_t)count, &length);
    RELEASE(json);
    return take_bytes(env, output, length);
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(lyricTiming)(JAVA_ARGS, jcharArray text, jint format) {
    (void)type;
    if (!text) return NULL;
    jsize count = (*env)->GetArrayLength(env, text);
    if (count <= 0 || count > 1024 * 1024) return NULL;
    jchar *units = (*env)->GetCharArrayElements(env, text, NULL);
    if (!units) return NULL;
    size_t length = 0;
    uint8_t *output = auralis_lyric_timing((const uint16_t *)units, (size_t)count, format, &length);
    (*env)->ReleaseCharArrayElements(env, text, units, JNI_ABORT);
    return take_bytes(env, output, length);
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(cacheRead)(JAVA_ARGS, jbyteArray path, jint limit) {
    (void)type;
    if (limit < 0) return NULL;
    char *name = cstring(env, path);
    size_t length = 0;
    uint8_t *output = name ? auralis_cache_read(name, (size_t)limit, &length) : NULL;
    free(name);
    return take_bytes(env, output, length);
}

JNIEXPORT jboolean JNICALL JNI_METHOD(cacheWrite)(JAVA_ARGS, jbyteArray path, jbyteArray data) {
    (void)type;
    INPUT_OR_RETURN(data, JNI_FALSE);
    char *name = cstring(env, path);
    int result = name ? auralis_cache_write(name, (const uint8_t *)bytes, (size_t)count) : 0;
    free(name);
    RELEASE(data);
    return result == 1;
}

JNIEXPORT jboolean JNICALL JNI_METHOD(byteRange)(JAVA_ARGS, jbyteArray header, jlong size, jlongArray output) {
    (void)type;
    if (!output || (*env)->GetArrayLength(env, output) != 2) return JNI_FALSE;
    INPUT_OR_RETURN(header, JNI_FALSE);
    int64_t bounds[2];
    int ok = auralis_parse_range((const uint8_t *)bytes, (size_t)count, (int64_t)size, bounds);
    RELEASE(header);
    if (!ok) return JNI_FALSE;
    jlong result[] = {(jlong)bounds[0], (jlong)bounds[1]};
    (*env)->SetLongArrayRegion(env, output, 0, 2, result);
    return JNI_TRUE;
}

JNIEXPORT jlong JNICALL JNI_METHOD(tdOpen)(JAVA_ARGS, jbyteArray path) {
    (void)type;
    char *name = cstring(env, path);
    auralis_td *transport = name ? auralis_td_open_library(name) : NULL;
    free(name);
    return (jlong)(uintptr_t)transport;
}

#define TD_REQUEST(name, call) \
    JNIEXPORT jint JNICALL JNI_METHOD(name)(JAVA_ARGS, jlong handle, jbyteArray json, jint timeout) { \
        (void)type; \
        if (timeout < 0) return -1; \
        INPUT_OR_RETURN(json, -1); \
        int32_t result = call(TD(handle), (const uint8_t *)bytes, (size_t)count, (uint32_t)timeout); \
        RELEASE(json); \
        return result; \
    }
TD_REQUEST(tdRequest, auralis_td_request)
TD_REQUEST(tdAuth, auralis_td_auth_command)
TD_REQUEST(tdScan, auralis_td_music_scan)

#define TD_STRING(name, call) \
    JNIEXPORT jint JNICALL JNI_METHOD(name)(JAVA_ARGS, jlong handle, jbyteArray input) { \
        (void)type; \
        char *text = cstring(env, input); \
        int32_t result = (input && !text) ? 0 : call(TD(handle), text); \
        free(text); \
        return result; \
    }
TD_STRING(tdCancel, auralis_td_cancel_request)
TD_STRING(tdAttachMusic, auralis_td_attach_music_repository)
TD_STRING(tdAttachVideo, auralis_td_attach_video_repository)

JNIEXPORT jint JNICALL JNI_METHOD(tdState)(JAVA_ARGS, jlong handle) {
    (void)env; (void)type;
    return auralis_td_auth_state(TD(handle));
}

JNIEXPORT jbyteArray JNICALL JNI_METHOD(tdPoll)(JAVA_ARGS, jlong handle) {
    (void)type;
    size_t length = 0;
    const void *output = auralis_td_poll_media(TD(handle), &length);
    return copy_bytes(env, output, length);
}

JNIEXPORT void JNICALL JNI_METHOD(tdClose)(JAVA_ARGS, jlong handle) {
    (void)env; (void)type;
    auralis_td_destroy(TD(handle));
}
