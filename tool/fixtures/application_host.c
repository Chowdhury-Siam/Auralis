/* Linux integration host for the public SDK. No Dart, Flutter, TDLib or MPV. */
#define _POSIX_C_SOURCE 200809L
#include "auralis_core.h"

#include <assert.h>
#include <inttypes.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <errno.h>
#include <sys/wait.h>
#include <unistd.h>

void *td_json_client_create(void);
void td_json_client_send(void *, const char *);
const char *td_json_client_receive(void *, double);
void td_json_client_destroy(void *);

static void owned_transport(const char *fixture) {
    assert(auralis_td_open_library(NULL) == NULL);
    assert(auralis_td_open_library("fixture-relative.so") == NULL);
    assert(auralis_td_open_library("/nonexistent/auralis-tdjson.so") == NULL);

    for (unsigned round = 0; round < 3; ++round) {
        auralis_td *first = auralis_td_open_library(fixture);
        auralis_td *second = auralis_td_open_library(fixture);
        assert(first && second);
        auralis_td_send(first, "{\"@type\":\"close\"}");
        const char *closed = "[{\"@type\":\"updateAuthorizationState\","
                             "\"authorization_state\":{\"@type\":\"authorizationStateClosed\"}}]";
        size_t length = 0;
        const char *reply = auralis_td_poll(first, &length);
        assert(reply && length == strlen(closed) && !memcmp(reply, closed, length));
        auralis_td_destroy(first);
        const char request[] = "{\"@type\":\"getAuthorizationState\",\"@extra\":\"1\"}";
        assert(auralis_td_request(second, (const uint8_t *)request, strlen(request), 1000) == 1);
        const uint8_t *frame = auralis_td_poll_media(second, &length);
        const char expected[] = "{\"@type\":\"ok\",\"@extra\":\"1\"}";
        assert(frame && length == 8 + strlen(expected));
        assert(memcmp(frame + 8, expected, strlen(expected)) == 0);
        auralis_td_destroy(second);
    }
}

static void managed_transport(void) {
    auralis_td *client = auralis_td_create(td_json_client_create,
        td_json_client_send, td_json_client_receive, td_json_client_destroy);
    assert(client != NULL);
    const char read[] = "{\"@type\":\"readFilePart\",\"count\":32,\"@extra\":\"auralis-media:1\"}";
    assert(auralis_td_request(client, (const uint8_t *)read, strlen(read), 1000) == 1);
    size_t n = 0;
    const uint8_t *frame = auralis_td_poll_media(client, &n);
    assert(frame && n == 8 + strlen("auralis-media:1") + 32);
    assert(frame[4] == 32 && frame[5] == 0);
    assert(!memcmp(frame + 8, "auralis-media:1", strlen("auralis-media:1")));
    for (size_t i = n - 32; i < n; ++i) assert(frame[i] == 'x');
    assert(auralis_td_request(client, (const uint8_t *)read, strlen(read), 1000) == 0);
    const char cancel[] = "{\"@type\":\"getFile\",\"@extra\":\"2\"}";
    assert(auralis_td_request(client, (const uint8_t *)cancel, strlen(cancel), 1000) == 1);
    assert(auralis_td_cancel_request(client, "2") == 1);
    assert(auralis_td_poll_media(client, &n) == NULL && n == 0);
    const char expires[] = "{\"@type\":\"getFile\",\"@extra\":\"3\"}";
    assert(auralis_td_request(client, (const uint8_t *)expires, strlen(expires), 1) == 1);
    struct timespec wait = {.tv_nsec = 10 * 1000 * 1000};
    while (nanosleep(&wait, &wait) != 0) assert(errno == EINTR);
    const char timeout[] = "{\"@type\":\"auralisRequestTimeout\",\"@extra\":\"3\"}";
    frame = auralis_td_poll_media(client, &n);
    assert(frame && n == 8 + strlen(timeout));
    assert(frame[4] == 255 && frame[7] == 255);
    assert(!memcmp(frame + 8, timeout, strlen(timeout)));
    assert(auralis_td_poll_media(client, &n) == NULL && n == 0);
    auralis_td_send(client, "{\"@type\":\"close\"}");
    assert(auralis_td_poll_media(client, &n) != NULL && n > 8);
    auralis_td_destroy(client);
}

typedef struct {
    char reply[512];
    char update[256];
    unsigned step;
} FakeAuthorization;

static void *authorization_create(void) {
    FakeAuthorization *client = calloc(1, sizeof(*client));
    assert(client);
    strcpy(client->update,
        "{\"@type\":\"updateAuthorizationState\","
        "\"authorization_state\":{\"@type\":\"authorizationStateWaitTdlibParameters\"}}");
    return client;
}

static void authorization_send(void *context, const char *request) {
    static const char *const methods[] = {
        "setTdlibParameters", "setAuthenticationPhoneNumber", "checkAuthenticationCode",
        "checkAuthenticationPassword", "logOut"
    };
    static const char *const states[] = {
        "authorizationStateWaitPhoneNumber", "authorizationStateWaitCode",
        "authorizationStateWaitPassword", "authorizationStateReady", "authorizationStateClosed"
    };
    FakeAuthorization *client = context;
    const unsigned step = client->step++;
    assert(step < sizeof(methods) / sizeof(methods[0]));
    char expected[100];
    snprintf(expected, sizeof(expected), "\"@type\":\"%s\"", methods[step]);
    assert(strstr(request, expected));
    if (step == 0) assert(strstr(request, "C:\\\\App\\\\db"));
    if (step == 1) assert(strstr(request, "+880123456"));
    if (step == 2) assert(strstr(request, "\"code\":\"12345\""));
    if (step == 3) assert(strstr(request, "\"password\":\" test password \""));
    snprintf(client->reply, sizeof(client->reply),
        "{\"@type\":\"ok\",\"@extra\":\"%u\"}", step + 1);
    snprintf(client->update, sizeof(client->update),
        "{\"@type\":\"updateAuthorizationState\",\"authorization_state\":{\"@type\":\"%s\"}}",
        states[step]);
}

