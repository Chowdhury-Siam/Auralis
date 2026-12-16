#include <jni.h>
#include <stdbool.h>
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "mpv/client.h"
#include "mpv/stream_cb.h"

extern int av_jni_set_java_vm(void *vm, void *reserved);

enum { BUFFER_BYTES = 128 * 1024, SNAPSHOT_SIZE = 8 };
enum { BUFFERING = 1, READY, ENDED, FAILED };

typedef struct {
    JavaVM *vm;
    mpv_handle *player;
    jobject source, surface;
    jmethodID open, read, close, cancel;
    jlong snapshot[SNAPSHOT_SIZE];
} Session;

typedef struct {
    Session *session;
    jbyteArray buffer;
    int64_t size, position;
} Stream;

typedef struct { JNIEnv *env; bool attached; } Thread;

static Thread enter(Session *session) {
    Thread t = {0};
    if ((*session->vm)->GetEnv(session->vm, (void **)&t.env, JNI_VERSION_1_6) == JNI_OK)
        return t;
    t.attached = (*session->vm)->AttachCurrentThread(session->vm, &t.env, NULL) == JNI_OK;
    return t;
}

static void leave(Session *session, Thread t) {
    if (t.attached) (*session->vm)->DetachCurrentThread(session->vm);
}

static bool exception(JNIEnv *env) {
    if (!(*env)->ExceptionCheck(env)) return false;
    (*env)->ExceptionClear(env);
    return true;
}

static int64_t read_stream(void *cookie, char *bytes, uint64_t count) {
    Stream *stream = cookie;
    Session *s = stream->session;
    Thread t = enter(s);
    if (!t.env) return -1;
    JNIEnv *env = t.env;
    jint limit = count > BUFFER_BYTES ? BUFFER_BYTES : (jint)count;
    jint read = (*env)->CallIntMethod(env, s->source, s->read, stream->buffer, limit);
    if (exception(env) || read > limit || read < 0) read = -1;
    if (read > 0) {
        (*env)->GetByteArrayRegion(env, stream->buffer, 0, read, (jbyte *)bytes);
        if (exception(env)) read = -1;
        else stream->position += read;
    }
    leave(s, t);
    return read;
}

static int64_t seek_stream(void *cookie, int64_t offset) {
    Stream *stream = cookie;
    if (offset < 0 || (stream->size >= 0 && offset > stream->size)) return MPV_ERROR_GENERIC;
    if (offset == stream->position) return offset;
    if (stream->size < 0) return MPV_ERROR_UNSUPPORTED;
    Session *s = stream->session;
    Thread t = enter(s);
    if (!t.env) return MPV_ERROR_GENERIC;
    JNIEnv *env = t.env;
    jlong result = (*env)->CallLongMethod(env, s->source, s->open, (jlong)offset);
    bool failed = exception(env) || result < 0;
    if (!failed) stream->position = offset;
    leave(s, t);
    return failed ? MPV_ERROR_GENERIC : offset;
}

static int64_t size_stream(void *cookie) {
    Stream *stream = cookie;
    return stream->size >= 0 ? stream->size : MPV_ERROR_UNSUPPORTED;
}

static void close_stream(void *cookie) {
    Stream *stream = cookie;
    Session *s = stream->session;
    Thread t = enter(s);
    if (t.env) {
        JNIEnv *env = t.env;
        (*env)->DeleteGlobalRef(env, stream->buffer);
        (*env)->CallVoidMethod(env, s->source, s->close);
        exception(env);
    }
    leave(s, t);
    free(stream);
}

static void cancel_stream(void *cookie) {
    Session *s = ((Stream *)cookie)->session;
    Thread t = enter(s);
    if (t.env) {
        (*t.env)->CallVoidMethod(t.env, s->source, s->cancel);
        exception(t.env);
    }
    leave(s, t);
}

