/* Exercise the shared desktop adapter without any platform display or codecs. */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

struct event { int32_t id, error; uint64_t reply; void *data; };
struct end_file { int32_t reason, error; int64_t entry; };
struct player {
    struct event event;
    struct end_file end;
    int64_t entry, subtitle;
    int next_event, paused;
    double position, duration, speed;
};

unsigned long mpv_client_api_version(void) { return 2UL << 16; }
void *mpv_create(void) { return calloc(1, sizeof(struct player)); }
int32_t mpv_initialize(void *handle) {
    struct player *player = handle;
    player->speed = 1;
    player->duration = 10;
    return 0;
}
void mpv_free(void *pointer) { free(pointer); }
void mpv_terminate_destroy(void *handle) { free(handle); }
int32_t mpv_set_option_string(void *handle, const char *key, const char *value) {
    (void)handle; (void)key; (void)value;
    return 0;
}
int32_t mpv_set_property_string(void *handle, const char *key, const char *value) {
    struct player *player = handle;
    if (!strcmp(key, "pause")) player->paused = !strcmp(value, "yes");
    if (!strcmp(key, "sid")) player->subtitle = strtoll(value, NULL, 10);
    if (!strcmp(key, "speed")) player->speed = strtod(value, NULL);
    return 0;
}
int32_t mpv_command(void *handle, const char *const *args) {
    struct player *player = handle;
    if (!strcmp(args[0], "loadfile")) {
        if (!args[1] || strcmp(args[2], "replace") || args[3]) return -1;
        player->position = 0;
        ++player->entry;
        player->next_event = 1;
    } else if (!strcmp(args[0], "seek")) {
        player->position = strtod(args[1], NULL);
        if (player->position >= player->duration) player->next_event = 3;
    } else if (!strcmp(args[0], "stop")) {
        player->next_event = 0;
    }
    return 0;
}
int32_t mpv_get_property(void *handle, const char *name, int32_t format, void *value) {
    struct player *player = handle;
    if (format == 4 && !strcmp(name, "track-list/count")) *(int64_t *)value = 2;
    else if (format == 4 && !strcmp(name, "track-list/1/id")) *(int64_t *)value = 8;
    else if (format == 3 && !strcmp(name, "track-list/1/selected")) *(int32_t *)value = player->subtitle == 8;
    else if (format == 1 && !strcmp(name, "track-list/0/type")) *(char **)value = strdup("video");
    else if (format == 1 && !strcmp(name, "track-list/1/type")) *(char **)value = strdup("sub");
    else if (format == 1 && !strcmp(name, "track-list/1/title")) *(char **)value = strdup("Signs");
    else if (format == 1 && !strcmp(name, "track-list/1/lang")) *(char **)value = strdup("eng");
    else if (format == 3 && !strcmp(name, "pause")) *(int32_t *)value = player->paused;
    else if (format == 3 && !strcmp(name, "paused-for-cache")) *(int32_t *)value = 0;
    else if (format == 5 && !strcmp(name, "time-pos")) *(double *)value = player->position;
    else if (format == 5 && !strcmp(name, "duration")) *(double *)value = player->duration;
    else if (format == 5 && !strcmp(name, "speed")) *(double *)value = player->speed;
    else return -1;
    return 0;
}
const struct event *mpv_wait_event(void *handle, double timeout) {
    struct player *player = handle;
    (void)timeout;
    player->event = (struct event){0};
    if (player->next_event == 1) {
        player->event.id = 6;
        player->event.data = &player->entry;
        player->next_event = 2;
    } else if (player->next_event == 2) {
        player->event.id = 8;
        player->next_event = 0;
    } else if (player->next_event == 3) {
        player->end = (struct end_file){0, 0, player->entry};
        player->event.id = 7;
        player->event.data = &player->end;
        player->next_event = 0;
    }
    return &player->event;
}