static const char *authorization_receive(void *context, double timeout) {
    FakeAuthorization *client = context;
    (void)timeout;
    // Keep the contents valid until the next receive, with replies and
    // authorization updates delivered in the same ordered TDLib batch.
    static _Thread_local char frame[512];
    char *next = client->reply[0] ? client->reply : client->update;
    if (!next[0]) return NULL;
    strcpy(frame, next);
    next[0] = '\0';
    return frame;
}

static void managed_authorization(void) {
    auralis_td *client = auralis_td_create(authorization_create,
        authorization_send, authorization_receive, free);
    auralis_td *other = auralis_td_create(authorization_create,
        authorization_send, authorization_receive, free);
    assert(client && other);
    size_t n = 0;
    assert(auralis_td_auth_state(client) == AURALIS_TD_AUTH_UNKNOWN);
    assert(auralis_td_poll_media(client, &n) && n > 8);
    assert(auralis_td_auth_state(client) == AURALIS_TD_AUTH_PARAMETERS);
    const char *const actions[] = {
        "{\"op\":\"configure\",\"@extra\":\"1\",\"configuration\":{"
        "\"database_directory\":\"C:\\\\App\\\\db\",\"files_directory\":\"cache\","
        "\"database_encryption_key\":\"test\",\"api_id\":1,"
        "\"api_hash\":\"0123456789abcdef0123456789abcdef\",\"device_model\":\"test\","
        "\"system_version\":\"test\",\"application_version\":\"test\"}}",
        "{\"op\":\"submit\",\"@extra\":\"2\",\"value\":\"00-880-123456\"}",
        "{\"op\":\"submit\",\"@extra\":\"3\",\"value\":\" 12345 \"}",
        "{\"op\":\"submit\",\"@extra\":\"4\",\"value\":\" test password \"}",
        "{\"op\":\"sign_out\",\"@extra\":\"5\"}"
    };
    const int outputs[] = {AURALIS_TD_AUTH_PHONE, AURALIS_TD_AUTH_CODE,
        AURALIS_TD_AUTH_PASSWORD, AURALIS_TD_AUTH_READY, AURALIS_TD_AUTH_CLOSED};
    const char invalid[] = "{\"op\":\"request_qr\",\"@extra\":\"1\"}";
    assert(auralis_td_auth_command(client, (const uint8_t *)invalid, strlen(invalid), 1000) == -2);
    for (size_t i = 0; i < sizeof(outputs) / sizeof(outputs[0]); ++i) {
        assert(auralis_td_auth_command(client, (const uint8_t *)actions[i], strlen(actions[i]), 1000) == 1);
        assert(auralis_td_poll_media(client, &n) && n > 8);
        assert(auralis_td_auth_state(client) == outputs[i]);
    }
    assert(auralis_td_auth_state(other) == AURALIS_TD_AUTH_UNKNOWN);
    assert(auralis_td_poll_media(other, &n) && n > 8);
    assert(auralis_td_auth_state(other) == AURALIS_TD_AUTH_PARAMETERS);
    auralis_td_destroy(other);
    auralis_td_destroy(client);
}

typedef struct {
    char reply[4096];
    unsigned pages;
    bool available;
} FakeMusicScan;

static void *music_scan_create(void) {
    return calloc(1, sizeof(FakeMusicScan));
}

static void music_scan_send(void *context, const char *request) {
    FakeMusicScan *client = context;
    const char *key = strstr(request, "\"@extra\":\"");
    assert(key);
    key += strlen("\"@extra\":\"");
    const int key_length = (int)strcspn(key, "\"");
    if (strstr(request, "\"@type\":\"getFile\"")) {
        snprintf(client->reply, sizeof(client->reply),
            "{\"@type\":\"ok\",\"@extra\":\"%.*s\"}", key_length, key);
    } else {
        assert(strstr(request, "\"@type\":\"searchChatMessages\""));
        assert(strstr(request, "\"chat_id\":-47"));
        unsigned page = client->pages++;
        static const char *const messages[] = {
            "[{\"chat_id\":-47,\"id\":33,\"date\":4,\"content\":{\"@type\":\"messageAudio\","
            "\"audio\":{\"title\":\"River\",\"performer\":\"Artist\",\"duration\":9,"
            "\"audio\":{\"id\":9,\"size\":123}}}}]",
            "[]",
            "[{\"chat_id\":-47,\"id\":20,\"content\":{\"@type\":\"messageDocument\","
            "\"document\":{\"file_name\":\"Two.FLAC\",\"document\":{\"id\":19,\"size\":55}}}},"
            "{\"chat_id\":-47,\"id\":22,\"content\":{\"@type\":\"messageDocument\","
            "\"document\":{\"file_name\":\"Skip.pdf\",\"document\":{\"id\":12}}}}]"
        };
        if (page == 1) assert(strstr(request, "\"from_message_id\":33"));
        if (page == 0 || page == 2) assert(strstr(request, "\"from_message_id\":0"));
        assert(strstr(request, page == 2 ? "searchMessagesFilterDocument" : "searchMessagesFilterAudio"));
        // The final scan tests a repeated cursor error after an ordinary page.
        const unsigned next = page == 0 || page >= 3 ? 33 : 0;
        snprintf(client->reply, sizeof(client->reply),
            "{\"@type\":\"foundChatMessages\",\"@extra\":\"%.*s\","
            "\"next_from_message_id\":%u,\"messages\":%s}", key_length, key, next,
            messages[page < 3 ? page : 1]);
    }
    client->available = true;
}

static const char *music_scan_receive(void *context, double timeout) {
    FakeMusicScan *client = context;
    (void)timeout;
    if (!client->available) return NULL;
    client->available = false;
    return client->reply;
}

static int submit_music(auralis_td *client, const char *command) {
    return auralis_td_music_scan(client, (const uint8_t *)command, strlen(command), 1000);
}