static int open_stream(void *user, char *uri, mpv_stream_cb_info *info) {
    Session *s = user;
    if (strcmp(uri, "auralismedia://current")) return MPV_ERROR_LOADING_FAILED;
    Thread t = enter(s);
    if (!t.env) return MPV_ERROR_LOADING_FAILED;
    JNIEnv *env = t.env;
    Stream *stream = calloc(1, sizeof(*stream));
    if (stream) {
        jbyteArray array = (*env)->NewByteArray(env, BUFFER_BYTES);
        if (array) {
            stream->buffer = (*env)->NewGlobalRef(env, array);
            (*env)->DeleteLocalRef(env, array);
        }
        exception(env);
        if (stream->buffer) {
            stream->size = (*env)->CallLongMethod(env, s->source, s->open, (jlong)0);
            if (exception(env) || stream->size < -1) {
                (*env)->DeleteGlobalRef(env, stream->buffer);
                stream->buffer = NULL;
            }
        }
    }
    leave(s, t);
    if (!stream || !stream->buffer) {
        free(stream);
        return MPV_ERROR_LOADING_FAILED;
    }
    stream->session = s;
    info->cookie = stream;
    info->read_fn = read_stream;
    info->seek_fn = seek_stream;
    info->size_fn = size_stream;
    info->close_fn = close_stream;
    info->cancel_fn = cancel_stream;
    return 0;
}

static void destroy(JNIEnv *env, Session *s) {
    if (s->player) mpv_terminate_destroy(s->player);
    (*env)->DeleteGlobalRef(env, s->source);
    (*env)->DeleteGlobalRef(env, s->surface);
    free(s);
}

static const char *properties[] = {
    "time-pos", "duration", "paused-for-cache", "width", "height", "demuxer-cache-time", "container-fps",
};
static const mpv_format formats[] = {
    MPV_FORMAT_DOUBLE, MPV_FORMAT_DOUBLE, MPV_FORMAT_FLAG,
    MPV_FORMAT_INT64, MPV_FORMAT_INT64, MPV_FORMAT_DOUBLE, MPV_FORMAT_DOUBLE,
};

#define JNI(name) Java_com_auralis_siam_nativeapp_MpvNative_##name

JNIEXPORT jlong JNICALL JNI(create)(JNIEnv *env, jobject self, jobject source, jint audio_session, jboolean gpu_next) {
    (void)self;
    Session *s = calloc(1, sizeof(*s));
    if (!s) return 0;
    if ((*env)->GetJavaVM(env, &s->vm) != JNI_OK) goto fail;
    av_jni_set_java_vm(s->vm, NULL);
    s->source = (*env)->NewGlobalRef(env, source);
    jclass type = (*env)->GetObjectClass(env, source);
    s->open = (*env)->GetMethodID(env, type, "open", "(J)J");
    s->read = (*env)->GetMethodID(env, type, "read", "([BI)I");
    s->close = (*env)->GetMethodID(env, type, "close", "()V");
    s->cancel = (*env)->GetMethodID(env, type, "cancel", "()V");
    (*env)->DeleteLocalRef(env, type);
    if (exception(env) || !s->source || !s->open || !s->read || !s->close || !s->cancel) goto fail;
    s->player = mpv_create();
    if (!s->player) goto fail;
    const char *options[][2] = {
        {"config", "no"}, {"load-scripts", "no"}, {"ytdl", "no"}, {"access-references", "no"},
        {"terminal", "no"}, {"osc", "no"}, {"input-default-bindings", "no"},
        {"force-window", "no"}, {"pause", "yes"}, {"vid", "no"},
        {"vo", gpu_next ? "gpu-next,gpu" : "gpu"}, {"gpu-context", "android"}, {"hwdec", "mediacodec-copy"},
        {"demuxer-max-bytes", "24MiB"}, {"demuxer-max-back-bytes", "8MiB"},
    };
    for (size_t i = 0; i < sizeof(options)/sizeof(*options); ++i) {
        if (mpv_set_option_string(s->player, options[i][0], options[i][1]) < 0) goto fail;
    }
    if (audio_session > 0) {
        char session_id[16];
        snprintf(session_id, sizeof(session_id), "%d", (int)audio_session);
        if (mpv_set_option_string(s->player, "audiotrack-session-id", session_id) >= 0)
            mpv_set_option_string(s->player, "ao", "audiotrack,opensles");
    }
    if (mpv_initialize(s->player) < 0 ||
        mpv_stream_cb_add_ro(s->player, "auralismedia", s, open_stream) < 0) goto fail;
    for (size_t i = 0; i < SNAPSHOT_SIZE - 1; ++i)
        mpv_observe_property(s->player, i + 1, properties[i], formats[i]);
    s->snapshot[0] = BUFFERING;
    return (jlong)(intptr_t)s;
fail:
    destroy(env, s);
    return 0;
}

