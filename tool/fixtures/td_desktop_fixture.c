/* Synthetic TDLib for the shared native desktop application command. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char reply[4096];
    const char *authorization;
    int available;
    int buffered;
} Client;

static const char message[] =
    "{\"@type\":\"message\",\"chat_id\":-10042,\"id\":11,\"date\":42,"
    "\"content\":{\"@type\":\"messageAudio\",\"audio\":{\"title\":\"Sample\","
    "\"performer\":\"Artist\",\"file_name\":\"sample.mp3\",\"mime_type\":\"audio/mpeg\","
    "\"duration\":12,\"audio\":{\"id\":9,\"size\":5}}}}";

const char *td_execute(const char *request) {
    (void)request;
    return "{\"@type\":\"ok\"}";
}

void *td_json_client_create(void) { return calloc(1, sizeof(Client)); }
void td_json_client_destroy(void *pointer) { free(pointer); }

const char *td_json_client_receive(void *pointer, double timeout) {
    Client *client = pointer;
    (void)timeout;
    if (client->available) {
        client->available = 0;
        return client->reply;
    }
    const char *state = client->authorization;
    client->authorization = NULL;
    return state;
}

void td_json_client_send(void *pointer, const char *request) {
    Client *client = pointer;
    char key[128] = "";
    const char *extra = strstr(request, "\"@extra\":\"");
    if (extra != NULL) {
        extra += strlen("\"@extra\":\"");
        size_t count = strcspn(extra, "\"");
        if (count >= sizeof(key)) abort();
        memcpy(key, extra, count);
    }
    char body[3000];
    const char *reply = "{\"@type\":\"ok\"";
    if (strstr(request, "\"@type\":\"getAuthorizationState\"")) {
        reply = "{\"@type\":\"authorizationStateWaitTdlibParameters\"";
    } else if (strstr(request, "\"@type\":\"setTdlibParameters\"")) {
        client->authorization = "{\"@type\":\"updateAuthorizationState\",\"authorization_state\":{\"@type\":\"authorizationStateReady\"}}";
    } else if (strstr(request, "\"@type\":\"loadChats\"")) {
        reply = "{\"@type\":\"error\",\"code\":404";
    } else if (strstr(request, "\"@type\":\"getChats\"")) {
        reply = "{\"@type\":\"chats\",\"chat_ids\":[-10042]";
    } else if (strstr(request, "\"@type\":\"getChat\"")) {
        reply = "{\"@type\":\"chat\",\"id\":-10042,\"title\":\"Channel\",\"type\":{\"@type\":\"chatTypeSupergroup\",\"is_channel\":true}";
    } else if (strstr(request, "\"@type\":\"searchChatMessages\"")) {
        snprintf(body, sizeof(body), "{\"@type\":\"foundChatMessages\",\"messages\":[%s],\"next_from_message_id\":0", message);
        reply = body;
    } else if (strstr(request, "\"@type\":\"getMessage\"")) {
        snprintf(body, sizeof(body), "%.*s", (int)(strlen(message) - 1), message);
        reply = body;
    } else if (strstr(request, "\"@type\":\"getFileDownloadedPrefixSize\"")) {
        const char *offset = strstr(request, "\"offset\":");
        long start = offset == NULL ? 0 : strtol(offset + strlen("\"offset\":"), NULL, 10);
        snprintf(body, sizeof(body), "{\"@type\":\"fileDownloadedPrefixSize\",\"size\":%ld",
                 client->buffered && start >= 0 && start < 5 ? 5 - start : 0);
        reply = body;
    } else if (strstr(request, "\"@type\":\"readFilePart\"")) {
        const char *offset = strstr(request, "\"offset\":");
        const char *count = strstr(request, "\"count\":");
        long start = offset == NULL ? 0 : strtol(offset + strlen("\"offset\":"), NULL, 10);
        long bytes = count == NULL ? 0 : strtol(count + strlen("\"count\":"), NULL, 10);
        const char *encoded = start == 0 && bytes == 5 ? "YXVkaW8=" :
            start == 1 && bytes == 3 ? "dWRp" : start == 3 && bytes == 2 ? "aW8=" : NULL;
        if (encoded == NULL || !client->buffered) abort();
        snprintf(body, sizeof(body), "{\"@type\":\"filePart\",\"data\":\"%s\"", encoded);
        reply = body;
    } else if (strstr(request, "\"@type\":\"downloadFile\"")) {
        client->buffered = 1;
        if (getenv("AURALIS_DESKTOP_TEST_PAUSE_DOWNLOAD") != NULL) {
            client->authorization = "{\"@type\":\"updateFile\",\"file\":{\"id\":9,\"local\":{\"downloaded_size\":2}}}";
            return;
        }
        const char *file = getenv("AURALIS_DESKTOP_TEST_DOWNLOAD");
        if (file == NULL) abort();
        snprintf(body, sizeof(body), "{\"@type\":\"file\",\"id\":9,\"size\":5,\"local\":{\"path\":\"%s\",\"is_downloading_completed\":true}", file);
        reply = body;
    } else if (strstr(request, "\"@type\":\"logOut\"")) {
        client->authorization = "{\"@type\":\"updateAuthorizationState\",\"authorization_state\":{\"@type\":\"authorizationStateClosed\"}}";
    }
    snprintf(client->reply, sizeof(client->reply), "%s,\"@extra\":\"%s\"}", reply, key);
    client->available = 1;
}