static void expect_frame(auralis_td *client, const char *needle, const char *excluded) {
    size_t length;
    const uint8_t *frame = auralis_td_poll_media(client, &length);
    char text[4096];
    assert(frame && length > 8 && length - 8 < sizeof(text));
    assert(frame[4] == 255 && frame[7] == 255);
    memcpy(text, frame + 8, length - 8);
    text[length - 8] = '\0';
    assert(strstr(text, needle));
    if (excluded) assert(!strstr(text, excluded));
}

static void managed_music_scan(void) {
    auralis_td *client = auralis_td_create(music_scan_create,
        music_scan_send, music_scan_receive, free);
    assert(client);
    assert(submit_music(client, "{\"op\":\"start\",\"@extra\":\"1\",\"chat_id\":-47,\"title\":\"Shows\"}") == 1);
    assert(submit_music(client, "{\"op\":\"next\",\"@extra\":\"2\",\"scan\":\"1\"}") == -2);
    expect_frame(client, "\"title\":\"River\"", "foundChatMessages");
    size_t length;
    assert(auralis_td_poll_media(client, &length) == NULL && length == 0);
    const char file[] = "{\"@type\":\"getFile\",\"@extra\":\"2\"}";
    assert(auralis_td_request(client, (const uint8_t *)file, strlen(file), 1000) == 1);
    expect_frame(client, "\"@extra\":\"2\"", NULL);
    assert(submit_music(client, "{\"op\":\"next\",\"@extra\":\"3\",\"scan\":\"1\"}") == 1);
    expect_frame(client, "\"done\":false", NULL);
    assert(submit_music(client, "{\"op\":\"next\",\"@extra\":\"4\",\"scan\":\"1\"}") == 1);
    expect_frame(client, "\"title\":\"Two\"", "Skip.pdf");
    assert(submit_music(client, "{\"op\":\"next\",\"@extra\":\"5\",\"scan\":\"1\"}") == -2);
    assert(submit_music(client, "{\"op\":\"start\",\"@extra\":\"5\",\"chat_id\":-47,\"title\":\"Shows\"}") == 1);
    expect_frame(client, "\"done\":false", NULL);
    assert(submit_music(client, "{\"op\":\"next\",\"@extra\":\"6\",\"scan\":\"5\"}") == 1);
    expect_frame(client, "pagination did not advance", NULL);
    assert(submit_music(client, "{\"op\":\"start\",\"@extra\":\"7\",\"chat_id\":-47,\"title\":\"Shows\"}") == 1);
    assert(submit_music(client, "{\"op\":\"cancel\",\"scan\":\"7\"}") == 1);
    assert(auralis_td_poll_media(client, &length) == NULL && length == 0);
    auralis_td_destroy(client);
}

static FakeMusicScan *music_resume_fixture;

static void *music_resume_create(void) {
    FakeMusicScan *client = music_scan_create();
    assert(client);
    client->pages = 1;
    music_resume_fixture = client;
    return client;
}

static void inject_music_update(auralis_td *client, const char *event, const char *expected) {
    assert(strlen(event) < sizeof(music_resume_fixture->reply));
    strcpy(music_resume_fixture->reply, event);
    music_resume_fixture->available = true;
    size_t length;
    const uint8_t *frame = auralis_td_poll_media(client, &length);
    assert(frame && length > 8);
    const size_t first_length = (size_t)frame[0] | ((size_t)frame[1] << 8) |
        ((size_t)frame[2] << 16) | ((size_t)frame[3] << 24);
    assert(first_length == strlen(event));
    assert(!memcmp(frame + 8, event, first_length));
    const size_t offset = first_length + 8;
    if (!expected) {
        assert(length == offset);
        return;
    }
    char text[4096];
    assert(length > offset + 8 && length - offset - 8 < sizeof(text));
    memcpy(text, frame + offset + 8, length - offset - 8);
    text[length - offset - 8] = '\0';
    assert(strstr(text, "auralisMusicChanges") && strstr(text, expected));
}

