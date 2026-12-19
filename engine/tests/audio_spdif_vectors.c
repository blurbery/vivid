/*
 * Lucid Engine, mpv patch 0019. Run against a host libmpv and an AAC file.
 * Copyright (C) 2026 blurbery
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */

#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <mpv/client.h>

// An immediate write that leaves AAC decoded must rebuild with a live
// decoder thread. The same write on the player thread should keep the chain.
static bool check_write(const char *file, bool threaded, bool flip)
{
    mpv_handle *mpv = mpv_create();
    if (!mpv)
        return false;
    bool ok = false;
    const char *queue = threaded ? "yes" : "no";
    const char *load[] = {"loadfile", file, NULL};
    if (mpv_set_option_string(mpv, "config", "no") < 0 ||
        mpv_set_option_string(mpv, "ao", "null") < 0 ||
        mpv_set_option_string(mpv, "vid", "no") < 0 ||
        mpv_set_option_string(mpv, "ad-queue-enable", queue) < 0 ||
        mpv_set_option_string(mpv, "audio-spdif", "") < 0 ||
        mpv_request_log_messages(mpv, "v") < 0 ||
        mpv_initialize(mpv) < 0 || mpv_command(mpv, load) < 0)
        goto done;

    bool written = false;
    int selected = 0;
    int64_t until = mpv_get_time_us(mpv) + 5000000;
    while (mpv_get_time_us(mpv) < until) {
        mpv_event *event = mpv_wait_event(mpv, 0.1);
        if (event->event_id == MPV_EVENT_END_FILE || event->event_id == MPV_EVENT_SHUTDOWN)
            break;
        if (!written && event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
            // Changing the option does not replace the running wrapper.
            if (flip && mpv_set_property_string(mpv, "ad-queue-enable", threaded ? "no" : "yes") < 0)
                break;
            if (mpv_set_property_string(mpv, "audio-spdif", "ac3,eac3") < 0)
                break;
            written = true;
        } else if (event->event_id == MPV_EVENT_LOG_MESSAGE) {
            mpv_event_log_message *msg = event->data;
            if (strstr(msg->text, "Selected decoder: aac"))
                selected++;
            bool kept = strstr(msg->text, "keeping the audio chain") != NULL;
            if (written && (kept || selected == 2)) {
                ok = threaded ? selected == 2 && !kept : selected == 1 && kept;
                break;
            }
        }
    }
done:
    printf("%s  audio-spdif on AAC with ad-queue-enable=%s%s\n",
           ok ? "ok" : "FAIL", queue, flip ? " then toggled" : "");
    mpv_terminate_destroy(mpv);
    return ok;
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: %s AAC_FILE\n", argv[0]);
        return 2;
    }
    bool ok = true;
    for (int flip = 0; flip <= 1; flip++) {
        ok &= check_write(argv[1], false, flip);
        ok &= check_write(argv[1], true, flip);
    }
    return ok ? 0 : 1;
}