JNIEXPORT jint JNICALL JNI(load)(JNIEnv *env, jobject self, jlong handle, jlong position) {
    (void)env;
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    char options[48];
    snprintf(options, sizeof(options), "start=%" PRId64 ".%03" PRId64,
             (int64_t)position / 1000, (int64_t)position % 1000);
    const char *args[] = {"loadfile", "auralismedia://current", "replace", "-1", options, NULL};
    return mpv_command_async(s->player, 1, args);
}

JNIEXPORT void JNICALL JNI(surface)(JNIEnv *env, jobject self, jlong handle, jobject surface) {
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    jobject ref = surface ? (*env)->NewGlobalRef(env, surface) : NULL;
    if (surface && !ref) return;
    if (s->surface) mpv_set_property_string(s->player, "vid", "no");
    int64_t wid = (intptr_t)ref;
    int result = mpv_set_option(s->player, "wid", MPV_FORMAT_INT64, &wid);
    if (ref && result < 0) {
        (*env)->DeleteGlobalRef(env, ref);
        return;
    }
    if (result >= 0 || !s->surface) {
        (*env)->DeleteGlobalRef(env, s->surface);
        s->surface = ref;
    }
    if (ref) mpv_set_property_string(s->player, "vid", "auto");
}

JNIEXPORT jboolean JNICALL JNI(audioTrackOutput)(JNIEnv *env, jobject self, jlong handle) {
    (void)env;
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    if (!s) return JNI_FALSE;
    char *output = mpv_get_property_string(s->player, "current-ao");
    int matches = output && strcmp(output, "audiotrack") == 0;
    mpv_free(output);
    return matches ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jint JNICALL JNI(audioProfile)(JNIEnv *env, jobject self, jlong handle,
        jstring filters, jstring replaygain) {
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    if (!s || !filters || !replaygain) return -1;
    const char *chain = (*env)->GetStringUTFChars(env, filters, NULL);
    if (!chain) return -1;
    const char *mode = (*env)->GetStringUTFChars(env, replaygain, NULL);
    if (!mode) {
        (*env)->ReleaseStringUTFChars(env, filters, chain);
        return -1;
    }
    int result = mpv_set_property_string(s->player, "replaygain", mode);
    if (result >= 0) result = mpv_set_property_string(s->player, "af", chain);
    (*env)->ReleaseStringUTFChars(env, filters, chain);
    (*env)->ReleaseStringUTFChars(env, replaygain, mode);
    return result;
}

JNIEXPORT void JNICALL JNI(control)(JNIEnv *env, jobject self, jlong handle, jint op, jdouble value) {
    (void)env;
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    if (op == 0) {
        int pause = value != 0;
        mpv_set_property_async(s->player, 0, "pause", MPV_FORMAT_FLAG, &pause);
    } else if (op == 1) {
        double seconds = value / 1000.0;
        mpv_set_property_async(s->player, 0, "time-pos", MPV_FORMAT_DOUBLE, &seconds);
    } else if (op == 2) {
        double volume = value * 100.0;
        mpv_set_property_async(s->player, 0, "volume", MPV_FORMAT_DOUBLE, &volume);
    } else if (op == 3) {
        double speed = value;
        mpv_set_property_async(s->player, 0, "speed", MPV_FORMAT_DOUBLE, &speed);
    } else if (op == 4) {
        int correct = value != 0;
        mpv_set_property_async(s->player, 0, "audio-pitch-correction", MPV_FORMAT_FLAG, &correct);
    } else if (op == 5 && value >= -100 && value <= 100) {
        mpv_set_property_async(s->player, 0, "brightness", MPV_FORMAT_DOUBLE, &value);
    } else if (op >= 6 && op <= 8 && value >= -1 && value <= (op == 6 ? 2 : 1)) {
        const char *properties[] = {"video-zoom", "video-pan-x", "video-pan-y"};
        mpv_set_property_async(s->player, 0, properties[op - 6], MPV_FORMAT_DOUBLE, &value);
    } else if (op == 9 && value >= 0 && value <= 2) {
        int keep_aspect = value != 2;
        double panscan = value == 1 ? 1.0 : 0.0;
        mpv_set_property_async(s->player, 0, "keepaspect", MPV_FORMAT_FLAG, &keep_aspect);
        mpv_set_property_async(s->player, 0, "panscan", MPV_FORMAT_DOUBLE, &panscan);
    }
}

JNIEXPORT void JNICALL JNI(subtitleStyle)(JNIEnv *env, jobject self, jlong handle, jstring name, jstring text) {
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    if (!s || !name || !text) return;
    const char *option = (*env)->GetStringUTFChars(env, name, NULL);
    if (!option) return;
    const char *value = (*env)->GetStringUTFChars(env, text, NULL);
    if (value) {
        mpv_set_property_string(s->player, option, value);
        (*env)->ReleaseStringUTFChars(env, text, value);
    }
    (*env)->ReleaseStringUTFChars(env, name, option);
}

JNIEXPORT jint JNICALL JNI(videoCommand)(JNIEnv *env, jobject self, jlong handle, jobjectArray arguments) {
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    if (!s || !arguments) return MPV_ERROR_INVALID_PARAMETER;
    jsize count = (*env)->GetArrayLength(env, arguments);
    if (count <= 0 || count > 8) return MPV_ERROR_INVALID_PARAMETER;
    jstring strings[8] = {0};
    const char *args[9] = {0};
    int result = MPV_ERROR_INVALID_PARAMETER;
    jsize index = 0;
    while (index < count) {
        strings[index] = (*env)->GetObjectArrayElement(env, arguments, index);
        if (!strings[index]) goto cleanup;
        args[index] = (*env)->GetStringUTFChars(env, strings[index], NULL);
        if (!args[index]) goto cleanup;
        index++;
    }
    if (strcmp(args[0], "auralis-ambient") == 0) {
        const char *remove[] = {"vf", "remove", "@auralis-ambient", NULL};
        mpv_command(s->player, remove);
        char *gamma = mpv_get_property_string(s->player, "video-params/gamma");
        int hdr = gamma && (strcmp(gamma, "pq") == 0 || strcmp(gamma, "hlg") == 0);
        if (gamma) mpv_free(gamma);
        result = 0;
        if (!hdr && count == 2) {
            const char *filter[] = {"vf", "add", args[1], NULL};
            result = mpv_command(s->player, filter);
        }
    } else {
        result = mpv_command(s->player, args);
    }
cleanup:
    for (jsize slot = 0; slot < count; slot++) {
        if (args[slot]) (*env)->ReleaseStringUTFChars(env, strings[slot], args[slot]);
        if (strings[slot]) (*env)->DeleteLocalRef(env, strings[slot]);
    }
    return result;
}

JNIEXPORT jint JNICALL JNI(saveFrame)(JNIEnv *env, jobject self, jlong handle, jstring filename,
                                          jboolean subtitles) {
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    if (!s || !filename) return MPV_ERROR_INVALID_PARAMETER;
    const char *path = (*env)->GetStringUTFChars(env, filename, NULL);
    if (!path) return MPV_ERROR_NOMEM;
    const char *args[] = {"screenshot-to-file", path, subtitles ? "subtitles" : "video", NULL};
    int result = mpv_command(s->player, args);
    (*env)->ReleaseStringUTFChars(env, filename, path);
    return result;
}

JNIEXPORT jint JNICALL JNI(addSubtitle)(JNIEnv *env, jobject self, jlong handle, jstring filename) {
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    if (!s || !filename) return MPV_ERROR_INVALID_PARAMETER;
    const char *path = (*env)->GetStringUTFChars(env, filename, NULL);
    if (!path) return MPV_ERROR_NOMEM;
    const char *args[] = {"sub-add", path, "select", NULL};
    int status = mpv_command(s->player, args);
    (*env)->ReleaseStringUTFChars(env, filename, path);
    return status;
}

JNIEXPORT jlongArray JNICALL JNI(videoTracks)(JNIEnv *env, jobject self, jlong handle) {
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    int64_t count = 0;
    if (!s || mpv_get_property(s->player, "track-list/count", MPV_FORMAT_INT64, &count) < 0)
        return (*env)->NewLongArray(env, 0);
    jlong values[128 * 3];
    jsize length = 0;
    for (int i = 0; i < count && i < 128; ++i) {
        char key[48];
        snprintf(key, sizeof(key), "track-list/%d/type", i);
        char *type = mpv_get_property_string(s->player, key);
        int kind = type && strcmp(type, "sub") == 0 ? 1
                 : type && strcmp(type, "audio") == 0 ? 2 : 0;
        mpv_free(type);
        if (kind == 0) continue;
        snprintf(key, sizeof(key), "track-list/%d/id", i);
        int64_t id = 0;
        if (mpv_get_property(s->player, key, MPV_FORMAT_INT64, &id) < 0 || id <= 0) continue;
        snprintf(key, sizeof(key), "track-list/%d/selected", i);
        int selected = 0;
        mpv_get_property(s->player, key, MPV_FORMAT_FLAG, &selected);
        values[length++] = id;
        values[length++] = kind;
        values[length++] = selected;
    }
    jlongArray output = (*env)->NewLongArray(env, length);
    if (output && length > 0) (*env)->SetLongArrayRegion(env, output, 0, length, values);
    return output;
}

JNIEXPORT void JNICALL JNI(selectVideoTrack)(JNIEnv *env, jobject self, jlong handle, jint kind, jlong id) {
    (void)env;
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    if (!s || id < 0) return;
    const char *property = kind == 1 ? "sid" : kind == 2 ? "aid" : kind == 3 ? "secondary-sid" : NULL;
    if (!property || (kind == 2 && id == 0)) return;
    char value[32];
    if (id == 0) strcpy(value, "no");
    else snprintf(value, sizeof(value), "%" PRId64, (int64_t)id);
    mpv_set_property_string(s->player, property, value);
}

JNIEXPORT void JNICALL JNI(poll)(JNIEnv *env, jobject self, jlong handle, jlongArray output) {
    (void)self;
    Session *s = (Session *)(intptr_t)handle;
    for (int count = 0; count < 64; ++count) {
        const mpv_event *event = mpv_wait_event(s->player, 0);
        if (event->event_id == MPV_EVENT_NONE) break;
        if (event->event_id == MPV_EVENT_FILE_LOADED || event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
            s->snapshot[0] = READY;
        } else if (event->event_id == MPV_EVENT_END_FILE) {
            const mpv_event_end_file *end = event->data;
            if (end->reason == MPV_END_FILE_REASON_EOF) s->snapshot[0] = ENDED;
            else s->snapshot[0] = FAILED;
        } else if (event->event_id == MPV_EVENT_COMMAND_REPLY && event->reply_userdata == 1 && event->error < 0) {
            s->snapshot[0] = FAILED;
        } else if (event->event_id == MPV_EVENT_PROPERTY_CHANGE) {
            uint64_t id = event->reply_userdata;
            const mpv_event_property *prop = event->data;
            if (id == 0 || id >= SNAPSHOT_SIZE || !prop->data || prop->format != formats[id-1]) continue;
            if (prop->format == MPV_FORMAT_DOUBLE) {
                double seconds = *(double *)prop->data;
                if (seconds >= 0 && seconds < 1e10) s->snapshot[id] = (jlong)(seconds * 1000);
            } else if (prop->format == MPV_FORMAT_INT64) {
                s->snapshot[id] = *(int64_t *)prop->data;
            } else {
                s->snapshot[id] = *(int *)prop->data;
            }
        }
    }
    jsize slots = (*env)->GetArrayLength(env, output);
    (*env)->SetLongArrayRegion(env, output, 0, slots < SNAPSHOT_SIZE ? slots : SNAPSHOT_SIZE, s->snapshot);
}

JNIEXPORT void JNICALL JNI(release)(JNIEnv *env, jobject self, jlong handle) {
    (void)self;
    destroy(env, (Session *)(intptr_t)handle);
}