static void durable_music_scan(const char *base) {
    char path[2048], request[4096];
    const int written = snprintf(path, sizeof(path), "%s.music", base);
    assert(written > 0 && (size_t)written < sizeof(path));
    snprintf(request, sizeof(request),
        "{\"op\":\"start\",\"@extra\":\"1\",\"chat_id\":-47,\"title\":\"Shows\",\"repository\":\"%s\"}", path);
    const pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        auralis_td *first = auralis_td_create(music_scan_create,
            music_scan_send, music_scan_receive, free);
        assert(submit_music(first, request) == 1);
        expect_frame(first, "\"title\":\"River\"", NULL);
        _exit(0);
    }
    int status;
    assert(waitpid(child, &status, 0) == child);
    assert(WIFEXITED(status) && WEXITSTATUS(status) == 0);
    size_t length;
    assert(auralis_music_repository_page(path, -47, 0, 0, 32, &length) == NULL && length == 0);
    auralis_td *second = auralis_td_create(music_resume_create,
        music_scan_send, music_scan_receive, free);
    assert(submit_music(second, request) == 1);
    expect_frame(second, "\"title\":\"River\"", NULL);
    assert(submit_music(second, "{\"op\":\"next\",\"@extra\":\"2\",\"scan\":\"1\"}") == 1);
    expect_frame(second, "\"done\":false", NULL);
    assert(auralis_td_attach_music_repository(second, path) == 1);
    inject_music_update(second,
        "{\"@type\":\"updateDeleteMessages\",\"chat_id\":-47,\"message_ids\":[70],"
        "\"is_permanent\":true,\"from_cache\":false}", "\"removed\":[\"-47:70\"]");
    assert(submit_music(second, "{\"op\":\"next\",\"@extra\":\"3\",\"scan\":\"1\"}") == 1);
    expect_frame(second, "\"title\":\"Two\"", "Skip.pdf");
    assert(submit_music(second, "{\"op\":\"next\",\"@extra\":\"4\",\"scan\":\"1\"}") == 1);
    expect_frame(second, "\"removed\":[\"-47:70\"]", NULL);
    uint8_t *bytes = auralis_music_repository_page(path, -47, 0, 1, 1, &length);
    char text[1024];
    assert(bytes && length < sizeof(text));
    memcpy(text, bytes, length);
    text[length] = '\0';
    auralis_bytes_destroy(bytes, length);
    assert(strstr(text, "\"title\":\"Two\"") && strstr(text, "\"count\":2"));
    assert(!strstr(text, "\"title\":\"River\""));
    assert(auralis_music_repository_page(path, -48, 0, 0, 1, &length) == NULL && length == 0);
    assert(auralis_td_attach_music_repository(second, path) == 1);
    auralis_music_reader *reader = auralis_music_reader_open(path, -47);
    assert(reader);
    int64_t pinned = 0;
    assert(sscanf(text, "{\"revision\":%" SCNd64, &pinned) == 1 && pinned > 0);
    inject_music_update(second,
        "{\"@type\":\"updateNewMessage\",\"message\":{\"chat_id\":-47,\"id\":51,\"date\":9,"
        "\"content\":{\"@type\":\"messageAudio\",\"audio\":{\"title\":\"New\","
        "\"audio\":{\"id\":50}}}}}", "\"title\":\"New\"");
    assert(auralis_music_repository_page(path, -47, pinned, 0, 1, &length) == NULL && length == 0);
    inject_music_update(second,
        "{\"@type\":\"updateMessageContent\",\"chat_id\":-47,\"message_id\":33,"
        "\"new_content\":{\"@type\":\"messageAudio\",\"audio\":{\"title\":\"Edited\","
        "\"audio\":{\"id\":9}}}}", "\"title\":\"Edited\"");
    inject_music_update(second,
        "{\"@type\":\"updateDeleteMessages\",\"chat_id\":-47,\"message_ids\":[20],"
        "\"is_permanent\":false,\"from_cache\":true}", NULL);
    inject_music_update(second,
        "{\"@type\":\"updateDeleteMessages\",\"chat_id\":-47,\"message_ids\":[20],"
        "\"is_permanent\":true,\"from_cache\":false}", "\"removed\":[\"-47:20\"]");
    bytes = auralis_music_repository_page(path, -47, 0, 0, 2, &length);
    assert(bytes && length < sizeof(text));
    memcpy(text, bytes, length);
    text[length] = '\0';
    auralis_bytes_destroy(bytes, length);
    assert(strstr(text, "\"title\":\"Edited\"") && strstr(text, "\"date\":4"));
    assert(strstr(text, "\"title\":\"New\"") && strstr(text, "\"count\":2"));
    assert(!strstr(text, "\"title\":\"Two\""));
    bytes = auralis_music_reader_next(reader, 128, &length);
    assert(bytes && length < sizeof(text));
    memcpy(text, bytes, length);
    text[length] = '\0';
    auralis_bytes_destroy(bytes, length);
    assert(strstr(text, "\"title\":\"River\""));
    assert(strstr(text, "\"title\":\"Two\""));
    assert(!strstr(text, "\"title\":\"Edited\""));
    assert(auralis_music_reader_next(reader, 128, &length) == NULL && length == 0);
    auralis_music_reader_close(reader);
    assert(auralis_td_cancel_request(second, NULL) == 1);
    inject_music_update(second,
        "{\"@type\":\"updateDeleteMessages\",\"chat_id\":-47,\"message_ids\":[51],"
        "\"is_permanent\":true,\"from_cache\":false}", NULL);
    auralis_td_destroy(second);

    assert(auralis_music_scan_protocol() >= 2);
    snprintf(request, sizeof(request),
        "{\"op\":\"start\",\"@extra\":\"1\",\"chat_id\":-47,\"title\":\"Shows\","
        "\"repository\":\"%s\",\"publish_only\":true,\"restart\":true}", path);
    auralis_td *publisher = auralis_td_create(music_scan_create,
        music_scan_send, music_scan_receive, free);
    assert(publisher && submit_music(publisher, request) == 1);
    expect_frame(publisher, "\"tracks\":[]", "\"title\":\"River\"");
    bytes = auralis_music_repository_page(path, -47, 0, 0, 2, &length);
    assert(bytes);
    auralis_bytes_destroy(bytes, length);
    assert(submit_music(publisher, "{\"op\":\"next\",\"@extra\":\"2\",\"scan\":\"1\"}") == 1);
    expect_frame(publisher, "\"tracks\":[]", NULL);
    assert(submit_music(publisher, "{\"op\":\"next\",\"@extra\":\"3\",\"scan\":\"1\"}") == 1);
    expect_frame(publisher, "\"done\":true,\"tracks\":[]", "\"title\":\"Two\"");
    bytes = auralis_music_repository_page(path, -47, 0, 0, 2, &length);
    assert(bytes && length < sizeof(text));
    memcpy(text, bytes, length);
    text[length] = '\0';
    auralis_bytes_destroy(bytes, length);
    assert(strstr(text, "\"title\":\"River\""));
    assert(!strstr(text, "\"title\":\"Edited\""));
    auralis_td_destroy(publisher);
    assert(unlink(path) == 0);
}

static uint64_t app;
static unsigned generation = 1;
static _Thread_local char response[262144];

static const char *take(uint8_t *bytes, size_t size) {
    assert(bytes != NULL && size > 0 && size < sizeof response);
    memcpy(response, bytes, size);
    response[size] = '\0';
    auralis_bytes_destroy(bytes, size);
    return response;
}

static uint64_t number(const char *json, const char *key) {
    char pattern[100];
    snprintf(pattern, sizeof pattern, "\"%s\":", key);
    const char *at = strstr(json, pattern);
    assert(at != NULL);
    return strtoull(at + strlen(pattern), NULL, 10);
}

static void expect(const char *value, const char *needle) {
    if (strstr(value, needle) == NULL) {
        fprintf(stderr, "Expected %s in %s\n", needle, value);
        abort();
    }
}

static const char *command(const char *json) {
    char request[16384];
    int written = snprintf(request, sizeof request,
        "{\"generation\":%u,\"command\":%s}", generation, json);
    assert(written > 0 && (size_t)written < sizeof request);
    size_t size;
    uint8_t *bytes = auralis_app_command(app, (const uint8_t *)request, (size_t)written, &size);
    return take(bytes, size);
}

