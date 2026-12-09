// Drives VDC through its C API for the end-to-end test (lucid.py
// test-silodirect), the way the app does: the library is loaded with dlopen()
// and every function is resolved with dlsym(). Nothing links it.
//
//   harness <library>
//
// It reads one command per line from standard input and answers each with
// one line on standard output:
//
//   start <config file>    start <handle> <result JSON or error message>
//   ready <ms>             ready <0 or 1>
//   status [<handle>]      status <JSON>
//   events <since> [<h>]   events <JSON>
//   path                   path <text>
//   ticket <text>          ticket <0 or 1>
//   netchange              netchange
//   laststart              laststart <JSON>
//   version                version <JSON>
//   key <64 hex digits>    key <node key>
//   panic                  panic <result of vdc_test_panic>, or "panic absent"
//   closegateway           closegateway <result of vdc_test_close_gateway>, or "closegateway absent"
//   stop                   stop
//   quit                   (exits)
//
// No handle means the session the last start made; an explicit 0 is the
// process itself, as vdc_status(0) and vdc_events(0, ...) take it.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void *library;

static void *symbol(const char *name) {
    void *p = dlsym(library, name);
    if (!p) {
        fprintf(stderr, "harness: %s is not exported: %s\n", name, dlerror());
        exit(2);
    }
    return p;
}

static void answer(const char *command, char *text, void (*release)(char *)) {
    printf("%s %s\n", command, text ? text : "(null)");
    fflush(stdout);
    if (text)
        release(text);
}

static char *read_file(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f)
        return NULL;
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    rewind(f);
    char *data = malloc((size_t)size + 1);
    if (data && fread(data, 1, (size_t)size, f) != (size_t)size) {
        free(data);
        data = NULL;
    }
    if (data)
        data[size] = 0;
    fclose(f);
    return data;
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: harness <library>\n");
        return 2;
    }
    // The image must not be in the process before this call.
    if (dlsym(RTLD_DEFAULT, "vdc_version")) {
        fprintf(stderr, "harness: vdc_version is present before dlopen\n");
        return 2;
    }
    library = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        fprintf(stderr, "harness: dlopen: %s\n", dlerror());
        return 2;
    }
    int64_t (*vdc_start)(const char *, char **) = symbol("vdc_start");
    char *(*vdc_last_start_error)(void) = symbol("vdc_last_start_error");
    int32_t (*vdc_set_ticket)(int64_t, const char *) = symbol("vdc_set_ticket");
    int32_t (*vdc_ready)(int64_t, int32_t) = symbol("vdc_ready");
    char *(*vdc_path)(int64_t) = symbol("vdc_path");
    char *(*vdc_status)(int64_t) = symbol("vdc_status");
    char *(*vdc_events)(int64_t, uint64_t) = symbol("vdc_events");
    void (*vdc_network_changed)(int64_t) = symbol("vdc_network_changed");
    void (*vdc_stop)(int64_t) = symbol("vdc_stop");
    char *(*vdc_public_key)(const uint8_t *) = symbol("vdc_public_key");
    char *(*vdc_version)(void) = symbol("vdc_version");
    void (*vdc_free)(char *) = symbol("vdc_free");
    int32_t (*vdc_test_panic)(void) = dlsym(library, "vdc_test_panic");
    int32_t (*vdc_test_close_gateway)(int64_t) = dlsym(library, "vdc_test_close_gateway");

    int64_t session = 0;
    static char line[1 << 16];
    while (fgets(line, sizeof line, stdin)) {
        line[strcspn(line, "\r\n")] = 0;
        char *argument = strchr(line, ' ');
        if (argument)
            *argument++ = 0;
        else
            argument = line + strlen(line);
        if (!strcmp(line, "start")) {
            char *config = read_file(argument), *out = NULL;
            session = vdc_start(config, &out);
            printf("start %lld %s\n", (long long)session, out ? out : "(null)");
            fflush(stdout);
            if (out)
                vdc_free(out);
            free(config);
        } else if (!strcmp(line, "ready")) {
            printf("ready %d\n", vdc_ready(session, atoi(argument)));
            fflush(stdout);
        } else if (!strcmp(line, "status")) {
            answer("status", vdc_status(*argument ? atoll(argument) : session), vdc_free);
        } else if (!strcmp(line, "events")) {
            char *end = argument;
            uint64_t since = strtoull(argument, &end, 10);
            answer("events", vdc_events(*end ? atoll(end) : session, since), vdc_free);
        } else if (!strcmp(line, "path")) {
            answer("path", vdc_path(session), vdc_free);
        } else if (!strcmp(line, "ticket")) {
            printf("ticket %d\n", vdc_set_ticket(session, argument));
            fflush(stdout);
        } else if (!strcmp(line, "netchange")) {
            vdc_network_changed(session);
            printf("netchange\n");
            fflush(stdout);
        } else if (!strcmp(line, "laststart")) {
            answer("laststart", vdc_last_start_error(), vdc_free);
        } else if (!strcmp(line, "version")) {
            answer("version", vdc_version(), vdc_free);
        } else if (!strcmp(line, "key")) {
            uint8_t key[32] = {0};
            for (int i = 0; i < 32 && strlen(argument) >= 64; i++)
                sscanf(argument + 2 * i, "%2hhx", &key[i]);
            answer("key", vdc_public_key(key), vdc_free);
        } else if (!strcmp(line, "panic")) {
            if (vdc_test_panic)
                printf("panic %d\n", vdc_test_panic());
            else
                printf("panic absent\n");
            fflush(stdout);
        } else if (!strcmp(line, "closegateway")) {
            if (vdc_test_close_gateway)
                printf("closegateway %d\n", vdc_test_close_gateway(session));
            else
                printf("closegateway absent\n");
            fflush(stdout);
        } else if (!strcmp(line, "stop")) {
            vdc_stop(session);
            printf("stop\n");
            fflush(stdout);
        } else if (!strcmp(line, "quit")) {
            break;
        } else {
            printf("unknown %s\n", line);
            fflush(stdout);
        }
    }
    return 0;
}
