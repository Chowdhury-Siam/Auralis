/* Offline TDLib JSON client fixture for transport and loopback measurements. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char *reply;
    int available;
} Client;

const char *td_execute(const char *request) {
    (void)request;
    return "{\"@type\":\"ok\"}";
}

void *td_json_client_create(void) {
    return calloc(1, sizeof(Client));
}

void td_json_client_destroy(void *pointer) {
    Client *client = pointer;
    free(client->reply);
    free(client);
}

const char *td_json_client_receive(void *pointer, double timeout) {
    Client *client = pointer;
    (void)timeout;
    if (!client->available) return NULL;
    client->available = 0;
    return client->reply;
}

void td_json_client_send(void *pointer, const char *request) {
    Client *client = pointer;
    const char *extra = strstr(request, "\"@extra\":\"");
    char tag[80] = "";
    if (extra != NULL) {
        extra += strlen("\"@extra\":\"");
        size_t n = strcspn(extra, "\"");
        if (n >= sizeof(tag)) return;
        memcpy(tag, extra, n);
        tag[n] = 0;
    }
    size_t count = 0;
    if (strstr(request, "\"@type\":\"readFilePart\"") != NULL) {
        const char *field = strstr(request, "\"count\":");
        if (field == NULL) return;
        count = strtoul(field + strlen("\"count\":"), NULL, 10);
        if (count > 1024 * 1024) return;
    }
    const size_t capacity = (count + 2) / 3 * 4 + 256;
    char *reply = realloc(client->reply, capacity);
    if (reply == NULL) return;
    client->reply = reply;
    if (strstr(request, "\"@type\":\"close\"") != NULL) {
        strcpy(reply, "{\"@type\":\"updateAuthorizationState\","
                      "\"authorization_state\":{\"@type\":\"authorizationStateClosed\"}}");
    } else if (count != 0) {
        const int header = snprintf(reply, capacity, "{\"@type\":\"filePart\",\"data\":\"");
        char *out = reply + header;
        for (size_t i = 0; i < count / 3; ++i, out += 4) {
            memcpy(out, "eHh4", 4);
        }
        if (count % 3 != 0) {
            memcpy(out, count % 3 == 1 ? "eA==" : "eHg=", 4);
            out += 4;
        }
        snprintf(out, capacity - (size_t)(out - reply), "\",\"@extra\":\"%s\"}", tag);
    } else if (strstr(request, "getFileDownloadedPrefixSize") != NULL) {
        snprintf(reply, capacity, "{\"@type\":\"fileDownloadedPrefixSize\","
                "\"size\":134217728,\"@extra\":\"%s\"}", tag);
    } else {
        snprintf(reply, capacity, "{\"@type\":\"ok\",\"@extra\":\"%s\"}", tag);
    }
    client->available = 1;
}