static const char *query(const char *json) {
    size_t size;
    uint8_t *bytes = auralis_app_query(app, (const uint8_t *)json, strlen(json), &size);
    return take(bytes, size);
}

static const char *poll(uint64_t sub) {
    size_t size;
    uint8_t *bytes = auralis_app_poll(app, sub, 64, &size);
    return take(bytes, size);
}

static uint64_t open_app(const char *path) {
    char config[4096];
    int written = snprintf(config, sizeof config,
        "{\"storage\":\"%s\",\"account\":\"fixture-a\"}", path);
    assert(written > 0 && (size_t)written < sizeof config);
    size_t size;
    uint8_t *bytes = auralis_app_open((const uint8_t *)config, (size_t)written, &size);
    expect(take(bytes, size), "\"ok\":true");
    return number(response, "handle");
}

static void recover_queue(const char *path) {
    char journal_path[2048];
    const int length = snprintf(journal_path, sizeof(journal_path), "%s.crash", path);
    assert(length > 0 && (size_t)length < sizeof(journal_path));
    const pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        app = open_app(journal_path);
        expect(command("{\"op\":\"edit_queue\",\"edit\":{\"action\":\"replace\","
            "\"ids\":[\"a\",\"b\",\"a\"],\"selected\":2}}"), "\"ok\":true");
        expect(command("{\"op\":\"edit_queue\",\"edit\":{\"action\":\"move\",\"from\":0,\"to\":2}}"),
            "\"selected\":1");
        expect(command("{\"op\":\"edit_queue\",\"edit\":{\"action\":\"insert\","
            "\"id\":\"next\",\"next\":true}}"), "\"inserted\":2");
        _exit(0);
    }
    int status;
    assert(waitpid(child, &status, 0) == child);
    assert(WIFEXITED(status) && WEXITSTATUS(status) == 0);
    app = open_app(journal_path);
    expect(query("{\"op\":\"queue\",\"offset\":0,\"limit\":4}"),
        "\"ids\":[\"b\",\"a\",\"next\",\"a\"]");
    expect(query("{\"op\":\"state\"}"), "\"selected\":1");
    assert(auralis_app_close(app) == 1);
    assert(unlink(journal_path) == 0);
}

static void *insert_queue(void *argument) {
    (void)argument;
    for (int i = 0; i < 64; ++i) {
        expect(command("{\"op\":\"edit_queue\",\"edit\":{\"action\":\"insert\","
            "\"id\":\"-1:7\",\"next\":false}}"), "\"ok\":true");
    }
    return NULL;
}

static void seed(const char *legacy_path) {
    const char *payload = "{\"version\":1,\"title\":\"Music\",\"tracks\":[{"
        "\"id\":\"-1:7\",\"title\":\"Night Train\",\"artist\":\"Fixture\","
        "\"source\":\"Music\",\"mime\":\"audio/flac\",\"date\":100,"
        "\"size\":100000,\"duration\":12345}]}";
    assert(auralis_media_write(legacy_path, "music", 0,
        (const uint8_t *)payload, strlen(payload)) == 1);
}

static uint64_t bind_media(const char *legacy_path) {
    char config[4096];
    int written = snprintf(config, sizeof config, "{\"generation\":%u,\"path\":\"%s\","
        "\"scope\":\"music\",\"legacy_stamp\":0}", generation, legacy_path);
    assert(written > 0 && (size_t)written < sizeof config);
    return auralis_app_media_open(app, (const uint8_t *)config, (size_t)written);
}

