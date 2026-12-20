/*
 * Lucid Engine. Run against a host libmpv and 30 s of mono PCM in Matroska.
 * Copyright (C) 2026 blurbery
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */

#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <mpv/client.h>

static double position(mpv_handle *mpv)
{
    double pts;
    return mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &pts) < 0 ? NAN : pts;
}

static void wait_ms(mpv_handle *mpv, int ms)
{
    int64_t until = mpv_get_time_us(mpv) + ms * 1000;
    while (mpv_get_time_us(mpv) < until)
        mpv_wait_event(mpv, 0.01);
}

static bool check_speed(mpv_handle *mpv, const char *file, bool play_first)
{
    const char *load[] = {"loadfile", file, NULL};
    // Use the null output's simulated device queue to exercise mpv's
    // audio clock independently of AVFoundation and the hardware route.
    if (mpv_set_option_string(mpv, "config", "no") < 0 ||
        mpv_set_option_string(mpv, "ao", "null") < 0 ||
        mpv_set_option_string(mpv, "ao-null-buffer", "2") < 0 ||
        mpv_set_option_string(mpv, "vid", "no") < 0 ||
        mpv_set_option_string(mpv, "ad-queue-enable", "no") < 0 ||
        mpv_set_option_string(mpv, "audio-spdif", "ac3,eac3") < 0 ||
        mpv_initialize(mpv) < 0 || mpv_command(mpv, load) < 0)
        return false;

    int64_t until = mpv_get_time_us(mpv) + 5000000;
    double playing;
    do {
        if (mpv_get_time_us(mpv) >= until)
            return false;
        mpv_wait_event(mpv, 0.01);
        playing = position(mpv);
    } while (!isfinite(playing) || playing < 0.2);

    // Match Vivid's writes for each speed away from 1x.
    if (mpv_set_property_string(mpv, "audio-spdif", "") < 0 ||
        mpv_set_property_string(mpv, "speed", "0.5") < 0 ||
        mpv_set_property_string(mpv, "pause", "yes") < 0)
        return false;
    // Give the player loop time to report the paused position even if
    // the client has already received the reply to the pause write.
    wait_ms(mpv, 250);
    double paused = position(mpv);
    if (!isfinite(paused))
        return false;
    // Play can reach the core before Vivid's asynchronous rate writes.
    if (play_first) {
        if (mpv_set_property_string(mpv, "pause", "no") < 0)
            return false;
        wait_ms(mpv, 100);
    }
    double before = position(mpv);
    if (!isfinite(before) ||
        mpv_set_property_string(mpv, "audio-spdif", "") < 0 ||
        mpv_set_property_string(mpv, "speed", "2") < 0)
        return false;

    // A synchronous property reply can precede the queued seek. While the
    // seek runs audio-pts may be unavailable, but it must never jump back.
    double raw = NAN;
    int status = mpv_get_property(mpv, "audio-pts", MPV_FORMAT_DOUBLE, &raw);
    bool raw_ok = status == MPV_ERROR_PROPERTY_UNAVAILABLE ||
                  (status >= 0 && isfinite(raw) && raw >= before - 0.001);
    if (!raw_ok)
        fprintf(stderr, "Position %.3f before speed change, audio-pts %.3f after (status %d)\n",
                before, raw, status);
    if (!play_first && mpv_set_property_string(mpv, "pause", "no") < 0)
        return false;

    // Check for jumps from the paused position onwards, including the
    // restart. Measure speed only once the clock runs, as PlaybackHoldTests
    // does, so refilling the device queue does not count against the rate.
    int64_t start = 0;
    double from = 0, peak = fmax(playing, paused);
    double drop = peak - fmin(paused, before);
    peak = fmax(peak, before);
    until = mpv_get_time_us(mpv) + 5000000;
    for (;;) {
        mpv_wait_event(mpv, 0.01);
        double pts = position(mpv);
        int64_t now = mpv_get_time_us(mpv);
        if (!isfinite(pts))
            return false;
        drop = fmax(drop, peak - pts);
        peak = fmax(peak, pts);
        if (!start) {
            if (now >= until) {
                fprintf(stderr, "Clock failed to restart from %.3f, last %.3f, drop %.3f s\n",
                        paused, pts, drop);
                return false;
            }
            if (pts > paused + 0.3) {
                start = now;
                from = pts;
            }
        } else if (now - start >= 2000000) {
            double elapsed = (now - start) / 1e6;
            double rate = (pts - from) / elapsed;
            printf("Playing %.3f, paused %.3f, time-pos %.3f -> %.3f in %.3f s, "
                   "rate %.3fx, drop %.3f s\n", playing, paused, from, pts, elapsed, rate, drop);
            // Allow one tick of the Matroska fixture's millisecond time base.
            return raw_ok && paused - playing < 0.3 && drop <= 0.001 &&
                   rate > 1.4 && rate < 2.6;
        }
    }
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: %s PCM_FILE\n", argv[0]);
        return 2;
    }
    bool passed = true;
    int ran = 0;
    for (int play_first = 0; play_first <= 1; play_first++) {
        mpv_handle *mpv = mpv_create();
        bool ok = mpv && check_speed(mpv, argv[1], play_first);
        if (mpv)
            mpv_terminate_destroy(mpv);
        printf("%s  speed changed from 0.5x to 2x %s Play\n",
               ok ? "ok" : "FAIL", play_first ? "after" : "before");
        passed &= ok;
        ran++;
    }
    printf("%d vectors run\n", ran);
    return passed && ran > 0 ? 0 : 1;
}