static void production_workflow(const char *media_path) {
    char args[8192], current[128];
    const char *account = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
    const char *device = "device-fixture-0001";
    expect(command("{\"op\":\"adopt_preferences\",\"legacy\":{\"volume\":40.0}}"), "40.0");
    const char *mirror = strstr(query("{\"op\":\"preference_mirror\"}"), "\"mirror\":\"");
    assert(mirror != NULL);
    memcpy(current, mirror + strlen("\"mirror\":\""), 64);
    current[64] = '\0';
    expect(command("{\"op\":\"set_volume\",\"volume\":49}"), "49.0");
    snprintf(args, sizeof args,
        "{\"op\":\"adopt_preferences\",\"legacy\":{\"volume\":40.0},\"mirror\":\"%s\"}", current);
    expect(command(args), "49.0");
    expect(command("{\"op\":\"set_volume\",\"volume\":40}"), "40.0");

    expect(command("{\"op\":\"set_telegram_account\",\"account\":\"telegram-a\"}"), "telegram-a");
    generation++;
    expect(command("{\"op\":\"telegram_authorization\",\"state\":\"authorizationStateReady\"}"),
        "\"resume_saved_session\":true");
    snprintf(args, sizeof args,
        "{\"op\":\"register_media_source\",\"scope\":\"music\",\"path\":\"%s\",\"legacy_stamp\":0}",
        media_path);
    expect(command(args), "\"scope\":\"music\"");
    expect(query("{\"op\":\"media_sources\"}"), "\"scope\":\"music\"");
    snprintf(args, sizeof args, "{\"generation\":%u,\"scope\":\"music\"}", generation);
    uint64_t lease = auralis_app_media_open(app, (const uint8_t *)args, strlen(args));
    assert(lease != 0);

    snprintf(args, sizeof args,
        "{\"op\":\"sync_checkpoint\",\"checkpoint\":{\"account\":\"%s\",\"device\":\"%s\","
        "\"cursor\":5,\"clock\":100,\"rows\":[{\"id\":\"favorites:-1:7\",\"version\":1}]}}",
        account, device);
    expect(command(args), "\"revision\":1");
    snprintf(args, sizeof args,
        "{\"op\":\"sync_preview\",\"account\":\"%s\",\"device\":\"%s\",\"cursor\":5,\"end\":9,"
        "\"changes\":[{\"id\":\"favorites:-1:7\",\"sequence\":9,\"version\":2,\"actor\":\"remote\","
        "\"op_id\":\"remote-operation-8\",\"time\":200,\"deleted\":false,\"base_version\":1,"
        "\"field\":{\"path\":[\"favorite\",\"-1:7\"],\"value\":true}}]}",
        account, device);
    expect(command(args), "\"action\":\"apply\"");
    snprintf(args, sizeof args,
        "{\"op\":\"sync_checkpoint_page\",\"account\":\"%s\",\"device\":\"%s\",\"limit\":1}",
        account, device);
    expect(query(args), "\"cursor\":5");
    expect(response, "\"field\":null");

    for (int i = 0; i < 7; ++i) {
        expect(command("{\"op\":\"start_job\",\"request\":{\"kind\":\"adapter\","
            "\"service\":\"metadata\"}}"), "\"state\":\"queued\"");
    }
    expect(command("{\"op\":\"claim_jobs\",\"limit\":8}"), "\"service\":\"metadata\"");
    expect(command("{\"op\":\"claim_jobs\",\"limit\":8}"), "\"jobs\":[]");
    expect(command("{\"op\":\"start_job\",\"request\":{\"kind\":\"adapter\","
        "\"service\":\"stream\"}}"), "\"state\":\"queued\"");
    expect(command("{\"op\":\"claim_jobs\",\"limit\":8}"), "\"service\":\"stream\"");
    expect(command("{\"op\":\"set_telegram_account\",\"account\":\"telegram-b\"}"), "telegram-b");
    generation++;
    size_t size = 0;
    assert(auralis_app_media_read(app, lease, 0, 1, &size) == NULL);
    expect(query("{\"op\":\"media_sources\"}"), "\"sources\":[]");
    expect(query("{\"op\":\"telegram_session\"}"), "\"resume_saved_session\":false");
    expect(command("{\"op\":\"claim_jobs\",\"limit\":8}"), "\"jobs\":[]");
}
static void independent_services(void) {
    static const char configuration[] =
        "{\"account\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\"}";
    size_t length = 0;
    uint8_t *opened = auralis_app_open((const uint8_t *)configuration, strlen(configuration), &length);
    app = number(take(opened, length), "handle");
    generation = 1;

    const uint64_t td = auralis_app_td_open(app);
    const uint64_t id = auralis_app_td_begin(app, td);
    const uint64_t sub = auralis_app_subscribe(app);
    expect(command("{\"op\":\"prepare_telegram_sign_in\",\"request\":{\"existing\":{},"
        "\"api_id\":23,\"api_hash\":\"01234567890123456789012345678901\","
        "\"database_key\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\"}}"), "\"configure\":true");
    expect(poll(sub), "\"events\":[]");
    expect(command("{\"op\":\"bootstrap_telegram_account\",\"credentials\":"
        "\"{\\\"apiId\\\":23,\\\"apiHash\\\":\\\"01234567890123456789012345678901\\\","
        "\\\"databaseKey\\\":\\\"secret-key\\\"}\"}"), "\"generation\":2");
    generation++;
    assert(auralis_app_td_finish(app, td, id) == 0);
    assert(strstr(poll(sub), "secret-key") == NULL);

    uint64_t old_lease = number(command("{\"op\":\"room_begin\",\"id\":\"a\"}"), "lease");
    expect(command("{\"op\":\"room_leave\"}"), "\"id\":null");
    uint64_t new_lease = number(command("{\"op\":\"room_begin\",\"id\":\"a\"}"), "lease");
    assert(old_lease != new_lease);
    char room[128];
    snprintf(room, sizeof room, "{\"op\":\"room_leave\",\"lease\":%" PRIu64 "}", old_lease);
    expect(command(room), "stale_generation");
    expect(query("{\"op\":\"room\",\"now_ms\":0}"), "\"id\":\"a\"");

    expect(command("{\"op\":\"sync_checkpoint\",\"checkpoint\":{"
        "\"account\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\",\"device\":\"device-a\","
        "\"cursor\":9,\"clock\":100,\"rows\":[{\"id\":\"favorites:-1:7\",\"version\":2}]}}"),
        "\"revision\":1");
    expect(command("{\"op\":\"sync_adopt_checkpoint\",\"device\":\"device-b\",\"revision\":1}"),
        "invalid_transition");
    expect(command("{\"op\":\"sync_adopt_checkpoint\",\"device\":\"device-a\",\"revision\":1}"),
        "\"rows\":1");
    expect(query("{\"op\":\"sync\",\"limit\":4}"), "\"cursor\":9");
    expect(response, "\"field\":null");
    expect(command("{\"op\":\"sync_adopt_checkpoint\",\"device\":\"device-a\",\"revision\":1}"),
        "invalid_transition");
    assert(auralis_app_close(app) == 1);
    generation = 1;
}

int main(int argc, char **argv) {
    managed_transport();
    managed_authorization();
    managed_music_scan();
    if (argc != 3 && argc != 4) {
        fprintf(stderr, "usage: %s APP_DB LEGACY_DB [TD_FIXTURE] (absolute paths)\n", argv[0]);
        return 2;
    }
    if (argc == 4) owned_transport(argv[3]);
    assert(auralis_core_abi() == 1);
    independent_services();
    recover_queue(argv[1]);
    durable_music_scan(argv[1]);
    app = open_app(argv[1]);
    assert(app != 0);
    uint64_t first_app = app;
    uint64_t sub = auralis_app_subscribe(app);
    uint64_t independent = auralis_app_subscribe(app);
    assert(sub != 0 && independent != 0 && independent != sub);
    size_t invalid_size;
    uint8_t *invalid = auralis_app_query(app, (const uint8_t *)"x", SIZE_MAX, &invalid_size);
    expect(take(invalid, invalid_size), "\"error\":\"invalid_input\"");
    assert(auralis_app_query(app, NULL, 0, NULL) == NULL);
    expect(command("{\"op\":\"set_preferences\",\"preferences\":{\"password\":\"fixture\"}}"),
        "\"error\":\"invalid_input\"");
    expect(command("{\"op\":\"library_apply\",\"delta\":{\"upsert\":["
        "{\"id\":\"duplicate\",\"title\":\"A\",\"artist\":\"B\",\"kind\":\"music\",\"duration_ms\":1},"
        "{\"id\":\"duplicate\",\"title\":\"A\",\"artist\":\"B\",\"kind\":\"music\",\"duration_ms\":1}]}}"),
        "\"error\":\"invalid_input\"");
    expect(query("{\"op\":\"library\",\"limit\":1}"), "\"items\":[]");
    expect(query("{\"op\":\"state\"}"), "\"account\":\"fixture-a\"");
    expect(command("{\"op\":\"set_foreground\",\"active\":false}"), "\"foreground\":false");
    expect(command("{\"op\":\"set_preferences\",\"preferences\":{\"volume\":40,\"repeat\":\"all\"}}"),
        "\"volume\":40.0");
    expect(command("{\"op\":\"library_apply\",\"delta\":{\"upsert\":["
        "{\"id\":\"-1:7\",\"title\":\"Night Train\",\"artist\":\"Fixture\","
        "\"kind\":\"music\",\"duration_ms\":12345,\"collection\":\"old\",\"telegram_file\":7},"
        "{\"id\":\"-1:8\",\"title\":\"Another Song\",\"artist\":\"Fixture\","
        "\"kind\":\"music\",\"duration_ms\":20000,\"collection\":\"new\"}],"
        "\"redirects\":{\"old\":\"new\"}}}"), "\"changed\":2");
    const char *window = query("{\"op\":\"library\",\"text\":\"TRAIN\",\"collection\":\"new\",\"limit\":2}");
    expect(window, "Night Train");
    assert(strstr(window, "Another Song") == NULL);
    expect(query("{\"op\":\"library\",\"limit\":1}"), "\"after\":\"-1:7\"");
    expect(query("{\"op\":\"library\",\"limit\":1,\"after\":\"-1:7\"}"), "Another Song");

    seed(argv[2]);
    uint64_t reader = bind_media(argv[2]);
    assert(reader != 0);
    size_t media_size;
    uint8_t *media = auralis_app_media_read(app, reader, 0, 1, &media_size);
    assert(media != NULL && media_size > 20 && media[0] == 1 && media[4] == 1 && media[12] == 1);
    auralis_bytes_destroy(media, media_size);

    expect(command("{\"op\":\"edit_queue\",\"edit\":{\"action\":\"replace\","
        "\"ids\":[\"-1:7\",\"-1:8\",\"-1:7\"],\"selected\":2}}"), "\"selected\":2");
    expect(command("{\"op\":\"edit_queue\",\"edit\":{\"action\":\"move\","
        "\"from\":0,\"to\":2}}"), "\"selected\":1");
    expect(query("{\"op\":\"queue\",\"offset\":0,\"limit\":8}"),
        "\"ids\":[\"-1:8\",\"-1:7\",\"-1:7\"]");
    expect(command("{\"op\":\"advance_queue\",\"automatic\":true}"), "\"selected\":2");
    expect(command("{\"op\":\"advance_queue\",\"automatic\":true}"), "\"selected\":0");
    expect(command("{\"op\":\"playback_feedback\",\"playback\":{\"revision\":2,"
        "\"playing\":true,\"position_ms\":321,\"duration_ms\":12345,\"buffering\":false}}"),
        "\"position_ms\":321");
    expect(command("{\"op\":\"playback_feedback\",\"playback\":{\"revision\":1,"
        "\"playing\":true,\"position_ms\":7,\"duration_ms\":12345,\"buffering\":false}}"),
        "\"error\":\"stale_generation\"");

    expect(command("{\"op\":\"start_job\",\"request\":{\"kind\":\"telegram_scan\","
        "\"channel_id\":-1}}"), "\"error\":\"invalid_transition\"");
    expect(command("{\"op\":\"telegram_authorization\",\"state\":\"authorizationStateReady\"}"),
        "\"resume_saved_session\":true");
    uint64_t job = number(command("{\"op\":\"start_job\",\"request\":{\"kind\":\"lyrics\","
        "\"media_id\":\"-1:7\"}}"), "id");
    assert(number(command("{\"op\":\"start_job\",\"request\":{\"kind\":\"lyrics\","
        "\"media_id\":\"-1:7\"}}"), "id") == job);
    expect(command("{\"op\":\"claim_jobs\",\"limit\":2}"), "\"provider\":\"embedded\"");
    uint64_t lease = number(response, "lease");
    char work[256];
    snprintf(work, sizeof work, "{\"op\":\"finish_job\",\"id\":%" PRIu64
        ",\"lease\":%" PRIu64 ",\"outcome\":{\"status\":\"missing\"}}", job, lease);
    expect(command(work), "\"state\":\"queued\"");
    expect(command("{\"op\":\"claim_jobs\",\"limit\":2}"), "\"provider\":\"lrclib\"");
    assert(number(response, "lease") != lease);
    expect(command(work), "\"error\":\"invalid_transition\"");
    snprintf(work, sizeof work, "{\"op\":\"cancel_job\",\"id\":%" PRIu64 "}", job);
    expect(command(work), "\"state\":\"cancelled\"");

    expect(command("{\"op\":\"room_begin\",\"id\":\"room-member\"}"), "room-member");
    expect(command("{\"op\":\"room_snapshot\",\"received_ms\":110,\"sent_ms\":90,"
        "\"snapshot\":{\"revision\":3,\"server_ms\":1000,\"member_present\":true,\"live\":true,"
        "\"queue\":[\"song\"],\"track\":\"song\",\"playing\":true,\"position_ms\":13,"
        "\"updated_ms\":1000,\"duration_ms\":50000}}"), "\"connected\":true");
    expect(query("{\"op\":\"room\",\"now_ms\":111}"), "\"position_ms\":24");
    expect(command("{\"op\":\"room_disconnected\",\"terminal\":false}"), "\"retry_ms\":1000");

    expect(command("{\"op\":\"sync_edit\",\"edit\":{\"field\":{\"path\":[\"favorite\",\"-1:7\"],"
        "\"value\":true},\"time\":100,\"deleted\":false,\"seed\":false,"
        "\"op_id\":\"operation-0000001\"}}"), "\"changed\":true");
    expect(query("{\"op\":\"sync\",\"limit\":5}"), "\"baseVersion\":0");
    expect(command("{\"op\":\"sync_pull\",\"device\":\"device-a\",\"base_cursor\":0,"
        "\"page\":{\"ok\":true,\"cursor\":5,\"hasMore\":false,\"changes\":[{"
        "\"entityId\":\"-1:7\",\"entityType\":\"favorites\",\"sequence\":5,"
        "\"version\":1,\"deviceId\":\"device-a\",\"operationId\":\"operation-0000001\","
        "\"changedAt\":100,\"operation\":\"upsert\","
        "\"payload\":{\"mediaId\":\"-1:7\",\"favorite\":true}}]}}"), "\"cursor\":5");
    expect(query("{\"op\":\"sync\",\"limit\":5}"), "\"pending\":null");

    expect(command("{\"op\":\"sync_apply\",\"page\":{\"device\":\"device-a\",\"base_cursor\":5,"
        "\"end\":9,\"has_more\":false,\"changes\":[{\"id\":\"favorites:-1:7\",\"sequence\":8,"
        "\"version\":2,\"actor\":\"device-a\",\"op_id\":\"operation-0000002\",\"time\":200,"
        "\"deleted\":true,\"field\":{\"path\":[\"favorite\",\"-1:7\"],\"value\":true}},"
        "{\"id\":\"favorites:-1:7\",\"sequence\":9,\"version\":4,\"actor\":\"device-a\","
        "\"op_id\":\"operation-0000003\",\"time\":300,\"deleted\":true,"
        "\"field\":{\"path\":[\"favorite\",\"-1:7\"],\"value\":true}}]}}"),
        "\"error\":\"invalid_transition\"");
    expect(query("{\"op\":\"sync\",\"limit\":1}"), "\"cursor\":5");
    assert(strstr(response, "\"field\":null") == NULL);

    uint64_t td = auralis_app_td_open(app);
    uint64_t other_td = auralis_app_td_open(app);
    assert(td != 0 && other_td != 0 && td != other_td);
    uint64_t request = auralis_app_td_begin(app, td);
    assert(request != 0 && auralis_app_td_finish(app, other_td, request) == 0);
    assert(auralis_app_td_finish(app, td, request) == 1);
    assert(auralis_app_td_finish(app, td, request) == 0);
    assert(auralis_app_td_close(app, other_td) == 1);

    expect(poll(sub), "\"service\":\"library\"");
    expect(poll(independent), "\"service\":\"library\"");
    expect(poll(sub), "\"events\":[]");
    assert(auralis_app_unsubscribe(app, independent) == 1);

    pthread_t threads[4];
    for (size_t i = 0; i < 4; ++i) assert(pthread_create(&threads[i], NULL, insert_queue, NULL) == 0);
    for (size_t i = 0; i < 4; ++i) assert(pthread_join(threads[i], NULL) == 0);
    expect(query("{\"op\":\"queue\",\"offset\":255,\"limit\":4}"), "\"count\":259");
    for (size_t i = 0; i < 10; ++i) insert_queue(NULL);
    expect(poll(sub), "\"reset\"");

    expect(command("{\"op\":\"switch_account\",\"account\":\"fixture-b\"}"), "\"generation\":2");
    expect(command("{\"op\":\"room_leave\"}"), "\"stale_generation\"");
    generation = 2;
    assert(auralis_app_td_begin(app, td) == 0);
    assert(auralis_app_media_read(app, reader, 0, 1, &media_size) == NULL && media_size == 0);
    expect(query("{\"op\":\"library\",\"limit\":1}"), "\"items\":[]");
    expect(query("{\"op\":\"sync\",\"limit\":1}"), "\"cursor\":0");
    expect(query("{\"op\":\"state\"}"), "\"queue_count\":0");
    expect(command("{\"op\":\"switch_account\",\"account\":\"fixture-a\"}"), "\"generation\":3");
    generation = 3;
    expect(query("{\"op\":\"state\"}"), "\"queue_count\":899");
    production_workflow(argv[2]);
    assert(auralis_app_close(app) == 1);
    assert(auralis_app_close(app) == 0);
    expect(query("{\"op\":\"state\"}"), "\"error\":\"closed\"");

    app = open_app(argv[1]);
    assert(app != first_app);
    expect(query("{\"op\":\"preferences\"}"), "\"volume\":40.0");
    expect(query("{\"op\":\"library_item\",\"id\":\"-1:7\"}"), "Night Train");
    expect(query("{\"op\":\"sync\",\"limit\":5}"), "\"cursor\":5");
    expect(query("{\"op\":\"queue\",\"offset\":0,\"limit\":1}"), "\"count\":899");
    generation = 1;
    expect(command("{\"op\":\"set_telegram_account\",\"account\":\"telegram-a\"}"), "telegram-a");
    generation++;
    expect(query("{\"op\":\"telegram_session\"}"), "\"resume_saved_session\":true");
    expect(response, "\"authorization\":\"disconnected\"");
    expect(command("{\"op\":\"telegram_authorization\",\"state\":\"authorizationStateClosed\"}"),
        "\"reopen_closed_session\":true");
    expect(command("{\"op\":\"set_foreground\",\"active\":false}"), "\"foreground\":false");
    expect(query("{\"op\":\"telegram_session\"}"), "\"reopen_closed_session\":false");
    expect(command("{\"op\":\"set_foreground\",\"active\":true}"), "\"foreground\":true");
    expect(query("{\"op\":\"telegram_session\"}"), "\"reopen_closed_session\":true");
    expect(command("{\"op\":\"telegram_resume\",\"enabled\":false}"), "\"reopen_closed_session\":false");
    assert(auralis_app_close(app) == 1);
    puts("Application host passed Telegram authorization, Music scan, lifecycle, Library, queue, preferences, jobs, rooms, sync, events, concurrent edits and reopen");
    return 0;
}
