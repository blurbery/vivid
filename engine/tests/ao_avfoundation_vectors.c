/*
 * Lucid Engine: test vectors for the AVFoundation audio output.
 *
 * Copyright (C) 2026 blurbery
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Built by `lucid.py test-audio` on the build host against the audio output
 * sources of the mpv tree the pipeline has just patched (never a copy), and
 * run once per slice. It drives the shipped decision code through fakes of
 * mpv, the session, the renderer, the synchroniser, AVPlayer and the clock,
 * and covers every vector of section 9.3 of the patch specification. It
 * prints how many vectors ran and fails when any failed or none ran.
 */

#include <inttypes.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ao_avfoundation_compressed.h"
#include "ao_avfoundation_core.h"
#include "ao_avfoundation_iec61937.h"
#include "ao_avfoundation_pcm.h"
#include "ao_avfoundation_startup.h"

#if defined(__APPLE__)
#include <CoreMedia/CoreMedia.h>
#endif

// Times are written as integer nanoseconds so that boundaries such as
// "1 s minus 1 ns" stay exact.
#define SEC(n) ((int64_t)(n) * INT64_C(1000000000))
#define MS(n) ((int64_t)(n) * INT64_C(1000000))

// ------------------------------------------------------------ the harness

static int vectors_run;
static int vectors_failed;
static int checks_failed_in_vector;
static const char *vector_name;

static void vector_begin(const char *name)
{
    vector_name = name;
    checks_failed_in_vector = 0;
}

static void vector_end(void)
{
    vectors_run++;
    if (checks_failed_in_vector) {
        vectors_failed++;
        printf("FAIL  %s\n", vector_name);
    } else {
        printf("ok    %s\n", vector_name);
    }
}

#define CHECK(cond, ...) do {                                      \
        if (!(cond)) {                                             \
            checks_failed_in_vector++;                             \
            printf("      %s:%d: %s: ", __FILE__, __LINE__, #cond); \
            printf(__VA_ARGS__);                                   \
            printf("\n");                                          \
        }                                                          \
    } while (0)

// ------------------------------------------------------------- fake mpv

#define MAX_LINES 4096

struct line {
    enum avfao_level level;
    char text[600];
};

struct fake_host {
    int64_t now;
    struct line lines[MAX_LINES];
    int nlines;

    int64_t queued;
    int frame_bytes;
    int reads;
    int64_t ends[8];           // end times of the first reads
    int64_t last_end_ns;
    int last_frames;
    int read_limit;            // -1: return every frame asked for
    bool read_eof;
    const uint8_t *source;     // NULL: silence
    size_t source_len;
    size_t source_pos;
    void (*on_read)(void);
    int stop_streaming;
    int reloads;
    double latency;
};

static struct fake_host F;

static int64_t host_now(void *ctx)
{
    return F.now;
}

static void host_log(void *ctx, enum avfao_level level, const char *fmt, va_list va)
{
    if (F.nlines >= MAX_LINES)
        return;
    struct line *l = &F.lines[F.nlines++];
    l->level = level;
    vsnprintf(l->text, sizeof(l->text), fmt, va);
    size_t n = strlen(l->text);
    if (n && l->text[n - 1] == '\n')
        l->text[n - 1] = '\0';
}

static int host_read(void *ctx, void *data, int frames, int64_t end_ns, bool *eof)
{
    F.reads++;
    if (F.reads <= 8)
        F.ends[F.reads - 1] = end_ns;
    F.last_end_ns = end_ns;
    F.last_frames = frames;
    if (F.on_read)
        F.on_read();
    int n = F.read_limit < 0 ? frames : (F.read_limit < frames ? F.read_limit : frames);
    size_t bytes = (size_t)n * F.frame_bytes;
    uint8_t *out = data;
    for (size_t i = 0; i < bytes; i++) {
        if (F.source && F.source_pos < F.source_len) {
            out[i] = F.source[F.source_pos++];
        } else {
            out[i] = 0;
        }
    }
    *eof = F.read_eof;
    return n;
}

static int64_t host_queued(void *ctx)
{
    return F.queued;
}

static void host_stop_streaming(void *ctx)
{
    F.stop_streaming++;
}

static void host_request_reload(void *ctx)
{
    F.reloads++;
}

static double host_latency(void *ctx)
{
    return F.latency;
}

static const struct avfao_host_ops host_ops = {
    .now = host_now,
    .log = host_log,
    .read = host_read,
    .queued_frames = host_queued,
    .stop_streaming = host_stop_streaming,
    .request_reload = host_request_reload,
    .output_latency = host_latency,
};

static const struct avfao_host HOST = {.ops = &host_ops, .ctx = NULL};

static void host_reset(void)
{
    memset(&F, 0, sizeof(F));
    F.read_limit = -1;
    F.frame_bytes = 4;
}

static void clear_lines(void)
{
    F.nlines = 0;
}

static int count_text(const char *text)
{
    int n = 0;
    for (int i = 0; i < F.nlines; i++)
        n += strcmp(F.lines[i].text, text) == 0;
    return n;
}

static int count_prefix(const char *prefix)
{
    int n = 0;
    for (int i = 0; i < F.nlines; i++)
        n += strncmp(F.lines[i].text, prefix, strlen(prefix)) == 0;
    return n;
}

static int find_text(const char *text)
{
    for (int i = 0; i < F.nlines; i++) {
        if (strcmp(F.lines[i].text, text) == 0)
            return i;
    }
    return -1;
}

static int find_prefix(const char *prefix)
{
    for (int i = 0; i < F.nlines; i++) {
        if (strncmp(F.lines[i].text, prefix, strlen(prefix)) == 0)
            return i;
    }
    return -1;
}

static bool has_line(enum avfao_level level, const char *text)
{
    int i = find_text(text);
    return i >= 0 && F.lines[i].level == level;
}

static void dump_lines(void)
{
    for (int i = 0; i < F.nlines; i++)
        printf("        [%d] %s\n", F.lines[i].level, F.lines[i].text);
}

// -------------------------------------------------- fake AVPlayer and item

struct fake_player {
    int item_creates;
    int teardowns;
    int rate_calls;
    int rate_one;
    int rate_zero;
    int seeks;
    bool timebase_valid;
    int64_t timebase_ns;
    bool current_valid;
    int64_t current_ns;
    int status;
    int time_control;
    bool failed;
    int serves;
    int64_t gap;
    int timer_armed;
    int timer_idle;
    bool create_fails;
    bool clock_after_rate_set; // rate 1 moves the clock to clock_after_rate
    int64_t clock_after_rate;
};

static struct fake_player P;
static struct avfao_cx CX;
static struct avfao_trace TRACE;

static bool cx_item_create(void *ctx)
{
    if (P.create_fails)
        return false;
    P.item_creates++;
    return true;
}

static void cx_item_teardown(void *ctx)
{
    P.teardowns++;
    P.rate_zero++;
}

static void cx_set_rate(void *ctx, float rate)
{
    P.rate_calls++;
    if (rate == 1) {
        P.rate_one++;
        if (P.clock_after_rate_set)
            P.timebase_ns = P.current_ns = P.clock_after_rate;
    }
    if (rate == 0)
        P.rate_zero++;
}

static void cx_seek(void *ctx)
{
    P.seeks++;
}

static bool cx_timebase(void *ctx, int64_t *ns)
{
    if (!P.timebase_valid)
        return false;
    *ns = P.timebase_ns;
    return true;
}

static bool cx_current(void *ctx, int64_t *ns)
{
    if (!P.current_valid)
        return false;
    *ns = P.current_ns;
    return true;
}

static int cx_status(void *ctx)
{
    return P.status;
}

static int cx_time_control(void *ctx)
{
    return P.time_control;
}

static bool cx_failure(void *ctx, char *desc, size_t ds, char *domain, size_t dms, long *code)
{
    if (!P.failed)
        return false;
    snprintf(desc, ds, "%s", "Cannot Decode");
    snprintf(domain, dms, "%s", "AVFoundationErrorDomain");
    *code = -11821;
    return true;
}

static void cx_serve(void *ctx)
{
    P.serves++;
}

static int64_t cx_gap(void *ctx)
{
    return P.gap;
}

static void cx_timer(void *ctx, bool armed)
{
    if (armed) {
        P.timer_armed++;
    } else {
        P.timer_idle++;
    }
}

static const struct avfao_cx_ops cx_ops = {
    .item_create = cx_item_create,
    .item_teardown = cx_item_teardown,
    .set_rate = cx_set_rate,
    .seek_to_start = cx_seek,
    .timebase_time = cx_timebase,
    .current_time = cx_current,
    .item_status = cx_status,
    .time_control = cx_time_control,
    .failure = cx_failure,
    .serve = cx_serve,
    .reader_gap = cx_gap,
    .timer = cx_timer,
};

struct cx_setup {
    double lead, grace, first_grace;
    bool anchor_start, anchor_resume, initial_mode;
    enum avfao_codec codec;
    int carrier;
};

static struct cx_setup default_setup(void)
{
    return (struct cx_setup){
        .lead = 8, .grace = 2, .first_grace = 2,
        .codec = AVFAO_CODEC_EAC3, .carrier = 192000,
    };
}

// A playing item with nothing fed: the preamble of 9.3 (item ready, clock
// 0, initial-start mode off unless asked for).
static void cx_begin(const struct cx_setup *s)
{
    host_reset();
    memset(&P, 0, sizeof(P));
    memset(&TRACE, 0, sizeof(TRACE));
    avfao_block_clear();
    P.timebase_valid = true;
    P.status = AVFAO_ITEM_READY;
    P.gap = -1;
    struct avfao_cx_cfg cfg = {
        .lead = s->lead, .grace = s->grace, .first_grace = s->first_grace,
        .anchor_start = s->anchor_start, .anchor_resume = s->anchor_resume,
    };
    bool ok = avfao_cx_init(&CX, &HOST, &cx_ops, NULL, &TRACE, s->codec, s->carrier, &cfg);
    CHECK(ok, "avfao_cx_init failed");
    CX.st.initial_mode = s->initial_mode;
    F.read_limit = 0;
    avfao_cx_start(&CX);
    F.read_limit = -1;
    clear_lines();
    P.rate_calls = P.rate_one = P.rate_zero = P.seeks = 0;
    P.serves = 0;
    F.reads = 0;
}

static void cx_finish(void)
{
    avfao_cx_uninit(&CX);
}

static size_t put_burst(uint8_t *buf, int type_byte, int pd, int payload_len, bool sync,
                        int padding);

// Whole E-AC-3 bursts (one 32 ms period each) as mpv's spdif muxer writes
// them; the first `unsynced` lack the syncword.
static uint8_t stream_buf[24576 * 48];

static void use_eac3_stream(int bursts, int unsynced)
{
    size_t n = 0;
    for (int i = 0; i < bursts && i < 48; i++)
        n += put_burst(stream_buf + n, 0x15, 100, 100, i >= unsynced, 24576 - 8 - 100);
    F.source = stream_buf;
    F.source_len = n;
    F.source_pos = 0;
}

// One supervision evaluation at host time t with fed duration f.
static void tick(int64_t t, int64_t f)
{
    F.now = t;
    CX.fed_ns = f;
    avfao_cx_supervise(&CX);
}

static void tick_c(int64_t t, int64_t f, int64_t c)
{
    P.timebase_ns = c;
    tick(t, f);
}

static bool deadline_is(int64_t when)
{
    return CX.st.deadline_set && !CX.st.deadline_cleared && CX.st.deadline_ns == when;
}

// ------------------------------------------------------------ 9.3.1

static void test_supervision(void)
{
    struct cx_setup s = default_setup();

    vector_begin("9.3.1 P1 not primed: rate never requested");
    cx_begin(&s);
    tick(SEC(0), MS(400));
    tick(SEC(6), MS(900));
    CHECK(P.rate_one == 0, "rate requests %d", P.rate_one);
    CHECK(P.seeks == 0 && !CX.fallback, "seeks %d", P.seeks);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 P2 primed at 1 s: rate once, deadline 9");
    cx_begin(&s);
    tick(SEC(0), MS(400));
    tick(SEC(6), MS(900));
    tick(SEC(7), SEC(1));
    CHECK(P.rate_one == 1, "rate requests %d", P.rate_one);
    CHECK(deadline_is(SEC(9)), "deadline %" PRId64, CX.st.deadline_ns);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 P3 end of file primes");
    cx_begin(&s);
    // mpv reports end of file on the step's first read.
    F.now = SEC(3);
    F.read_eof = true;
    F.read_limit = 0;
    avfao_cx_step(&CX);
    CHECK(CX.eof && F.stop_streaming == 1, "no end of file");
    tick(SEC(3), MS(300));
    CHECK(P.rate_one == 1, "rate requests %d", P.rate_one);
    CHECK(deadline_is(SEC(5)), "deadline %" PRId64, CX.st.deadline_ns);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 P4 paused: nothing");
    cx_begin(&s);
    avfao_cx_pause(&CX, true);
    P.rate_one = P.rate_zero = P.rate_calls = 0;
    tick(SEC(30), SEC(5));
    CHECK(P.rate_calls == 0 && P.seeks == 0 && !CX.fallback, "calls %d", P.rate_calls);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 P5 no item: nothing");
    cx_begin(&s);
    avfao_cx_reset(&CX);
    CX.playing = true;
    P.rate_one = P.rate_zero = P.rate_calls = 0;
    tick(SEC(30), SEC(5));
    CHECK(P.rate_calls == 0 && P.seeks == 0 && !CX.fallback, "calls %d", P.rate_calls);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 P6 fallback already requested: nothing");
    cx_begin(&s);
    avfao_cx_fallback(&CX);
    P.rate_one = P.rate_zero = P.rate_calls = 0;
    tick(SEC(30), SEC(5));
    CHECK(P.rate_calls == 0 && P.seeks == 0 && F.reloads == 1, "calls %d", P.rate_calls);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 P7 grace 3: deadline 3 after both ticks");
    s.grace = 3;
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    CHECK(P.rate_one == 1 && deadline_is(SEC(3)), "after first tick");
    tick(SEC(1), SEC(16));
    CHECK(P.rate_one == 1 && deadline_is(SEC(3)), "after second tick");
    cx_finish();
    vector_end();
    s = default_setup();

    vector_begin("9.3.1 E1 engagement at 1.5 s");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick_c(MS(1500), SEC(3), 1);
    CHECK(P.seeks == 0, "seeks %d", P.seeks);
    CHECK(CX.st.deadline_cleared, "deadline not cleared");
    CHECK(has_line(AVFAO_V, "compressed clock engaged after 1.500 s, seeked 0, anchors 0"),
          "engaged line missing");
    cx_finish();
    vector_end();

    vector_begin("9.3.1 E2 engagement before a later deadline");
    s.grace = 3;
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick(SEC(2), SEC(16));
    tick_c(MS(2500), SEC(16), MS(100));
    CHECK(P.seeks == 0 && CX.st.deadline_cleared, "seeks %d", P.seeks);
    cx_finish();
    vector_end();
    s = default_setup();

    vector_begin("9.3.1 E3 seek, then engagement, then a clock of 0");
    cx_begin(&s);
    tick(SEC(5), SEC(1));
    tick(SEC(7), SEC(2));
    CHECK(P.seeks == 1, "seek at 7: %d", P.seeks);
    tick_c(SEC(8), SEC(3), MS(200));
    CHECK(CX.st.deadline_cleared, "not cleared at 8");
    CHECK(has_line(AVFAO_V, "compressed clock engaged after 3.000 s, seeked 1, anchors 0"),
          "engaged line missing");
    clear_lines();
    tick_c(SEC(20), SEC(3), 0);
    CHECK(F.nlines == 0 && P.seeks == 1 && !CX.fallback, "something at 20");
    cx_finish();
    vector_end();

    vector_begin("9.3.1 E4 unpause moves the deadline");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    F.now = MS(500);
    avfao_cx_pause(&CX, true);
    F.now = SEC(1);
    avfao_cx_pause(&CX, false);
    CHECK(deadline_is(SEC(3)), "deadline %" PRId64, CX.st.deadline_ns);
    tick_c(MS(2500), SEC(2), MS(100));
    CHECK(has_line(AVFAO_V, "compressed clock engaged after 2.500 s, seeked 0, anchors 0"),
          "engaged line missing");
    cx_finish();
    vector_end();

    vector_begin("9.3.1 R1 progress before the deadline does not postpone the seek");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick(SEC(1), SEC(2));
    CHECK(deadline_is(SEC(2)), "deadline %" PRId64, CX.st.deadline_ns);
    tick(SEC(2), SEC(4));
    CHECK(P.seeks == 1, "seeks %d", P.seeks);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 R2 grace 3: seek at 3");
    s.grace = 3;
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick(SEC(3), SEC(16));
    CHECK(P.seeks == 1, "seeks %d", P.seeks);
    cx_finish();
    vector_end();
    s = default_setup();

    vector_begin("9.3.1 R3 one seek on each item");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick(SEC(2), SEC(1));
    CHECK(P.seeks == 1, "first item seeks %d", P.seeks);
    avfao_cx_reset(&CX);
    avfao_cx_start(&CX);
    CHECK(P.item_creates == 2, "items %d", P.item_creates);
    tick(SEC(5), SEC(1));
    tick(SEC(7), SEC(1));
    CHECK(P.seeks == 2, "seeks %d", P.seeks);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 R4 the seek's calls: one seek, rate 1 twice, nothing else");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick(SEC(2), SEC(1));
    CHECK(P.seeks == 1, "seeks %d", P.seeks);
    CHECK(P.rate_one == 2 && P.rate_calls == 2, "rate calls %d (rate 1: %d)",
          P.rate_calls, P.rate_one);
    CHECK(P.teardowns == 0 && P.item_creates == 1, "other item calls");
    CHECK(has_line(AVFAO_WARN, "playback did not engage; seeking to the stream start"),
          "warning missing");
    CHECK(count_prefix("first start recovery after") == 0, "first-start line outside mode");
    cx_finish();
    vector_end();

    vector_begin("9.3.1 W1 slow source extends the deadline after the seek");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick(SEC(2), SEC(2));
    CHECK(P.seeks == 1 && deadline_is(SEC(4)), "seek at 2");
    tick(SEC(3), SEC(5));
    CHECK(deadline_is(SEC(5)), "deadline %" PRId64, CX.st.deadline_ns);
    tick(MS(4500), SEC(7));
    CHECK(deadline_is(MS(6500)), "deadline %" PRId64, CX.st.deadline_ns);
    tick(SEC(6), SEC(9));
    CHECK(deadline_is(SEC(8)), "deadline %" PRId64, CX.st.deadline_ns);
    tick(MS(7900), SEC(9));
    CHECK(!CX.fallback, "fallback at 7.9");
    tick(SEC(8), SEC(9));
    CHECK(CX.fallback, "no fallback at 8");
    CHECK(has_line(AVFAO_ERR, "native compressed playback did not start; falling back to PCM"),
          "fallback line missing");
    cx_finish();
    vector_end();

    vector_begin("9.3.1 W2 a small gain extends by the grace from that tick");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick(SEC(2), SEC(1));
    CHECK(P.seeks == 1 && deadline_is(SEC(4)), "seek at 2");
    tick(MS(2050), SEC(1));
    CHECK(deadline_is(MS(4050)), "deadline %" PRId64, CX.st.deadline_ns);
    tick(SEC(4), SEC(1));
    CHECK(!CX.fallback, "fallback at 4");
    tick(MS(4050), SEC(1));
    CHECK(CX.fallback, "no fallback at 4.05");
    cx_finish();
    vector_end();

    vector_begin("9.3.1 W3 a full start-up lead does not extend");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick(SEC(2), SEC(16));
    CHECK(P.seeks == 1, "seeks %d", P.seeks);
    tick(SEC(4), SEC(16));
    CHECK(CX.fallback, "no fallback at 4");
    cx_finish();
    vector_end();

    vector_begin("9.3.1 F1 fallback once, block set, rate 0");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    tick(SEC(2), SEC(1));
    tick(SEC(3), SEC(1));
    CHECK(deadline_is(SEC(5)), "deadline %" PRId64, CX.st.deadline_ns);
    P.rate_zero = 0;
    tick(SEC(5), SEC(1));
    CHECK(CX.fallback && F.reloads == 1, "fallback %d reloads %d", CX.fallback, F.reloads);
    CHECK(avfao_blocked(AVFAO_CODEC_EAC3) && !avfao_blocked(AVFAO_CODEC_AC3), "block");
    CHECK(P.rate_zero == 1, "rate 0 calls %d", P.rate_zero);
    tick(SEC(9), SEC(1));
    CHECK(F.reloads == 1, "reloads %d", F.reloads);
    cx_finish();
    vector_end();

    struct cx_setup airplay = default_setup();
    airplay.grace = 1;
    airplay.first_grace = 0.25;
    airplay.initial_mode = true;

    vector_begin("9.3.1 I1 initial grace, first-start line, warning, seek");
    cx_begin(&airplay);
    tick(SEC(0), SEC(1));
    CHECK(deadline_is(MS(250)), "deadline %" PRId64, CX.st.deadline_ns);
    tick(MS(200), SEC(2));
    CHECK(P.seeks == 0, "seek at 0.2");
    tick(MS(250), SEC(2));
    int first = find_text("first start recovery after 0.250 s");
    int warn = find_text("playback did not engage; seeking to the stream start");
    CHECK(first >= 0 && F.lines[first].level == AVFAO_V, "first-start line");
    CHECK(warn > first && F.lines[warn].level == AVFAO_WARN, "warning after it");
    CHECK(P.seeks == 1, "seeks %d", P.seeks);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 I2 an item that is not ready is held");
    cx_begin(&airplay);
    P.status = 0;
    tick(SEC(0), SEC(1));
    tick(MS(600), SEC(2));
    CHECK(P.seeks == 0, "seek at 0.6");
    P.status = AVFAO_ITEM_READY;
    tick(MS(650), SEC(2));
    CHECK(P.seeks == 1, "seeks %d", P.seeks);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 I3 an item never ready seeks at the ordinary grace");
    cx_begin(&airplay);
    P.status = 0;
    tick(SEC(0), SEC(1));
    tick(SEC(1), SEC(2));
    CHECK(P.seeks == 1, "seeks %d", P.seeks);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 I4 initial-start mode off");
    struct cx_setup off = airplay;
    off.initial_mode = false;
    cx_begin(&off);
    tick(SEC(0), SEC(1));
    CHECK(deadline_is(SEC(1)), "deadline %" PRId64, CX.st.deadline_ns);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 I5 initial grace capped at the ordinary grace");
    struct cx_setup capped = airplay;
    capped.first_grace = 3;
    cx_begin(&capped);
    tick(SEC(0), SEC(1));
    CHECK(deadline_is(SEC(1)), "deadline %" PRId64, CX.st.deadline_ns);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 I6 engagement ends initial-start mode for later items");
    cx_begin(&airplay);
    tick(SEC(0), SEC(1));
    tick_c(MS(100), SEC(2), MS(100));
    CHECK(!CX.st.initial_mode, "mode still on");
    avfao_cx_reset(&CX);
    avfao_cx_start(&CX);
    tick(SEC(5), SEC(1));
    CHECK(P.seeks == 0, "seeks %d", P.seeks);
    CHECK(deadline_is(SEC(6)), "deadline %" PRId64, CX.st.deadline_ns);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 I7 unpause before engagement uses the ordinary grace");
    cx_begin(&airplay);
    tick(SEC(0), SEC(1));
    F.now = MS(100);
    avfao_cx_pause(&CX, true);
    F.now = MS(200);
    avfao_cx_pause(&CX, false);
    CHECK(deadline_is(MS(1200)), "deadline %" PRId64, CX.st.deadline_ns);
    tick(MS(300), SEC(2));
    CHECK(P.seeks == 0, "seek at 0.3");
    clear_lines();
    tick(MS(1200), SEC(2));
    CHECK(has_line(AVFAO_V, "first start recovery after 1.200 s"), "first-start line");
    CHECK(P.seeks == 1, "seeks %d", P.seeks);
    cx_finish();
    vector_end();

    vector_begin("9.3.1 I8 initial-start mode survives a reset");
    cx_begin(&airplay);
    tick(SEC(0), SEC(1));
    avfao_cx_reset(&CX);
    avfao_cx_start(&CX);
    tick(SEC(10), SEC(1));
    CHECK(deadline_is(MS(10250)), "deadline %" PRId64, CX.st.deadline_ns);
    cx_finish();
    vector_end();
}

// ------------------------------------------------------------ 9.3.2

static void test_start_anchoring(void)
{
    struct row {
        const char *name;
        int64_t since;          // since the last anchor read; -1: pacing at origin
        int64_t fed;
        int64_t clock;
        bool eof;
        bool option;
        bool rate_requested;
        bool fallback;
        bool room;
        int64_t now;
        bool eligible;
    } rows[] = {
        {"0.25 s, fed 10", MS(250), SEC(10), 0, false, true, true, false, true, SEC(30), true},
        {"0.1 s, fed 19.5", MS(100), MS(19500), 0, false, true, true, false, true, SEC(30), true},
        {"0.1 s - 1 ns", MS(100) - 1, SEC(12), 0, false, true, true, false, true, SEC(30), false},
        {"fed 20", SEC(1), SEC(20), 0, false, true, true, false, true, SEC(30), false},
        {"fed 20 s - 1 ns", SEC(1), SEC(20) - 1, 0, false, true, true, false, true, SEC(30), true},
        {"clock 1 ns", SEC(1), SEC(12), 1, false, true, true, false, true, SEC(30), false},
        {"end of file", SEC(1), SEC(12), 0, true, true, true, false, true, SEC(30), false},
        {"option off", SEC(1), SEC(12), 0, false, false, true, false, true, SEC(30), false},
        {"rate 1 not requested", SEC(1), SEC(3), 0, false, true, false, false, true, SEC(30), false},
        {"fallback requested", SEC(1), SEC(12), 0, false, true, true, true, true, SEC(30), false},
        {"no window room", SEC(1), SEC(12), 0, false, true, true, false, false, SEC(30), false},
        {"pacing at origin, host 30 s", -1, SEC(12), 0, false, true, true, false, true, SEC(30), true},
    };
    for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
        char name[160];
        snprintf(name, sizeof(name), "9.3.2 start anchoring: %s", rows[i].name);
        vector_begin(name);
        struct avfao_startup st;
        avfao_startup_init(&st);
        st.rate_requested = rows[i].rate_requested;
        st.anchor_pacing_ns = rows[i].since < 0 ? 0 : rows[i].now - rows[i].since;
        struct avfao_startup_cfg cfg;
        avfao_startup_cfg_init(&cfg, 8, 2, 2, rows[i].option, false);
        struct avfao_startup_view v = {
            .now_ns = rows[i].now, .fed_ns = rows[i].fed, .clock_ns = rows[i].clock,
            .eof = rows[i].eof, .item_ready = true,
        };
        bool due = avfao_start_anchor_due(&st, &cfg, &v, rows[i].fallback, rows[i].room);
        CHECK(due == rows[i].eligible, "got %d", due);
        vector_end();
    }

    // The same rule inside a real feed step: one anchor read, counted.
    vector_begin("9.3.2 start anchoring in a feed step reads once and counts it");
    struct cx_setup s = default_setup();
    s.anchor_start = true;
    cx_begin(&s);
    F.queued = 100000;
    // Rate 1 from supervision leaves the pacing time at mpv's clock origin,
    // so the step at 29.9 s anchors, and so does the one 0.1 s later.
    tick(SEC(29), MS(19500));
    CHECK(P.rate_one == 1 && CX.st.anchor_pacing_ns == 0, "rate 1");
    F.now = SEC(30) - MS(100);
    avfao_cx_step(&CX);
    F.reads = 0;
    F.now = SEC(30);
    avfao_cx_step(&CX);
    CHECK(F.reads == 1, "reads %d", F.reads);
    CHECK(CX.st.anchors == 2, "anchors %d", CX.st.anchors);
    CHECK(CX.st.anchor_pacing_ns == SEC(30), "pacing %" PRId64, CX.st.anchor_pacing_ns);
    cx_finish();
    vector_end();
}

// ------------------------------------------------------------ 9.3.3

struct resume_row {
    const char *name;
    bool pending;
    int64_t since_unpause;
    int64_t since_anchor;
    int64_t clock;
    int64_t recorded;
    bool eof;
    bool option;
    bool read_fallback;
    bool failed;
    // Expected.
    bool read;
    bool resumed_line;
    bool still_pending;
    bool no_serving;
};

static struct avfao_cx *hook_cx;

static void fallback_on_read(void)
{
    avfao_cx_fallback(hook_cx);
}

static void run_resume_row(const struct resume_row *r)
{
    char name[200];
    snprintf(name, sizeof(name), "9.3.3 resume: %s", r->name);
    vector_begin(name);
    struct cx_setup s = default_setup();
    s.anchor_resume = r->option;
    cx_begin(&s);

    int64_t now = SEC(100);
    int64_t unpaused = now - r->since_unpause;
    F.queued = 100000;
    P.current_valid = true;
    // The fed duration is an input, as in the ticks of 9.3: enough that
    // filling has nothing to do, unless a read in filling must request the
    // fallback.
    int64_t fed = r->read_fallback ? r->clock + SEC(4) : r->clock + SEC(20);
    tick(SEC(50), fed);
    CHECK(P.rate_one == 1, "rate 1 not requested");
    P.timebase_ns = P.current_ns = r->recorded;
    if (r->pending) {
        // A real pause and unpause record the resume; the unpause's own
        // step makes the first anchor read when the option is on.
        F.now = unpaused - MS(100);
        avfao_cx_pause(&CX, true);
        F.now = unpaused;
        avfao_cx_pause(&CX, false);
        if (r->option && r->since_anchor < r->since_unpause) {
            // The latest anchor read, which reports mpv's end of file in the
            // end-of-file row.
            F.read_eof = r->eof;
            F.now = now - r->since_anchor;
            avfao_cx_step(&CX);
            CHECK(CX.eof == r->eof, "end of file %d", CX.eof);
        }
    }

    F.now = now;
    P.timebase_ns = P.current_ns = r->clock;
    if (r->read_fallback) {
        hook_cx = &CX;
        F.on_read = fallback_on_read;
    }
    P.failed = r->failed;
    clear_lines();
    F.reads = 0;
    P.serves = 0;
    P.seeks = 0;

    avfao_cx_step(&CX);

    int reads_expected = r->read ? 1 : (r->read_fallback ? 1 : 0);
    CHECK(F.reads == reads_expected, "reads %d, expected %d", F.reads, reads_expected);
    int resumed = count_prefix("compressed clock resumed after ");
    CHECK(resumed == (r->resumed_line ? 1 : 0), "resumed lines %d", resumed);
    CHECK(CX.st.resume_pending == r->still_pending, "pending %d", CX.st.resume_pending);
    if (r->no_serving) {
        CHECK(P.serves == 0, "serves %d", P.serves);
        CHECK(P.seeks == 0 && count_prefix("compressed clock engaged") == 0,
              "supervision ran");
    }
    if (r->failed) {
        int rej = find_text("player rejected the compressed stream: Cannot Decode "
                            "(AVFoundationErrorDomain:-11821)");
        int fb = find_text("falling back to PCM");
        CHECK(rej >= 0 && F.lines[rej].level == AVFAO_ERR, "rejection line");
        CHECK(fb == rej + 1 && F.lines[fb].level == AVFAO_ERR, "separate fallback line");
        CHECK(F.reloads == 1 && CX.fallback, "fallback");
    }
    if (checks_failed_in_vector)
        dump_lines();
    F.on_read = NULL;
    cx_finish();
    vector_end();
}

static void test_resume(void)
{
    const struct resume_row rows[] = {
        {"0.7 s, 0.3 s, 30 and 30", true, MS(700), MS(300), SEC(30), SEC(30), false, true,
         false, false, true, false, true, false},
        {"clock 29.5 below 30", true, MS(700), MS(300), MS(29500), SEC(30), false, true,
         false, false, true, false, true, false},
        {"clock 0 and 0", true, MS(700), MS(300), 0, 0, false, true,
         false, false, true, false, true, false},
        {"clock 30 + 1 ns: resumed", true, MS(700), MS(300), SEC(30) + 1, SEC(30), false, true,
         false, false, false, true, false, false},
        {"2 s - 1 ns since unpause", true, SEC(2) - 1, MS(300), SEC(30), SEC(30), false, true,
         false, false, true, false, true, false},
        {"2 s since unpause", true, SEC(2), MS(300), SEC(30), SEC(30), false, true,
         false, false, false, false, true, false},
        {"0.1 s - 1 ns since the last anchor", true, MS(700), MS(100) - 1, SEC(30), SEC(30),
         false, true, false, false, false, false, true, false},
        {"end of file", true, MS(700), MS(300), SEC(30), SEC(30), true, true,
         false, false, false, false, true, false},
        {"option off", true, MS(700), MS(300), SEC(30), SEC(30), false, false,
         false, false, false, false, true, false},
        {"option off, clock 31: resumed", true, MS(700), MS(300), SEC(31), SEC(30), false, false,
         false, false, false, true, false, false},
        {"no pending resume", false, MS(700), MS(300), SEC(31), SEC(30), false, true,
         false, false, false, false, false, false},
        {"a read requested a fallback: resumed, nothing after", true, MS(700), MS(300),
         SEC(31), SEC(30), false, true, true, false, false, true, false, true},
        {"item failed: rejection, resume stays pending", true, MS(700), MS(300), SEC(31),
         SEC(30), false, true, false, true, false, false, true, true},
    };
    for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++)
        run_resume_row(&rows[i]);

    vector_begin("9.3.3 resume: the feed step at the end of an unpause anchors");
    struct cx_setup s = default_setup();
    s.anchor_resume = true;
    cx_begin(&s);
    F.queued = 100000;
    P.timebase_ns = SEC(30);
    tick(SEC(29), SEC(40));
    F.now = MS(29500);
    avfao_cx_pause(&CX, true);
    F.reads = 0;
    F.now = SEC(30);
    avfao_cx_pause(&CX, false);
    CHECK(F.reads == 1, "reads %d", F.reads);
    CHECK(CX.st.resume_pending, "no pending resume");
    CHECK(CX.st.resume_clock_ns == SEC(30) && CX.st.resume_ns == SEC(30), "recorded");
    cx_finish();
    vector_end();
}

// ------------------------------------------------------------ 9.3.4

static void test_prefetch_compressed(void)
{
    struct row {
        int64_t queued;
        int64_t fed;
        int64_t position;
        bool skipped;
    } rows[] = {
        {0, SEC(3), 0, true},
        {4799, SEC(3), 0, true},
        {4800, SEC(3), 0, false},
        {0, SEC(3), SEC(2), true},
        {0, SEC(3), SEC(2) + 1, false},
        {0, SEC(3), SEC(3), false},
        {0, 0, 0, false},
        {100, SEC(12), 0, true},
    };
    for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
        char name[160];
        snprintf(name, sizeof(name), "9.3.4 compressed prefetch guard: queued %" PRId64
                 ", fed %.3f, position %.9f", rows[i].queued,
                 rows[i].fed / 1e9, rows[i].position / 1e9);
        vector_begin(name);
        struct cx_setup s = default_setup();
        s.carrier = 48000; // a planned read of 4800 frames
        s.codec = AVFAO_CODEC_AC3;
        cx_begin(&s);
        F.now = SEC(10);
        F.queued = rows[i].queued;
        F.read_limit = 0; // no data comes back, so at most one read
        CX.fed_ns = rows[i].fed;
        P.timebase_ns = rows[i].position;
        P.current_valid = true;
        P.current_ns = rows[i].position;
        avfao_cx_step(&CX);
        bool skipped = F.reads == 0;
        CHECK(skipped == rows[i].skipped, "reads %d", F.reads);
        CHECK(F.reads == 0 || F.last_frames == 4800, "planned %d", F.last_frames);
        cx_finish();
        vector_end();
    }
}

// ------------------------------------------------- fake renderer and sync

struct fake_renderer {
    int id;
    float volume;
    bool muted;
    bool observed;
    bool released;
    bool ready;
    int status;
    int flushes;
    int enqueued;
    int request_when_ready;
    int stop_requesting;
};

struct fake_sync {
    int id;
    bool released;
    double rate;
    int64_t time;
};

static struct fake_renderer renderers[16];
static struct fake_sync syncs[16];
static int nrenderers, nsyncs;

struct fake_pcm {
    bool renderer_fails;
    bool sync_fails;
    int timer_on;
    int timer_off;
    int restarts;
    int enqueue_fails;
    int buffers_live;
};

static struct fake_pcm R;
static struct avfao_pcm PCM;

static int64_t pcm_sync_time(void *ctx, void *sync)
{
    return ((struct fake_sync *)sync)->time;
}

static double pcm_sync_rate(void *ctx, void *sync)
{
    return ((struct fake_sync *)sync)->rate;
}

static void pcm_set_rate(void *ctx, void *sync, double rate)
{
    ((struct fake_sync *)sync)->rate = rate;
}

static bool pcm_ready(void *ctx, void *renderer)
{
    return ((struct fake_renderer *)renderer)->ready;
}

static int pcm_status(void *ctx, void *renderer)
{
    return ((struct fake_renderer *)renderer)->status;
}

static int pcm_sufficient(void *ctx, void *renderer)
{
    return 1;
}

static void pcm_flush(void *ctx, void *renderer)
{
    ((struct fake_renderer *)renderer)->flushes++;
}

static void pcm_stop_requesting(void *ctx, void *renderer)
{
    ((struct fake_renderer *)renderer)->stop_requesting++;
}

static void pcm_request_when_ready(void *ctx, void *renderer)
{
    ((struct fake_renderer *)renderer)->request_when_ready++;
}

static void *pcm_buffer_new(void *ctx, size_t bytes)
{
    R.buffers_live++;
    return malloc(bytes);
}

static void pcm_buffer_free(void *ctx, void *buffer)
{
    R.buffers_live--;
    free(buffer);
}

static bool pcm_enqueue(void *ctx, void *renderer, void *buffer, size_t bytes,
                        int frames, int64_t pts)
{
    R.buffers_live--;
    free(buffer);
    if (R.enqueue_fails)
        return false;
    ((struct fake_renderer *)renderer)->enqueued++;
    return true;
}

static void pcm_timer(void *ctx, bool on)
{
    if (on) {
        R.timer_on++;
    } else {
        R.timer_off++;
    }
}

static void *pcm_renderer_new(void *ctx)
{
    if (R.renderer_fails)
        return NULL;
    if (nrenderers >= (int)(sizeof(renderers) / sizeof(renderers[0]))) {
        CHECK(false, "fake renderer pool exhausted");
        return NULL;
    }
    struct fake_renderer *r = &renderers[nrenderers];
    *r = (struct fake_renderer){.id = nrenderers, .volume = 1, .ready = true};
    nrenderers++;
    return r;
}

static void *pcm_sync_new(void *ctx, void *renderer)
{
    if (R.sync_fails)
        return NULL;
    if (nsyncs >= (int)(sizeof(syncs) / sizeof(syncs[0]))) {
        CHECK(false, "fake synchroniser pool exhausted");
        return NULL;
    }
    struct fake_sync *s = &syncs[nsyncs];
    *s = (struct fake_sync){.id = nsyncs};
    nsyncs++;
    return s;
}

static float pcm_volume(void *ctx, void *renderer)
{
    return ((struct fake_renderer *)renderer)->volume;
}

static void pcm_set_volume(void *ctx, void *renderer, float volume)
{
    ((struct fake_renderer *)renderer)->volume = volume;
}

static bool pcm_muted(void *ctx, void *renderer)
{
    return ((struct fake_renderer *)renderer)->muted;
}

static void pcm_set_muted(void *ctx, void *renderer, bool muted)
{
    ((struct fake_renderer *)renderer)->muted = muted;
}

static void pcm_observe(void *ctx, void *renderer, bool on)
{
    ((struct fake_renderer *)renderer)->observed = on;
}

static void pcm_release(void *ctx, void *renderer, void *sync)
{
    if (renderer) {
        struct fake_renderer *r = renderer;
        // No observer may outlive its renderer.
        CHECK(!r->observed, "renderer %d released while observed", r->id);
        r->released = true;
    }
    if (sync)
        ((struct fake_sync *)sync)->released = true;
}

static void pcm_restart(void *ctx)
{
    R.restarts++;
    // As the glue does it on the AO queue: the driver's reset, then start.
    avfao_pcm_reset(&PCM);
    avfao_pcm_start(&PCM);
}

static const struct avfao_pcm_ops pcm_ops = {
    .sync_time = pcm_sync_time,
    .sync_rate = pcm_sync_rate,
    .set_rate = pcm_set_rate,
    .ready = pcm_ready,
    .status = pcm_status,
    .sufficient = pcm_sufficient,
    .flush = pcm_flush,
    .stop_requesting = pcm_stop_requesting,
    .request_when_ready = pcm_request_when_ready,
    .buffer_new = pcm_buffer_new,
    .buffer_free = pcm_buffer_free,
    .enqueue = pcm_enqueue,
    .timer = pcm_timer,
    .renderer_new = pcm_renderer_new,
    .synchroniser_new = pcm_sync_new,
    .volume = pcm_volume,
    .set_volume = pcm_set_volume,
    .muted = pcm_muted,
    .set_muted = pcm_set_muted,
    .observe = pcm_observe,
    .release = pcm_release,
    .restart = pcm_restart,
};

static struct fake_renderer *cur_renderer(void)
{
    return PCM.renderer;
}

static struct fake_sync *cur_sync(void)
{
    return PCM.sync;
}

// A 48 kHz stereo float PCM sink as open leaves it.
static void pcm_begin(double max_lookahead, double audio_buffer, bool timer_ok)
{
    host_reset();
    memset(&R, 0, sizeof(R));
    memset(&TRACE, 0, sizeof(TRACE));
    nrenderers = nsyncs = 0;
    F.frame_bytes = 8;
    avfao_pcm_init(&PCM, &HOST, &pcm_ops, NULL, &TRACE, 48000, 8);
    PCM.renderer = pcm_renderer_new(NULL);
    PCM.sync = pcm_sync_new(NULL, PCM.renderer);
    pcm_observe(NULL, PCM.renderer, true);
    avfao_pcm_choose_mode(&PCM, max_lookahead, audio_buffer, timer_ok);
}

// Playing, or (bounded only, mpv patch 0053) waiting for its first buffer.
static bool pcm_started(void)
{
    return cur_sync()->rate == 1 ? !PCM.clock_waits : PCM.bounded && PCM.clock_waits;
}

// ------------------------------------------------------------ 9.3.5

static void test_prefetch_pcm(void)
{
    struct row {
        int64_t queued;
        int64_t ahead;
        bool skipped;
    } rows[] = {
        {0, 0, false},
        {0, SEC(3), true},
        {4799, SEC(1), true},
        {4800, SEC(1), false},
        {0, SEC(1) - 1, false},
        {0, -MS(500), false},
    };
    for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
        char name[160];
        snprintf(name, sizeof(name), "9.3.5 PCM prefetch guard: queued %" PRId64
                 ", ahead %.9f", rows[i].queued, rows[i].ahead / 1e9);
        vector_begin(name);
        pcm_begin(4, 0.2, true);
        avfao_pcm_start(&PCM);
        F.now = SEC(10);
        F.queued = rows[i].queued;
        F.read_limit = 0;
        cur_sync()->time = SEC(20);
        PCM.end_ns = SEC(20) + rows[i].ahead;
        F.reads = 0;
        avfao_pcm_tick(&PCM);
        CHECK((F.reads == 0) == rows[i].skipped, "reads %d", F.reads);
        CHECK(F.reads == 0 || F.last_frames == 4800, "request %d", F.last_frames);
        vector_end();
    }
}

// ------------------------------------------------------------ 9.3.6

static void test_bounded_pcm(void)
{
    struct row {
        int64_t ahead;
        bool ready;
        bool feeding;
        bool read;
    } rows[] = {
        {-MS(500), true, true, true},
        {SEC(2), true, true, true},
        {SEC(4) - 1, true, true, true},
        {SEC(4), true, true, false},
        {0, false, true, false},
        {0, true, false, false},
        {-MS(500), false, false, false},
    };
    for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
        char name[160];
        snprintf(name, sizeof(name), "9.3.6 bounded feed condition: ahead %.9f, ready %d, "
                 "feeding %d", rows[i].ahead / 1e9, rows[i].ready, rows[i].feeding);
        vector_begin(name);
        pcm_begin(4, 0.2, true);
        avfao_pcm_start(&PCM);
        if (!rows[i].feeding)
            avfao_pcm_set_feeding(&PCM, false);
        F.now = SEC(10);
        F.queued = 1000000;
        F.read_limit = 0;
        cur_renderer()->ready = rows[i].ready;
        cur_sync()->time = SEC(20);
        PCM.end_ns = SEC(20) + rows[i].ahead;
        F.reads = 0;
        avfao_pcm_tick(&PCM);
        CHECK((F.reads > 0) == rows[i].read, "reads %d", F.reads);
        vector_end();
    }

    struct mode {
        const char *name;
        double max_lookahead;
        double audio_buffer;
        bool timer_ok;
        bool bounded;
        int64_t bound;
        int warnings;
    } modes[] = {
        {"0 and 0.2: unbounded", 0, 0.2, true, false, 0, 0},
        {"0 and 5: unbounded", 0, 5, true, false, 0, 0},
        {"4 and 0.2: bound 4 s", 4, 0.2, true, true, SEC(4), 0},
        {"0.1 and 0.2: bound 0.2 s", 0.1, 0.2, true, true, MS(200), 0},
        {"4, timer fails: one warning, unbounded", 4, 0.2, false, false, 0, 1},
    };
    for (size_t i = 0; i < sizeof(modes) / sizeof(modes[0]); i++) {
        char name[160];
        snprintf(name, sizeof(name), "9.3.6 mode selection: %s", modes[i].name);
        vector_begin(name);
        pcm_begin(modes[i].max_lookahead, modes[i].audio_buffer, modes[i].timer_ok);
        CHECK(PCM.bounded == modes[i].bounded, "bounded %d", PCM.bounded);
        CHECK(PCM.bound_ns == modes[i].bound, "bound %" PRId64, PCM.bound_ns);
        int warnings = 0;
        for (int n = 0; n < F.nlines; n++)
            warnings += F.lines[n].level == AVFAO_WARN;
        CHECK(warnings == modes[i].warnings && F.nlines == modes[i].warnings,
              "lines %d warnings %d", F.nlines, warnings);
        vector_end();
    }

    vector_begin("9.3.6 unbounded: readiness callbacks, no timer, no extra edges or lines");
    pcm_begin(0, 0.2, true);
    F.now = SEC(30);
    avfao_pcm_start(&PCM);
    CHECK(cur_renderer()->request_when_ready == 1, "readiness requests");
    CHECK(R.timer_on == 0 && R.timer_off == 0, "timer used");
    CHECK(PCM.end_ns == -1 && cur_sync()->rate == 1, "start state");
    avfao_pcm_pause(&PCM, true);
    CHECK(cur_sync()->rate == 0, "pause rate");
    avfao_pcm_pause(&PCM, false);
    CHECK(cur_sync()->rate == 1, "resume rate");
    CHECK(F.nlines == 0, "lines %d", F.nlines);
    avfao_pcm_reset(&PCM);
    CHECK(F.nlines == 1 && find_prefix("trace edge reset: clock ") == 0, "reset edge");
    CHECK(!PCM.fresh_pending && nrenderers == 1, "fresh sink in unbounded mode");
    avfao_pcm_start(&PCM);
    CHECK(nrenderers == 1 && F.nlines == 1, "start after reset");
    // A feed: end time and the enqueued end.
    cur_sync()->time = SEC(2);
    PCM.end_ns = -1;
    F.queued = 0;
    avfao_pcm_feed(&PCM);
    CHECK(F.reads == 1, "the readiness feed has no prefetch guard");
    CHECK(F.last_end_ns == SEC(30) + MS(100), "end %" PRId64, F.last_end_ns);
    CHECK(PCM.end_ns == SEC(2) + MS(100), "enqueued end %" PRId64, PCM.end_ns);
    CHECK(R.buffers_live == 0, "buffers leaked %d", R.buffers_live);
    vector_end();

    vector_begin("9.3.6 fresh sink carries volume and mute, resets the end and the line time");
    pcm_begin(4, 0.2, true);
    F.now = SEC(30);
    avfao_pcm_start(&PCM);
    avfao_pcm_tick(&PCM);
    CHECK(PCM.line_ns == SEC(30), "line time %" PRId64, PCM.line_ns);
    struct fake_renderer *old = cur_renderer();
    struct fake_sync *old_sync = cur_sync();
    old->volume = 0.6f;
    old->muted = true;
    avfao_pcm_reset(&PCM);
    CHECK(PCM.fresh_pending && PCM.end_ns == -1 && !PCM.feeding, "reset state");
    clear_lines();
    avfao_pcm_start(&PCM);
    CHECK(cur_renderer() != old && cur_sync() != old_sync, "objects not replaced");
    CHECK(cur_renderer()->volume == 0.6f && cur_renderer()->muted, "volume or mute lost");
    CHECK(PCM.end_ns == -1 && PCM.line_ns == 0 && !PCM.fresh_pending, "state after replace");
    CHECK(old->released && old_sync->released && !old->observed, "old objects");
    CHECK(cur_renderer()->observed, "new renderer not observed");
    CHECK(find_text("pcm fresh sink after reset") == 0 &&
          find_prefix("trace edge start-fresh: clock ") == 1, "lines");
    CHECK(PCM.feeding && cur_sync()->rate == 0, "feeding, the clock at rest");
    struct fake_renderer *second = cur_renderer();
    second->volume = 1.0f;
    second->muted = false;
    avfao_pcm_reset(&PCM);
    avfao_pcm_start(&PCM);
    CHECK(cur_renderer() != second && cur_renderer()->volume == 1.0f &&
          !cur_renderer()->muted, "second replacement");
    vector_end();

    vector_begin("9.3.6 restart notifications: the new renderer's restart, never the old one's");
    pcm_begin(4, 0.2, true);
    F.now = SEC(30);
    avfao_pcm_start(&PCM);
    struct fake_renderer *first_renderer = cur_renderer();
    avfao_pcm_reset(&PCM);
    avfao_pcm_start(&PCM);
    clear_lines();
    avfao_pcm_notification(&PCM, "AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification",
                           false, 0, first_renderer);
    CHECK(R.restarts == 0, "old renderer restarted the sink");
    CHECK(F.nlines == 1 && has_line(AVFAO_V, "notification name: "
          "AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification"), "name line");
    clear_lines();
    avfao_pcm_notification(&PCM,
                           "AVSampleBufferAudioRendererOutputConfigurationDidChangeNotification",
                           true, 1.5, cur_renderer());
    CHECK(R.restarts == 1, "restarts %d", R.restarts);
    static const char *const expected[] = {
        "notification name: AVSampleBufferAudioRendererOutputConfigurationDidChangeNotification",
        "notification flush time 1.500, current 1",
        "trace edge restart: clock ",
        "restarting due to system notification; this will cause desync",
        "trace edge reset: clock ",
        "pcm fresh sink after reset",
        "trace edge start-fresh: clock ",
    };
    CHECK(F.nlines == 7, "lines %d", F.nlines);
    for (int n = 0; n < 7 && n < F.nlines; n++) {
        CHECK(strncmp(F.lines[n].text, expected[n], strlen(expected[n])) == 0,
              "line %d is '%s'", n, F.lines[n].text);
    }
    CHECK(F.lines[3].level == AVFAO_WARN, "warning level");
    if (checks_failed_in_vector)
        dump_lines();
    vector_end();

    vector_begin("9.3.6 renderer creation fails: one reload, old renderer kept, still pending");
    pcm_begin(4, 0.2, true);
    avfao_pcm_start(&PCM);
    struct fake_renderer *kept = cur_renderer();
    avfao_pcm_reset(&PCM);
    R.renderer_fails = true;
    clear_lines();
    avfao_pcm_start(&PCM);
    CHECK(F.reloads == 1, "reloads %d", F.reloads);
    CHECK(cur_renderer() == kept && !kept->released, "old renderer replaced");
    CHECK(PCM.fresh_pending, "not pending");
    CHECK(has_line(AVFAO_WARN, "pcm fresh sink failed; requesting audio reload"), "warning");
    CHECK(count_prefix("trace edge") == 0 && !PCM.feeding, "carried on after failure");
    vector_end();

    vector_begin("9.3.6 synchroniser creation fails: one reload, new renderer released");
    pcm_begin(4, 0.2, true);
    avfao_pcm_start(&PCM);
    kept = cur_renderer();
    avfao_pcm_reset(&PCM);
    R.sync_fails = true;
    avfao_pcm_start(&PCM);
    CHECK(F.reloads == 1, "reloads %d", F.reloads);
    CHECK(cur_renderer() == kept && PCM.fresh_pending, "state");
    CHECK(nrenderers == 2 && renderers[1].released, "half-made renderer kept");
    vector_end();

    vector_begin("9.3.6 pending replacement: pause, resume and notifications do nothing more");
    pcm_begin(4, 0.2, true);
    avfao_pcm_start(&PCM);
    avfao_pcm_reset(&PCM);
    clear_lines();
    double rate = cur_sync()->rate;
    int on = R.timer_on, off = R.timer_off;
    avfao_pcm_pause(&PCM, true);
    avfao_pcm_pause(&PCM, false);
    CHECK(F.nlines == 0 && cur_sync()->rate == rate && R.timer_on == on &&
          R.timer_off == off && !PCM.feeding, "pause or resume acted");
    avfao_pcm_notification(&PCM, "AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification",
                           true, 0.25, cur_renderer());
    CHECK(F.nlines == 2 && R.restarts == 0, "lines %d restarts %d", F.nlines, R.restarts);
    CHECK(has_line(AVFAO_V, "notification flush time 0.250, current 1"), "flush line");
    vector_end();

    vector_begin("9.3.6 first tick after init logs the transport line at once with fed 0.000");
    pcm_begin(4, 0.2, true);
    F.now = SEC(3);
    F.read_limit = 0;
    avfao_pcm_start(&PCM);
    clear_lines();
    avfao_pcm_tick(&PCM);
    CHECK(find_prefix("pcm: clock 0.000, fed 0.000, ahead 0.000, rate 0.000, status 0, "
                      "latency 0.000, sufficient 1") == 0, "transport line");
    if (checks_failed_in_vector)
        dump_lines();
    vector_end();

    vector_begin("9.3.6 transport line cadence: 2 s, 250 ms in the detail window");
    pcm_begin(4, 0.2, true);
    F.read_limit = 0;
    F.now = SEC(100);
    avfao_pcm_start(&PCM); // trace edge: detail window until 108 s
    clear_lines();
    avfao_pcm_tick(&PCM);
    F.now = SEC(100) + MS(249);
    avfao_pcm_tick(&PCM);
    F.now = SEC(100) + MS(250);
    avfao_pcm_tick(&PCM);
    CHECK(count_prefix("pcm: ") == 2, "detail cadence %d", count_prefix("pcm: "));
    F.now = SEC(110);
    avfao_pcm_tick(&PCM);
    F.now = SEC(111);
    avfao_pcm_tick(&PCM);
    F.now = SEC(112);
    avfao_pcm_tick(&PCM);
    CHECK(count_prefix("pcm: ") == 4, "plain cadence %d", count_prefix("pcm: "));
    vector_end();

    vector_begin("9.3.6 renderer failure: warning, feeding off, reload, nothing enqueued");
    pcm_begin(4, 0.2, true);
    F.now = SEC(10);
    avfao_pcm_start(&PCM);
    cur_renderer()->status = 2;
    clear_lines();
    F.reads = 0;
    avfao_pcm_tick(&PCM);
    CHECK(find_prefix("pcm: ") == 0, "transport line first");
    CHECK(has_line(AVFAO_WARN, "pcm renderer failed; requesting audio reload"), "warning");
    CHECK(!PCM.feeding && F.reloads == 1 && F.reads == 0, "state");
    vector_end();

    vector_begin("9.3.6 bounded end of file: feeding off, renderer and end kept");
    pcm_begin(4, 0.2, true);
    F.now = SEC(10);
    F.queued = 1000000;
    avfao_pcm_start(&PCM);
    F.read_eof = true;
    F.read_limit = 100;
    avfao_pcm_tick(&PCM);
    CHECK(!PCM.feeding && F.stop_streaming == 1, "feeding %d", PCM.feeding);
    CHECK(PCM.end_ns > 0 && nrenderers == 1 && !PCM.fresh_pending, "kept");
    avfao_pcm_start(&PCM);
    CHECK(find_prefix("trace edge start: clock ") >= 0 && nrenderers == 1, "plain start");
    vector_end();

    vector_begin("9.3.6 the clock waits for the first buffer, at a start and after a reset");
    pcm_begin(4, 0.2, true);
    F.now = SEC(10);
    for (int round = 0; round < 2; round++) {
        F.queued = 0;
        F.read_limit = 0;
        avfao_pcm_start(&PCM);
        CHECK(PCM.feeding && cur_sync()->rate == 0, "round %d: started over nothing", round);
        avfao_pcm_tick(&PCM);
        CHECK(cur_sync()->rate == 0, "round %d: a read without audio", round);
        F.queued = 1000000;
        F.read_limit = -1;
        F.reads = 0;
        avfao_pcm_tick(&PCM);
        CHECK(F.reads > 0 && cur_sync()->rate == 1, "round %d: reads %d rate %.1f", round,
              F.reads, cur_sync()->rate);
        CHECK(PCM.end_ns == F.reads * MS(100), "round %d: the first buffer is at 0", round);
        avfao_pcm_reset(&PCM);
        CHECK(cur_sync()->rate == 0 && !PCM.clock_waits, "round %d: reset", round);
    }
    vector_end();

    vector_begin("9.3.6 a pause while the clock waits: it waits on after the unpause");
    pcm_begin(4, 0.2, true);
    F.now = SEC(10);
    F.queued = 1000000;
    avfao_pcm_start(&PCM);
    avfao_pcm_pause(&PCM, true);
    CHECK(cur_sync()->rate == 0 && !PCM.feeding, "paused");
    avfao_pcm_pause(&PCM, false);
    CHECK(cur_sync()->rate == 0 && PCM.feeding, "unpaused over nothing");
    avfao_pcm_tick(&PCM);
    CHECK(cur_sync()->rate == 1, "first buffer");
    avfao_pcm_pause(&PCM, true);
    avfao_pcm_pause(&PCM, false);
    CHECK(cur_sync()->rate == 1, "an ordinary unpause starts at once");
    vector_end();

    vector_begin("9.3.6 no clock is left waiting: end of file without audio, a running clock");
    pcm_begin(4, 0.2, true);
    F.now = SEC(10);
    F.queued = 0;
    avfao_pcm_start(&PCM);
    F.read_eof = true;
    F.read_limit = 0;
    avfao_pcm_feed(&PCM);
    CHECK(!PCM.clock_waits && cur_sync()->rate == 1, "end of file");
    // mpv starts again, without a reset, when audio follows an end of file.
    cur_sync()->time = SEC(5);
    avfao_pcm_start(&PCM);
    CHECK(!PCM.clock_waits && cur_sync()->rate == 1, "a running clock goes on");
    vector_end();

    vector_begin("9.3.6 a tick reads at most four times and stops at the bound");
    pcm_begin(4, 0.2, true);
    F.now = SEC(10);
    F.queued = 1000000;
    avfao_pcm_start(&PCM);
    F.reads = 0;
    avfao_pcm_tick(&PCM);
    CHECK(F.reads == 4 && PCM.end_ns == MS(400), "reads %d end %" PRId64, F.reads, PCM.end_ns);
    PCM.end_ns = SEC(4) - MS(50);
    F.reads = 0;
    avfao_pcm_tick(&PCM);
    CHECK(F.reads == 1, "reads at the bound %d", F.reads);
    CHECK(R.buffers_live == 0, "buffers leaked %d", R.buffers_live);
    vector_end();
}

// ------------------------------------------------------------ 9.3.7

struct fake_session {
    int category;
    int multichannel;
    int activate;
    int deactivate;
    int max_reads;
    int route_lines;
    int preferred_calls;
    long preferred;
    long max;
    int queues;
    int pcm_opens;
    int compressed_opens;
    int discards;
    bool open_fails;
};

static struct fake_session SS;

static void ss_category(void *ctx) { SS.category++; }
static void ss_multichannel(void *ctx) { SS.multichannel++; }
static void ss_activate(void *ctx) { SS.activate++; }
static void ss_deactivate(void *ctx) { SS.deactivate++; }
static long ss_max(void *ctx) { SS.max_reads++; return SS.max; }
static void ss_route(void *ctx, long max) { SS.route_lines++; }
static void ss_preferred(void *ctx, long n) { SS.preferred_calls++; SS.preferred = n; }

static const struct avfao_session_ops session_ops = {
    .set_category_and_mode = ss_category,
    .declare_multichannel = ss_multichannel,
    .activate = ss_activate,
    .deactivate = ss_deactivate,
    .max_output_channels = ss_max,
    .log_route = ss_route,
    .set_preferred_output_channels = ss_preferred,
};

static bool oo_queue(void *ctx) { SS.queues++; return true; }
static bool oo_pcm(void *ctx) { SS.pcm_opens++; return !SS.open_fails; }
static bool oo_cx(void *ctx, enum avfao_codec c) { SS.compressed_opens++; return !SS.open_fails; }
static void oo_discard(void *ctx) { SS.discards++; }

static const struct avfao_open_ops open_ops = {
    .create_queue = oo_queue,
    .open_pcm = oo_pcm,
    .open_compressed = oo_cx,
    .discard = oo_discard,
};

static bool open_with(enum avfao_kind kind, int channels, bool accept, bool manage)
{
    struct avfao_open_args args = {
        .kind = kind,
        .format_name = kind == AVFAO_KIND_PCM ? "floatp" :
                       kind == AVFAO_KIND_AC3 ? "spdif-ac3" :
                       kind == AVFAO_KIND_EAC3 ? "spdif-eac3" : "spdif-dts",
        .channels = channels,
        .accept_compressed = accept,
        .manage_session = manage,
    };
    return avfao_open(&HOST, &session_ops, &open_ops, NULL, &args);
}

static void test_session(void)
{
    vector_begin("9.3.7 manage-audio-session off: no category, mode or activation ever");
    host_reset();
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    avfao_block_clear();
    avfao_block_set(AVFAO_CODEC_AC3);
    bool ok1 = open_with(AVFAO_KIND_PCM, 2, true, false);
    avfao_session_end(&session_ops, NULL, false);
    avfao_block_set(AVFAO_CODEC_AC3);
    bool ok2 = open_with(AVFAO_KIND_AC3, 2, true, false);   // blocked: fails
    bool ok3 = open_with(AVFAO_KIND_OTHER_SPDIF, 2, true, false); // unsupported: fails
    SS.open_fails = true;
    bool ok4 = open_with(AVFAO_KIND_EAC3, 2, true, false);  // sink fails
    SS.open_fails = false;
    bool ok5 = open_with(AVFAO_KIND_EAC3, 2, true, false);
    avfao_session_end(&session_ops, NULL, false);
    CHECK(ok1 && !ok2 && !ok3 && !ok4 && ok5, "outcomes %d %d %d %d %d", ok1, ok2, ok3, ok4, ok5);
    CHECK(SS.category == 0 && SS.activate == 0 && SS.deactivate == 0, "session calls");
    CHECK(SS.discards == 3, "discards %d", SS.discards);
    CHECK(count_prefix("not opening spdif-ac3: ") == 1, "block refusal line");
    for (int n = 0; n < F.nlines; n++) {
        CHECK(strstr(F.lines[n].text, "falling back to PCM") == NULL, "fault text in '%s'",
              F.lines[n].text);
    }
    vector_end();

    vector_begin("9.3.7 6-channel PCM, maximum 8: multichannel declared, preferred 6");
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    CHECK(open_with(AVFAO_KIND_PCM, 6, true, false), "open");
    CHECK(SS.multichannel == 1 && SS.preferred_calls == 1 && SS.preferred == 6, "preferred %ld",
          SS.preferred);
    CHECK(SS.category == 0 && SS.activate == 0, "session managed");
    vector_end();

    vector_begin("9.3.7 6-channel PCM, maximum 2: preferred 2");
    memset(&SS, 0, sizeof(SS));
    SS.max = 2;
    CHECK(open_with(AVFAO_KIND_PCM, 6, true, false), "open");
    CHECK(SS.preferred == 2, "preferred %ld", SS.preferred);
    vector_end();

    vector_begin("9.3.7 stereo PCM: no multichannel declaration");
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    CHECK(open_with(AVFAO_KIND_PCM, 2, true, false), "open");
    CHECK(SS.multichannel == 0 && SS.preferred == 2, "multichannel %d", SS.multichannel);
    vector_end();

    vector_begin("9.3.7 compressed: multichannel declared, route line, no preferred count");
    memset(&SS, 0, sizeof(SS));
    SS.max = 2;
    avfao_block_clear();
    CHECK(open_with(AVFAO_KIND_EAC3, 2, true, false), "open");
    CHECK(SS.multichannel == 1 && SS.route_lines == 1 && SS.preferred_calls == 0, "calls");
    vector_end();

    vector_begin("9.3.7 spdif with accept-compressed off: no session call at all");
    host_reset();
    memset(&SS, 0, sizeof(SS));
    CHECK(!open_with(AVFAO_KIND_EAC3, 2, false, true), "open succeeded");
    CHECK(SS.category + SS.multichannel + SS.activate + SS.deactivate + SS.max_reads +
          SS.route_lines + SS.preferred_calls == 0, "session calls");
    CHECK(SS.queues == 0 && SS.discards == 0, "allocation");
    CHECK(F.nlines == 1 && F.lines[0].level == AVFAO_V, "verbose note");
    vector_end();

    vector_begin("9.3.7 manage-audio-session on: activate, and deactivate on both paths");
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    CHECK(open_with(AVFAO_KIND_PCM, 2, true, true), "open");
    CHECK(SS.category == 1 && SS.activate == 1 && SS.deactivate == 0, "init calls");
    avfao_session_end(&session_ops, NULL, true);
    CHECK(SS.deactivate == 1, "uninit deactivation");
    SS.open_fails = true;
    CHECK(!open_with(AVFAO_KIND_PCM, 2, true, true), "failing open");
    CHECK(SS.activate == 2 && SS.deactivate == 2, "error path deactivation");
    vector_end();

    vector_begin("9.3.7 a PCM open clears the passthrough block before anything can fail");
    memset(&SS, 0, sizeof(SS));
    avfao_block_set(AVFAO_CODEC_AC3);
    avfao_block_set(AVFAO_CODEC_EAC3);
    SS.open_fails = true;
    CHECK(!open_with(AVFAO_KIND_PCM, 2, true, false), "open");
    CHECK(!avfao_blocked(AVFAO_CODEC_AC3) && !avfao_blocked(AVFAO_CODEC_EAC3), "block kept");
    vector_end();
}

// ------------------------------------------------------------ 9.3.8

static bool eof_at_read;

static void record_eof(void)
{
    eof_at_read = hook_cx->eof;
}

static void test_eof_restart(void)
{
    vector_begin("9.3.8 start after end of file keeps the item and reads at once");
    struct cx_setup s = default_setup();
    cx_begin(&s);
    // 40 real bursts (1.28 s): fed, written and primed, so rate 1 goes in.
    use_eac3_stream(40, 0);
    F.now = SEC(40);
    F.queued = 1000000;
    avfao_cx_step(&CX);
    CHECK(CX.fed_ns == 40 * INT64_C(32000000) && P.rate_one == 1, "fed %" PRId64, CX.fed_ns);
    // Then mpv reports end of file.
    F.read_eof = true;
    F.read_limit = 0;
    avfao_cx_step(&CX);
    CHECK(CX.eof, "no end of file");
    int64_t head = CX.win.head;
    int64_t consumed = CX.consumed_frames;
    F.read_eof = false;
    F.read_limit = -1;
    P.rate_one = 0;
    F.reads = 0;
    clear_lines();
    hook_cx = &CX;
    F.on_read = record_eof;
    eof_at_read = true;
    avfao_cx_start(&CX);
    CHECK(has_line(AVFAO_V, "resuming compressed feed after audio EOF"), "line");
    CHECK(F.reads > 0 && !eof_at_read, "reads %d, eof at read %d", F.reads, eof_at_read);
    CHECK(P.item_creates == 1 && P.teardowns == 0, "item replaced");
    CHECK(CX.win.head == head && CX.consumed_frames > consumed, "stream offsets");
    CHECK(P.rate_one == 1, "rate requests %d", P.rate_one);
    int line = find_text("resuming compressed feed after audio EOF");
    int edge = find_prefix("trace edge start: clock ");
    CHECK(line >= 0 && edge > line, "order");
    F.on_read = NULL;
    cx_finish();
    vector_end();

    vector_begin("9.3.8 end of file stops filling and primes; the step still serves");
    cx_begin(&s);
    F.now = SEC(1);
    F.queued = 1000000;
    F.read_eof = true;
    F.read_limit = 10;
    avfao_cx_step(&CX);
    CHECK(F.reads == 1 && CX.eof && F.stop_streaming == 1, "reads %d", F.reads);
    CHECK(P.serves == 1, "serves %d", P.serves);
    CHECK(P.rate_one == 1, "end of file primes: %d", P.rate_one);
    cx_finish();
    vector_end();
}

// ------------------------------------------------------------ 9.3.9

static struct avfao_iec IEC;
static struct avfao_window WIN;
static int64_t FED, DROPPED;

static void iec_begin(enum avfao_codec codec, int carrier)
{
    host_reset();
    bool ok = avfao_iec_alloc(&IEC, codec, carrier) &&
              avfao_window_alloc(&WIN, avfao_window_capacity(8));
    CHECK(ok, "allocation");
    FED = DROPPED = 0;
}

static void iec_finish(void)
{
    avfao_iec_free(&IEC);
    avfao_window_free(&WIN);
}

// Appends one burst: preamble, Pd, then a payload whose byte-swapped form
// starts with the syncword (when sync) and then counts up.
static size_t put_burst(uint8_t *buf, int type_byte, int pd, int payload_len, bool sync,
                        int padding)
{
    size_t n = 0;
    buf[n++] = 0x72;
    buf[n++] = 0xF8;
    buf[n++] = 0x1F;
    buf[n++] = 0x4E;
    buf[n++] = (uint8_t)type_byte;
    buf[n++] = 0x00;
    buf[n++] = (uint8_t)(pd & 0xFF);
    buf[n++] = (uint8_t)(pd >> 8);
    for (int i = 0; i < payload_len; i++) {
        // swapped[i] = raw[i ^ 1]
        uint8_t swapped;
        if (i == 0) {
            swapped = sync ? 0x0B : 0x12;
        } else if (i == 1) {
            swapped = sync ? 0x77 : 0x34;
        } else {
            swapped = (uint8_t)(i * 7 + 3);
        }
        buf[n + (i ^ 1)] = swapped;
    }
    if (payload_len & 1)
        buf[n + payload_len] = 0; // the pad byte that completes the last word
    n += (payload_len + 1) & ~1;
    for (int i = 0; i < padding; i++)
        buf[n++] = 0;
    return n;
}

static bool unwrap(const uint8_t *data, size_t len)
{
    memcpy(IEC.carry + IEC.carry_len, data, len);
    IEC.carry_len += len;
    return avfao_iec_unwrap(&IEC, &WIN, &HOST, &FED, &DROPPED);
}

static bool window_payload_ok(int64_t offset, int len)
{
    const uint8_t *w = avfao_window_bytes(&WIN, offset);
    for (int i = 0; i < len; i++) {
        uint8_t expect = i == 0 ? 0x0B : i == 1 ? 0x77 : (uint8_t)(i * 7 + 3);
        if (w[i] != expect)
            return false;
    }
    return true;
}

static void test_unwrapping(void)
{
    static uint8_t buf[200000];
    size_t n;

    vector_begin("9.3.9 valid AC-3 bursts with zero padding");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = 0;
    n += put_burst(buf + n, 0x01, 1000 * 8, 1000, true, 6144 - 8 - 1000);
    n += put_burst(buf + n, 0x01, 1200 * 8, 1200, true, 6144 - 8 - 1200);
    n += put_burst(buf + n, 0x01, 800 * 8, 800, true, 100);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(WIN.head == 3000, "head %" PRId64, WIN.head);
    CHECK(window_payload_ok(0, 1000) && window_payload_ok(1000, 1200) &&
          window_payload_ok(2200, 800), "payload bytes");
    CHECK(FED == 3 * INT64_C(32000000) && DROPPED == 0, "fed %" PRId64, FED);
    CHECK(F.nlines == 0, "lines %d", F.nlines);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 E-AC-3 stream with a data type 0x01 preamble");
    iec_begin(AVFAO_CODEC_EAC3, 192000);
    n = put_burst(buf, 0x01, 100, 100, true, 40);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(F.nlines == 1 && has_line(AVFAO_WARN, "skipping unexpected IEC 61937 data type 0x1"),
          "lines %d", F.nlines);
    CHECK(WIN.head == 0 && FED == 0, "accepted");
    iec_finish();
    vector_end();

    vector_begin("9.3.9 scanning resumes one byte after a wrong data type");
    iec_begin(AVFAO_CODEC_EAC3, 192000);
    // A wrong-type preamble claiming a long payload, then a valid burst
    // straight after its 8 bytes: only a one-byte resume finds it.
    n = put_burst(buf, 0x02, 2000, 0, true, 0);
    n += put_burst(buf + n, 0x15, 100, 100, true, 20);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(WIN.head == 100 && F.nlines == 1, "head %" PRId64 ", lines %d", WIN.head, F.nlines);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 AC-3 byte 4 = 0x81 is data type 0x01");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = put_burst(buf, 0x81, 64 * 8, 64, true, 10);
    CHECK(unwrap(buf, n) && WIN.head == 64 && F.nlines == 0, "head %" PRId64, WIN.head);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 AC-3 Pd 100 bits is a 12-byte payload");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = put_burst(buf, 0x01, 100, 12, true, 20);
    CHECK(unwrap(buf, n) && WIN.head == 12 && F.nlines == 0, "head %" PRId64, WIN.head);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 AC-3 Pd 76: odd 9-byte payload dropped");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = put_burst(buf, 0x01, 76, 9, true, 20);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(F.nlines == 1 && has_line(AVFAO_WARN, "discarding burst with odd payload length"),
          "lines");
    CHECK(DROPPED == INT64_C(32000000) && FED == 0 && WIN.head == 0, "dropped %" PRId64, DROPPED);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 AC-3 Pd 63: invalid 7-byte payload");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = put_burst(buf, 0x01, 63, 8, true, 20);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(has_line(AVFAO_WARN, "skipping burst with invalid payload length 7") &&
          F.nlines == 1, "lines %d", F.nlines);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 AC-3 Pd 64 and 49088 accepted");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = put_burst(buf, 0x01, 64, 8, true, 0);
    n += put_burst(buf + n, 0x01, 49088, 6136, true, 0);
    CHECK(unwrap(buf, n) && WIN.head == 6144 && F.nlines == 0, "head %" PRId64, WIN.head);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 AC-3 Pd 49096: 6137 bytes is invalid");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = put_burst(buf, 0x01, 49096, 6136, true, 10);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(count_text("skipping burst with invalid payload length 6137") == 1, "warning");
    iec_finish();
    vector_end();

    vector_begin("9.3.9 E-AC-3 Pd 24568 accepted, 24569 invalid");
    iec_begin(AVFAO_CODEC_EAC3, 192000);
    n = put_burst(buf, 0x15, 24568, 24568, true, 0);
    CHECK(unwrap(buf, n) && WIN.head == 24568 && F.nlines == 0, "head %" PRId64, WIN.head);
    n = put_burst(buf, 0x15, 24569, 24568, true, 10);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(count_text("skipping burst with invalid payload length 24569") == 1, "warning");
    iec_finish();
    vector_end();

    vector_begin("9.3.9 E-AC-3 Pd 9: odd, dropped, resume 18 bytes after the preamble");
    iec_begin(AVFAO_CODEC_EAC3, 192000);
    n = put_burst(buf, 0x15, 9, 9, true, 0);
    // A wrong-type preamble inside the skipped 18 bytes would warn if the
    // scan resumed early.
    buf[9] = 0x72; buf[10] = 0xF8; buf[11] = 0x1F; buf[12] = 0x4E; buf[13] = 0x02;
    CHECK(n == 18, "burst length %zu", n);
    n += put_burst(buf + n, 0x15, 20, 20, true, 10);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(F.nlines == 1 && has_line(AVFAO_WARN, "discarding burst with odd payload length"),
          "lines %d", F.nlines);
    CHECK(WIN.head == 20 && DROPPED == INT64_C(32000000), "head %" PRId64, WIN.head);
    if (checks_failed_in_vector)
        dump_lines();
    iec_finish();
    vector_end();

    vector_begin("9.3.9 wrong data type and bad length: only the data-type warning");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = put_burst(buf, 0x15, 3, 8, true, 10);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(F.nlines == 1 && count_prefix("skipping unexpected IEC 61937 data type") == 1,
          "lines %d", F.nlines);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 an incomplete payload is kept from its preamble");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = put_burst(buf, 0x01, 1000 * 8, 1000, true, 0);
    CHECK(unwrap(buf, 500), "fallback");
    CHECK(F.nlines == 0 && IEC.carry_len == 500 && WIN.head == 0, "carry %" PRId64,
          IEC.carry_len);
    vector_end();

    vector_begin("9.3.9 a burst split across two reads is appended once, complete");
    CHECK(unwrap(buf + 500, n - 500), "fallback");
    CHECK(WIN.head == 1000 && window_payload_ok(0, 1000) && FED == INT64_C(32000000),
          "head %" PRId64, WIN.head);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 no syncword after the swap: dropped");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    n = put_burst(buf, 0x01, 100 * 8, 100, false, 10);
    CHECK(unwrap(buf, n), "fallback");
    CHECK(F.nlines == 1 && has_line(AVFAO_WARN, "discarding burst without syncframe"), "lines");
    CHECK(DROPPED == INT64_C(32000000) && FED == 0 && WIN.head == 0, "dropped %" PRId64, DROPPED);
    iec_finish();
    vector_end();

    vector_begin("9.3.9 19200 bytes with no preamble: silent, last 7 bytes kept");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    for (int i = 0; i < 19200; i++)
        buf[i] = (uint8_t)(i * 13 + 1);
    CHECK(unwrap(buf, 19200), "fallback");
    CHECK(F.nlines == 0 && IEC.carry_len == 7 && FED == 0, "carry %" PRId64, IEC.carry_len);
    CHECK(memcmp(IEC.carry, buf + 19200 - 7, 7) == 0, "kept bytes");
    iec_finish();
    vector_end();

    vector_begin("9.3.9 window overflow falls back with its own line");
    iec_begin(AVFAO_CODEC_AC3, 48000);
    WIN.capacity = 50;
    n = put_burst(buf, 0x01, 100 * 8, 100, true, 10);
    CHECK(!unwrap(buf, n), "no fallback");
    CHECK(F.nlines == 1 && has_line(AVFAO_ERR,
          "elementary stream window overflow; falling back to PCM"), "lines");
    iec_finish();
    vector_end();
}

// ----------------------------------------------- feed step and clock extras

static void test_feed_details(void)
{
    vector_begin("constants: buffer and window sizes, burst periods");
    struct avfao_iec a;
    CHECK(avfao_iec_alloc(&a, AVFAO_CODEC_EAC3, 192000) && a.carry_size == 175104 &&
          a.burst_ns == 32000000, "192 kHz E-AC-3 %" PRId64, a.carry_size);
    avfao_iec_free(&a);
    CHECK(avfao_iec_alloc(&a, AVFAO_CODEC_EAC3, 176400) && a.carry_size == 168864 &&
          a.burst_ns == 34829932, "176.4 kHz E-AC-3 %" PRId64 " %" PRId64, a.carry_size,
          a.burst_ns);
    avfao_iec_free(&a);
    CHECK(avfao_iec_alloc(&a, AVFAO_CODEC_AC3, 48000) && a.carry_size == 43776 &&
          a.burst_ns == 32000000 && a.data_type == 1 && a.burst_bytes == 6144, "48 kHz AC-3");
    avfao_iec_free(&a);
    CHECK(avfao_window_capacity(8) == 15728640, "window %" PRId64, avfao_window_capacity(8));
    vector_end();

    vector_begin("mpv's end time comes from consumed frames minus dropped duration");
    struct cx_setup s = default_setup();
    cx_begin(&s);
    // The first 100 ms read holds one burst without a syncframe: 32 ms
    // dropped, nothing fed. The second read's end time counts 100 ms
    // written minus 32 ms dropped, not the fed duration.
    use_eac3_stream(1, 1);
    F.now = SEC(5);
    F.queued = 1000000;
    avfao_cx_step(&CX);
    CHECK(F.reads >= 2, "reads %d", F.reads);
    CHECK(CX.dropped_ns >= INT64_C(32000000) && CX.fed_ns == 0, "dropped %" PRId64,
          CX.dropped_ns);
    CHECK(F.ends[0] == SEC(5) + MS(100), "first end %" PRId64, F.ends[0]);
    CHECK(F.ends[1] == SEC(5) + MS(68) + MS(100), "second end %" PRId64, F.ends[1]);
    cx_finish();
    vector_end();

    vector_begin("compressed clock: timebase first, currentTime fallback, clamped to fed");
    cx_begin(&s);
    CX.fed_ns = SEC(10);
    P.timebase_ns = SEC(3);
    P.current_valid = true;
    P.current_ns = SEC(4);
    CHECK(avfao_cx_clock(&CX) == SEC(3), "timebase");
    CHECK(avfao_cx_feed_position(&CX) == SEC(4), "later reading for the feed");
    P.timebase_valid = false;
    CHECK(avfao_cx_clock(&CX) == SEC(4), "currentTime");
    P.current_valid = false;
    CHECK(avfao_cx_clock(&CX) == 0, "neither");
    P.timebase_valid = true;
    P.timebase_ns = SEC(12);
    CHECK(avfao_cx_clock(&CX) == SEC(10), "clamped");
    P.timebase_ns = -5;
    CHECK(avfao_cx_clock(&CX) == 0, "negative");
    cx_finish();
    vector_end();

    vector_begin("feed step: status line from -1, heartbeat every 100, every 5 in detail");
    cx_begin(&s);
    F.read_limit = 0;
    P.time_control = 1;
    F.now = SEC(1000);
    clear_lines();
    avfao_cx_reset(&CX);
    avfao_cx_start(&CX);  // a new item: its first step logs from -1
    CHECK(has_line(AVFAO_V, "item status -1 -> 1, time control -1 -> 1, pos 0.000s, "
                            "fed 0.000s"), "status line");
    F.now = SEC(1010);    // past the start edge's detail window
    clear_lines();
    uint64_t first = CX.heartbeat;
    int to_hundred = (int)(100 - first % 100);
    for (int i = 0; i < to_hundred; i++)
        avfao_cx_step(&CX);
    CHECK(count_prefix("heartbeat: ") == 1, "heartbeats %d", count_prefix("heartbeat: "));
    CHECK(has_line(AVFAO_V, "heartbeat: raw pos -1.000s, clamped 0.000s, fed 0.000s, "
                            "status 1, tc 1, reader gap -1 B"), "heartbeat text");
    avfao_cx_pause(&CX, true); // a trace edge opens the detail window
    clear_lines();
    for (int i = 0; i < 10; i++)
        avfao_cx_step(&CX);
    CHECK(count_prefix("heartbeat: ") == 2, "detail heartbeats %d",
          count_prefix("heartbeat: "));
    CHECK(CX.heartbeat == first + to_hundred + 10, "counter %" PRIu64, CX.heartbeat);
    avfao_cx_fallback(&CX);
    avfao_cx_step(&CX);
    CHECK(CX.heartbeat == first + to_hundred + 10, "a step that does nothing counted");
    if (checks_failed_in_vector)
        dump_lines();
    cx_finish();
    vector_end();

    vector_begin("filling: at most 64 reads in one step");
    cx_begin(&s);
    F.now = SEC(1);
    F.queued = 100000000;
    avfao_cx_step(&CX);  // silence: reads succeed but feed nothing
    CHECK(F.reads == 64, "reads %d", F.reads);
    cx_finish();
    vector_end();

    vector_begin("loader serving: below, data, wait, beyond, finish, trim");
    host_reset();
    struct avfao_window w;
    CHECK(avfao_window_alloc(&w, avfao_window_capacity(8)), "alloc");
    w.head = 5000000;
    w.base = 1000000;
    int64_t len = 0;
    CHECK(avfao_serve_request(&HOST, &w, 999999, -1, &len) == AVFAO_SERVE_BELOW, "below");
    CHECK(has_line(AVFAO_ERR, "loader requested offset 999999 below the retained window at "
                              "1000000"), "below line");
    CHECK(avfao_serve_request(&HOST, &w, 4000000, -1, &len) == AVFAO_SERVE_DATA &&
          len == 1000000, "to end %" PRId64, len);
    CHECK(avfao_serve_request(&HOST, &w, 4000000, 4000100, &len) == AVFAO_SERVE_DATA &&
          len == 100, "bounded %" PRId64, len);
    CHECK(avfao_serve_request(&HOST, &w, 5000000, -1, &len) == AVFAO_SERVE_WAIT, "wait");
    clear_lines();
    CHECK(avfao_serve_request(&HOST, &w, 5000001, -1, &len) == AVFAO_SERVE_BEYOND, "beyond");
    CHECK(F.nlines == 1 && F.lines[0].level == AVFAO_V &&
          strstr(F.lines[0].text, "loader requested offset") == NULL, "beyond line");
    CHECK(avfao_serve_request(&HOST, &w, 4000100, 4000100, &len) == AVFAO_SERVE_FINISH, "end");
    avfao_window_trim(&w, 4000000);
    CHECK(w.base == 4000000 - 2097152, "trim %" PRId64, w.base);
    avfao_window_trim(&w, 1000);
    CHECK(w.base == 4000000 - 2097152, "trim moved back");
    avfao_window_free(&w);
    vector_end();

    vector_begin("rejection: two separate error lines, one fallback, block set");
    cx_begin(&s);
    P.failed = true;
    F.queued = 1000000;
    avfao_cx_step(&CX);
    CHECK(F.reads == 0 && P.serves == 0 && F.reloads == 1, "reads %d serves %d", F.reads,
          P.serves);
    CHECK(avfao_blocked(AVFAO_CODEC_EAC3), "block");
    avfao_cx_step(&CX);
    CHECK(F.reloads == 1 && count_text("falling back to PCM") == 1, "repeat");
    cx_finish();
    vector_end();

    vector_begin("trace edges: format and the 8 s detail window");
    host_reset();
    struct avfao_trace t = {0};
    F.now = SEC(50);
    F.latency = 0.025;
    CHECK(!avfao_in_detail_window(&HOST, &t), "window before any edge");
    avfao_trace_edge(&HOST, &t, "start-fresh", -1, -1);
    CHECK(has_line(AVFAO_V, "trace edge start-fresh: clock -0.000, fed -0.000, latency 0.025"),
          "line '%s'", F.nlines ? F.lines[0].text : "");
    F.now = SEC(58) - 1;
    CHECK(avfao_in_detail_window(&HOST, &t), "inside");
    F.now = SEC(58);
    CHECK(!avfao_in_detail_window(&HOST, &t), "outside");
    vector_end();

    vector_begin("pause and reset: timer idled, rate 0, item torn down from byte 0");
    cx_begin(&s);
    use_eac3_stream(40, 0);
    F.queued = 1000000;
    F.now = SEC(1);
    avfao_cx_step(&CX);
    CHECK(CX.fed_ns > 0 && CX.win.head > 0 && P.rate_one == 1, "fed %" PRId64, CX.fed_ns);
    F.now = SEC(2);
    avfao_cx_pause(&CX, true);
    F.now = SEC(3);
    avfao_cx_pause(&CX, false);
    CHECK(CX.st.resume_pending, "no pending resume");
    P.timer_idle = 0;
    P.rate_zero = 0;
    F.now = SEC(4);
    avfao_cx_pause(&CX, true);
    CHECK(P.timer_idle == 1 && P.rate_zero == 1 && !CX.st.resume_pending, "pause");
    avfao_cx_reset(&CX);
    CHECK(P.teardowns == 1 && !CX.item && CX.fed_ns == 0 && CX.win.head == 0, "reset");
    avfao_cx_start(&CX);
    CHECK(P.item_creates == 2 && CX.last_status == AVFAO_ITEM_READY, "new item");
    cx_finish();
    vector_end();
}

// ------------------------------------------------- review vectors

static void test_review(void)
{
    struct cx_setup s = default_setup();
    struct target_row {
        const char *name;
        int64_t timebase;
        int64_t current;
        int64_t fed;
        int64_t queued;
        bool read;
    } rows[] = {
        {"start-up target at position 0 is twice the lead: fed 16 s - 1 ns reads",
         0, 0, SEC(16) - 1, 1000000, true},
        {"start-up target at position 0 is twice the lead: fed 16 s does not",
         0, 0, SEC(16), 1000000, false},
        {"start-up target at position 0 is twice the lead: fed 9 s reads",
         0, 0, SEC(9), 1000000, true},
        {"steady target above position 0 is the lead: 1 s and fed 9 s - 1 ns reads",
         SEC(1), SEC(1), SEC(9) - 1, 1000000, true},
        {"steady target above position 0 is the lead: 1 s and fed 9 s does not",
         SEC(1), SEC(1), SEC(9), 1000000, false},
        {"fill pacing uses the later currentTime: timebase 2 s, current 5 s, fed 12 s",
         SEC(2), SEC(5), SEC(12), 1000000, true},
        {"prefetch reserve uses the feed position: timebase 1 s, current 2.5 s, fed 3 s",
         SEC(1), MS(2500), SEC(3), 0, true},
    };
    for (size_t i = 0; i < sizeof(rows) / sizeof(rows[0]); i++) {
        vector_begin(rows[i].name);
        cx_begin(&s);
        F.now = SEC(10);
        F.queued = rows[i].queued;
        F.read_limit = 0;
        P.timebase_ns = rows[i].timebase;
        P.current_valid = true;
        P.current_ns = rows[i].current;
        CX.fed_ns = rows[i].fed;
        avfao_cx_step(&CX);
        CHECK((F.reads > 0) == rows[i].read, "reads %d", F.reads);
        cx_finish();
        vector_end();
    }

    vector_begin("unbounded restart: warning, then the name, then one restart");
    pcm_begin(0, 0.2, true);
    F.now = SEC(5);
    avfao_pcm_start(&PCM);
    clear_lines();
    avfao_pcm_notification(&PCM, "AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification",
                           true, 2.0, cur_renderer());
    CHECK(R.restarts == 1, "restarts %d", R.restarts);
    CHECK(F.nlines == 3, "lines %d", F.nlines);
    CHECK(F.nlines >= 3 && F.lines[0].level == AVFAO_WARN &&
          strcmp(F.lines[0].text, "restarting due to system notification; this will "
                 "cause desync") == 0, "warning first");
    CHECK(F.nlines >= 3 && strcmp(F.lines[1].text, "notification name: "
          "AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification") == 0, "name second");
    CHECK(F.nlines >= 3 && strncmp(F.lines[2].text, "trace edge reset: clock ", 24) == 0,
          "reset third");
    CHECK(count_prefix("notification flush time") == 0, "flush line outside the bound");
    if (checks_failed_in_vector)
        dump_lines();
    vector_end();

    // mpv patch 0051: what a notification does in each transport state.
    for (int bounded = 0; bounded < 2; bounded++) {
        static const char *const note =
            "AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification";

        vector_begin(bounded ? "bounded: a restart while paused waits for the unpause"
                             : "unbounded: a restart while paused waits for the unpause");
        pcm_begin(bounded ? 4 : 0, 0.2, true);
        F.now = SEC(30);
        avfao_pcm_start(&PCM);
        avfao_pcm_pause(&PCM, true);
        struct fake_renderer *before = cur_renderer();
        int requests = before->request_when_ready;
        clear_lines();
        for (int n = 0; n < 2; n++)
            avfao_pcm_notification(&PCM, note, false, 0, cur_renderer());
        CHECK(R.restarts == 0 && cur_sync()->rate == 0, "restarted while paused");
        CHECK(before->request_when_ready == requests && !PCM.feeding, "asked for data while paused");
        CHECK(count_prefix("trace edge reset: clock ") >= 1, "stale audio not flushed");
        CHECK(count_text("restarting due to system notification; this will cause desync") == 0,
              "restart warning");
        // A pause that repeats must not lose the pending restart.
        avfao_pcm_pause(&PCM, true);
        avfao_pcm_pause(&PCM, false);
        CHECK(pcm_started() && PCM.end_ns == -1, "unpause did not start the output");
        if (bounded) {
            CHECK(PCM.feeding && cur_renderer() != before, "no fresh sink at the unpause");
        } else {
            CHECK(before->request_when_ready == requests + 1, "no data asked for at the unpause");
        }
        // Later pauses are plain again.
        struct fake_renderer *after = cur_renderer();
        requests = after->request_when_ready;
        avfao_pcm_pause(&PCM, true);
        CHECK(cur_sync()->rate == 0, "pause rate");
        avfao_pcm_pause(&PCM, false);
        CHECK(pcm_started() && cur_renderer() == after &&
              after->request_when_ready == requests, "a plain unpause restarted");
        avfao_pcm_notification(&PCM, note, false, 0, cur_renderer());
        CHECK(R.restarts == 1, "restarts while playing %d", R.restarts);
        vector_end();

        vector_begin(bounded ? "bounded: a start or unpause after the end follows notifications again"
                             : "unbounded: a start or unpause after the end follows notifications again");
        for (int unpause = 0; unpause < 2; unpause++) {
            pcm_begin(bounded ? 4 : 0, 0.2, true);
            F.now = SEC(30);
            avfao_pcm_start(&PCM);
            F.read_eof = unpause;
            if (unpause)
                avfao_pcm_feed(&PCM);
            F.read_eof = false;
            avfao_pcm_pause(&PCM, true);
            requests = cur_renderer()->request_when_ready;
            // More audio: mpv starts the output, or unpauses it where it had
            // paused it itself.
            if (unpause) {
                avfao_pcm_pause(&PCM, false);
            } else {
                avfao_pcm_start(&PCM);
            }
            CHECK(pcm_started(), "rate");
            CHECK(bounded ? PCM.feeding : cur_renderer()->request_when_ready == requests + 1,
                  "no data asked for");
            avfao_pcm_notification(&PCM, note, false, 0, cur_renderer());
            CHECK(R.restarts == 1 && pcm_started(), "restarts %d", R.restarts);
        }
        vector_end();

        vector_begin(bounded ? "bounded: no restart before the start, after a reset or at the end"
                             : "unbounded: no restart before the start, after a reset or at the end");
        pcm_begin(bounded ? 4 : 0, 0.2, true);
        F.now = SEC(30);
        avfao_pcm_notification(&PCM, note, false, 0, cur_renderer());
        CHECK(R.restarts == 0 && cur_sync()->rate == 0, "restarted before the start");
        avfao_pcm_start(&PCM);
        avfao_pcm_reset(&PCM);
        avfao_pcm_notification(&PCM, note, false, 0, cur_renderer());
        CHECK(R.restarts == 0 && cur_sync()->rate == 0, "restarted after a reset");
        // A seek while paused forgets the pending restart.
        avfao_pcm_start(&PCM);
        avfao_pcm_pause(&PCM, true);
        avfao_pcm_notification(&PCM, note, false, 0, cur_renderer());
        avfao_pcm_reset(&PCM);
        CHECK(!PCM.restart_pending, "the reset kept the pending restart");
        avfao_pcm_start(&PCM);
        F.read_eof = true;
        avfao_pcm_feed(&PCM);
        F.read_eof = false;
        clear_lines();
        double rate = cur_sync()->rate;
        avfao_pcm_notification(&PCM, note, false, 0, cur_renderer());
        CHECK(R.restarts == 0 && cur_sync()->rate == rate, "restarted at the end");
        CHECK(count_prefix("trace edge reset: clock ") == 0, "the end's queued audio was flushed");
        avfao_pcm_start(&PCM);
        avfao_pcm_notification(&PCM, note, false, 0, cur_renderer());
        CHECK(R.restarts == 1, "no restart once more data arrived");
        vector_end();
    }

    vector_begin("flush times: infinite prints inf or -inf, invalid prints nan");
    pcm_begin(4, 0.2, true);
    avfao_pcm_start(&PCM);
    clear_lines();
    // From a renderer that is not the current one, so nothing restarts.
    avfao_pcm_notification(&PCM, "n", true, INFINITY, NULL);
    avfao_pcm_notification(&PCM, "n", true, -INFINITY, NULL);
    avfao_pcm_notification(&PCM, "n", true, NAN, NULL);
    CHECK(count_text("notification flush time inf, current 0") == 1, "inf");
    CHECK(count_text("notification flush time -inf, current 0") == 1, "-inf");
    CHECK(count_text("notification flush time nan, current 0") == 1, "nan");
    CHECK(R.restarts == 0, "restarts %d", R.restarts);
    if (checks_failed_in_vector)
        dump_lines();
    vector_end();

    vector_begin("after a fallback: unpause and start still request rate 1, start makes an item");
    cx_begin(&s);
    tick(SEC(0), SEC(1));
    CHECK(P.rate_one == 1, "rate 1");
    avfao_cx_fallback(&CX);
    P.rate_one = 0;
    F.reads = 0;
    uint64_t heartbeat = CX.heartbeat;
    int armed = P.timer_armed;
    F.now = SEC(1);
    avfao_cx_pause(&CX, true);
    F.now = SEC(2);
    avfao_cx_pause(&CX, false);
    CHECK(P.rate_one == 1, "unpause rate requests %d", P.rate_one);
    CHECK(deadline_is(SEC(4)), "deadline %" PRId64, CX.st.deadline_ns);
    CHECK(CX.st.resume_pending && CX.st.resume_ns == SEC(2) &&
          CX.st.anchor_pacing_ns == 0, "resume");
    CHECK(P.timer_armed == armed + 1, "timer not armed");
    avfao_cx_start(&CX);
    CHECK(P.rate_one == 2, "start rate requests %d", P.rate_one);
    avfao_cx_reset(&CX);
    avfao_cx_start(&CX);
    CHECK(CX.item && P.item_creates == 2, "items %d", P.item_creates);
    CHECK(P.rate_one == 2, "rate requested on the new item");
    CHECK(F.reads == 0 && CX.heartbeat == heartbeat && P.serves == 0, "a step acted");
    CHECK(F.reloads == 1, "reloads %d", F.reloads);
    cx_finish();
    vector_end();

    vector_begin("unpause records the clock read after its rate-1 request");
    cx_begin(&s);
    tick(SEC(0), SEC(10));
    P.timebase_ns = SEC(5);
    F.now = SEC(1);
    avfao_cx_pause(&CX, true);
    P.clock_after_rate_set = true;
    P.clock_after_rate = SEC(7);
    clear_lines();
    F.now = SEC(2);
    avfao_cx_pause(&CX, false);
    CHECK(CX.st.resume_clock_ns == SEC(7), "recorded %" PRId64, CX.st.resume_clock_ns);
    CHECK(find_prefix("trace edge resume: clock 5.000, ") == 0, "edge before the request");
    cx_finish();
    vector_end();
}

// ------------------------------------------------------------ 9.3.10

#define STALL_WARN "compressed clock stalled at "
#define STALL_ERR "compressed clock stayed stalled; falling back to PCM"

// The stall watch's fake player: the tables above, with a loader that can
// hold a request to the end of the stream, the hold option and the reason a
// waiting player gives.
struct fake_watch {
    bool loader;            // a request to the end of the resource is pending
    int64_t loader_offset;  // its current offset
    int64_t loader_cap;     // it takes nothing at or past this offset (0: no cap)
    bool hold;
    int reason;
    // pending_events reports a system pause, or a route change, from this
    // call on (0: never).
    int pause_pending_after;
    int route_pending_after;
    int pause_pending_calls;
    // An interruption, or a route change, is posted while the watch's
    // warning or error is being logged.
    bool log_posts_pause;
    bool log_posts_route;
    bool reload_pending;    // mpv has not taken the output's reload yet
    bool eof_queued;        // mpv's queue ends with an end of file
    // drain_source(): the frames mpv still holds before its end of file, and
    // the frames reads have taken of them.
    int64_t drain_left;
    int64_t drain_given;
    // pending_events reports a time jump from this call on (0: never).
    int jump_pending_after;
    // A notification is posted while the watch's line that contains this
    // text is being logged (NULL: its warning or error).
    const char *log_posts_at;
    bool log_posts_jump;
    // Called from inside the watch's log call, for whatever else can change
    // while a line is logged.
    void (*on_log)(void);
    // The player's getters, counted. on_query runs once, straight after
    // getter number query_at has read its value: whatever can change while
    // the player is being asked.
    bool lose_item_after_read;
    int queries;
    int query_at;
    void (*on_query)(void);
    // The count of player getters when the hold, mpv's queued end of file
    // and the pending notifications were last sampled; and those three and
    // the count itself as they were at the last rate call.
    int hold_at, eof_at, pending_at;
    int rate_at, rate_hold_at, rate_eof_at, rate_pending_at;
    // Called once from inside the next rate-1 call.
    void (*on_rate)(void);
};

static struct fake_watch W;

static void wx_serve(void *ctx)
{
    P.serves++;
    if (!W.loader)
        return;
    int64_t len = 0;
    int64_t end = W.loader_cap ? W.loader_cap : -1;
    if (avfao_cx_serve_request(&CX, W.loader_offset, end, &len) == AVFAO_SERVE_DATA)
        W.loader_offset += len;
}

static void wx_query(void)
{
    W.queries++;
    if (W.on_query && W.queries == W.query_at) {
        void (*run)(void) = W.on_query;
        W.on_query = NULL;
        run();
    }
}

static bool wx_timebase(void *ctx, int64_t *ns)
{
    bool valid = cx_timebase(ctx, ns);
    wx_query();
    return valid;
}

static bool wx_current(void *ctx, int64_t *ns)
{
    bool valid = cx_current(ctx, ns);
    if (W.lose_item_after_read)
        P.current_valid = false;
    wx_query();
    return valid;
}

static int wx_status(void *ctx)
{
    int status = cx_status(ctx);
    wx_query();
    return status;
}

static int wx_time_control(void *ctx)
{
    int status = cx_time_control(ctx);
    wx_query();
    return status;
}

static void wx_set_rate(void *ctx, float rate)
{
    W.rate_at = W.queries;
    W.rate_hold_at = W.hold_at;
    W.rate_eof_at = W.eof_at;
    W.rate_pending_at = W.pending_at;
    cx_set_rate(ctx, rate);
    if (rate == 1 && W.on_rate) {
        void (*run)(void) = W.on_rate;
        W.on_rate = NULL;
        run();
    }
}

static bool wx_hold(void *ctx)
{
    W.hold_at = W.queries;
    return W.hold;
}

static int wx_reason(void *ctx)
{
    int reason = W.reason;
    wx_query();
    return reason;
}

static int wx_pending_events(void *ctx)
{
    W.pending_at = W.queries;
    W.pause_pending_calls++;
    int pending = 0;
    if (W.pause_pending_after && W.pause_pending_calls >= W.pause_pending_after)
        pending |= AVFAO_PENDING_PAUSE;
    if (W.route_pending_after && W.pause_pending_calls >= W.route_pending_after)
        pending |= AVFAO_PENDING_ROUTE;
    if (W.jump_pending_after && W.pause_pending_calls >= W.jump_pending_after)
        pending |= AVFAO_PENDING_JUMP;
    return pending;
}

// mpv's log call, during which a notification can be posted.
static void wh_log(void *ctx, enum avfao_level level, const char *fmt, va_list va)
{
    host_log(ctx, level, fmt, va);
    if (W.log_posts_at ? !strstr(F.lines[F.nlines - 1].text, W.log_posts_at)
                       : level != AVFAO_WARN && level != AVFAO_ERR)
        return;
    if (W.log_posts_pause)
        W.pause_pending_after = 1;
    if (W.log_posts_route)
        W.route_pending_after = 1;
    if (W.log_posts_jump)
        W.jump_pending_after = 1;
    if (W.on_log)
        W.on_log();
}

static bool wh_reload_pending(void *ctx)
{
    return W.reload_pending;
}

static bool wh_eof_queued(void *ctx, int64_t *queued_frames)
{
    W.eof_at = W.queries;
    *queued_frames = host_queued(ctx);
    return W.eof_queued;
}

// The fake mpv above, with the two questions the stall watch's sink asks.
static const struct avfao_host_ops whost_ops = {
    .now = host_now,
    .log = wh_log,
    .read = host_read,
    .queued_frames = host_queued,
    .stop_streaming = host_stop_streaming,
    .request_reload = host_request_reload,
    .output_latency = host_latency,
    .reload_pending = wh_reload_pending,
    .eof_queued = wh_eof_queued,
};

static const struct avfao_host WHOST = {.ops = &whost_ops, .ctx = NULL};

static const struct avfao_cx_ops wx_ops = {
    .item_create = cx_item_create,
    .item_teardown = cx_item_teardown,
    .set_rate = wx_set_rate,
    .seek_to_start = cx_seek,
    .timebase_time = wx_timebase,
    .current_time = wx_current,
    .item_status = wx_status,
    .time_control = wx_time_control,
    .failure = cx_failure,
    .serve = wx_serve,
    .reader_gap = cx_gap,
    .timer = cx_timer,
    .hold = wx_hold,
    .waiting_reason = wx_reason,
    .pending_events = wx_pending_events,
};

// Stand-ins for two mpv instances.
static const char owner_a, owner_b;

static int64_t stall_t, stall_c;
// The host time at which the preamble ended and the park was timed.
static int64_t stall_t0;
// How much of the fed duration the loader has not handed to the player.
static int64_t stall_held_back;
// Whether the last evaluations of stall_run() had the clock moving.
static bool stall_was_moving;

static void wx_begin(const struct cx_setup *s)
{
    cx_begin(s);
    memset(&W, 0, sizeof(W));
    CX.ops = &wx_ops;
    CX.host = &WHOST;
    CX.owner = &owner_a;
    stall_was_moving = false;
    // mpv's queue is full, as it is while a title plays.
    F.queued = 1 << 30;
    stall_held_back = 0;
}

// The preamble of 9.3.10 without the movement: rate 1 at 0 s, engaged at
// 0.5 s with the clock at 1 s and 9 s fed, all of it delivered, and the
// clock standing from then on. The evaluation at 0.6 s is the first
// comparison to show it standing, from which a park is timed. The watch has
// not seen the clock moving, so it is in the event wait every start begins
// with.
static void stall_begin_unmoved(const struct cx_setup *s)
{
    wx_begin(s);
    tick(SEC(0), SEC(1));
    tick_c(MS(500), SEC(9), SEC(1));
    CHECK(CX.st.deadline_cleared && P.rate_one == 1, "not engaged");
    tick_c(MS(550), SEC(9), SEC(1));
    tick_c(MS(600), SEC(9), SEC(1));
    CHECK(CX.st.watch_since_ns == MS(600) && CX.st.route_wait, "park timed from %" PRId64,
          CX.st.watch_since_ns);
    stall_t = stall_t0 = MS(600);
    stall_c = SEC(1);
    clear_lines();
}

// The preamble of 9.3.10: rate 1 at 0 s, engaged at 0.5 s with the clock at
// 0.3 s and 9 s fed, all of it delivered. The clock then moves with the host
// clock until it reads 1 s at 1.2 s, which the watch sees as moving, so the
// event wait that every start begins with is over; and then it stands. The
// evaluation at 1.3 s is the first comparison to show it standing, from
// which a park is timed.
static void stall_begin(const struct cx_setup *s)
{
    wx_begin(s);
    tick(SEC(0), SEC(1));
    tick_c(MS(500), SEC(9), MS(300));
    CHECK(CX.st.deadline_cleared && P.rate_one == 1, "not engaged");
    CHECK(CX.st.route_wait, "engagement ended the event wait");
    for (int64_t t = MS(550); t <= MS(1200); t += MS(50))
        tick_c(t, SEC(9), t - MS(200));
    CHECK(!CX.st.route_wait, "the clock was not seen moving");
    tick_c(MS(1250), SEC(9), SEC(1));
    tick_c(MS(1300), SEC(9), SEC(1));
    CHECK(CX.st.watch_since_ns == MS(1300), "park timed from %" PRId64, CX.st.watch_since_ns);
    stall_t = stall_t0 = MS(1300);
    stall_c = SEC(1);
    clear_lines();
}

// One supervision evaluation at stall_t: the fed duration `ahead` of the
// clock, and the delivered duration stall_held_back short of it.
static void stall_tick(int64_t ahead)
{
    int64_t fed = stall_c + ahead;
    // With something held back, the delivered offset stops short of the
    // write head and moves with the delivered duration.
    CX.delivered_ns = stall_held_back ? fed - stall_held_back : 0;
    CX.delivered = stall_held_back ? 1 + CX.delivered_ns / 1000000 : 0;
    CX.win.head = stall_held_back ? CX.delivered + 1 : 0;
    tick_c(stall_t, fed, stall_c);
}

// One evaluation every 50 ms for `duration`, the clock moving with the host
// clock or parked.
static void stall_run(int64_t duration, int64_t ahead, bool moving)
{
    for (int64_t d = 0; d < duration; d += MS(50)) {
        stall_t += MS(50);
        if (moving)
            stall_c += MS(50);
        stall_tick(ahead);
        stall_was_moving = moving;
    }
}

static bool stall_quiet(int rate_one)
{
    return P.rate_one == rate_one && P.seeks == 0 && P.rate_zero == 0 &&
           F.reloads == 0 && !CX.fallback && F.nlines == 0;
}

// After movement, a park is timed from the first comparison that shows the
// clock standing: up to three evaluations after the last that saw it move.
static void stall_settle(int64_t ahead)
{
    for (int n = 0; n < 3 && CX.st.watch_moving; n++)
        stall_run(MS(50), ahead, false);
    CHECK(!CX.st.watch_moving, "the park was not timed");
}

// The request comes at exactly `at` of parked evaluations and not 50 ms
// earlier; the fallback, when one is due, the same after it. After movement
// or an event the park is first timed.
static void stall_expect(int64_t request_at, int64_t fallback_after, int64_t ahead)
{
    if (stall_was_moving || CX.st.watch_moving)
        stall_settle(ahead);
    int rate = P.rate_one;
    stall_run(request_at - MS(50), ahead, false);
    CHECK(P.rate_one == rate && !CX.fallback, "early request: rate %d", P.rate_one - rate);
    stall_run(MS(50), ahead, false);
    CHECK(P.rate_one == rate + 1 && !CX.fallback, "no request: rate %d", P.rate_one - rate);
    if (fallback_after < 0)
        return;
    stall_run(fallback_after - MS(50), ahead, false);
    CHECK(P.rate_one == rate + 1 && !CX.fallback && F.reloads == 0, "early fallback");
    stall_run(MS(50), ahead, false);
    CHECK(CX.fallback && F.reloads == 1, "no fallback: reloads %d", F.reloads);
}

// Every burst of the generated stream is the same, so it can repeat.
static void stall_loop_stream(void)
{
    F.source_pos %= 24576;
}

// A playing item fed from an endless E-AC-3 stream, driven by feed steps,
// with the loader taking everything that is written.
static void stall_steps_begin(const struct cx_setup *s)
{
    wx_begin(s);
    use_eac3_stream(48, 0);
    F.on_read = stall_loop_stream;
    W.loader = true;
}

// mpv's queue at the end of a stream: each read returns what it asked for
// from what is left (W.drain_left frames), and the read that empties it
// returns the rest and reports the end of file. The watch makes no such read.
static void drain_source(void)
{
    stall_loop_stream();
    int asked = F.last_frames;
    int given = W.drain_left < asked ? (int)W.drain_left : asked;
    F.read_eof = W.drain_left <= asked;
    W.drain_left -= given;
    W.drain_given += given;
    F.read_limit = given;
}

// One feed step every 50 ms for `duration`. A moving clock follows the host
// clock up to the fed duration, as a playing AVPlayer's does.
static void stall_steps(int64_t duration, bool moving)
{
    for (int64_t d = 0; d < duration; d += MS(50)) {
        F.now += MS(50);
        if (moving) {
            int64_t c = P.timebase_ns + MS(50);
            P.timebase_ns = c < CX.fed_ns ? c : CX.fed_ns;
        }
        avfao_cx_step(&CX);
    }
}

// A stream whose bursts differ in size, made as it is read: each new burst
// takes the payload size current at the time, and every end offset in the
// elementary stream is kept, so a test knows exactly how much audio any
// stream offset holds.
#define VBR_WINDOW 8
#define VBR_MAX 8192
static uint8_t vbr_buf[24576 * VBR_WINDOW];
static int vbr_payload;
static int vbr_made;
static int64_t vbr_end[VBR_MAX];    // stream offset at which burst n ends

static void vbr_make(int slot)
{
    put_burst(vbr_buf + (size_t)slot * 24576, 0x15, vbr_payload, vbr_payload, true,
              24576 - 8 - vbr_payload);
    if (vbr_made < VBR_MAX) {
        vbr_end[vbr_made] = (vbr_made ? vbr_end[vbr_made - 1] : 0) + vbr_payload;
        vbr_made++;
    }
}

static void vbr_on_read(void)
{
    int done = (int)(F.source_pos / 24576);
    if (!done)
        return;
    memmove(vbr_buf, vbr_buf + (size_t)done * 24576, (size_t)(VBR_WINDOW - done) * 24576);
    F.source_pos -= (size_t)done * 24576;
    for (int slot = VBR_WINDOW - done; slot < VBR_WINDOW; slot++)
        vbr_make(slot);
}

// The duration of the whole bursts that end at or below a stream offset.
static int64_t vbr_duration(int64_t offset)
{
    int n = 0;
    while (n < vbr_made && vbr_end[n] <= offset)
        n++;
    return n * CX.iec.burst_ns;
}

static void vbr_begin(const struct cx_setup *s, int payload)
{
    wx_begin(s);
    vbr_payload = payload;
    vbr_made = 0;
    for (int slot = 0; slot < VBR_WINDOW; slot++)
        vbr_make(slot);
    F.source = vbr_buf;
    F.source_len = sizeof(vbr_buf);
    F.source_pos = 0;
    F.on_read = vbr_on_read;
    W.loader = true;
}

// After movement, feed steps with the clock standing until the park is
// timed: the first comparison that shows the clock standing.
static void stall_steps_settle(void)
{
    for (int n = 0; n < 3 && CX.st.watch_moving; n++)
        stall_steps(MS(50), false);
    CHECK(!CX.st.watch_moving, "the park was not timed");
}

// One feed step every 50 ms; a moving clock plays what the loader has handed
// over and no further.
static void vbr_steps(int64_t duration, bool moving)
{
    for (int64_t d = 0; d < duration; d += MS(50)) {
        F.now += MS(50);
        if (moving) {
            int64_t c = P.timebase_ns + MS(50);
            int64_t limit = avfao_cx_delivered(&CX);
            P.timebase_ns = c < limit ? c : limit;
        }
        avfao_cx_step(&CX);
    }
}

// What can change while one of the watch's lines is being logged.
static void on_log_hold(void)
{
    W.hold = true;
}

static void on_log_playing(void)
{
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
}

static void on_log_playing_and_on(void)
{
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
    P.timebase_ns += MS(50);
}

static void on_log_one_ms(void)
{
    stall_c += MS(1);
    P.timebase_ns = stall_c;
    W.on_log = NULL;
}

static void on_log_eof_queued(void)
{
    W.eof_queued = true;
    F.read_limit = 0;
    F.read_eof = true;
    W.on_log = NULL;
}

// The commit step's player getters, one after another: `commit_change`
// happens during number `commit_k` of those that follow the line being
// logged.
static void (*commit_change)(void);
static int commit_k;
static int commit_logged_at;

static void on_log_arm_query(void)
{
    commit_logged_at = W.queries;
    W.query_at = W.queries + commit_k;
    W.on_query = commit_change;
    W.on_log = NULL;
}

static void change_hold(void)
{
    W.hold = true;
}

// A player getter that takes 300 ms, longer than the gap the watch allows
// between comparisons.
static void change_slow_read(void)
{
    F.now += MS(300);
    stall_t += MS(300);
}

// A player getter that takes 100 ms, well within the gap.
static void change_read_takes_100ms(void)
{
    F.now += MS(100);
    stall_t += MS(100);
}

static void change_eof_queued(void)
{
    W.eof_queued = true;
}

static void change_pause_pending(void)
{
    W.pause_pending_after = 1;
}

static void change_route_pending(void)
{
    W.route_pending_after = 1;
}

static void change_jump_pending(void)
{
    W.jump_pending_after = 1;
}

static void change_waiting(void)
{
    P.time_control = AVFAO_TIME_CONTROL_WAITING;
}

static void test_stall(void)
{
    struct cx_setup s = default_setup();

    vector_begin("9.3.10 S1 parked with audio delivered: rate 1 again at 2 s, once, and it recovers");
    stall_begin(&s);
    stall_run(MS(1950), SEC(8), false);
    CHECK(stall_quiet(1), "something before 2 s: rate %d, lines %d", P.rate_one, F.nlines);
    stall_run(MS(50), SEC(8), false);
    CHECK(P.rate_one == 2, "rate requests at 2 s: %d", P.rate_one);
    CHECK(has_line(AVFAO_WARN, "compressed clock stalled at 1.000s, delivered 9.000s, "
                   "fed 9.000s, time control 0, waiting reason 0; requesting rate 1 again"),
          "stall line missing");
    CHECK(F.nlines == 1 && P.seeks == 0 && P.rate_zero == 0, "more than the request");
    stall_run(MS(300), SEC(8), false);
    stall_run(SEC(30), SEC(8), true);
    CHECK(P.rate_one == 2 && F.nlines == 1, "after recovery: rate %d, lines %d",
          P.rate_one, F.nlines);
    CHECK(P.seeks == 0 && P.rate_zero == 0 && F.reloads == 0 && !CX.fallback, "fallback");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S2 each park gets its own single request");
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    stall_run(SEC(5), SEC(8), true);
    CHECK(P.rate_one == 2, "first park: %d", P.rate_one);
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(5), SEC(8), true);
    CHECK(P.rate_one == 3 && count_prefix(STALL_WARN) == 2, "second park: %d", P.rate_one);
    CHECK(P.seeks == 0 && F.reloads == 0 && !CX.fallback, "fallback");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S3 still parked 2 s after the request: fallback, exactly once");
    stall_begin(&s);
    int idle = P.timer_idle;
    stall_expect(SEC(2), SEC(2), SEC(8));
    CHECK(has_line(AVFAO_ERR, STALL_ERR) && count_text(STALL_ERR) == 1, "error line");
    CHECK(find_prefix(STALL_WARN) == 0 && find_text(STALL_ERR) == 1 && F.nlines == 2,
          "lines %d", F.nlines);
    CHECK(avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3) &&
          !avfao_block_recorded(&owner_a, AVFAO_CODEC_AC3), "block");
    CHECK(P.rate_zero == 1 && P.timer_idle == idle + 1 && P.seeks == 0, "fallback calls");
    stall_run(SEC(60), SEC(8), false);
    CHECK(F.reloads == 1 && P.rate_one == 2 && P.rate_zero == 1 && F.nlines == 2,
          "after the fallback: reloads %d, rate %d", F.reloads, P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S4 paused while parked: nothing");
    stall_begin(&s);
    stall_run(SEC(1), SEC(8), false);
    F.now = stall_t;
    avfao_cx_pause(&CX, true);
    clear_lines();
    P.rate_calls = P.rate_zero = 0;
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_calls == 0 && P.seeks == 0 && F.reloads == 0 && !CX.fallback &&
          F.nlines == 0, "calls %d, lines %d", P.rate_calls, F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S5 an unpause restarts the watch from its own request, and is an event: no fallback until the clock has been seen moving");
    stall_begin(&s);
    stall_run(MS(1900), SEC(8), false);
    F.now = stall_t;
    avfao_cx_pause(&CX, true);
    F.now = stall_t += SEC(20);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    CHECK(P.rate_one == 2 && CX.st.route_wait, "the unpause's request: %d", P.rate_one);
    clear_lines();
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(10), SEC(8), false);
    CHECK(P.rate_one == 3 && count_prefix(STALL_WARN) == 1 && count_text(STALL_ERR) == 0 &&
          !CX.fallback, "after the unpause: rate %d", P.rate_one);
    // The clock is seen moving, and stands again: an ordinary park.
    stall_run(SEC(1), SEC(8), true);
    CHECK(!CX.st.route_wait, "the wait outlived the movement");
    stall_expect(SEC(2), SEC(2), SEC(8));
    CHECK(P.rate_one == 4 && count_prefix(STALL_WARN) == 2 && count_text(STALL_ERR) == 1,
          "lines");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S5b a pause too short to be a gap, and a start without a reset: each times the park again");
    stall_begin(&s);
    stall_run(MS(1900), SEC(8), false);
    F.now = stall_t;
    avfao_cx_pause(&CX, true);
    F.now = stall_t += MS(200);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 0, "the unpause: rate %d", P.rate_one);
    stall_expect(SEC(2), -1, SEC(8));
    CHECK(P.rate_one == 3 && count_prefix(STALL_WARN) == 1, "rate %d", P.rate_one);
    cx_finish();
    stall_begin(&s);
    stall_run(MS(1900), SEC(8), false);
    // mpv starts the output again after an underrun, with no reset.
    F.now = stall_t;
    F.read_limit = 0;
    avfao_cx_start(&CX);
    F.read_limit = -1;
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 0, "the start: rate %d", P.rate_one);
    stall_expect(SEC(2), -1, SEC(8));
    CHECK(P.rate_one == 3 && count_prefix(STALL_WARN) == 1, "rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S6 end of file with the tail delivered: rate 1 once, never the fallback");
    stall_begin(&s);
    CX.eof = true;
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1 && F.nlines == 1,
          "more than one request: rate %d, lines %d", P.rate_one, F.nlines);
    CHECK(F.reloads == 0 && !CX.fallback && P.rate_zero == 0 && P.seeks == 0, "fallback");
    cx_finish();
    stall_begin(&s);
    CX.eof = true;
    stall_run(SEC(60), 0, false);
    CHECK(stall_quiet(1), "drained: rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S6b mpv holds less than one read (a slow source): rate 1 once, no fallback until it has one");
    stall_begin(&s);
    F.queued = CX.read_frames - 1;
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one == 2 && F.nlines == 1 && F.reloads == 0 && !CX.fallback,
          "rate %d, lines %d, reloads %d", P.rate_one, F.nlines, F.reloads);
    // A whole read queued again: the park is long past its second stall time.
    F.queued = CX.read_frames;
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 2, "no fallback with data queued");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S6c the end of file queued in mpv behind a full lead, parked: rate 1 once and nothing else, no read and no fallback; audio queued behind the end of file makes the park an ordinary one");
    stall_begin(&s);
    // A full lead, so the sink is not reading: it has not seen the end of
    // file itself, and mpv still holds more than one read.
    F.queued = CX.carrier_rate / 2;
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    // A read, if the watch made one, would run into the end of file.
    F.read_limit = 0;
    F.read_eof = true;
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one == 2 && F.nlines == 1 && count_prefix(STALL_WARN) == 1 && F.reloads == 0 &&
          !CX.fallback && F.reads == 0 && !CX.eof && F.stop_streaming == 0,
          "rate %d, lines %d, reloads %d, reads %d", P.rate_one, F.nlines, F.reloads, F.reads);
    cx_finish();
    // A following file's audio is queued behind the end of file (gapless, no
    // video) a second after the request: the stream goes on, the request
    // was made in this park, and the park is an ordinary one.
    stall_begin(&s);
    F.queued = CX.carrier_rate / 2;
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(1), SEC(8), false);
    W.eof_queued = false;
    stall_run(MS(950), SEC(8), false);
    CHECK(!CX.fallback && F.reads == 0, "early: reads %d", F.reads);
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 2 && F.reads == 0,
          "no fallback with a successor");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S6e one request at the end of a stream, whatever times the park again (a route change, a player that says it is playing and then stops saying so, a hold, a clock that stirs), and never a read or a fallback; the next title's own tail gets its own request");
    // A route change after the request.
    stall_begin(&s);
    F.queued = CX.carrier_rate / 2;
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    F.read_limit = 0;
    F.read_eof = true;
    stall_run(SEC(60), SEC(8), false);
    CHECK(F.reads == 0 && !CX.eof && P.rate_one == 2 && !CX.fallback && F.nlines == 1,
          "after a route change: reads %d, rate %d", F.reads, P.rate_one);
    // The new route plays: the tail is heard, and nothing was cut.
    stall_run(SEC(1), SEC(7), true);
    CHECK(!CX.st.route_wait && F.reads == 0 && P.rate_one == 2, "the route wait stayed");
    cx_finish();
    // A player that says it is playing, and then no longer does.
    stall_begin(&s);
    F.queued = CX.carrier_rate / 2;
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
    F.read_limit = 0;
    F.read_eof = true;
    stall_run(SEC(60), SEC(8), false);
    P.time_control = 0;
    stall_run(SEC(60), SEC(8), false);
    CHECK(F.reads == 0 && !CX.eof && P.rate_one == 2 && !CX.fallback && F.nlines == 1,
          "after a player that said it was playing: reads %d, rate %d", F.reads, P.rate_one);
    cx_finish();
    // A hold set and let go after the request.
    stall_begin(&s);
    F.queued = CX.carrier_rate / 2;
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    W.hold = true;
    stall_run(SEC(10), SEC(8), false);
    W.hold = false;
    F.read_limit = 0;
    F.read_eof = true;
    stall_run(SEC(60), SEC(8), false);
    CHECK(F.reads == 0 && !CX.eof && P.rate_one == 2 && count_prefix(STALL_WARN) == 1 &&
          !CX.fallback && CX.st.route_wait,
          "after a hold: reads %d, rate %d", F.reads, P.rate_one);
    cx_finish();
    // The clock changes once after the request (20 ms in one comparison) and
    // stands again: the park is timed again, and has no request of its own;
    // the stream's one request has been made, so nothing follows.
    stall_begin(&s);
    F.queued = CX.carrier_rate / 2;
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(1), SEC(8), false);
    stall_c += MS(20);
    stall_run(MS(50), SEC(8) - MS(20), false);
    CHECK(!CX.st.watch_requested && CX.st.watch_moving && CX.st.watch_end_requested,
          "the change did not restart the park");
    F.read_limit = 0;
    F.read_eof = true;
    stall_run(SEC(60), SEC(8) - MS(20), false);
    CHECK(F.reads == 0 && !CX.eof && P.rate_one == 2 && count_prefix(STALL_WARN) == 1 &&
          !CX.fallback && !CX.st.watch_requested,
          "after motion: reads %d, rate %d", F.reads, P.rate_one);
    cx_finish();
    // The tail plays on after the request, for long enough to be seen
    // moving, and parks again: the player played, so this park at the end
    // of the stream has a request of its own.
    stall_begin(&s);
    F.queued = CX.carrier_rate / 2;
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(1), SEC(8), true);
    CHECK(!CX.st.watch_end_requested, "the request stood after the clock was seen moving");
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one == 3 && !CX.fallback && F.reloads == 0 && F.reads == 0,
          "after the tail played on: rate %d", P.rate_one);
    cx_finish();
    // The next title's audio is queued behind the end of file and plays on
    // the same item, and its own tail parks: the first title's request does
    // not stand in the way of this one's.
    stall_begin(&s);
    F.queued = CX.carrier_rate / 2;
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    W.eof_queued = false;
    stall_run(SEC(5), SEC(8), true);
    CHECK(!CX.st.watch_end_requested && P.rate_one == 2, "the first tail's request stood");
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one == 3 && !CX.fallback && F.reads == 0 && F.reloads == 0,
          "the second tail: rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S6f the request made at the end of a stream never stands for a later park's: the player resumes briefly and stops again, audio is then queued behind the end of file, and the new park makes its own request before any fallback");
    for (int resumed = 50; resumed <= 450; resumed += 100) {
        stall_begin(&s);
        F.queued = CX.carrier_rate / 2;
        W.eof_queued = true;
        stall_expect(SEC(2), -1, SEC(8));
        // The player resumes, for less than the half second that would show
        // it moving, and stops again.
        stall_run(MS(resumed), SEC(8), true);
        CHECK(CX.st.watch_end_requested && !CX.st.watch_requested,
              "resumed %d ms: the park was not timed again", resumed);
        // The second park, still at the end of the stream: no second
        // request, and nothing else.
        stall_run(MS(2500), SEC(8), false);
        CHECK(P.rate_one == 2 && !CX.fallback && !CX.st.watch_requested,
              "resumed %d ms: rate %d in the second park", resumed, P.rate_one);
        // A following file's audio is queued: the stream no longer ends.
        // The park is past its stall time and has no request of its own, so
        // the request comes first, and no fallback with it.
        W.eof_queued = false;
        stall_run(MS(50), SEC(8), false);
        CHECK(P.rate_one == 3 && !CX.fallback && F.reloads == 0 &&
              count_prefix(STALL_WARN) == 2 && count_text(STALL_ERR) == 0,
              "resumed %d ms: rate %d, fallback %d when the stream went on", resumed,
              P.rate_one, CX.fallback);
        // The fallback a stall time after that request, and not before.
        stall_run(MS(1950), SEC(8), false);
        CHECK(!CX.fallback && F.reloads == 0, "resumed %d ms: early fallback", resumed);
        stall_run(MS(50), SEC(8), false);
        CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 3,
              "resumed %d ms: no fallback after the park's own request", resumed);
        cx_finish();
    }
    // The stream's one request is forgotten once the stream goes on: when it
    // ends again, with no playback seen in between, a park there gets a
    // request.
    stall_begin(&s);
    F.queued = CX.carrier_rate / 2;
    W.eof_queued = true;
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(MS(100), SEC(8), true);
    stall_run(MS(2500), SEC(8), false);
    W.eof_queued = false;
    stall_run(MS(50), SEC(8), false);
    CHECK(P.rate_one == 3 && !CX.st.watch_end_requested, "the stream went on: rate %d",
          P.rate_one);
    // A second later the stream ends again, and the clock stirs once more.
    stall_run(SEC(1), SEC(8), false);
    W.eof_queued = true;
    stall_run(MS(100), SEC(8), true);
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one == 4 && !CX.fallback && F.reloads == 0, "the second end: rate %d",
          P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S6d one request for an end-of-file park, across route windows and a hold");
    stall_begin(&s);
    CX.eof = true;
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(SEC(50), SEC(8), false);
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1, "requests %d", P.rate_one - 1);
    W.hold = true;
    stall_run(SEC(5), SEC(8), false);
    W.hold = false;
    stall_run(SEC(50), SEC(8), false);
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1 && !CX.fallback,
          "requests after the hold %d", P.rate_one - 1);
    // The same with the end of file only queued in mpv.
    cx_finish();
    stall_begin(&s);
    W.eof_queued = true;
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(SEC(50), SEC(8), false);
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1 && !CX.fallback,
          "queued: requests %d", P.rate_one - 1);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S7 a starving source: the clock at the delivered duration is not a stall");
    stall_begin(&s);
    stall_run(SEC(60), 0, false);
    CHECK(stall_quiet(1), "nothing queued: rate %d, lines %d", P.rate_one, F.nlines);
    stall_run(SEC(60), SEC(1) - 1, false);
    CHECK(stall_quiet(1), "1 s - 1 ns queued: rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S8 the park is timed from when a second is queued again");
    stall_begin(&s);
    stall_held_back = MS(7800);
    stall_run(SEC(60), SEC(8), false);
    int64_t before_recovery = CX.delivered;
    // The first recovered delivery restarts the park one evaluation later.
    stall_held_back = SEC(7);
    stall_expect(MS(2050), -1, SEC(8));
    CHECK(CX.delivered > before_recovery && count_prefix(STALL_WARN) == 1,
          "expected one request after the delivered offset grew");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S9 a seek mid-park (reset, start): the new item starts clean");
    stall_begin(&s);
    stall_run(SEC(3), SEC(8), false);
    CHECK(P.rate_one == 2 && CX.st.watch_requested, "no request before the seek");
    F.now = stall_t;
    avfao_cx_reset(&CX);
    P.timebase_ns = 0;
    F.read_limit = 0;
    avfao_cx_start(&CX);
    F.read_limit = -1;
    CHECK(!CX.st.watch_requested && !CX.st.deadline_cleared && !CX.st.watch_clock_known &&
          !CX.st.watch_timebase.known && CX.st.watch_since_ns == 0 &&
          !CX.st.watch_end_requested, "state kept");
    clear_lines();
    P.rate_one = P.rate_zero = P.rate_calls = 0;
    // The new item is under start-up supervision again: its clock sits at 0
    // for 1.9 s, past what would have been the old park's fallback.
    stall_c = 0;
    stall_run(MS(50), SEC(1), false);
    CHECK(P.rate_one == 1, "row 2 on the new item: %d", P.rate_one);
    stall_run(MS(1850), SEC(8), false);
    CHECK(P.rate_one == 1 && P.seeks == 0 && !CX.fallback && F.nlines == 0,
          "start-up changed: rate %d, seeks %d", P.rate_one, P.seeks);
    stall_run(MS(50), SEC(8), true);
    CHECK(CX.st.deadline_cleared && count_prefix("compressed clock engaged after") == 1,
          "not engaged");
    stall_expect(SEC(2), -1, SEC(8));
    CHECK(count_prefix(STALL_WARN) == 1, "the new item's own request");
    CHECK(F.reloads == 0 && !CX.fallback && P.seeks == 0, "fallback");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S9b a seek inside a route window, late in a session: the window keeps its own end");
    stall_begin(&s);
    // The process has been running for half an hour.
    F.now = stall_t += SEC(1800);
    stall_run(MS(50), SEC(8), true);
    int64_t t0 = stall_t;
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(SEC(2) + MS(150), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1, "no request in the window");
    stall_run(SEC(1), SEC(8), false);
    // A seek: reset and start, then the new item engages and parks again.
    F.now = stall_t;
    avfao_cx_reset(&CX);
    P.timebase_ns = 0;
    F.read_limit = 0;
    avfao_cx_start(&CX);
    F.read_limit = -1;
    stall_c = 0;
    stall_run(MS(50), SEC(1), false);
    stall_run(MS(1850), SEC(8), false);
    stall_run(MS(50), SEC(8), true);
    CHECK(CX.st.deadline_cleared, "not engaged");
    // The window began at the route change and ends 15 s after it, not half
    // an hour later: its next request comes in the next window.
    stall_run(t0 + SEC(19) - stall_t, SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 2 && !CX.fallback, "the next window: %d requests",
          count_prefix(STALL_WARN));
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S9c a pause before engagement after a seek preserves the spent route window");
    stall_begin(&s);
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(SEC(3), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1, "no first request");
    avfao_cx_reset(&CX);
    stall_c = P.timebase_ns = 0;
    F.read_limit = 0;
    avfao_cx_start(&CX);
    stall_run(MS(200), SEC(1), false);
    CHECK(CX.st.rate_requested && !CX.st.deadline_cleared, "expected start-up");
    avfao_cx_pause(&CX, true);
    F.now = stall_t += SEC(60);
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    stall_run(MS(50), SEC(8), true);
    stall_run(MS(2150), SEC(8), false);
    CHECK(CX.st.deadline_cleared && count_prefix(STALL_WARN) == 1 && !CX.fallback,
          "requests after 5.4 active seconds: %d", count_prefix(STALL_WARN));
    stall_run(MS(11550), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1, "early second request");
    stall_run(MS(50), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 2 && !CX.fallback, "next window missed its request");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S10 a speed change replaces the AO mid-park: nothing carries over");
    stall_begin(&s);
    stall_run(SEC(3), SEC(8), false);
    CHECK(P.rate_one == 2, "no request before the change");
    F.now = stall_t;
    avfao_cx_reset(&CX);
    avfao_cx_close(&CX);
    cx_finish();
    CHECK(F.reloads == 0 && !avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3),
          "the old AO fell back");
    stall_begin(&s);
    stall_run(SEC(30), SEC(8), true);
    stall_run(MS(1950), SEC(8), false);
    CHECK(stall_quiet(1), "new AO: rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S11 evaluations more than 1 s apart are not one park");
    stall_begin(&s);
    for (int i = 1; i <= 10; i++)
        tick_c(stall_t0 + i * (SEC(1) + 1), SEC(9), SEC(1));
    tick_c(SEC(600), SEC(9), SEC(1));
    tick_c(SEC(3600), SEC(9), SEC(1));
    CHECK(stall_quiet(1), "rate %d, lines %d", P.rate_one, F.nlines);
    // Exactly 1 s apart still is one.
    tick_c(SEC(3601), SEC(9), SEC(1));
    CHECK(stall_quiet(1), "after 1 s");
    tick_c(SEC(3602), SEC(9), SEC(1));
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1, "after 2 s: %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S12 ordinary grace 5: request at 5 s, fallback at 10 s");
    s.grace = 5;
    stall_begin(&s);
    stall_expect(SEC(5), SEC(5), SEC(8));
    cx_finish();
    vector_end();
    s = default_setup();

    vector_begin("9.3.10 S13 ordinary grace 1 (Vivid's AirPlay value): still 2 s and 4 s");
    s.grace = 1;
    s.first_grace = 0.25;
    stall_begin(&s);
    stall_expect(SEC(2), SEC(2), SEC(8));
    cx_finish();
    vector_end();
    s = default_setup();

    vector_begin("9.3.10 S14 a clock creeping 1 ns a step, forwards or backwards, is parked: each action on time");
    for (int dir = 1; dir >= -1; dir -= 2) {
        stall_begin(&s);
        for (int i = 1; i <= 39; i++)
            tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1) + dir * i);
        CHECK(stall_quiet(1), "%d: early: rate %d, lines %d", dir, P.rate_one, F.nlines);
        tick_c(stall_t0 + SEC(2), SEC(9), SEC(1) + dir * 40);
        CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1 && !CX.fallback,
              "%d: creeping: rate %d", dir, P.rate_one);
        for (int i = 41; i <= 79; i++)
            tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1) + dir * i);
        CHECK(!CX.fallback && P.rate_one == 2, "%d: early fallback", dir);
        tick_c(stall_t0 + SEC(4), SEC(9), SEC(1) + dir * 80);
        CHECK(CX.fallback && F.reloads == 1, "%d: no fallback while creeping", dir);
        cx_finish();
    }
    vector_end();

    vector_begin("9.3.10 S14b a tenth of real time is a change, less is not; a clock that gains a millisecond or more in a comparison is not still");
    // 0.26 and 0.12 of real time: changed at every comparison, never parked.
    for (int n = 0; n < 2; n++) {
        stall_begin(&s);
        for (int i = 1; i <= 400; i++)
            tick_c(stall_t0 + i * MS(50), SEC(9) + i * MS(13), SEC(1) + i * MS(n ? 6 : 13));
        CHECK(stall_quiet(1), "%s: rate %d, lines %d", n ? "0.12x" : "0.26x", P.rate_one,
              F.nlines);
        cx_finish();
    }
    // 0.08 of real time: not a change, so the request comes; not still
    // either, so nothing can follow it.
    stall_begin(&s);
    for (int i = 1; i <= 39; i++)
        tick_c(stall_t0 + i * MS(50), SEC(9) + i * MS(4), SEC(1) + i * MS(4));
    CHECK(stall_quiet(1), "0.08x: early: rate %d", P.rate_one);
    tick_c(stall_t0 + SEC(2), SEC(9) + 40 * MS(4), SEC(1) + 40 * MS(4));
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1, "0.08x: rate %d", P.rate_one);
    for (int i = 41; i <= 1240; i++)
        tick_c(stall_t0 + i * MS(50), SEC(9) + i * MS(4), SEC(1) + i * MS(4));
    CHECK(!CX.fallback && F.reloads == 0 && P.rate_one == 2 && F.nlines == 1,
          "0.08x: rate %d, fallback %d", P.rate_one, CX.fallback);
    cx_finish();
    // 49 ms in one step after the request, then standing: a change. The park
    // starts again at the first comparison that shows the clock standing,
    // with a request of its own, and the fallback a stall time after that.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2, "no request");
    stall_c += MS(49);
    stall_run(MS(50), SEC(8) - MS(49), false);
    CHECK(!CX.st.watch_requested && CX.st.watch_moving, "49 ms: no change seen");
    stall_run(MS(100), SEC(8) - MS(49), false);
    CHECK(CX.st.watch_since_ns == stall_t && !CX.st.watch_moving, "49 ms: park not timed");
    stall_run(MS(1950), SEC(8) - MS(49), false);
    CHECK(P.rate_one == 2 && !CX.fallback, "49 ms: early second request");
    stall_run(MS(50), SEC(8) - MS(49), false);
    CHECK(P.rate_one == 3 && !CX.fallback, "49 ms: no second request: rate %d", P.rate_one);
    stall_run(MS(1950), SEC(8) - MS(49), false);
    CHECK(!CX.fallback, "49 ms: early fallback");
    stall_run(MS(50), SEC(8) - MS(49), false);
    CHECK(CX.fallback && F.reloads == 1, "49 ms: no fallback");
    cx_finish();
    // 4 ms after the request, then standing: less than a tenth of the host
    // time at either reading, so not a change, and the park and its request
    // stand; not still, so the clock has to stand for the stall time from
    // the comparison that shows it before the fallback.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2, "no request");
    stall_c += MS(4);
    stall_run(MS(100), SEC(8) - MS(4), false);
    CHECK(CX.st.watch_requested && CX.st.watch_timebase.still_ns == stall_t,
          "4 ms: taken for a change, or for still");
    stall_run(MS(1950), SEC(8) - MS(4), false);
    CHECK(!CX.fallback && P.rate_one == 2, "4 ms: early fallback");
    stall_run(MS(50), SEC(8) - MS(4), false);
    CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 2, "4 ms: no fallback");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S14c a gain of less than a millisecond is not motion, however close together the readings");
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2, "no request");
    // A feed step 2 microseconds after the last, the clock a microsecond on:
    // half real time, and no sign that anything plays.
    stall_t += 2000;
    stall_c += 1000;
    stall_tick(SEC(8));
    CHECK(CX.st.watch_requested, "a microsecond taken for a change");
    stall_run(SEC(2) - MS(50), SEC(8), false);
    CHECK(!CX.fallback, "early fallback");
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 2, "no fallback: rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 S15 Vivid's AirPlay options: slow start, recovery seek and slow resume as before");
    s.grace = 1;
    s.first_grace = 0.25;
    s.anchor_start = s.anchor_resume = true;
    s.initial_mode = true;
    wx_begin(&s);
    stall_t = 0;
    stall_c = 0;
    tick(SEC(0), SEC(1));
    stall_run(MS(250), SEC(2), false);
    CHECK(P.rate_one == 2 && P.seeks == 1, "recovery seek at 0.25 s: seeks %d", P.seeks);
    // The clock moves 0.85 s after the seek, as measured on HomePods.
    stall_run(MS(800), SEC(16), false);
    CHECK(P.rate_one == 2 && P.seeks == 1 && !CX.fallback, "before engagement");
    stall_run(SEC(30), SEC(8), true);
    CHECK(count_prefix("compressed clock engaged after 1.100 s, seeked 1") == 1, "engaged");
    F.now = stall_t;
    avfao_cx_pause(&CX, true);
    F.now = stall_t += SEC(60);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    // Three times the measured 0.6 s before the clock moves again.
    stall_run(MS(1900), SEC(8), false);
    stall_run(SEC(30), SEC(8), true);
    CHECK(P.rate_one == 3 && P.seeks == 1, "rate %d, seeks %d", P.rate_one, P.seeks);
    CHECK(count_prefix(STALL_WARN) == 0 && count_text(STALL_ERR) == 0 && F.reloads == 0 &&
          !CX.fallback, "the stall watch acted");
    cx_finish();
    vector_end();
    s = default_setup();

    vector_begin("9.3.10 T1 a recovery that begins at the 4 s deadline: the fallback waits, and is not needed");
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    stall_run(MS(1950), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback, "before the deadline");
    // The evaluation at the deadline: 30 ms gained, and the player says it
    // is playing.
    stall_t += MS(50);
    stall_c += MS(30);
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
    stall_tick(SEC(8));
    CHECK(!CX.fallback && F.reloads == 0 && P.rate_zero == 0, "fell back on a recovering player");
    stall_run(SEC(30), SEC(8), true);
    stall_run(MS(1950), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback && F.reloads == 0 && F.nlines == 1,
          "rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    // The same with only the clock to go by: 30 ms, time control still 0.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    stall_run(MS(1950), SEC(8), false);
    stall_t += MS(50);
    stall_c += MS(30);
    stall_tick(SEC(8));
    CHECK(!CX.fallback, "fell back on 30 ms of movement");
    stall_run(SEC(5), SEC(8), true);
    CHECK(P.rate_one == 2 && !CX.fallback && F.reloads == 0, "after the recovery");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 T2 a recovery that begins at the 2 s deadline: no request");
    stall_begin(&s);
    stall_run(MS(1950), SEC(8), false);
    stall_t += MS(50);
    stall_c += MS(30);
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
    stall_tick(SEC(8));
    stall_run(SEC(30), SEC(8), true);
    CHECK(stall_quiet(1), "rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 T3 a player that says it is playing while its clock creeps or stands: nothing; once it stops saying so, the request, then the fallback");
    stall_begin(&s);
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
    for (int i = 1; i <= 1250; i++)
        tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1) + i);
    CHECK(stall_quiet(1), "creeping: acted on a player that reports playing: rate %d",
          P.rate_one);
    // It stops saying so, still creeping: the request at once, the park
    // being long past its stall time, and the fallback a stall time later.
    P.time_control = 0;
    tick_c(stall_t0 + 1251 * MS(50), SEC(9), SEC(1) + 1251);
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1 && !CX.fallback,
          "creeping: no request once it stopped reporting playing");
    for (int i = 1252; i <= 1290; i++)
        tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1) + i);
    CHECK(!CX.fallback, "creeping: early fallback");
    tick_c(stall_t0 + 1291 * MS(50), SEC(9), SEC(1) + 1291);
    CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 2, "creeping: no fallback");
    cx_finish();
    stall_begin(&s);
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
    stall_run(SEC(60), SEC(8), false);
    CHECK(stall_quiet(1), "standing: acted on a player that reports playing");
    P.time_control = 0;
    stall_run(MS(50), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback, "standing: no request once it stopped");
    // It says so again after the request: no fallback for as long as it does.
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
    stall_run(SEC(60), SEC(8), false);
    CHECK(!CX.fallback && P.rate_one == 2 && F.nlines == 1,
          "standing: fell back while reporting playing");
    P.time_control = 0;
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1, "standing: no fallback once it stopped");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 T4 changes at and after the deadline: each restarts the park, and the request comes a stall time after the clock is next seen standing");
    stall_begin(&s);
    stall_run(MS(1950), SEC(8), false);
    // 30 ms at the deadline, then standing, then 30 ms more 450 ms later.
    stall_t += MS(50);
    stall_c += MS(30);
    stall_tick(SEC(8));
    CHECK(P.rate_one == 1 && CX.st.watch_moving, "request at the deadline");
    stall_run(MS(400), SEC(8), false);
    stall_t += MS(50);
    stall_c += MS(30);
    stall_tick(SEC(8));
    CHECK(P.rate_one == 1 && CX.st.watch_moving, "the second change was missed");
    stall_run(MS(100), SEC(8), false);
    CHECK(CX.st.watch_since_ns == stall_t, "park not timed");
    stall_run(MS(1950), SEC(8), false);
    CHECK(P.rate_one == 1, "early request");
    stall_run(MS(50), SEC(8), false);
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1, "no request");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 T5 a stop of 1.99 s never brings a request, however the evaluations fall");
    {
        int acted = 0;
        for (int phase = 0; phase < 50; phase++) {
            for (int step = 0; step < 3; step++) {
                stall_begin(&s);
                // The clock runs with the host clock, stops at h0 for 1.99 s
                // and runs on. Evaluations every 50, 25 or 75 ms.
                int64_t interval = step == 0 ? MS(50) : step == 1 ? MS(25) : MS(75);
                int64_t h0 = SEC(3) + MS(phase), h1 = h0 + MS(1990);
                for (int64_t t = stall_t0 + interval; t < SEC(8); t += interval) {
                    int64_t run = t < h0 ? t - stall_t0 : t < h1 ? h0 - stall_t0
                                                               : t - stall_t0 - MS(1990);
                    tick_c(t, SEC(9) + run, SEC(1) + run);
                }
                acted += !stall_quiet(1);
                cx_finish();
            }
        }
        CHECK(acted == 0, "%d of 150 samplings brought a request or a line", acted);
    }
    vector_end();

    vector_begin("9.3.10 A1 two standing clocks 100 ms apart, read in turn: parked, not moving");
    stall_begin(&s);
    P.current_ns = SEC(1) + MS(100);
    for (int i = 1; i <= 39; i++) {
        P.current_valid = i % 2;
        tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1));
    }
    CHECK(stall_quiet(1), "early: rate %d, lines %d", P.rate_one, F.nlines);
    P.current_valid = false;
    tick_c(stall_t0 + SEC(2), SEC(9), SEC(1));
    CHECK(P.rate_one == 2 && !CX.fallback, "request at 2 s: rate %d", P.rate_one);
    for (int i = 41; i <= 79; i++) {
        P.current_valid = i % 2;
        tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1));
    }
    CHECK(!CX.fallback, "early fallback");
    // The item time was unreadable at the request. It keeps the record it
    // had before it, was read 50 ms after it and every 100 ms since, the
    // last time 50 ms ago, and has not differed: both clocks have stood for
    // the stall time since the request at 4 s.
    P.current_valid = false;
    tick_c(stall_t0 + SEC(4), SEC(9), SEC(1));
    CHECK(CX.fallback && F.reloads == 1, "fallback at 4 s");
    cx_finish();
    // Each of the two unreadable in turn.
    stall_begin(&s);
    P.current_ns = SEC(1) + MS(100);
    for (int i = 1; i <= 1480 && !CX.fallback; i++) {
        P.current_valid = i % 2;
        P.timebase_valid = !(i % 2);
        tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1));
    }
    CHECK(P.rate_one == 2 && CX.fallback && F.reloads == 1 && F.now == stall_t0 + SEC(4),
          "74 s: rate %d, fallback %d at %" PRId64, P.rate_one, CX.fallback, F.now);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 A2 two moving clocks 100 ms apart, read in turn: moving");
    stall_begin(&s);
    P.current_valid = true;
    for (int i = 1; i <= 1200; i++) {
        P.current_valid = i % 2;
        P.timebase_valid = !(i % 2);
        P.current_ns = SEC(1) + MS(100) + i * MS(50);
        tick_c(stall_t0 + i * MS(50), SEC(70), SEC(1) + i * MS(50));
    }
    CHECK(stall_quiet(1), "rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 A3 a clock that swings between two values is somewhere else at every comparison: never parked, as with the shipped sink");
    stall_begin(&s);
    // 100 ms back and forth, changing every 100 ms and every 150 ms.
    for (int i = 1; i <= 2000; i++)
        tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1) + (i / 2 % 2) * MS(100));
    CHECK(stall_quiet(1), "100 ms swing: rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    stall_begin(&s);
    for (int i = 1; i <= 2000; i++)
        tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1) + (i / 3 % 2) * MS(100));
    CHECK(stall_quiet(1), "150 ms swing: rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 H1 hold set during a park: nothing; cleared: the park is timed from the first evaluation without it, and the hold was an event: the request, no fallback");
    stall_begin(&s);
    stall_run(MS(1900), SEC(8), false);
    W.hold = true;
    stall_run(SEC(60), SEC(8), false);
    CHECK(stall_quiet(1), "held: rate %d, lines %d", P.rate_one, F.nlines);
    W.hold = false;
    stall_run(MS(50), SEC(8), false);
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(10), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1 && count_text(STALL_ERR) == 0 && !CX.fallback &&
          CX.st.route_wait, "lines");
    // The clock is seen moving: an ordinary park again.
    stall_run(SEC(1), SEC(8), true);
    stall_expect(SEC(2), SEC(2), SEC(8));
    CHECK(count_prefix(STALL_WARN) == 2 && count_text(STALL_ERR) == 1, "lines after movement");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 H2 hold set after the request: no fallback; cleared: a new request and no fallback");
    stall_begin(&s);
    stall_run(SEC(3), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback, "no request at 2 s");
    W.hold = true;
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback && F.reloads == 0, "acted while held");
    W.hold = false;
    stall_run(MS(50), SEC(8), false);
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(10), SEC(8), false);
    CHECK(P.rate_one == 3 && count_prefix(STALL_WARN) == 2 && count_text(STALL_ERR) == 0 &&
          !CX.fallback, "lines");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 H3 hold set and cleared while the clock moves: nothing");
    stall_begin(&s);
    stall_run(SEC(5), SEC(8), true);
    W.hold = true;
    stall_run(SEC(5), SEC(8), true);
    W.hold = false;
    stall_run(SEC(5), SEC(8), true);
    stall_run(MS(1950), SEC(8), false);
    CHECK(stall_quiet(1), "rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 H4 hold during start-up: rate 1 when primed, no seek, no fallback; the deadline restarts at the first evaluation without it");
    wx_begin(&s);
    W.hold = true;
    stall_t = 0;
    stall_c = 0;
    tick(SEC(0), SEC(1));
    CHECK(P.rate_one == 1 && deadline_is(SEC(2)), "row 2 under hold: rate %d", P.rate_one);
    stall_run(SEC(60), SEC(16), false);
    CHECK(P.rate_one == 1 && P.seeks == 0 && !CX.fallback && F.reloads == 0 && F.nlines == 0,
          "held: rate %d, seeks %d", P.rate_one, P.seeks);
    CHECK(deadline_is(SEC(62)), "deadline %" PRId64, CX.st.deadline_ns);
    W.hold = false;
    stall_run(MS(50), SEC(16), false);
    CHECK(deadline_is(stall_t + SEC(2)), "deadline after the release %" PRId64, CX.st.deadline_ns);
    stall_run(MS(1950), SEC(16), false);
    CHECK(P.seeks == 0, "early seek");
    stall_run(MS(50), SEC(16), false);
    CHECK(P.seeks == 1 && P.rate_one == 2 && !CX.fallback, "seek 2 s after the hold");
    W.hold = true;
    stall_run(SEC(60), SEC(16), false);
    CHECK(P.seeks == 1 && !CX.fallback && F.reloads == 0, "fallback while held");
    W.hold = false;
    stall_run(MS(50), SEC(16), false);
    stall_run(MS(1950), SEC(16), false);
    CHECK(!CX.fallback, "early fallback");
    stall_run(MS(50), SEC(16), false);
    CHECK(CX.fallback && F.reloads == 1 &&
          has_line(AVFAO_ERR, "native compressed playback did not start; falling back to PCM"),
          "fallback 2 s after the hold");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 H5 hold in initial-start mode: the first-start grace again, and engagement is not held");
    s.grace = 1;
    s.first_grace = 0.25;
    s.initial_mode = true;
    wx_begin(&s);
    W.hold = true;
    stall_t = 0;
    stall_c = 0;
    tick(SEC(0), SEC(1));
    stall_run(SEC(10), SEC(16), false);
    CHECK(P.seeks == 0 && deadline_is(MS(10250)), "deadline %" PRId64, CX.st.deadline_ns);
    W.hold = false;
    stall_run(MS(50), SEC(16), false);
    CHECK(deadline_is(MS(10300)), "deadline after the release %" PRId64, CX.st.deadline_ns);
    stall_run(MS(200), SEC(16), false);
    CHECK(P.seeks == 0, "early seek");
    stall_run(MS(50), SEC(16), false);
    CHECK(P.seeks == 1 && count_prefix("first start recovery after ") == 1, "seek");
    W.hold = true;
    stall_run(SEC(5), SEC(16), false);
    CHECK(deadline_is(stall_t + SEC(1)), "ordinary grace after the seek");
    stall_run(MS(50), SEC(8), true);
    CHECK(CX.st.deadline_cleared && count_prefix("compressed clock engaged after") == 1,
          "engagement held back");
    cx_finish();
    vector_end();
    s = default_setup();

    vector_begin("9.3.10 H6 hold cleared while the sink was not running: the first evaluation after it restarts the deadline, before and after the seek, and the park");
    wx_begin(&s);
    W.hold = true;
    tick(SEC(0), SEC(1));
    tick(SEC(1), SEC(16));
    CHECK(deadline_is(SEC(3)), "held deadline %" PRId64, CX.st.deadline_ns);
    // Nothing runs for 59 s, and the hold is cleared in that time.
    W.hold = false;
    tick(SEC(60), SEC(16));
    CHECK(P.seeks == 0 && P.rate_one == 1 && deadline_is(SEC(62)),
          "stale deadline: seeks %d, deadline %" PRId64, P.seeks, CX.st.deadline_ns);
    tick(SEC(62) - MS(50), SEC(16));
    CHECK(P.seeks == 0, "early seek");
    tick(SEC(62), SEC(16));
    CHECK(P.seeks == 1 && P.rate_one == 2, "seek 2 s after the release");
    W.hold = true;
    tick(SEC(63), SEC(16));
    W.hold = false;
    tick(SEC(200), SEC(16));
    CHECK(!CX.fallback && deadline_is(SEC(202)), "stale deadline after the seek");
    tick(SEC(202) - MS(50), SEC(16));
    CHECK(!CX.fallback, "early fallback");
    tick(SEC(202), SEC(16));
    CHECK(CX.fallback && F.reloads == 1, "fallback 2 s after the release");
    cx_finish();
    // After engagement, with evaluations close enough to be one park.
    stall_begin(&s);
    stall_run(MS(1500), SEC(8), false);
    W.hold = true;
    stall_run(MS(50), SEC(8), false);
    W.hold = false;
    stall_t += MS(900);
    stall_tick(SEC(8));
    CHECK(stall_quiet(1), "request at the release: rate %d", P.rate_one);
    stall_expect(SEC(2), -1, SEC(8));
    cx_finish();
    vector_end();

    vector_begin("9.3.10 H7 a held item that is not ready gets its readiness allowance again when the hold goes");
    s.grace = 1;
    s.first_grace = 0.25;
    s.initial_mode = true;
    wx_begin(&s);
    P.status = 0;
    W.hold = true;
    stall_t = 0;
    stall_c = 0;
    tick(SEC(0), SEC(1));
    stall_run(SEC(10), SEC(16), false);
    W.hold = false;
    // The first evaluation without the hold, at 10.05 s. The first-start
    // deadline is 0.25 s later, but the item is not ready: it has 1 s.
    stall_run(MS(1000), SEC(16), false);
    CHECK(P.seeks == 0, "sought %d ms after the release", (int)((stall_t - MS(10050)) / MS(1)));
    stall_run(MS(50), SEC(16), false);
    CHECK(P.seeks == 1 && count_prefix("first start recovery after 11.050 s") == 1,
          "no seek 1 s after the release");
    cx_finish();
    // Ready: the first-start grace, as before.
    wx_begin(&s);
    W.hold = true;
    stall_t = 0;
    stall_c = 0;
    tick(SEC(0), SEC(1));
    stall_run(SEC(10), SEC(16), false);
    W.hold = false;
    stall_run(MS(250), SEC(16), false);
    CHECK(P.seeks == 0, "early seek");
    stall_run(MS(50), SEC(16), false);
    CHECK(P.seeks == 1, "no seek 0.25 s after the release");
    cx_finish();
    vector_end();
    s = default_setup();

    vector_begin("9.3.10 I1 an interruption latches a system pause: nothing until mpv unpauses; then the request and no fallback");
    stall_begin(&s);
    stall_run(SEC(1), SEC(8), false);
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_INTERRUPTED);
    stall_run(SEC(120), SEC(8), false);
    CHECK(stall_quiet(1) && CX.st.system_pause, "latched: rate %d, lines %d", P.rate_one,
          F.nlines);
    F.now = stall_t;
    avfao_cx_pause(&CX, true);
    CHECK(CX.st.system_pause, "a pause cleared the latch");
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    CHECK(!CX.st.system_pause && P.rate_one == 2, "unpause: rate %d", P.rate_one);
    clear_lines();
    P.rate_zero = 0;
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(10), SEC(8), false);
    CHECK(P.rate_one == 3 && !CX.fallback && F.reloads == 0 && count_text(STALL_ERR) == 0,
          "after the unpause: rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 I2 the latch is cleared by start and by reset, and by nothing else");
    stall_begin(&s);
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_INTERRUPTED);
    stall_run(SEC(30), SEC(8), true);
    stall_run(SEC(30), SEC(8), false);
    CHECK(stall_quiet(1) && CX.st.system_pause, "latched through play and a park");
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    CHECK(CX.st.system_pause, "a route change cleared the latch");
    F.now = stall_t;
    F.read_limit = 0;
    avfao_cx_start(&CX);
    F.read_limit = -1;
    CHECK(!CX.st.system_pause && P.rate_one == 2, "start: rate %d", P.rate_one);
    clear_lines();
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(10), SEC(8), false);
    CHECK(P.rate_one == 3 && !CX.fallback && F.reloads == 0, "after the start: rate %d",
          P.rate_one);
    cx_finish();
    stall_begin(&s);
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_INTERRUPTED);
    F.now = stall_t;
    avfao_cx_reset(&CX);
    CHECK(!CX.st.system_pause, "reset");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 I3 a lost route (unplug) latches too; after mpv's unpause, requests but no fallback until the clock has moved");
    stall_begin(&s);
    stall_run(SEC(1), SEC(8), false);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_LOST);
    stall_run(SEC(5), SEC(8), false);
    CHECK(stall_quiet(1) && CX.st.system_pause, "latched: rate %d", P.rate_one);
    F.now = stall_t;
    avfao_cx_pause(&CX, true);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    clear_lines();
    CHECK(P.rate_one == 2, "the unpause's request");
    // The window does not run while the pause is latched.
    int64_t resumed_at = stall_t;
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(resumed_at + SEC(15) - stall_t - MS(50), SEC(8), false);
    CHECK(P.rate_one == 3 && !CX.fallback, "inside the window: rate %d", P.rate_one);
    // The window ends 15 s after mpv's unpause: one more request.
    stall_run(MS(50), SEC(8), false);
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one >= 5 && !CX.fallback && F.reloads == 0, "fell back with the route "
          "still waiting: rate %d", P.rate_one);
    // The clock moves: the route has settled. A later park is an ordinary one.
    stall_run(SEC(5), SEC(8), true);
    int requests = P.rate_one;
    stall_expect(SEC(2), SEC(2), SEC(8));
    CHECK(P.rate_one == requests + 1, "rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 I4 an interruption reported while the deadline's step runs stops that step's action, even from inside its log call");
    stall_begin(&s);
    stall_run(MS(1950), SEC(8), false);
    CHECK(W.pause_pending_calls == 0, "asked with no action due: %d", W.pause_pending_calls);
    // The notification is posted after this step has read the player and
    // before it asks for rate 1: the step asks at that point.
    W.pause_pending_after = 1;
    stall_run(MS(50), SEC(8), false);
    CHECK(W.pause_pending_calls == 1, "asked %d times", W.pause_pending_calls);
    // The step makes no request, and does not latch the pause itself: the
    // count has no time, so the notification may be a stale one that its
    // own block will drop. The park is timed afresh.
    CHECK(stall_quiet(1) && !CX.st.system_pause, "request made: rate %d", P.rate_one);
    stall_run(SEC(60), SEC(8), false);
    CHECK(stall_quiet(1), "while pending: rate %d", P.rate_one);
    // Its block runs: a fresh interruption latches the pause then.
    avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_INTERRUPTED, stall_t);
    CHECK(CX.st.system_pause, "a fresh interruption did not latch");
    cx_finish();
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    stall_run(MS(1950), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback, "before the deadline");
    // The request asked twice, before and after its line; so does the fallback.
    CHECK(W.pause_pending_calls == 2, "asked %d times", W.pause_pending_calls);
    W.pause_pending_after = 3;
    stall_run(MS(50), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && !CX.st.system_pause && count_text(STALL_ERR) == 0,
          "fell back");
    stall_run(SEC(60), SEC(8), false);
    CHECK(!CX.fallback && P.rate_one == 2, "while pending");
    cx_finish();
    // Posted while the warning is being logged: the warning stands, the
    // request is not made.
    stall_begin(&s);
    W.log_posts_pause = true;
    stall_run(SEC(2), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1 && P.rate_one == 1 && P.rate_calls == 1 &&
          !CX.st.system_pause && !CX.st.watch_requested,
          "requested after an interruption: rate %d", P.rate_one);
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one == 1 && F.nlines == 1 && !CX.fallback, "while pending");
    cx_finish();
    // Posted while the error is being logged: no fallback.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    W.log_posts_pause = true;
    stall_run(SEC(2), SEC(8), false);
    CHECK(count_text(STALL_ERR) == 1 && !CX.fallback && F.reloads == 0 && P.rate_zero == 0 &&
          !CX.st.system_pause, "fell back after an interruption");
    stall_run(SEC(60), SEC(8), false);
    CHECK(!CX.fallback && P.rate_one == 2 && count_text(STALL_ERR) == 1, "while pending");
    cx_finish();
    // Posted well before the deadline, its block still waiting behind the
    // step: the same.
    stall_begin(&s);
    W.pause_pending_after = 1;
    stall_run(SEC(10), SEC(8), false);
    CHECK(stall_quiet(1) && !CX.st.system_pause, "rate %d", P.rate_one);
    cx_finish();
    // A stale interruption, counted when the step commits and posted before
    // mpv's last unpause, must not leave the watch off: the step does not
    // latch, the block drops it, and the next park gets its request.
    stall_begin(&s);
    stall_run(SEC(1), SEC(8), false);
    {
        int64_t posted_at = stall_t;
        F.now = stall_t += MS(10);
        avfao_cx_pause(&CX, true);
        F.read_limit = 0;
        avfao_cx_pause(&CX, false);
        F.read_limit = -1;
        int base = P.rate_one;
        W.pause_pending_after = W.pause_pending_calls + 1;
        stall_run(SEC(3), SEC(8), false);
        CHECK(P.rate_one == base && !CX.st.system_pause, "acted while pending: rate %d",
              P.rate_one - base);
        avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_INTERRUPTED, posted_at);
        W.pause_pending_after = 0;
        CHECK(!CX.st.system_pause, "the stale interruption latched");
        stall_run(SEC(2), SEC(8), false);
        CHECK(P.rate_one == base + 1, "no request after the stale one was dropped: rate %d",
              P.rate_one - base);
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.10 I5 a route change reported while the fallback's step runs: no fallback");
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    stall_run(MS(1950), SEC(8), false);
    // Posted before the fallback's line.
    W.route_pending_after = W.pause_pending_calls + 1;
    stall_run(MS(50), SEC(8), false);
    // The action waits for the notification; until its block runs, the
    // watch has no route event to take in.
    CHECK(!CX.fallback && F.reloads == 0 && count_text(STALL_ERR) == 0,
          "fell back with a route change on its way");
    // The notification stays on its way here, so every later step is
    // cancelled as well.
    stall_run(SEC(10), SEC(8), false);
    CHECK(!CX.fallback && P.rate_one == 2, "inside the window: rate %d", P.rate_one);
    cx_finish();
    // Posted while the error is being logged.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    W.log_posts_route = true;
    stall_run(SEC(2), SEC(8), false);
    CHECK(count_text(STALL_ERR) == 1 && !CX.fallback && F.reloads == 0,
          "fell back with a route change posted during its line");
    stall_run(SEC(10), SEC(8), false);
    CHECK(!CX.fallback, "fell back later");
    cx_finish();
    // Posted while the warning is being logged: the warning stands and the
    // request is not made in that step. Once the notification has reached
    // the sink the request is made, and is the window's one.
    stall_begin(&s);
    W.log_posts_route = true;
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 1 && count_prefix(STALL_WARN) == 1 && !CX.st.route_requested,
          "rate %d", P.rate_one);
    // Its block runs: the notification is current, so it is a route event.
    W.log_posts_route = false;
    W.route_pending_after = 0;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    CHECK(CX.st.route_wait, "the route change was not taken in");
    // The route change started the park afresh: it is timed from the first
    // comparison after it that shows the clock standing, and the request
    // comes a stall time after that.
    stall_expect(SEC(2), -1, SEC(8));
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 2 && CX.st.route_wait &&
          CX.st.route_requested, "rate %d", P.rate_one);
    stall_run(SEC(12), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback, "a second request in the window: %d", P.rate_one);
    cx_finish();
    // Posted before mpv's unpause and on its way while the fallback's step
    // runs, after playback moved and parked again: the step waits for it,
    // its block finds it older than the unpause and drops it, and the
    // fallback follows at the next step. It never starts an event wait.
    stall_begin(&s);
    int64_t stale_posted_at = F.now;
    avfao_cx_pause(&CX, true);
    F.now = stall_t += MS(100);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    stall_run(SEC(1), SEC(8), true);
    CHECK(!CX.st.route_wait, "the clock was not seen moving after the unpause");
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(MS(1950), SEC(8), false);
    W.route_pending_after = W.pause_pending_calls + 1;
    stall_run(MS(50), SEC(8), false);
    CHECK(!CX.fallback, "fell back with a route change on its way");
    W.route_pending_after = 0;
    avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_ROUTE_CHANGED, stale_posted_at);
    CHECK(!CX.st.route_wait, "a notification older than the unpause began an event wait");
    stall_run(MS(100), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1, "no fallback once the stale notification was dropped");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 R1 a waiting player: one request in each route window, never the fallback, until the clock moves");
    stall_begin(&s);
    P.time_control = AVFAO_TIME_CONTROL_WAITING;
    W.reason = AVFAO_WAITING_EVALUATING_BUFFERING_RATE;
    // The wait is an event at the first evaluation that sees it, 50 ms into
    // the park, which starts the park afresh: it is timed from the first
    // comparison after the event that shows the clock standing, 100 ms on.
    stall_run(MS(150), SEC(8), false);
    CHECK(CX.st.route_wait && !CX.st.watch_moving && CX.st.watch_since_ns == stall_t,
          "the park was not timed after the event");
    stall_expect(SEC(2), -1, SEC(8));
    CHECK(has_line(AVFAO_WARN, "compressed clock stalled at 1.000s, delivered 9.000s, "
                   "fed 9.000s, time control 1, waiting reason 2; requesting rate 1 again"),
          "stall line");
    // The window began with the first waiting evaluation, 50 ms into the park.
    stall_run(SEC(13) - MS(150), SEC(8), false);
    CHECK(P.rate_one == 2, "a second request inside the window: %d", P.rate_one);
    stall_run(MS(50), SEC(8), false);
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(120), SEC(8), false);
    CHECK(P.rate_one >= 10 && P.rate_one <= 11 && F.reloads == 0 && !CX.fallback,
          "waiting: rate %d", P.rate_one);
    // It gives up waiting and pauses: still no fallback before the clock moves.
    P.time_control = 0;
    stall_run(SEC(60), SEC(8), false);
    CHECK(F.reloads == 0 && !CX.fallback, "fell back after waiting");
    stall_run(SEC(5), SEC(8), true);
    requests = P.rate_one;
    stall_expect(SEC(2), SEC(2), SEC(8));
    CHECK(P.rate_one == requests + 1, "rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 R1b a player that goes on waiting after its clock has moved and stopped is still in a route wait");
    stall_begin(&s);
    P.time_control = AVFAO_TIME_CONTROL_WAITING;
    stall_run(SEC(1), SEC(8), false);
    // The clock moves for a second, the player still reporting that it
    // waits, and stands again.
    stall_run(SEC(1), SEC(8), true);
    CHECK(CX.st.route_wait, "a waiting player left the event wait");
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.st.route_wait, "a waiting player is not in the event wait");
    stall_run(SEC(60), SEC(8), false);
    CHECK(P.rate_one >= 2 && F.reloads == 0 && !CX.fallback, "fell back on a waiting player");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 R7 engagement does not end the event wait: a park straight after it, with or without a route change before it, gets requests and no fallback until the clock has been seen moving");
    for (int route = 0; route < 2; route++) {
        if (route) {
            wx_begin(&s);
            tick(SEC(0), SEC(1));
            F.now = MS(100);
            avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
            CHECK(CX.st.route_wait, "no event wait");
            // The clock has advanced 50 ms at engagement and stands.
            tick_c(MS(500), SEC(9), MS(50));
            CHECK(CX.st.deadline_cleared && CX.st.route_wait, "engagement ended the wait");
            tick_c(MS(550), SEC(9), MS(50));
            tick_c(MS(600), SEC(9), MS(50));
            stall_t = stall_t0 = MS(600);
            stall_c = MS(50);
            clear_lines();
        } else {
            stall_begin_unmoved(&s);
        }
        stall_expect(SEC(2), -1, SEC(8));
        stall_run(SEC(60), SEC(8), false);
        CHECK(!CX.fallback && F.reloads == 0 && count_text(STALL_ERR) == 0 &&
              P.rate_one >= 4 && P.rate_one <= 6, "%d: rate %d, fallback %d", route,
              P.rate_one, CX.fallback);
        stall_run(SEC(1), SEC(8), true);
        CHECK(!CX.st.route_wait, "%d: the wait outlived the movement", route);
        requests = P.rate_one;
        stall_expect(SEC(2), SEC(2), SEC(8));
        CHECK(CX.fallback && F.reloads == 1 && P.rate_one == requests + 1, "%d: rate %d",
              route, P.rate_one);
        cx_finish();
    }
    vector_end();

    vector_begin("9.3.10 R2 a slow AirPlay reconnect, 12 s: one request, no fallback");
    stall_begin(&s);
    stall_run(SEC(30), SEC(8), true);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(SEC(12), SEC(8), false);
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1 && F.reloads == 0 && !CX.fallback,
          "reconnecting: rate %d", P.rate_one);
    stall_run(SEC(60), SEC(8), true);
    stall_run(MS(1950), SEC(8), false);
    CHECK(P.rate_one == 2 && F.nlines == 1 && F.reloads == 0 && !CX.fallback && P.seeks == 0,
          "after the reconnect: rate %d, lines %d", P.rate_one, F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 R3 one route change, then parked: a request in each window and no fallback, however long; after the clock moves, an ordinary park");
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    // The park is timed from the first comparison after the route change
    // that shows the clock standing, 150 ms after it.
    stall_expect(SEC(2), -1, SEC(8));
    CHECK(F.now == stall_t0 + MS(2150), "request at %" PRId64, F.now - stall_t0);
    stall_run(SEC(13) - MS(200), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback, "inside the window: rate %d", P.rate_one);
    // 15 s after the route change the window is over and the next begins:
    // one more request, 2 s into it.
    stall_run(MS(50), SEC(8), false);
    stall_expect(SEC(2), -1, SEC(8));
    stall_run(SEC(3), SEC(8), false);
    CHECK(P.rate_one == 3 && !CX.fallback && F.reloads == 0, "20 s: rate %d, fallback %d",
          P.rate_one, CX.fallback);
    stall_run(SEC(600), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && count_text(STALL_ERR) == 0, "fell back");
    stall_run(SEC(5), SEC(8), true);
    requests = P.rate_one;
    stall_expect(SEC(2), SEC(2), SEC(8));
    CHECK(P.rate_one == requests + 1 && count_text(STALL_ERR) == 1, "rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 R5 a route change at the instant playback stops: movement from before it does not count, and there is no fallback");
    for (int phase = 0; phase < 10; phase++) {
        stall_begin(&s);
        stall_run(SEC(5) + phase * MS(50), SEC(8), true);
        // The clock gains 50 ms more and stops; the notification arrives;
        // then the next evaluation.
        stall_c += MS(50);
        F.now = stall_t;
        avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
        stall_t += MS(50);
        stall_tick(SEC(8));
        CHECK(CX.st.route_wait, "movement from before the event ended the route wait");
        stall_run(SEC(120), SEC(8), false);
        CHECK(!CX.fallback && F.reloads == 0 && count_text(STALL_ERR) == 0, "fell back");
        CHECK(P.rate_one == 9, "requests %d in 120 s of 15 s windows", P.rate_one - 1);
        // Half a second of movement seen after the event ends the wait;
        // less does not.
        stall_run(MS(450), SEC(8), true);
        CHECK(CX.st.route_wait, "a little motion ended the wait");
        stall_run(MS(100), SEC(8), true);
        CHECK(!CX.st.route_wait, "sustained motion after the event did not end the wait");
        cx_finish();
    }
    vector_end();

    vector_begin("9.3.10 R6 one request in a route window, whatever restarts the park; a stall time of 15 s or more lengthens the window");
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(SEC(2) + MS(150), SEC(8), false);
    CHECK(P.rate_one == 2, "no request");
    // A hold and its release inside the window.
    W.hold = true;
    stall_run(MS(200), SEC(8), false);
    W.hold = false;
    stall_run(SEC(12), SEC(8), false);
    CHECK(P.rate_one == 2, "hold and release: %d requests in the window", P.rate_one - 1);
    // The window stood still for the 250 ms from the last evaluation before
    // the hold to the first one after it.
    stall_run(SEC(3) - MS(150), SEC(8), false);
    CHECK(P.rate_one == 2, "the window ran during the hold");
    stall_run(MS(50), SEC(8), false);
    CHECK(P.rate_one == 3 && !CX.fallback, "the next window: %d", P.rate_one - 1);
    cx_finish();
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    for (int i = 0; i < 6; i++) {
        stall_run(MS(2050), SEC(8), false);
        // A little more is delivered, which times the park again.
        stall_held_back = SEC(1) - i * MS(10);
        stall_run(MS(50), SEC(8), false);
    }
    CHECK(P.rate_one == 2 && !CX.fallback, "small deliveries: %d requests in 12.6 s",
          P.rate_one - 1);
    cx_finish();
    s.grace = 15;
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    // Stall time 15 s: the window is 16 s, and the request comes 15 s into it.
    stall_expect(SEC(15), -1, SEC(8));
    stall_run(SEC(1) - MS(200), SEC(8), false);
    CHECK(P.rate_one == 2, "inside the first window");
    stall_run(MS(50), SEC(8), false);
    stall_expect(SEC(15), -1, SEC(8));
    stall_run(SEC(42), SEC(8), false);
    CHECK(P.rate_one == 5 && !CX.fallback, "grace 15: %d requests in 74 s", P.rate_one - 1);
    cx_finish();
    s = default_setup();
    vector_end();

    vector_begin("9.3.10 R8 a window does not run while mpv has the output paused: after the unpause it has what it had left");
    for (int latched = 0; latched < 2; latched++) {
        stall_begin(&s);
        F.now = stall_t;
        avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
        stall_run(SEC(2) + MS(150), SEC(8), false);
        CHECK(count_prefix(STALL_WARN) == 1, "no request in the window");
        // 5 s into the window: an interruption (or none), then mpv pauses
        // the output for 15 s. No feed step runs while it is paused.
        stall_run(SEC(5) - SEC(2) - MS(150), SEC(8), false);
        if (latched)
            avfao_cx_system_event(&CX, AVFAO_SYSTEM_INTERRUPTED);
        avfao_cx_pause(&CX, true);
        F.now = stall_t += SEC(15);
        F.read_limit = 0;
        avfao_cx_pause(&CX, false);
        F.read_limit = -1;
        // The window had about 10 s left: no second watch request in it.
        stall_run(SEC(9), SEC(8), false);
        CHECK(count_prefix(STALL_WARN) == 1, "%s pause: a request %d s into a window that had 10 s left",
              latched ? "a latched" : "an mpv", 9);
        // Once it is over, the next window brings its request.
        stall_run(SEC(4), SEC(8), false);
        CHECK(count_prefix(STALL_WARN) == 2 && !CX.fallback, "the next window: %d",
              count_prefix(STALL_WARN));
        cx_finish();
    }
    // A latched pause shorter than the 1 s gap: the window still keeps its
    // time. 5 s into it, an interruption, mpv pauses for 0.9 s and unpauses.
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(SEC(5), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1, "no request in the window");
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_INTERRUPTED);
    avfao_cx_pause(&CX, true);
    F.now = stall_t += MS(900);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    // The window had 10 s left: none of it went in the pause, so the next
    // window and its request come 0.9 s later than if it had.
    stall_run(SEC(11) + MS(500), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1, "a short latched pause ran the window");
    stall_run(SEC(1) + MS(500), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 2 && !CX.fallback, "the next window: %d",
          count_prefix(STALL_WARN));
    cx_finish();
    // The same without an interruption: mpv alone pauses for 0.9 s, less
    // than the 1 s gap. The window still keeps its time.
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(SEC(5), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1, "no request in the window");
    avfao_cx_pause(&CX, true);
    F.now = stall_t += MS(900);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    stall_run(SEC(11) + MS(500), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1, "a short mpv pause ran the window");
    stall_run(SEC(1) + MS(500), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 2 && !CX.fallback, "after a short mpv pause, the next window: %d",
          count_prefix(STALL_WARN));
    cx_finish();
    // A route change while mpv has had the output paused for ten minutes:
    // the window begins at the change, so none of the pause before it is
    // added to the window when mpv unpauses a second later.
    stall_begin(&s);
    avfao_cx_pause(&CX, true);
    F.now = stall_t += SEC(600);
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    F.now = stall_t += SEC(1);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    stall_run(SEC(2) + MS(150), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1, "the window's request after the unpause: %d",
          count_prefix(STALL_WARN));
    // The window ends about 15 s after the unpause: the next one brings its
    // request 2 s later, not ten minutes later.
    stall_run(SEC(16), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 2 && !CX.fallback,
          "a route change in a long pause put the next window off: %d", count_prefix(STALL_WARN));
    cx_finish();
    // No evaluation for 60 s (a suspended app), and the first one back finds
    // the player waiting: that opens a window, and none of the 60 s before
    // it is added to the window.
    stall_begin(&s);
    P.time_control = AVFAO_TIME_CONTROL_WAITING;
    stall_t += SEC(60);
    stall_tick(SEC(8));
    stall_run(SEC(2) + MS(150), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1, "the waiting window's request: %d", count_prefix(STALL_WARN));
    stall_run(SEC(15), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 2 && !CX.fallback,
          "a gap before a waiting player's window put the next one off: %d", count_prefix(STALL_WARN));
    P.time_control = 0;
    cx_finish();
    vector_end();

    vector_begin("9.3.10 R4 route changes that keep coming do not put the next request off; without a park they change nothing");
    stall_begin(&s);
    for (int i = 0; i < 6; i++) {
        F.now = stall_t;
        avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
        stall_run(SEC(10), SEC(8), false);
    }
    // Windows of 15 s from the first change: requests 2 s into each.
    CHECK(P.rate_one == 5 && F.reloads == 0 && !CX.fallback, "rate %d", P.rate_one);
    cx_finish();
    stall_begin(&s);
    for (int i = 0; i < 6; i++) {
        F.now = stall_t;
        avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
        stall_run(SEC(10), SEC(8), true);
    }
    CHECK(stall_quiet(1) && !CX.st.route_wait, "playing: rate %d, lines %d", P.rate_one,
          F.nlines);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 L1 the loader has not handed over what was fed: not a park");
    stall_begin(&s);
    // 8 s fed past the clock, but only 0.5 s of it delivered.
    stall_held_back = MS(7500);
    stall_run(SEC(60), SEC(8), false);
    CHECK(stall_quiet(1), "rate %d, lines %d", P.rate_one, F.nlines);
    // 2 s delivered past the clock: a park, timed from the evaluation that
    // saw the delivery.
    stall_held_back = SEC(6);
    stall_run(MS(50), SEC(8), false);
    stall_expect(SEC(2), SEC(2), SEC(8));
    CHECK(has_line(AVFAO_WARN, "compressed clock stalled at 1.000s, delivered 3.000s, "
                   "fed 9.000s, time control 0, waiting reason 0; requesting rate 1 again"),
          "stall line");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 L2 delivery still advancing during a park: the player is busy, not parked");
    stall_begin(&s);
    for (int i = 0; i < 1200; i++) {
        // The loader hands over a little more at every evaluation.
        stall_held_back = SEC(6) - i * MS(1);
        stall_run(MS(50), SEC(8), false);
    }
    CHECK(stall_quiet(1), "advancing: rate %d, lines %d", P.rate_one, F.nlines);
    stall_expect(SEC(2), -1, SEC(8));
    cx_finish();
    vector_end();

    vector_begin("9.3.10 D1 the delivered duration is the whole bursts handed over, at any bit rate and any chunking");
    vbr_begin(&s, 2560);
    {
        static const int sizes[] = {2560, 1280, 768, 1792, 4096, 512};
        int wrong = 0, behind = 0, checked = 0;
        for (int i = 0; i < 1200; i++) {
            vbr_payload = sizes[(i / 40) % 6];
            // The loader takes a different, odd amount at each step, often
            // stopping in the middle of a burst, and sometimes nothing.
            W.loader_cap = i % 7 == 3 ? W.loader_offset
                                      : W.loader_offset + 1 + (int64_t)(i * 7919 % 30000);
            vbr_steps(MS(50), true);
            int64_t truth = vbr_duration(CX.delivered);
            if (CX.delivered < CX.win.head) {
                behind++;
                wrong += avfao_cx_delivered(&CX) != truth;
            } else {
                wrong += avfao_cx_delivered(&CX) != CX.fed_ns;
            }
            wrong += CX.delivered != W.loader_offset;
            checked++;
        }
        CHECK(wrong == 0 && behind > 200, "%d of %d steps wrong (%d with the loader behind)",
              wrong, checked, behind);
        CHECK(CX.win.mark_lost == 0, "the burst index lost %" PRId64, CX.win.mark_lost);
        CHECK(vbr_made < VBR_MAX, "burst record full");
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.10 D2 640 then 320 kb/s with the 320 part not delivered: the player has played all it was given, no action");
    vbr_begin(&s, 2560);
    vbr_steps(MS(100), false);
    vbr_steps(SEC(20), true);
    CHECK(CX.st.deadline_cleared && CX.delivered == CX.win.head, "not playing");
    // The loader's request goes away and the stream's bit rate halves.
    W.loader = false;
    vbr_payload = 1280;
    int64_t handed = avfao_cx_delivered(&CX);
    clear_lines();
    vbr_steps(SEC(40), true);
    CHECK(P.timebase_ns == handed, "the clock stopped at %" PRId64 ", not at what was "
          "delivered, %" PRId64, P.timebase_ns, handed);
    CHECK(CX.fed_ns >= handed + SEC(7) && avfao_cx_delivered(&CX) == handed,
          "delivered %" PRId64 " for %" PRId64 " handed over, fed %" PRId64,
          avfao_cx_delivered(&CX), handed, CX.fed_ns);
    CHECK(P.rate_one == 1 && F.reloads == 0 && !CX.fallback && count_prefix(STALL_WARN) == 0,
          "acted on audio the player never had: rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 D3 320 then 640 kb/s, 2 s of the 640 part delivered past a parked clock: the park is seen");
    vbr_begin(&s, 1280);
    vbr_steps(MS(100), false);
    for (int i = 0; i < 600; i++) {
        vbr_payload = i < 400 ? 1280 : 2560;
        // The loader takes nothing past burst 1000, which ends at 32 s.
        W.loader_cap = vbr_made >= 1000 ? vbr_end[999] : 0;
        vbr_steps(MS(50), true);
    }
    // The clock parks at about 30 s, with 2 s delivered past it and 8 s fed.
    int64_t parked_clock = P.timebase_ns;
    CHECK(avfao_cx_delivered(&CX) == 1000 * CX.iec.burst_ns && CX.fed_ns > SEC(36),
          "delivered %" PRId64 ", fed %" PRId64, avfao_cx_delivered(&CX), CX.fed_ns);
    CHECK(avfao_cx_delivered(&CX) - parked_clock >= SEC(2) - MS(100), "clock %" PRId64,
          parked_clock);
    clear_lines();
    int rate = P.rate_one;
    // The park is timed from the first comparison that shows the clock
    // standing, one to three steps after it stopped.
    vbr_steps(MS(2000), false);
    CHECK(P.rate_one == rate && count_prefix(STALL_WARN) == 0, "early request");
    vbr_steps(MS(150), false);
    CHECK(P.rate_one == rate + 1 && count_prefix(STALL_WARN) == 1,
          "a real stall hidden: rate %d", P.rate_one - rate);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 D4 a response past a gap does not extend what was delivered; filling the gap delivers all of it");
    vbr_begin(&s, 2560);
    W.loader = false;
    vbr_steps(SEC(1), false);
    CHECK(CX.win.head > 40000 && CX.delivered == 0 && avfao_cx_delivered(&CX) == 0, "set-up");
    {
        int64_t len = 0, head = CX.win.head;
        // Bytes 20000 onwards, with nothing before them handed over.
        CHECK(avfao_cx_serve_request(&CX, 20000, -1, &len) == AVFAO_SERVE_DATA &&
              len == head - 20000, "serve");
        CHECK(CX.delivered == 0 && avfao_cx_delivered(&CX) == 0 && CX.num_ahead == 1,
              "past a gap: delivered %" PRId64, CX.delivered);
        // The first 10000 bytes: three whole bursts of 2560 and part of a fourth.
        CHECK(avfao_cx_serve_request(&CX, 0, 10000, &len) == AVFAO_SERVE_DATA && len == 10000,
              "serve");
        CHECK(CX.delivered == 10000 && avfao_cx_delivered(&CX) == 3 * CX.iec.burst_ns,
              "partial burst counted: %" PRId64, avfao_cx_delivered(&CX));
        // A response that overlaps what was delivered and goes on from it.
        CHECK(avfao_cx_serve_request(&CX, 5000, 12800, &len) == AVFAO_SERVE_DATA, "serve");
        CHECK(CX.delivered == 12800 && avfao_cx_delivered(&CX) == 5 * CX.iec.burst_ns,
              "overlap: %" PRId64, avfao_cx_delivered(&CX));
        // One that lies wholly inside it changes nothing.
        avfao_cx_serve_request(&CX, 100, 200, &len);
        CHECK(CX.delivered == 12800, "inside");
        // The rest of the gap, and not a byte more: everything is delivered.
        CHECK(avfao_cx_serve_request(&CX, 12800, 20000, &len) == AVFAO_SERVE_DATA &&
              len == 7200, "serve");
        CHECK(CX.delivered == head && avfao_cx_delivered(&CX) == CX.fed_ns && CX.num_ahead == 0,
              "the gap closed: delivered %" PRId64 " of %" PRId64, CX.delivered, head);
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.10 D5 16 s served from byte 20000, then bytes 0 to 20000: all of it delivered, and a park is seen");
    vbr_begin(&s, 2560);
    W.loader = false;
    vbr_steps(SEC(3), false);
    {
        int64_t len = 0;
        CHECK(CX.fed_ns == SEC(16) && CX.win.head == 1280000, "set-up: fed %" PRId64, CX.fed_ns);
        avfao_cx_serve_request(&CX, 20000, -1, &len);
        avfao_cx_serve_request(&CX, 0, 20000, &len);
        CHECK(CX.delivered == 1280000 && avfao_cx_delivered(&CX) == SEC(16),
              "delivered %" PRId64 " ns of 16 s", avfao_cx_delivered(&CX));
    }
    // The player engages at 1 s and parks: 15 s delivered past its clock.
    W.loader = true;
    W.loader_offset = CX.delivered;
    P.timebase_ns = SEC(1);
    vbr_steps(MS(100), false);
    CHECK(CX.st.deadline_cleared, "not engaged");
    clear_lines();
    int gap_rate = P.rate_one;
    vbr_steps(MS(1950), false);
    CHECK(P.rate_one == gap_rate, "early request");
    vbr_steps(MS(100), false);
    CHECK(P.rate_one == gap_rate + 1 && count_prefix(STALL_WARN) == 1,
          "blind to a park: requests %d", P.rate_one - gap_rate);
    // The clock has not been seen moving since engagement: no fallback.
    vbr_steps(SEC(10), false);
    CHECK(!CX.fallback && CX.st.route_wait && P.rate_one == gap_rate + 1, "fell back");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 D6 stretches past a gap join when they touch or overlap; with more than eight the furthest is forgotten, which can only delay");
    vbr_begin(&s, 2560);
    W.loader = false;
    vbr_steps(SEC(3), false);
    {
        int64_t len = 0;
        // Three stretches that end up as one.
        avfao_cx_serve_request(&CX, 30000, 40000, &len);
        avfao_cx_serve_request(&CX, 50000, 60000, &len);
        CHECK(CX.num_ahead == 2, "stretches %d", CX.num_ahead);
        avfao_cx_serve_request(&CX, 40000, 50000, &len);
        CHECK(CX.num_ahead == 1 && CX.ahead[0].start == 30000 && CX.ahead[0].end == 60000,
              "not joined: %d", CX.num_ahead);
        avfao_cx_serve_request(&CX, 55000, 70000, &len);
        CHECK(CX.num_ahead == 1 && CX.ahead[0].end == 70000, "overlap not joined");
        avfao_cx_serve_request(&CX, 0, 30000, &len);
        CHECK(CX.delivered == 70000 && CX.num_ahead == 0 &&
              avfao_cx_delivered(&CX) == 27 * CX.iec.burst_ns, "delivered %" PRId64,
              CX.delivered);
        // Nine separate stretches: the ninth, the furthest, is not kept.
        for (int n = 0; n < 9; n++)
            avfao_cx_serve_request(&CX, 100000 + n * 20000, 110000 + n * 20000, &len);
        CHECK(CX.num_ahead == AVFAO_DELIVERY_RANGES, "stretches %d", CX.num_ahead);
        // One nearer than all of them is kept, and the furthest of the
        // eight (240000 to 250000) gives way to it.
        avfao_cx_serve_request(&CX, 80000, 90000, &len);
        {
            int nearest = 0, furthest = 0;
            for (int n = 0; n < CX.num_ahead; n++) {
                nearest += CX.ahead[n].start == 80000;
                furthest += CX.ahead[n].start >= 240000;
            }
            CHECK(CX.num_ahead == AVFAO_DELIVERY_RANGES && nearest == 1 && furthest == 0,
                  "stretches %d, the nearest %d, the furthest %d", CX.num_ahead, nearest,
                  furthest);
        }
        avfao_cx_serve_request(&CX, 70000, 80000, &len);
        CHECK(CX.delivered == 90000, "delivered %" PRId64, CX.delivered);
        avfao_cx_serve_request(&CX, 90000, 100000, &len);
        CHECK(CX.delivered == 110000, "delivered %" PRId64, CX.delivered);
        // Every gap filled in turn: the prefix stops where the first
        // forgotten stretch (240000 to 250000) began, and no further.
        for (int n = 0; n < 7; n++)
            avfao_cx_serve_request(&CX, 110000 + n * 20000, 120000 + n * 20000, &len);
        CHECK(CX.delivered == 240000 && CX.num_ahead == 0,
              "delivered %" PRId64 ", stretches %d", CX.delivered, CX.num_ahead);
        CHECK(avfao_cx_delivered(&CX) == (240000 / 2560) * CX.iec.burst_ns, "duration");
        // Handed over again, it counts.
        avfao_cx_serve_request(&CX, 240000, 250000, &len);
        CHECK(CX.delivered == 250000, "delivered %" PRId64, CX.delivered);
        // A response that runs past a stretch: the prefix does not come
        // back to where the stretch ended.
        avfao_cx_serve_request(&CX, 300000, 310000, &len);
        avfao_cx_serve_request(&CX, 250000, 320000, &len);
        CHECK(CX.delivered == 320000 && CX.num_ahead == 0,
              "delivered %" PRId64 ", stretches %d", CX.delivered, CX.num_ahead);
        // One that reaches two stretches joins both.
        avfao_cx_serve_request(&CX, 340000, 350000, &len);
        avfao_cx_serve_request(&CX, 360000, 370000, &len);
        avfao_cx_serve_request(&CX, 320000, 365000, &len);
        CHECK(CX.delivered == 370000 && CX.num_ahead == 0,
              "delivered %" PRId64 ", stretches %d", CX.delivered, CX.num_ahead);
        avfao_cx_serve_request(&CX, 350000, 360000, &len);
        CHECK(CX.delivered == 370000 && CX.num_ahead == 0, "inside");
        // A new item (a seek) starts with none.
        avfao_cx_serve_request(&CX, 400000, 410000, &len);
        CHECK(CX.num_ahead == 1, "stretches %d", CX.num_ahead);
        avfao_cx_reset(&CX);
        CHECK(CX.num_ahead == 0 && CX.delivered == 0 && avfao_cx_delivered(&CX) == 0,
              "carried over a seek: stretches %d", CX.num_ahead);
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.10 C1 the timebase stands still while the item time advances (HDMI): not a park");
    stall_begin(&s);
    P.current_valid = true;
    for (int i = 1; i <= 1200; i++) {
        P.current_ns = SEC(1) + i * MS(50);
        tick_c(stall_t0 + i * MS(50), SEC(70), SEC(1));
    }
    CHECK(stall_quiet(1), "item time moving: rate %d, lines %d", P.rate_one, F.nlines);
    // And the other way round.
    for (int i = 1201; i <= 2400; i++)
        tick_c(stall_t0 + i * MS(50), SEC(130), SEC(1) + i * MS(50));
    CHECK(stall_quiet(1), "timebase moving: rate %d, lines %d", P.rate_one, F.nlines);
    // Both stationary is a park, at the later of the two.
    stall_t = stall_t0 + 2400 * MS(50);
    stall_c = SEC(1) + 2400 * MS(50);
    stall_was_moving = true;
    stall_expect(SEC(2), -1, SEC(9));
    CHECK(count_prefix("compressed clock stalled at 121.000s, ") == 1, "stall line");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 C2 the watch reads the feed position, with its validity");
    wx_begin(&s);
    CX.fed_ns = SEC(10);
    static const int64_t readings[] = {-SEC(1), 0, 1, SEC(3), SEC(10), SEC(11)};
    int differences = 0;
    for (int tv = 0; tv < 2; tv++) {
        for (int cv = 0; cv < 2; cv++) {
            for (int a = 0; a < 6; a++) {
                for (int b = 0; b < 6; b++) {
                    P.timebase_valid = tv;
                    P.current_valid = cv;
                    P.timebase_ns = readings[a];
                    P.current_ns = readings[b];
                    int64_t pacing = -1;
                    bool valid = avfao_cx_pacing_clock(&CX, &pacing);
                    if (valid != (tv || cv) ||
                        (valid && pacing != avfao_cx_feed_position(&CX)))
                        differences++;
                }
            }
        }
    }
    CHECK(differences == 0, "%d readings differ from the feed position", differences);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 V1 a park of unknown readings only is still a park for the request, but clocks that cannot be read are no evidence for the fallback");
    stall_begin(&s);
    P.timebase_valid = false;
    stall_expect(SEC(2), -1, SEC(8));
    CHECK(count_prefix("compressed clock stalled at 1.000s, ") == 1, "the last known clock");
    stall_run(SEC(60), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && P.rate_one == 2, "fell back blind");
    // Readable again: once it has been seen to stand for the stall time, the
    // fallback.
    P.timebase_valid = true;
    stall_run(SEC(2), SEC(8), false);
    CHECK(!CX.fallback, "fell back before the clock had stood for the stall time");
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1, "no fallback from a clock seen to stand");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 V2 known and unknown readings in turn do not restart the park");
    stall_begin(&s);
    for (int i = 1; i <= 39; i++) {
        P.timebase_valid = i % 2;
        tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1));
    }
    CHECK(stall_quiet(1), "early: rate %d", P.rate_one);
    P.timebase_valid = false;
    tick_c(stall_t0 + SEC(2), SEC(9), SEC(1));
    CHECK(P.rate_one == 2 && !CX.fallback, "request at 2 s: rate %d", P.rate_one);
    for (int i = 41; i <= 79; i++) {
        P.timebase_valid = i % 2;
        tick_c(stall_t0 + i * MS(50), SEC(9), SEC(1));
    }
    CHECK(!CX.fallback, "early fallback");
    // The clock was unreadable at the request. It keeps the record it had
    // before it, was read 50 ms after it and every 100 ms since, the last
    // time 50 ms ago, and has not differed: it has stood for the stall time
    // since the request at 4 s.
    P.timebase_valid = false;
    tick_c(stall_t0 + SEC(4), SEC(9), SEC(1));
    CHECK(CX.fallback && F.reloads == 1, "fallback at 4 s");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 V3 unknown readings while the clock moves: nothing, and no movement is invented");
    stall_begin(&s);
    for (int i = 1; i <= 1200; i++) {
        P.timebase_valid = i % 3 != 1;
        tick_c(stall_t0 + i * MS(50), SEC(70), SEC(1) + i * MS(50));
    }
    CHECK(stall_quiet(1), "blips: rate %d, lines %d", P.rate_one, F.nlines);
    // Unknown from here on, with the clock (were it readable) still moving:
    // the watch sees a park at the last known reading.
    P.timebase_valid = false;
    stall_t = stall_t0 + 1200 * MS(50);
    stall_c = SEC(1) + 1200 * MS(50);
    // The park is timed from the last comparison, up to 100 ms before the
    // last reading.
    stall_run(MS(1850), SEC(8), true);
    CHECK(stall_quiet(1), "early: rate %d", P.rate_one);
    stall_run(MS(150), SEC(8), true);
    CHECK(P.rate_one == 2 && count_prefix("compressed clock stalled at 61.000s, ") == 1,
          "rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 J1 feed steps: the clock is set back 2.7 s, or 6 s, and plays on: nothing");
    {
        static const int64_t back[] = {MS(2700), SEC(6)};
        for (int j = 0; j < 2; j++) {
            for (int playing = 0; playing < 2; playing++) {
                stall_steps_begin(&s);
                stall_steps(MS(100), false);
                stall_steps(SEC(20), true);
                clear_lines();
                int rate = P.rate_one;
                P.time_control = playing ? AVFAO_TIME_CONTROL_PLAYING : 0;
                P.timebase_ns -= back[j];
                stall_steps(SEC(30), true);
                CHECK(P.rate_one == rate && count_prefix(STALL_WARN) == 0 && F.reloads == 0 &&
                      !CX.fallback, "set back %d ms, time control %d: requests %d, reloads %d",
                      (int)(back[j] / MS(1)), P.time_control, P.rate_one - rate, F.reloads);
                cx_finish();
            }
        }
    }
    vector_end();

    vector_begin("9.3.10 J2 feed steps: one reading 6 s ahead, then back and on; and the same on the item time alone: nothing");
    for (int item_time = 0; item_time < 2; item_time++) {
        stall_steps_begin(&s);
        stall_steps(MS(100), false);
        stall_steps(SEC(20), true);
        clear_lines();
        int rate = P.rate_one;
        for (int n = 0; n < 5; n++) {
            if (item_time) {
                P.current_valid = true;
                P.current_ns = P.timebase_ns + SEC(6);
                stall_steps(MS(50), true);
                P.current_valid = false;
            } else {
                P.timebase_ns += SEC(6);
                F.now += MS(50);
                avfao_cx_step(&CX);
                P.timebase_ns -= SEC(6) - MS(50);
            }
            stall_steps(SEC(6), true);
        }
        CHECK(P.rate_one == rate && count_prefix(STALL_WARN) == 0 && F.reloads == 0 &&
              !CX.fallback, "source %d: requests %d, reloads %d", item_time, P.rate_one - rate,
              F.reloads);
        cx_finish();
    }
    vector_end();

    vector_begin("9.3.10 J3 feed steps: a clock that swings between two values is somewhere else at every reading: never parked, as with the shipped sink; a swing slow enough to stand for two stall times is a park");
    for (int dwell = 1; dwell <= 7; dwell += dwell == 3 ? 4 : 1) {
        stall_steps_begin(&s);
        stall_steps(MS(100), false);
        stall_steps(SEC(20), true);
        clear_lines();
        int64_t low = P.timebase_ns;
        int rate = P.rate_one;
        // Each value read once, two, three or seven times running.
        for (int steps = 1; steps <= 2400; steps++) {
            F.now += MS(50);
            P.timebase_ns = low + (steps / dwell % 2) * MS(100);
            avfao_cx_step(&CX);
        }
        CHECK(!CX.fallback && F.reloads == 0 && P.rate_one == rate &&
              count_prefix(STALL_WARN) == 0 && count_text(STALL_ERR) == 0,
              "each value %d times: requests %d, fallback %d", dwell, P.rate_one - rate,
              CX.fallback);
        cx_finish();
    }
    // 5 s on each value.
    stall_steps_begin(&s);
    stall_steps(MS(100), false);
    stall_steps(SEC(20), true);
    clear_lines();
    {
        int64_t low = P.timebase_ns;
        int rate = P.rate_one, steps = 0;
        while (!CX.fallback && steps < 400) {
            F.now += MS(50);
            P.timebase_ns = low + (++steps / 100 % 2) * MS(100);
            avfao_cx_step(&CX);
        }
        CHECK(CX.fallback && F.reloads == 1 && P.rate_one == rate + 1 && steps >= 81 &&
              steps <= 83, "5 s on each value: requests %d, fallback %d after %d steps",
              P.rate_one - rate, CX.fallback, steps);
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.10 J4 the item's time jumped (the notification): an event, so the park starts afresh; a standing clock gets the request and no fallback");
    stall_begin(&s);
    stall_run(SEC(5), SEC(8), true);
    // The notification, the clock 6 s back, and on.
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_TIME_JUMPED);
    stall_c -= SEC(6);
    CHECK(CX.st.route_wait && !CX.st.watch_timebase.known, "the jump was not noted");
    stall_run(SEC(30), SEC(14), true);
    CHECK(stall_quiet(1) && !CX.st.route_wait, "after a jump: rate %d, lines %d", P.rate_one,
          F.nlines);
    // Notifications that keep coming on a standing clock: each times the
    // park again, so nothing; once they stop, the request, and no fallback.
    stall_run(MS(50), SEC(8), false);
    for (int i = 0; i < 80; i++) {
        F.now = stall_t;
        avfao_cx_system_event(&CX, AVFAO_SYSTEM_TIME_JUMPED);
        stall_run(MS(50), SEC(8), false);
    }
    CHECK(stall_quiet(1), "during the notifications: rate %d", P.rate_one);
    // The park is timed from the first comparison that shows the clock
    // standing after the last of them, 150 ms after it.
    stall_run(MS(2050), SEC(8), false);
    CHECK(stall_quiet(1), "early: rate %d", P.rate_one);
    stall_run(MS(50), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback, "no request: rate %d", P.rate_one);
    stall_run(SEC(10), SEC(8), false);
    CHECK(P.rate_one == 2 && !CX.fallback && F.reloads == 0, "rate %d, fallback %d",
          P.rate_one, CX.fallback);
    cx_finish();
    // A standing clock that the notification says was moved, 300 ms on,
    // after the request: an event, so no fallback; the park is timed from
    // it, and its window has a request of its own.
    stall_begin(&s);
    stall_run(SEC(3), SEC(8), false);
    CHECK(P.rate_one == 2, "no request");
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_TIME_JUMPED);
    stall_c += MS(300);
    stall_run(MS(2100), SEC(8), false);
    CHECK(!CX.fallback && P.rate_one == 2, "early: rate %d, fallback %d", P.rate_one,
          CX.fallback);
    stall_run(MS(50), SEC(8), false);
    CHECK(!CX.fallback && P.rate_one == 3, "no request 2.15 s after the jump: %d", P.rate_one);
    stall_run(SEC(10), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && P.rate_one == 3 && count_text(STALL_ERR) == 0,
          "a jump followed by a fallback");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 J5 one reading 6 s ahead on a standing clock, after the request: a change there and a change back, so the park starts again; no fallback from the first request");
    // The reading falls on a comparison, or between two.
    for (int64_t offset = MS(50); offset <= MS(100); offset += MS(50)) {
        stall_begin(&s);
        stall_run(SEC(3), SEC(8), false);
        CHECK(P.rate_one == 2, "no request");
        stall_t += offset;
        tick_c(stall_t, SEC(9), SEC(7));
        CHECK(!CX.st.watch_requested && CX.st.watch_moving, "no change seen");
        // Back at the next reading, and standing at the comparison after
        // it: the park is timed from there, with its own request and then
        // the fallback.
        stall_run(MS(150), SEC(8), false);
        CHECK(CX.st.watch_since_ns == stall_t && !CX.st.watch_moving, "park not timed");
        stall_run(SEC(2) - MS(50), SEC(8), false);
        CHECK(P.rate_one == 2 && !CX.fallback, "early second request, or a fallback");
        stall_run(MS(50), SEC(8), false);
        CHECK(P.rate_one == 3 && !CX.fallback, "no second request");
        stall_run(SEC(2) - MS(50), SEC(8), false);
        CHECK(!CX.fallback, "early fallback");
        stall_run(MS(50), SEC(8), false);
        CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 3, "no fallback");
        cx_finish();
    }
    vector_end();

    vector_begin("9.3.10 N1 readings across a gap: 150 ms gained in 600 ms, with unknown readings between, is a change and not movement: the event wait stays, and there is no fallback");
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(MS(100), SEC(8), false);
    P.timebase_valid = false;
    stall_run(MS(550), SEC(8), false);
    P.timebase_valid = true;
    stall_c += MS(150);
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.st.route_wait && CX.st.watch_moving && CX.st.watch_timebase.moving_ns == 0,
          "a gap taken for movement, or its change missed");
    // The same every 600 ms, at half real time: changes, so never a park,
    // and never movement.
    for (int i = 0; i < 40; i++) {
        P.timebase_valid = false;
        stall_run(MS(550), SEC(8), false);
        P.timebase_valid = true;
        stall_c += MS(300);
        stall_run(MS(50), SEC(8), false);
    }
    CHECK(CX.st.route_wait && stall_quiet(1), "sparse readings: rate %d, lines %d",
          P.rate_one, F.nlines);
    stall_run(SEC(60), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && CX.st.route_wait && P.rate_one >= 4,
          "standing after them: rate %d, fallback %d", P.rate_one, CX.fallback);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N2 a clock that advances only during a hold has not been seen moving: the event wait stays, and there is no fallback");
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(MS(500), SEC(8), false);
    W.hold = true;
    stall_run(SEC(5), SEC(8), true);
    CHECK(CX.st.route_wait && !CX.st.watch_timebase.known, "readings kept through a hold");
    W.hold = false;
    stall_run(MS(150), SEC(8), false);
    CHECK(CX.st.route_wait && CX.st.watch_timebase.moving_ns == 0,
          "the first comparison after the hold ended the wait");
    stall_run(SEC(60), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && CX.st.route_wait && P.rate_one >= 4,
          "rate %d, fallback %d", P.rate_one, CX.fallback);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N3 both clocks set back 6 s and playing on, with an extra evaluation 0.5 ms after every fifth, in 100 ms steps or not, whatever the player reports: nothing");
    for (int mode = 0; mode < 4; mode++) {
        stall_begin(&s);
        P.current_valid = true;
        int64_t t = stall_t, c = stall_c;
        for (int n = 1; n <= 200; n++) {
            t += MS(50);
            c += MS(50);
            P.current_ns = c;
            tick_c(t, c + SEC(8), c);
        }
        c -= SEC(6);
        P.time_control = mode & 2 ? AVFAO_TIME_CONTROL_PLAYING : 0;
        for (int n = 1; n <= 600; n++) {
            for (int extra = 0; extra < (n % 5 == 0 ? 2 : 1); extra++) {
                int64_t d = extra ? MS(1) / 2 : MS(50);
                t += d;
                c += d;
                P.current_ns = mode & 1 ? c / MS(100) * MS(100) : c;
                tick_c(t, c + SEC(8), P.current_ns);
            }
        }
        CHECK(stall_quiet(1), "mode %d: rate %d, lines %d", mode, P.rate_one, F.nlines);
        cx_finish();
    }
    vector_end();

    vector_begin("9.3.10 N4 the commit step: what changes while the warning or the error is logged cancels that step's action (the hold, a player that reports playing, a clock that moved, a time jump on its way, the end of the stream arriving), and leaves it for a later evaluation");
    // The hold set while the warning is logged: the warning stands, the
    // request is not made.
    stall_begin(&s);
    W.log_posts_at = STALL_WARN;
    W.on_log = on_log_hold;
    stall_run(SEC(2), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1 && P.rate_one == 1 && !CX.st.watch_requested,
          "requested under a hold: rate %d", P.rate_one);
    stall_run(SEC(10), SEC(8), false);
    CHECK(count_prefix(STALL_WARN) == 1 && P.rate_one == 1 && F.nlines == 1, "held");
    cx_finish();
    // The hold set while the error is logged: no fallback.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    W.log_posts_at = STALL_ERR;
    W.on_log = on_log_hold;
    stall_run(SEC(2), SEC(8), false);
    CHECK(count_text(STALL_ERR) == 1 && !CX.fallback && F.reloads == 0 && P.rate_zero == 0,
          "fell back under a hold");
    stall_run(SEC(10), SEC(8), false);
    CHECK(!CX.fallback && P.rate_one == 2 && F.nlines == 2, "held");
    cx_finish();
    // The player reports playing, its clock 50 ms on, while the error is
    // logged.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    W.log_posts_at = STALL_ERR;
    W.on_log = on_log_playing_and_on;
    stall_run(SEC(2), SEC(8), false);
    CHECK(count_text(STALL_ERR) == 1 && !CX.fallback && F.reloads == 0 &&
          !CX.st.watch_requested, "fell back on a player that began to play");
    cx_finish();
    // It only reports playing: no fallback while it does, and the fallback
    // when it stops.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    W.log_posts_at = STALL_ERR;
    W.on_log = on_log_playing;
    stall_run(SEC(2), SEC(8), false);
    CHECK(count_text(STALL_ERR) == 1 && !CX.fallback && CX.st.watch_requested,
          "fell back on a player that reports playing");
    stall_run(SEC(10), SEC(8), false);
    W.on_log = NULL;
    P.time_control = 0;
    stall_run(MS(50), SEC(8), false);
    CHECK(count_text(STALL_ERR) == 2 && CX.fallback && F.reloads == 1, "not left for later");
    cx_finish();
    // The clock reads 1 ms on while the error is logged, and stands there:
    // a change, so the park starts again.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    W.log_posts_at = STALL_ERR;
    W.on_log = on_log_one_ms;
    stall_run(SEC(2), SEC(8) - MS(1), false);
    CHECK(count_text(STALL_ERR) == 1 && !CX.fallback && !CX.st.watch_requested &&
          CX.st.watch_moving, "fell back on a clock that moved");
    stall_run(MS(100), SEC(8) - MS(1), false);
    CHECK(CX.st.watch_since_ns == stall_t, "park not timed");
    stall_run(SEC(2), SEC(8) - MS(1), false);
    CHECK(P.rate_one == 3 && !CX.fallback, "no second request");
    stall_run(SEC(2), SEC(8) - MS(1), false);
    CHECK(CX.fallback && count_text(STALL_ERR) == 2, "no fallback");
    cx_finish();
    // A time jump on its way to the sink when the fallback is due: not
    // taken as this item's, so no event; it only puts the fallback off.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    stall_run(MS(1950), SEC(8), false);
    W.jump_pending_after = W.pause_pending_calls + 1;
    stall_run(MS(50), SEC(8), false);
    CHECK(!CX.fallback && count_text(STALL_ERR) == 0 && !CX.st.route_wait &&
          CX.st.watch_requested, "fell back with a time jump on its way");
    W.jump_pending_after = 0;
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1 && count_text(STALL_ERR) == 1, "not left for later");
    cx_finish();
    // The same while the error is logged.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    W.log_posts_at = STALL_ERR;
    W.log_posts_jump = true;
    stall_run(SEC(2), SEC(8), false);
    CHECK(!CX.fallback && count_text(STALL_ERR) == 1, "fell back past a time jump");
    cx_finish();
    // mpv queues the end of the stream while the error is logged: no
    // fallback, which could only replay or cut the tail, and nothing else.
    stall_begin(&s);
    F.queued = CX.carrier_rate / 2;
    stall_run(SEC(2), SEC(8), false);
    W.log_posts_at = STALL_ERR;
    W.on_log = on_log_eof_queued;
    stall_run(SEC(2), SEC(8), false);
    CHECK(count_text(STALL_ERR) == 1 && !CX.fallback && F.reloads == 0 && F.reads == 0,
          "fell back with the end of the stream queued");
    stall_run(SEC(60), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && F.reads == 0 && !CX.eof && P.rate_one == 2 &&
          count_text(STALL_ERR) == 1,
          "after the end of the stream was queued: reads %d, rate %d", F.reads, P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N6 what the fallback goes on is read after the request: one reading after it and then none is no evidence; the clock has to be seen to stand for the stall time");
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2 && CX.st.watch_timebase.known &&
          CX.st.watch_timebase.last_at_ns == stall_t &&
          CX.st.watch_timebase.still_ns == stall_t, "the earlier readings were kept");
    stall_run(MS(50), SEC(8), false);
    P.timebase_valid = false;
    stall_run(SEC(10), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && P.rate_one == 2, "fell back on one reading");
    P.timebase_valid = true;
    stall_run(SEC(2), SEC(8), false);
    CHECK(!CX.fallback, "fell back before the clock had stood for the stall time");
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 2, "no fallback");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N7 moving is half real time or better, comparison after comparison, for half a second: less, or with a break, the event wait stays; extra evaluations 0.5 ms apart do not break it");
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    // 0.4 of real time for 10 s: a change at every comparison, never moving.
    for (int i = 0; i < 200; i++) {
        stall_t += MS(50);
        stall_c += MS(20);
        stall_tick(SEC(8));
    }
    CHECK(CX.st.route_wait && stall_quiet(1), "0.4x ended the wait: rate %d", P.rate_one);
    // Real time for 350 ms, then standing for 200 ms, over and over.
    for (int i = 0; i < 20; i++) {
        stall_run(MS(350), SEC(8), true);
        stall_run(MS(200), SEC(8), false);
    }
    CHECK(CX.st.route_wait && stall_quiet(1), "broken runs ended the wait");
    // Real time, with an extra evaluation 0.5 ms after every one.
    for (int i = 0; i < 12; i++) {
        stall_t += MS(50);
        stall_c += MS(50);
        stall_tick(SEC(8));
        stall_t += MS(1) / 2;
        stall_c += MS(1) / 2;
        stall_tick(SEC(8));
    }
    CHECK(!CX.st.route_wait && stall_quiet(1), "600 ms of movement did not end the wait");
    cx_finish();
    // Exactly half real time is moving.
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    for (int i = 0; i < 12; i++) {
        stall_t += MS(50);
        stall_c += MS(25);
        stall_tick(SEC(8));
    }
    CHECK(!CX.st.route_wait, "0.5x did not end the wait");
    cx_finish();
    // Real time for 300 ms, then unreadable for 300 ms while it runs on,
    // over and over: a gap ends the run.
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    for (int i = 0; i < 20; i++) {
        P.timebase_valid = true;
        stall_run(MS(300), SEC(8), true);
        P.timebase_valid = false;
        stall_run(MS(300), SEC(8), true);
    }
    CHECK(CX.st.route_wait && stall_quiet(1), "runs across gaps ended the wait");
    cx_finish();
    // A clock that swings 100 ms back and forth changes at every
    // comparison and is never moving.
    stall_begin(&s);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    for (int i = 1; i <= 400; i++) {
        stall_t += MS(50);
        P.timebase_ns = stall_c + (i / 2 % 2) * MS(100);
        tick(stall_t, stall_c + SEC(8));
    }
    CHECK(CX.st.route_wait && stall_quiet(1), "a swing ended the wait: rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N8 every clock that has given a reading has to be still: one that creeps, or goes out of sight, keeps the fallback away");
    // The timebase stands; the item time creeps 2 ms a step after the
    // request: not a change, so no new park, and not still.
    stall_begin(&s);
    P.current_valid = true;
    P.current_ns = SEC(1);
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2, "no request");
    for (int i = 0; i < 200; i++) {
        P.current_ns += MS(2);
        stall_run(MS(50), SEC(8), false);
    }
    CHECK(!CX.fallback && P.rate_one == 2 && F.nlines == 1, "fell back on a creeping clock");
    // The item time keeps its record across the request, and with it the
    // evaluations at which it is compared: the first after the creep ends
    // is 50 ms on, against a reading from during the creep, so the clock is
    // still from there.
    stall_run(SEC(2), SEC(8), false);
    CHECK(!CX.fallback, "early fallback");
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 2, "no fallback once it stood");
    cx_finish();
    // The timebase reads 3 ms on at every other evaluation and back at the
    // one between: never a change, and the readings that are skipped are
    // seen all the same, so never still.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2, "no request");
    for (int i = 1; i <= 400; i++) {
        stall_t += MS(50);
        P.timebase_ns = stall_c + (i % 2) * MS(3);
        tick(stall_t, stall_c + SEC(8));
    }
    CHECK(!CX.fallback && P.rate_one == 2 && F.nlines == 1,
          "fell back on a clock that stirs between the comparisons");
    // The last reading that differed was the one before the last.
    stall_run(MS(1900), SEC(8), false);
    CHECK(!CX.fallback, "early fallback");
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1, "no fallback once it stood");
    cx_finish();
    // The item time is read after the request and then cannot be.
    stall_begin(&s);
    P.current_valid = true;
    P.current_ns = SEC(1);
    stall_run(SEC(2) + MS(500), SEC(8), false);
    P.current_valid = false;
    stall_run(SEC(30), SEC(8), false);
    CHECK(!CX.fallback && P.rate_one == 2, "fell back with a clock out of sight");
    P.current_valid = true;
    stall_run(SEC(2), SEC(8), false);
    CHECK(!CX.fallback, "fell back before it had stood for the stall time");
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1, "no fallback");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N9 a notification posted before mpv's own unpause, start or reset and delivered after it is dropped: it cannot latch the system pause again");
    stall_begin(&s);
    stall_run(SEC(1), SEC(8), false);
    // The interruption is posted, and before its block reaches the queue
    // mpv pauses and unpauses the output.
    int64_t posted_at = stall_t;
    F.now = stall_t += MS(10);
    avfao_cx_pause(&CX, true);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    F.now = stall_t += MS(10);
    avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_INTERRUPTED, posted_at);
    avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_ROUTE_LOST, posted_at);
    CHECK(!CX.st.system_pause, "a stale interruption latched the pause");
    clear_lines();
    // The watch is not latched: the request a stall time after the unpause.
    stall_run(SEC(2) - MS(60), SEC(8), false);
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 0, "early: rate %d", P.rate_one);
    stall_run(MS(50), SEC(8), false);
    CHECK(P.rate_one == 3 && count_prefix(STALL_WARN) == 1, "latched: rate %d", P.rate_one);
    // One posted after the unpause latches as ever, whenever it arrives.
    avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_INTERRUPTED, posted_at + MS(10));
    CHECK(CX.st.system_pause, "an interruption after the unpause did not latch");
    cx_finish();
    // The bindings stamp a notification before anything else. The unpause
    // runs between the stamp and the block, a nanosecond after the stamp:
    // the unpause is the later of the two, for every kind of notification.
    stall_begin(&s);
    stall_run(SEC(1), SEC(8), false);
    posted_at = stall_t;
    F.now = stall_t += 1;
    avfao_cx_pause(&CX, true);
    F.read_limit = 0;
    avfao_cx_pause(&CX, false);
    F.read_limit = -1;
    {
        int64_t since = CX.st.watch_since_ns;
        avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_INTERRUPTED, posted_at);
        avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_ROUTE_LOST, posted_at);
        avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_ROUTE_CHANGED, posted_at);
        avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_TIME_JUMPED, posted_at);
        CHECK(!CX.st.system_pause && CX.st.watch_since_ns == since && !CX.st.watch_moving,
              "a notification stamped before the unpause took effect after it");
    }
    cx_finish();
    // The same across a start and across a reset.
    for (int reset = 0; reset < 2; reset++) {
        stall_begin(&s);
        posted_at = stall_t;
        F.now = stall_t += MS(10);
        F.read_limit = 0;
        if (reset)
            avfao_cx_reset(&CX);
        avfao_cx_start(&CX);
        F.read_limit = -1;
        F.now = stall_t += MS(10);
        avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_INTERRUPTED, posted_at);
        CHECK(!CX.st.system_pause, "a stale interruption latched across a %s",
              reset ? "reset" : "start");
        avfao_cx_system_event_posted(&CX, AVFAO_SYSTEM_INTERRUPTED, stall_t);
        CHECK(CX.st.system_pause, "a fresh interruption did not latch");
        cx_finish();
    }
    vector_end();

    vector_begin("9.3.10 P1 two stops with an event between them: the first never counts towards the second (a route change, a time jump, a hold, a player that waits; each with 50 ms of playback at the event)");
    for (int kind = 0; kind < 4; kind++) {
        for (int second = 600; second <= 1900; second += 650) {
            stall_begin(&s);
            stall_run(SEC(5), SEC(8), true);
            // The first stop, 1.6 s.
            stall_run(MS(1600), SEC(8), false);
            // The event, and 50 ms of playback with it.
            F.now = stall_t;
            if (kind == 0)
                avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
            if (kind == 1)
                avfao_cx_system_event(&CX, AVFAO_SYSTEM_TIME_JUMPED);
            if (kind == 2)
                W.hold = true;
            if (kind == 3)
                P.time_control = AVFAO_TIME_CONTROL_WAITING;
            stall_run(MS(50), SEC(8), true);
            W.hold = false;
            P.time_control = 0;
            // The second stop, and then the player resumes by itself.
            stall_run(MS(second), SEC(8), false);
            stall_run(SEC(5), SEC(8), true);
            CHECK(stall_quiet(1), "event %d, second stop %d ms: rate %d, lines %d", kind,
                  second, P.rate_one, F.nlines);
            cx_finish();
        }
    }
    // A second stop that lasts: the request a stall time after the first
    // comparison that showed the clock standing in it, and no earlier.
    stall_begin(&s);
    stall_run(SEC(5), SEC(8), true);
    stall_run(MS(1600), SEC(8), false);
    F.now = stall_t;
    avfao_cx_system_event(&CX, AVFAO_SYSTEM_ROUTE_CHANGED);
    stall_run(MS(50), SEC(8), true);
    {
        int64_t stopped = stall_t;
        stall_settle(SEC(8));
        CHECK(CX.st.watch_since_ns == stopped + MS(100), "park timed %" PRId64 " ms into it",
              (CX.st.watch_since_ns - stopped) / 1000000);
        stall_expect(SEC(2), -1, SEC(8));
        CHECK(stall_t == stopped + MS(2100), "request %" PRId64 " ms into the second stop",
              (stall_t - stopped) / 1000000);
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N11 the commit step asks the player first, and samples the hold, mpv's queued end of file and the pending notifications after its last question: no player getter lies between them and the action, and whatever appears during any getter cancels the action");
    // The order, at the request and at the fallback.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2 && W.rate_at > 0 && W.rate_hold_at == W.rate_at &&
          W.rate_eof_at == W.rate_at && W.rate_pending_at == W.rate_at,
          "request: getters %d, hold %d, end of file %d, pending %d", W.rate_at,
          W.rate_hold_at, W.rate_eof_at, W.rate_pending_at);
    stall_run(SEC(2), SEC(8), false);
    CHECK(CX.fallback && P.rate_zero == 1 && W.rate_hold_at == W.rate_at &&
          W.rate_eof_at == W.rate_at && W.rate_pending_at == W.rate_at,
          "fallback: getters %d, hold %d, end of file %d, pending %d", W.rate_at,
          W.rate_hold_at, W.rate_eof_at, W.rate_pending_at);
    cx_finish();
    {
        void (*changes[])(void) = {change_hold, change_eof_queued, change_pause_pending,
                                   change_route_pending, change_jump_pending};
        // How many getters the commit before the fallback calls: from the
        // error line to the fallback's own rate call.
        stall_begin(&s);
        stall_run(SEC(2), SEC(8), false);
        W.log_posts_at = STALL_ERR;
        commit_change = NULL;
        commit_k = 0;
        W.on_log = on_log_arm_query;
        stall_run(SEC(2), SEC(8), false);
        int getters = W.rate_at - commit_logged_at;
        CHECK(CX.fallback && getters >= 4, "getters in the fallback's commit: %d", getters);
        cx_finish();
        for (int c = 0; c < 5; c++) {
            for (int k = 1; k <= getters; k++) {
                stall_begin(&s);
                stall_run(SEC(2), SEC(8), false);
                W.log_posts_at = STALL_ERR;
                commit_change = changes[c];
                commit_k = k;
                W.on_log = on_log_arm_query;
                stall_run(SEC(2), SEC(8), false);
                CHECK(count_text(STALL_ERR) == 1 && !W.on_query && !CX.fallback &&
                      F.reloads == 0 && P.rate_zero == 0,
                      "change %d during getter %d of the fallback's commit: fallback %d", c,
                      k, CX.fallback);
                cx_finish();
            }
        }
        // The same at the request. The end of the stream arriving does not
        // cancel a request: it becomes the stream's one.
        stall_begin(&s);
        commit_change = NULL;
        commit_k = 0;
        W.on_log = on_log_arm_query;
        stall_run(SEC(2), SEC(8), false);
        getters = W.rate_at - commit_logged_at;
        CHECK(P.rate_one == 2 && getters >= 4, "getters in the request's commit: %d", getters);
        cx_finish();
        for (int c = 0; c < 5; c++) {
            for (int k = 1; k <= getters; k++) {
                stall_begin(&s);
                commit_change = changes[c];
                commit_k = k;
                W.on_log = on_log_arm_query;
                stall_run(SEC(2), SEC(8), false);
                if (changes[c] == change_eof_queued) {
                    CHECK(P.rate_one == 2 && CX.st.watch_end_requested && !W.on_query,
                          "end of file during getter %d of the request's commit: rate %d", k,
                          P.rate_one);
                } else {
                    CHECK(count_prefix(STALL_WARN) == 1 && !W.on_query && P.rate_one == 1,
                          "change %d during getter %d of the request's commit: rate %d", c, k,
                          P.rate_one);
                }
                cx_finish();
            }
        }
    }
    vector_end();

    vector_begin("9.3.10 N12 straight after the request an ordinary evaluation runs: a player that waits from the rate call on, or a hold set during it, is an event even when it is over by the next step, so no fallback; a clock that moves at the request starts a new park, which needs its own request");
    // The player waits from the rate call on and has given up by the next
    // evaluation.
    stall_begin(&s);
    W.on_rate = change_waiting;
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2 && CX.st.route_wait && CX.st.watch_waiting && !CX.st.watch_requested,
          "the wait was not taken in: event wait %d", CX.st.route_wait);
    P.time_control = 0;
    stall_run(SEC(10), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && count_text(STALL_ERR) == 0 && P.rate_one == 3,
          "after a wait at the request: fallback %d, rate %d", CX.fallback, P.rate_one);
    cx_finish();
    // The hold is set during the rate call and released before the next
    // evaluation.
    stall_begin(&s);
    W.on_rate = change_hold;
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2 && CX.st.route_wait && CX.st.held && !CX.st.watch_requested,
          "the hold was not taken in: event wait %d", CX.st.route_wait);
    W.hold = false;
    stall_run(SEC(10), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0 && count_text(STALL_ERR) == 0 && P.rate_one == 3,
          "after a hold at the request: fallback %d, rate %d", CX.fallback, P.rate_one);
    cx_finish();
    // The clock gains 50 ms at the request and stands again: a change, seen
    // against the reading taken before the request, so the park starts
    // again with no request of its own. Its request, then the fallback.
    stall_begin(&s);
    // The clock moves inside the rate-1 call itself, so the evaluation the
    // watch runs straight after its request is the one that must see it.
    P.clock_after_rate_set = true;
    P.clock_after_rate = stall_c + MS(50);
    stall_run(SEC(2), SEC(8), false);
    P.clock_after_rate_set = false;
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1, "no request");
    CHECK(!CX.st.watch_requested && CX.st.watch_moving,
          "the request step did not see the clock it moved");
    stall_c += MS(50);
    stall_run(MS(50), SEC(8) - MS(50), false);
    CHECK(!CX.st.watch_requested, "a clock that moved at the request");
    stall_expect(SEC(2), SEC(2), SEC(8) - MS(50));
    CHECK(P.rate_one == 3 && count_prefix(STALL_WARN) == 2 && count_text(STALL_ERR) == 1,
          "rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N13 a player getter that takes longer than the comparison gap in the fallback's last commit: no fallback on that reading; the evidence is gathered again");
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2, "no request");
    W.log_posts_at = STALL_ERR;
    commit_change = change_slow_read;
    commit_k = 1;
    W.on_log = on_log_arm_query;
    stall_run(SEC(2), SEC(8), false);
    CHECK(count_text(STALL_ERR) == 1 && !W.on_query && !CX.fallback && F.reloads == 0,
          "a fallback on a reading that took 300 ms: fallback %d", CX.fallback);
    // The slow reading left a gap between comparisons, so the clock must be
    // seen still for the stall time again before the fallback. It still
    // stands, and the readings now come in time.
    stall_run(SEC(1), SEC(8), false);
    CHECK(!CX.fallback, "a fallback before the clock was seen still again for the stall time");
    stall_run(SEC(2), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1 && count_text(STALL_ERR) == 2 && P.rate_one == 2,
          "no fallback once the reading came in time: fallback %d, rate %d", CX.fallback,
          P.rate_one);
    cx_finish();
    // The clocks stop answering 200 ms before the fallback is due, and the
    // last commit's first getter takes 100 ms: the getters answer within
    // 250 ms, but the clocks were last compared 300 ms before they did. No
    // fallback on that evidence; once the clocks answer again, it follows.
    stall_begin(&s);
    stall_run(SEC(2), SEC(8), false);
    CHECK(P.rate_one == 2, "no request");
    stall_run(MS(1800), SEC(8), false);
    P.timebase_valid = false;
    P.current_valid = false;
    W.log_posts_at = STALL_ERR;
    commit_change = change_read_takes_100ms;
    commit_k = 1;
    W.on_log = on_log_arm_query;
    stall_run(MS(400), SEC(8), false);
    CHECK(!CX.fallback && F.reloads == 0,
          "a fallback on comparisons older than 250 ms when the getters answered: fallback %d",
          CX.fallback);
    P.timebase_valid = true;
    P.current_valid = true;
    stall_run(SEC(3), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1, "no fallback once the clocks answered again: fallback %d",
          CX.fallback);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N14 the recovering item clock disappears after its first read");
    stall_begin(&s);
    P.current_valid = true;
    P.current_ns = SEC(1);
    stall_run(MS(3950), SEC(8), false);
    W.lose_item_after_read = true;
    P.current_ns = MS(1050);
    stall_run(MS(50), SEC(8), false);
    CHECK(!P.current_valid && CX.st.watch_clock_ns == MS(1050) &&
          !CX.st.watch_requested && !CX.fallback && !F.reloads && !count_text(STALL_ERR),
          "item recovery lost: fallback %d", CX.fallback);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N15 a returning item clock answers 300 ms after its last comparison");
    stall_begin(&s);
    P.current_valid = true;
    P.current_ns = SEC(1);
    stall_tick(SEC(8)); // Align both clocks on the 100 ms comparison boundary.
    stall_run(MS(3800), SEC(8), false);
    CHECK(CX.st.watch_item_time.last_at_ns == MS(5100), "last comparison");
    P.current_valid = false;
    stall_run(MS(150), SEC(8), false);
    P.current_valid = true;
    W.query_at = W.queries + 1;
    W.on_query = change_read_takes_100ms;
    stall_run(MS(50), SEC(8), false);
    CHECK(stall_t == MS(5400) && !CX.fallback && !count_text(STALL_ERR),
          "fallback across a gap: %d", CX.fallback);
    stall_run(MS(1950), SEC(8), false);
    CHECK(!CX.fallback, "getter time counted as still");
    stall_run(MS(50), SEC(8), false);
    CHECK(CX.fallback && F.reloads == 1 && P.rate_one == 2, "no fallback after fresh evidence");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 N16 large forward and reverse clock jumps restart the park");
    stall_begin(&s);
    stall_run(MS(3950), SEC(8), false);
    const int64_t jumps[] = {SEC(1000000000), INT64_MIN, INT64_MAX, -1};
    for (int i = 0; i < 4; i++) {
        tick_c(stall_t += MS(50), SEC(9), jumps[i]);
        CHECK(CX.st.watch_moving && !CX.st.watch_requested && !CX.fallback,
              "jump %d missed", i);
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.10 E1 feed steps: a title's tail parked for good: one request and nothing else; the sink reads nothing from mpv while it is parked, and there is no fallback");
    stall_steps_begin(&s);
    stall_steps(MS(100), false);
    stall_steps(SEC(20), true);
    // mpv's decoder is done: less than one read, and the end of file, are
    // queued, so the prefetch guard holds an ordinary read back.
    F.queued = 1000;
    W.eof_queued = true;
    clear_lines();
    {
        int reads = F.reads, rate = P.rate_one;
        stall_steps_settle();
        stall_steps(MS(1950), false);
        CHECK(P.rate_one == rate && count_prefix(STALL_WARN) == 0, "early request");
        stall_steps(MS(50), false);
        CHECK(P.rate_one == rate + 1 && F.reads == reads && !CX.eof, "request %d, reads %d",
              P.rate_one - rate, F.reads - reads);
        // What mpv still holds, and its end of file, are there to be read:
        // the watch leaves them to mpv.
        W.drain_left = 1000;
        F.on_read = drain_source;
        stall_steps(SEC(60), false);
        CHECK(P.rate_one == rate + 1 && !CX.fallback && F.reloads == 0 && F.reads == reads &&
              !CX.eof && F.stop_streaming == 0 && W.drain_left == 1000 && W.drain_given == 0 &&
              count_prefix(STALL_WARN) == 1 && count_text(STALL_ERR) == 0,
              "after the request: requests %d, reads %d, eof %d", P.rate_one - rate,
              F.reads - reads, CX.eof);
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.10 feed steps: a park stops the reads; rate 1 again at 2 s restarts them");
    stall_steps_begin(&s);
    stall_steps(MS(100), false);
    stall_steps(SEC(20), true);
    CHECK(P.rate_one == 1 && CX.st.deadline_cleared, "not playing: rate %d", P.rate_one);
    CHECK(CX.delivered == CX.win.head && avfao_cx_delivered(&CX) == CX.fed_ns,
          "delivered %" PRId64 " of %" PRId64, CX.delivered, CX.win.head);
    int64_t parked_at = avfao_cx_clock(&CX);
    // The park is timed from the first comparison that shows the clock
    // standing.
    stall_steps_settle();
    stall_steps(MS(950), false);
    int reads = F.reads;
    stall_steps(SEC(1), false);
    CHECK(F.reads == reads, "reads while parked: %d", F.reads - reads);
    CHECK(P.rate_one == 1 && count_prefix(STALL_WARN) == 0, "early request");
    stall_steps(MS(50), false);
    CHECK(P.rate_one == 2 && count_prefix(STALL_WARN) == 1, "rate %d", P.rate_one);
    stall_steps(SEC(10), true);
    CHECK(avfao_cx_clock(&CX) == parked_at + SEC(10), "clock %" PRId64, avfao_cx_clock(&CX));
    CHECK(F.reads > reads + 90, "reads after recovery: %d", F.reads - reads);
    CHECK(P.rate_one == 2 && P.seeks == 0 && P.rate_zero == 0 && F.reloads == 0 &&
          !CX.fallback, "more than one request");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 feed steps: parked for good: one fallback, then every step does nothing");
    stall_steps_begin(&s);
    stall_steps(MS(100), false);
    stall_steps(SEC(20), true);
    clear_lines();
    stall_steps_settle();
    stall_steps(MS(3950), false);
    CHECK(P.rate_one == 2 && !CX.fallback && F.reloads == 0, "before 4 s");
    stall_steps(MS(50), false);
    CHECK(CX.fallback && F.reloads == 1 && P.rate_zero == 1, "at 4 s: reloads %d", F.reloads);
    CHECK(find_prefix(STALL_WARN) >= 0 && find_prefix(STALL_WARN) < find_text(STALL_ERR),
          "line order");
    CHECK(has_line(AVFAO_ERR, STALL_ERR) && count_text("falling back to PCM") == 0,
          "error line");
    CHECK(avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3), "block not recorded");
    uint64_t heartbeat = CX.heartbeat;
    reads = F.reads;
    int serves = P.serves, lines = F.nlines;
    stall_steps(SEC(60), false);
    CHECK(F.reloads == 1 && P.rate_one == 2 && P.rate_zero == 1 && P.seeks == 0,
          "reloads %d, rate %d", F.reloads, P.rate_one);
    CHECK(CX.heartbeat == heartbeat && F.reads == reads && P.serves == serves &&
          F.nlines == lines, "a step acted after the fallback");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 feed steps: paused, with loader-triggered steps: nothing, then a normal resume");
    stall_steps_begin(&s);
    stall_steps(MS(100), false);
    stall_steps(SEC(20), true);
    stall_steps(SEC(1), false);
    avfao_cx_pause(&CX, true);
    clear_lines();
    P.rate_calls = P.rate_one = P.rate_zero = 0;
    reads = F.reads;
    stall_steps(SEC(60), false);
    CHECK(P.rate_calls == 0 && P.seeks == 0 && F.reloads == 0 && !CX.fallback &&
          F.reads == reads, "calls %d", P.rate_calls);
    CHECK(count_prefix(STALL_WARN) == 0 && count_text(STALL_ERR) == 0, "stall lines");
    avfao_cx_pause(&CX, false);
    stall_steps(MS(600), false);
    stall_steps(SEC(10), true);
    CHECK(P.rate_one == 1 && P.rate_calls == 1, "resume: rate %d", P.rate_one);
    CHECK(count_prefix("compressed clock resumed after 0.650 s") == 1, "resumed line");
    CHECK(count_prefix(STALL_WARN) == 0 && F.reloads == 0 && !CX.fallback, "stall watch");
    cx_finish();
    vector_end();

    vector_begin("9.3.10 feed steps: the source runs dry and the clock stops at the fed duration: nothing");
    stall_steps_begin(&s);
    stall_steps(MS(100), false);
    stall_steps(SEC(20), true);
    // mpv has nothing more for now; a loader request waits at the write head.
    F.read_limit = 0;
    F.queued = 0;
    P.gap = 0;
    clear_lines();
    stall_steps(SEC(120), true);
    CHECK(avfao_cx_clock(&CX) == CX.fed_ns, "the clock did not reach the fed duration");
    CHECK(P.rate_one == 1 && P.seeks == 0 && P.rate_zero == 0 && F.reloads == 0 &&
          !CX.fallback && count_prefix(STALL_WARN) == 0, "starved: rate %d", P.rate_one);
    // The source comes back and playback goes on.
    F.read_limit = -1;
    F.queued = 1 << 30;
    stall_steps(SEC(30), true);
    CHECK(P.rate_one == 1 && F.reloads == 0 && !CX.fallback &&
          count_prefix(STALL_WARN) == 0, "after the source came back: rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 feed steps: the player stops taking data: fed runs ahead, delivered does not, nothing");
    stall_steps_begin(&s);
    stall_steps(MS(100), false);
    stall_steps(SEC(20), true);
    // The request is gone (a reconnect); the clock plays out what it has.
    W.loader = false;
    int64_t had = avfao_cx_delivered(&CX);
    clear_lines();
    stall_steps(SEC(7) + MS(500), true);
    P.timebase_ns = had - MS(500);
    stall_steps(SEC(120), false);
    CHECK(avfao_cx_delivered(&CX) == had && had < CX.fed_ns, "delivered %" PRId64 " for %"
          PRId64, avfao_cx_delivered(&CX), had);
    CHECK(P.rate_one == 1 && F.reloads == 0 && !CX.fallback && count_prefix(STALL_WARN) == 0,
          "rate %d", P.rate_one);
    cx_finish();
    vector_end();

    vector_begin("9.3.10 feed steps: Vivid's AirPlay options: slow start and slow resume as before");
    s.grace = 1;
    s.first_grace = 0.25;
    s.anchor_start = s.anchor_resume = true;
    s.initial_mode = true;
    stall_steps_begin(&s);
    stall_steps(MS(300), false);
    CHECK(P.rate_one == 2 && P.seeks == 1, "recovery seek: rate %d, seeks %d",
          P.rate_one, P.seeks);
    stall_steps(MS(800), false);
    stall_steps(SEC(30), true);
    CHECK(count_prefix("compressed clock engaged after 1.100 s, seeked 1, anchors ") == 1 &&
          CX.st.anchors > 0, "engaged");
    avfao_cx_pause(&CX, true);
    F.now += SEC(60);
    avfao_cx_pause(&CX, false);
    stall_steps(MS(1900), false);
    stall_steps(SEC(30), true);
    CHECK(count_prefix("compressed clock resumed after 1.950 s, anchors ") == 1, "resumed");
    CHECK(P.rate_one == 3 && P.seeks == 1, "rate %d, seeks %d", P.rate_one, P.seeks);
    CHECK(count_prefix(STALL_WARN) == 0 && count_text(STALL_ERR) == 0 && F.reloads == 0 &&
          !CX.fallback, "the stall watch acted");
    cx_finish();
    vector_end();
}

// ------------------------------------------------------------ 9.3.11

static bool open_as(const void *owner, enum avfao_kind kind)
{
    struct avfao_open_args args = {
        .kind = kind,
        .format_name = kind == AVFAO_KIND_PCM ? "floatp" :
                       kind == AVFAO_KIND_AC3 ? "spdif-ac3" : "spdif-eac3",
        .channels = 2,
        .accept_compressed = true,
        .owner = owner,
    };
    return avfao_open(&HOST, &session_ops, &open_ops, NULL, &args);
}

// An output of `owner` that has fallen back, as the stall watch leaves it:
// its reload requested and not yet taken by mpv. Not through cx_begin(),
// which forgets every block.
static void block_fall_back(const void *owner, enum avfao_codec codec)
{
    struct avfao_cx_cfg cfg = {.lead = 8, .grace = 2, .first_grace = 2, .owner = owner};
    bool ok = avfao_cx_init(&CX, &WHOST, &wx_ops, NULL, &TRACE, codec, 192000, &cfg);
    CHECK(ok, "avfao_cx_init failed");
    avfao_cx_fallback(&CX);
    W.reload_pending = true;
    CHECK(CX.fallback && avfao_block_recorded(owner, codec) &&
          !avfao_block_standing(owner, codec, F.now), "the block is recorded, not armed");
}

// mpv takes the reload: it clears the event, resets the output and closes it.
static void block_reload_taken(void)
{
    W.reload_pending = false;
    avfao_cx_reset(&CX);
    avfao_cx_close(&CX);
    cx_finish();
}

static void test_block(void)
{
    vector_begin("9.3.11 B1 the reload's own open is refused, once");
    host_reset();
    memset(&W, 0, sizeof(W));
    avfao_block_clear();
    F.now = SEC(100);
    block_fall_back(&owner_a, AVFAO_CODEC_EAC3);
    block_reload_taken();
    CHECK(avfao_block_standing(&owner_a, AVFAO_CODEC_EAC3, F.now), "not armed by the close");
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    clear_lines();
    F.now = SEC(101);
    CHECK(!open_as(&owner_a, AVFAO_KIND_EAC3), "the reload opened passthrough");
    CHECK(count_prefix("not opening spdif-eac3: ") == 1 && F.lines[0].level == AVFAO_FATAL,
          "refusal line");
    CHECK(SS.compressed_opens == 0 && SS.discards == 1, "sink opened");
    CHECK(!avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3), "not consumed");
    CHECK(open_as(&owner_a, AVFAO_KIND_EAC3) && SS.compressed_opens == 1, "refused twice");
    vector_end();

    vector_begin("9.3.11 B2 another mpv instance neither honours the block nor clears it");
    avfao_block_clear();
    F.now = SEC(100);
    block_fall_back(&owner_a, AVFAO_CODEC_EAC3);
    block_reload_taken();
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    CHECK(open_as(&owner_b, AVFAO_KIND_EAC3), "the other instance was refused");
    CHECK(open_as(&owner_b, AVFAO_KIND_PCM), "the other instance's PCM open");
    CHECK(open_as(NULL, AVFAO_KIND_PCM), "an open without an owner");
    CHECK(avfao_block_standing(&owner_a, AVFAO_CODEC_EAC3, F.now),
          "another instance cleared the block");
    CHECK(!open_as(&owner_a, AVFAO_KIND_EAC3), "the reload opened passthrough");
    vector_end();

    vector_begin("9.3.11 B3 a PCM open from the same instance clears its blocks, both formats; so does the instance going away");
    avfao_block_clear();
    block_fall_back(&owner_a, AVFAO_CODEC_EAC3);
    block_reload_taken();
    block_fall_back(&owner_a, AVFAO_CODEC_AC3);
    block_reload_taken();
    block_fall_back(&owner_b, AVFAO_CODEC_AC3);
    block_reload_taken();
    CHECK(avfao_block_standing(&owner_a, AVFAO_CODEC_EAC3, F.now) &&
          avfao_block_standing(&owner_a, AVFAO_CODEC_AC3, F.now), "blocks not set");
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    SS.open_fails = true;
    CHECK(!open_as(&owner_a, AVFAO_KIND_PCM), "open");
    CHECK(!avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3) &&
          !avfao_block_recorded(&owner_a, AVFAO_CODEC_AC3), "block kept");
    CHECK(avfao_block_standing(&owner_b, AVFAO_CODEC_AC3, F.now), "the other's cleared");
    // The instance is destroyed: the bindings release what it owned.
    avfao_block_release(&owner_b);
    CHECK(!avfao_block_recorded(&owner_b, AVFAO_CODEC_AC3), "a destroyed instance's block");
    vector_end();

    vector_begin("9.3.11 B4 mpv resets the output with the reload still pending (a seek, a stop, a replaced title that keeps the output): the block is dropped there");
    avfao_block_clear();
    F.now = SEC(100);
    block_fall_back(&owner_a, AVFAO_CODEC_EAC3);
    // The title is replaced. With gapless audio mpv keeps this output: it
    // resets it, and only the next title's loop takes the reload.
    avfao_cx_reset(&CX);
    CHECK(!avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3), "block kept through the reset");
    W.reload_pending = false;
    avfao_cx_reset(&CX);
    avfao_cx_close(&CX);
    cx_finish();
    CHECK(!avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3), "the late reload armed a block");
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    CHECK(open_as(&owner_a, AVFAO_KIND_EAC3), "the next title's passthrough was refused");
    // Closed with the reload pending and no reset first: dropped as well.
    block_fall_back(&owner_a, AVFAO_CODEC_EAC3);
    avfao_cx_close(&CX);
    cx_finish();
    CHECK(!avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3), "block leaked at the close");
    // A reset after mpv took the reload keeps it for the close to arm.
    block_fall_back(&owner_a, AVFAO_CODEC_EAC3);
    W.reload_pending = false;
    avfao_cx_reset(&CX);
    CHECK(avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3) &&
          !avfao_block_standing(&owner_a, AVFAO_CODEC_EAC3, F.now), "dropped or armed early");
    avfao_cx_close(&CX);
    cx_finish();
    CHECK(avfao_block_standing(&owner_a, AVFAO_CODEC_EAC3, F.now), "not armed");
    vector_end();

    vector_begin("9.3.11 B5 an armed block stands for 5 s from the close; a block that is not armed refuses nothing");
    avfao_block_clear();
    F.now = SEC(100);
    block_fall_back(&owner_a, AVFAO_CODEC_EAC3);
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    CHECK(open_as(&owner_a, AVFAO_KIND_EAC3), "a block that is not armed refused an open");
    CHECK(avfao_block_recorded(&owner_a, AVFAO_CODEC_EAC3), "and was consumed by it");
    // The reload is taken a minute late; the 5 s run from the close.
    F.now = SEC(160);
    block_reload_taken();
    CHECK(avfao_block_standing(&owner_a, AVFAO_CODEC_EAC3, SEC(165) - 1), "expired early");
    CHECK(!avfao_block_standing(&owner_a, AVFAO_CODEC_EAC3, SEC(165)), "not expired");
    F.now = SEC(165);
    CHECK(open_as(&owner_a, AVFAO_KIND_EAC3), "an expired block refused the open");
    F.now = SEC(100);
    block_fall_back(&owner_a, AVFAO_CODEC_EAC3);
    block_reload_taken();
    F.now = SEC(105) - 1;
    CHECK(!open_as(&owner_a, AVFAO_KIND_EAC3), "a standing block let the open through");
    vector_end();

    vector_begin("9.3.11 B6 two instances fall back on one format: each reload is refused once");
    avfao_block_clear();
    F.now = SEC(100);
    block_fall_back(&owner_a, AVFAO_CODEC_EAC3);
    block_reload_taken();
    block_fall_back(&owner_b, AVFAO_CODEC_EAC3);
    block_reload_taken();
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    CHECK(!open_as(&owner_a, AVFAO_KIND_EAC3) && !open_as(&owner_b, AVFAO_KIND_EAC3),
          "a reload opened passthrough");
    CHECK(open_as(&owner_a, AVFAO_KIND_EAC3) && open_as(&owner_b, AVFAO_KIND_EAC3),
          "refused twice");
    vector_end();

    vector_begin("9.3.11 B7 a block is for one format, and an old output's close leaves a newer block alone");
    avfao_block_clear();
    F.now = SEC(100);
    block_fall_back(&owner_a, AVFAO_CODEC_AC3);
    uint64_t old_generation = CX.block_generation;
    block_reload_taken();
    memset(&SS, 0, sizeof(SS));
    SS.max = 8;
    CHECK(open_as(&owner_a, AVFAO_KIND_EAC3), "an AC-3 block refused E-AC-3");
    CHECK(avfao_block_standing(&owner_a, AVFAO_CODEC_AC3, F.now), "the AC-3 block went");
    block_fall_back(&owner_a, AVFAO_CODEC_AC3);
    CHECK(CX.block_generation != old_generation, "generations");
    avfao_block_settle(&owner_a, AVFAO_CODEC_AC3, old_generation, false, F.now);
    CHECK(avfao_block_recorded(&owner_a, AVFAO_CODEC_AC3), "a stale close dropped it");
    cx_finish();
    vector_end();

    vector_begin("9.3.11 B8 more blocks than records: the oldest gives way");
    avfao_block_clear();
    static const char owners[AVFAO_BLOCK_SLOTS + 1];
    for (int n = 0; n <= AVFAO_BLOCK_SLOTS; n++) {
        uint64_t generation = avfao_block_record(&owners[n], AVFAO_CODEC_EAC3, SEC(100));
        avfao_block_settle(&owners[n], AVFAO_CODEC_EAC3, generation, true, SEC(100));
    }
    CHECK(!avfao_block_recorded(&owners[0], AVFAO_CODEC_EAC3), "the oldest stayed");
    for (int n = 1; n <= AVFAO_BLOCK_SLOTS; n++)
        CHECK(avfao_block_standing(&owners[n], AVFAO_CODEC_EAC3, SEC(101)), "block %d", n);
    avfao_block_clear();
    vector_end();

    vector_begin("9.3.11 B9 every record taken, the oldest still waiting for its reload: an expired one gives way first");
    avfao_block_clear();
    static const char waiting[AVFAO_BLOCK_SLOTS + 1];
    // The oldest output has fallen back and its reload is not taken yet.
    uint64_t oldest = avfao_block_record(&waiting[0], AVFAO_CODEC_EAC3, SEC(100));
    // Seven newer blocks, each armed by its close and expired by SEC(106).
    for (int n = 1; n < AVFAO_BLOCK_SLOTS; n++) {
        uint64_t generation = avfao_block_record(&waiting[n], AVFAO_CODEC_EAC3, SEC(100));
        avfao_block_settle(&waiting[n], AVFAO_CODEC_EAC3, generation, true, SEC(100));
    }
    // Another output falls back once those have expired.
    avfao_block_record(&waiting[AVFAO_BLOCK_SLOTS], AVFAO_CODEC_EAC3, SEC(106));
    CHECK(avfao_block_recorded(&waiting[0], AVFAO_CODEC_EAC3),
          "the waiting block gave way to the new one");
    // Its reload is taken: the block stands for that reload.
    avfao_block_settle(&waiting[0], AVFAO_CODEC_EAC3, oldest, true, SEC(107));
    CHECK(avfao_block_standing(&waiting[0], AVFAO_CODEC_EAC3, SEC(108)),
          "the reload's block did not stand");
    CHECK(avfao_block_recorded(&waiting[AVFAO_BLOCK_SLOTS], AVFAO_CODEC_EAC3),
          "the new block was not recorded");
    avfao_block_clear();
    vector_end();
}

// ----------------------------------------------------------- 9.3.12

#define TC_LINE "time control: "

static int tc_reason_reads;

static int tcx_reason(void *ctx)
{
    tc_reason_reads++;
    return W.reason;
}

// The stall watch's fake player, counting how often the reason is asked for.
static const struct avfao_cx_ops tcx_ops = {
    .item_create = cx_item_create,
    .item_teardown = cx_item_teardown,
    .set_rate = cx_set_rate,
    .seek_to_start = cx_seek,
    .timebase_time = cx_timebase,
    .current_time = cx_current,
    .item_status = cx_status,
    .time_control = cx_time_control,
    .failure = cx_failure,
    .serve = wx_serve,
    .reader_gap = cx_gap,
    .timer = cx_timer,
    .hold = wx_hold,
    .waiting_reason = tcx_reason,
    .pending_events = wx_pending_events,
};

// The preamble of 9.3.12: a started item whose first reading (paused, no
// reason) has been taken, mpv giving nothing to read and the host clock at
// 0, so that supervision has nothing to do.
static void tc_begin(void)
{
    struct cx_setup s = default_setup();
    wx_begin(&s);
    CX.ops = &tcx_ops;
    F.read_limit = 0;
    tc_reason_reads = 0;
}

// One feed step with the player reporting this status and this reason.
static void tc_step(int time_control, int reason)
{
    P.time_control = time_control;
    W.reason = reason;
    avfao_cx_step(&CX);
}

// The step logged exactly this time-control line, as a warning; the lines
// are cleared for the next step.
static bool tc_logged(const char *text)
{
    bool ok = count_prefix(TC_LINE) == 1 && has_line(AVFAO_WARN, text);
    if (!ok)
        dump_lines();
    clear_lines();
    return ok;
}

static bool tc_silent(void)
{
    bool ok = count_prefix(TC_LINE) == 0;
    if (!ok)
        dump_lines();
    clear_lines();
    return ok;
}

// ^time control: (paused|waiting|playing) reason=([a-z_]+) pos=, and then a
// %.3f: the pattern Vivid reads the line with (2.9).
static bool tc_matches_pattern(const char *text)
{
    static const char *const states[] = {"paused", "waiting", "playing"};
    if (strncmp(text, TC_LINE, strlen(TC_LINE)) != 0)
        return false;
    const char *p = text + strlen(TC_LINE);
    size_t state = 0;
    for (int i = 0; i < 3 && !state; i++) {
        if (strncmp(p, states[i], strlen(states[i])) == 0)
            state = strlen(states[i]);
    }
    if (!state || strncmp(p + state, " reason=", 8) != 0)
        return false;
    p += state + 8;
    size_t reason = strspn(p, "abcdefghijklmnopqrstuvwxyz_");
    if (!reason || strncmp(p + reason, " pos=", 5) != 0)
        return false;
    p += reason + 5;
    size_t whole = strspn(p, "0123456789");
    return whole && p[whole] == '.' && strspn(p + whole + 1, "0123456789") == 3 &&
           p[whole + 4] == '\0';
}

// The fault substrings of 2.9, in its order.
static const char *const fault_substrings[] = {
    "elementary stream window overflow", "discarding burst with odd payload length",
    "discarding burst without syncframe", "skipping unexpected IEC 61937 data type",
    "skipping burst with invalid payload length", "no IEC 61937 sync found",
    "loader requested offset", "playback did not engage",
    "native compressed playback did not start", "player rejected the compressed stream",
    "falling back to PCM",
};

static bool has_fault_substring(const char *text)
{
    for (size_t i = 0; i < sizeof(fault_substrings) / sizeof(fault_substrings[0]); i++) {
        if (strstr(text, fault_substrings[i]))
            return true;
    }
    return false;
}

static void test_time_control(void)
{
    struct cx_setup s = default_setup();

    vector_begin("9.3.12 T1 an item's first reading is logged once, as a warning, after the status line");
    wx_begin(&s);
    CX.ops = &tcx_ops;
    F.read_limit = 0;
    avfao_cx_reset(&CX);
    clear_lines();
    avfao_cx_start(&CX);
    CHECK(count_prefix(TC_LINE) == 1 &&
          has_line(AVFAO_WARN, "time control: paused reason=none pos=0.000"), "first reading");
    CHECK(find_prefix("item status -1 -> 1, time control -1 -> 0") >= 0 &&
          find_prefix("item status ") < find_prefix(TC_LINE), "order");
    int tc_index = find_prefix(TC_LINE);
    CHECK(tc_index >= 0 && tc_matches_pattern(F.lines[tc_index].text), "pattern");
    if (checks_failed_in_vector)
        dump_lines();
    clear_lines();
    // The same state for 300 more steps, heartbeats among them: nothing.
    for (int i = 0; i < 300; i++)
        avfao_cx_step(&CX);
    CHECK(count_prefix("heartbeat: ") > 0 && count_prefix(TC_LINE) == 0, "lines %d",
          count_prefix(TC_LINE));
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T2 each status, on change only, with the compressed clock");
    tc_begin();
    CX.fed_ns = SEC(20);
    P.timebase_ns = MS(1500);
    tc_step(AVFAO_TIME_CONTROL_WAITING, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: waiting reason=none pos=1.500"), "waiting");
    P.timebase_ns = SEC(12) + 345600000;
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: playing reason=none pos=12.346"), "playing");
    for (int i = 0; i < 40; i++) {
        P.timebase_ns += MS(50);
        tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    }
    CHECK(tc_silent(), "a moving clock alone is no change");
    tc_step(AVFAO_TIME_CONTROL_PAUSED, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: paused reason=none pos=14.346"), "paused");
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: playing reason=none pos=14.346"), "playing again");
    // The clock is the compressed clock: never past the fed duration, 0
    // when neither clock can be read or the reading is negative.
    P.timebase_ns = SEC(25);
    tc_step(AVFAO_TIME_CONTROL_PAUSED, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: paused reason=none pos=20.000"), "clamped to fed");
    P.timebase_valid = false;
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: playing reason=none pos=0.000"), "no clock");
    P.timebase_valid = true;
    P.timebase_ns = -5;
    tc_step(AVFAO_TIME_CONTROL_PAUSED, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: paused reason=none pos=0.000"), "negative clock");
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T3 each reason for waiting, on change only");
    tc_begin();
    static const struct { int reason; const char *line; } reasons[] = {
        {AVFAO_WAITING_TO_MINIMIZE_STALLS,
         "time control: waiting reason=minimize_stalls pos=0.000"},
        {AVFAO_WAITING_EVALUATING_BUFFERING_RATE,
         "time control: waiting reason=evaluating_buffering_rate pos=0.000"},
        {AVFAO_WAITING_NO_ITEM, "time control: waiting reason=no_item_to_play pos=0.000"},
        {AVFAO_WAITING_INTERSTITIAL, "time control: waiting reason=interstitial pos=0.000"},
        {AVFAO_WAITING_COORDINATED_PLAYBACK,
         "time control: waiting reason=coordinated_playback pos=0.000"},
        {AVFAO_WAITING_OTHER, "time control: waiting reason=other pos=0.000"},
        {AVFAO_WAITING_NO_REASON, "time control: waiting reason=none pos=0.000"},
    };
    for (size_t i = 0; i < sizeof(reasons) / sizeof(reasons[0]); i++) {
        tc_step(AVFAO_TIME_CONTROL_WAITING, reasons[i].reason);
        CHECK(tc_logged(reasons[i].line), "reason %d", reasons[i].reason);
        for (int n = 0; n < 5; n++)
            tc_step(AVFAO_TIME_CONTROL_WAITING, reasons[i].reason);
        CHECK(tc_silent(), "reason %d repeated", reasons[i].reason);
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T4 a reason without a word of its own is other, and a change between two of them is none");
    tc_begin();
    tc_step(AVFAO_TIME_CONTROL_WAITING, AVFAO_WAITING_COORDINATED_PLAYBACK + 1);
    CHECK(tc_logged("time control: waiting reason=other pos=0.000"), "one past the last");
    tc_step(AVFAO_TIME_CONTROL_WAITING, 99);
    CHECK(tc_silent(), "99 after 7");
    tc_step(AVFAO_TIME_CONTROL_WAITING, -1);
    CHECK(tc_silent(), "-1 after 99");
    tc_step(AVFAO_TIME_CONTROL_WAITING, AVFAO_WAITING_OTHER);
    CHECK(tc_silent(), "other after -1");
    tc_step(AVFAO_TIME_CONTROL_WAITING, AVFAO_WAITING_NO_ITEM);
    CHECK(tc_logged("time control: waiting reason=no_item_to_play pos=0.000"), "a named one");
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T5 the reason is asked for only while the player waits");
    tc_begin();
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_TO_MINIMIZE_STALLS);
    CHECK(tc_logged("time control: playing reason=none pos=0.000"), "playing");
    tc_step(AVFAO_TIME_CONTROL_PAUSED, AVFAO_WAITING_NO_ITEM);
    CHECK(tc_logged("time control: paused reason=none pos=0.000"), "paused");
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_OTHER);
    CHECK(tc_logged("time control: playing reason=none pos=0.000"), "playing again");
    CHECK(tc_reason_reads == 0, "reason reads %d", tc_reason_reads);
    tc_step(AVFAO_TIME_CONTROL_WAITING, AVFAO_WAITING_TO_MINIMIZE_STALLS);
    CHECK(tc_logged("time control: waiting reason=minimize_stalls pos=0.000"), "waiting");
    CHECK(tc_reason_reads > 0, "reason not read");
    cx_finish();
    // A player binding without the reason: none.
    cx_begin(&s);
    F.read_limit = 0;
    P.time_control = AVFAO_TIME_CONTROL_WAITING;
    avfao_cx_step(&CX);
    CHECK(tc_logged("time control: waiting reason=none pos=0.000"), "no binding");
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T6 a status without a word is unknown, once, and fails Vivid's pattern");
    tc_begin();
    tc_step(3, AVFAO_WAITING_TO_MINIMIZE_STALLS);
    CHECK(F.nlines > 0 && !tc_matches_pattern(F.lines[F.nlines - 1].text) &&
          !has_fault_substring(F.lines[F.nlines - 1].text), "pattern or fault");
    CHECK(tc_logged("time control: unknown reason=none pos=0.000"), "unknown");
    tc_step(7, AVFAO_WAITING_NO_REASON);
    CHECK(tc_silent(), "7 after 3");
    tc_step(-1, AVFAO_WAITING_NO_REASON);
    CHECK(tc_silent(), "-1 after 7");
    CHECK(tc_reason_reads == 0, "reason reads %d", tc_reason_reads);
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: playing reason=none pos=0.000"), "playing");
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T7 every line matches Vivid's pattern and carries no fault substring");
    tc_begin();
    int seen = 0;
    static const int states[] = {AVFAO_TIME_CONTROL_PLAYING, AVFAO_TIME_CONTROL_PAUSED,
                                 AVFAO_TIME_CONTROL_WAITING};
    CX.fed_ns = SEC(4000);
    for (int st = 0; st < 3; st++) {
        for (int reason = -1; reason <= AVFAO_WAITING_COORDINATED_PLAYBACK + 1; reason++) {
            P.timebase_ns += SEC(1) + 1234567;
            tc_step(states[st], reason);
            for (int i = 0; i < F.nlines; i++) {
                const char *text = F.lines[i].text;
                if (strncmp(text, TC_LINE, strlen(TC_LINE)) != 0)
                    continue;
                seen++;
                CHECK(F.lines[i].level == AVFAO_WARN, "level of: %s", text);
                CHECK(tc_matches_pattern(text), "pattern: %s", text);
                CHECK(!has_fault_substring(text), "fault substring: %s", text);
            }
            clear_lines();
        }
    }
    // Playing, paused, and nine changes of words among the waiting player's
    // nine values: other, none, the three first named, other, the two newer
    // ones, other.
    CHECK(seen == 11, "lines %d", seen);
    CHECK(has_fault_substring("compressed clock stayed stalled; falling back to PCM") &&
          !tc_matches_pattern("time control: playing reason=none pos=nan") &&
          !tc_matches_pattern("time control: Playing reason=none pos=1.000") &&
          !tc_matches_pattern("item status 0 -> 1, time control 0 -> 1, pos 0.000s, fed 0.000s"),
          "the checks themselves");
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T8 pause and resume: read at feed steps only");
    tc_begin();
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: playing reason=none pos=0.000"), "playing");
    // mpv pauses: the feed timer idles and no step runs, so the player's
    // pause is not read. It plays again by the step that ends the unpause.
    avfao_cx_pause(&CX, true);
    P.time_control = AVFAO_TIME_CONTROL_PAUSED;
    CHECK(tc_silent(), "pause logged a line");
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
    avfao_cx_pause(&CX, false);
    CHECK(tc_silent(), "an unchanged status after the unpause");
    // A loader request runs a step during the pause: the pause is read.
    avfao_cx_pause(&CX, true);
    tc_step(AVFAO_TIME_CONTROL_PAUSED, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: paused reason=none pos=0.000"), "paused");
    P.time_control = AVFAO_TIME_CONTROL_WAITING;
    W.reason = AVFAO_WAITING_EVALUATING_BUFFERING_RATE;
    avfao_cx_pause(&CX, false);
    CHECK(tc_logged("time control: waiting reason=evaluating_buffering_rate pos=0.000"),
          "waiting after the unpause");
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: playing reason=none pos=0.000"), "playing after the unpause");
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T9 reset and a new item: the first reading again; a start without a reset: nothing");
    tc_begin();
    CX.fed_ns = SEC(20);
    P.timebase_ns = SEC(7);
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    CHECK(tc_logged("time control: playing reason=none pos=7.000"), "playing");
    // A seek: reset, with no item and no step, then start with a new item
    // whose player still says playing.
    avfao_cx_reset(&CX);
    avfao_cx_step(&CX);
    CHECK(tc_silent(), "a line with no item");
    P.timebase_ns = 0;
    avfao_cx_start(&CX);
    CHECK(tc_logged("time control: playing reason=none pos=0.000"),
          "the new item's first reading");
    // The end of the stream, then audio again with no reset: the same item.
    CX.eof = true;
    avfao_cx_start(&CX);
    CHECK(has_line(AVFAO_V, "resuming compressed feed after audio EOF"), "the same item");
    CHECK(tc_silent(), "a start with the item kept");
    // Two resets and starts with a waiting player: one line for each item.
    for (int i = 0; i < 2; i++) {
        P.time_control = AVFAO_TIME_CONTROL_WAITING;
        W.reason = AVFAO_WAITING_TO_MINIMIZE_STALLS;
        avfao_cx_reset(&CX);
        avfao_cx_start(&CX);
        CHECK(tc_logged("time control: waiting reason=minimize_stalls pos=0.000"), "item %d", i);
    }
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T10 no line once a fallback is requested; a rejected item's line comes first");
    tc_begin();
    P.failed = true;
    tc_step(AVFAO_TIME_CONTROL_WAITING, AVFAO_WAITING_NO_ITEM);
    int at = find_prefix(TC_LINE), rejected_at = find_prefix("player rejected the compressed stream");
    CHECK(at >= 0 && rejected_at > at && CX.fallback, "order %d %d", at, rejected_at);
    CHECK(tc_logged("time control: waiting reason=no_item_to_play pos=0.000"), "line");
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    tc_step(AVFAO_TIME_CONTROL_PAUSED, AVFAO_WAITING_NO_REASON);
    CHECK(tc_silent() && tc_reason_reads == 1, "after the fallback: reads %d", tc_reason_reads);
    cx_finish();
    vector_end();

    vector_begin("9.3.12 T11 the stall line keeps its numbers: the two newer reasons print as 4");
    static const int newer[] = {AVFAO_WAITING_INTERSTITIAL, AVFAO_WAITING_COORDINATED_PLAYBACK,
                                AVFAO_WAITING_OTHER};
    for (int i = 0; i < 3; i++) {
        stall_begin(&s);
        P.time_control = AVFAO_TIME_CONTROL_WAITING;
        W.reason = newer[i];
        // The wait is an event (3.4.16), so the park is timed afresh from the
        // first standing comparison after it, as in R1.
        stall_run(MS(150), SEC(8), false);
        stall_expect(SEC(2), -1, SEC(8));
        CHECK(has_line(AVFAO_WARN, "compressed clock stalled at 1.000s, delivered 9.000s, "
                       "fed 9.000s, time control 1, waiting reason 4; requesting rate 1 again"),
              "reason %d", newer[i]);
        // Supervision alone runs no diagnostics: the line belongs to the
        // feed step.
        CHECK(count_prefix(TC_LINE) == 0, "a time-control line from supervision");
        if (checks_failed_in_vector)
            dump_lines();
        cx_finish();
    }
    vector_end();

    vector_begin("9.3.12 T12 a title: start, play, pause, resume, seek, end");
    tc_begin();
    // start: the item is made afresh so its first reading is captured here,
    // not cleared with the set-up's lines; it must log exactly one line.
    avfao_cx_reset(&CX);
    clear_lines();
    avfao_cx_start(&CX);
    int lines = count_prefix(TC_LINE);
    CHECK(lines == 1 && has_line(AVFAO_WARN, "time control: paused reason=none pos=0.000"),
          "the first reading: %d lines", lines);
    clear_lines();
    tc_step(AVFAO_TIME_CONTROL_WAITING, AVFAO_WAITING_EVALUATING_BUFFERING_RATE);
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    for (int i = 0; i < 1200; i++)  // a minute of play
        avfao_cx_step(&CX);
    lines += count_prefix(TC_LINE);
    CHECK(lines == 3, "start and play: %d", lines);
    clear_lines();
    avfao_cx_pause(&CX, true);
    P.time_control = AVFAO_TIME_CONTROL_PAUSED;
    P.time_control = AVFAO_TIME_CONTROL_PLAYING;
    avfao_cx_pause(&CX, false);
    for (int i = 0; i < 200; i++)
        avfao_cx_step(&CX);
    CHECK(count_prefix(TC_LINE) == 0, "pause and resume: %d", count_prefix(TC_LINE));
    avfao_cx_reset(&CX);  // seek
    P.time_control = AVFAO_TIME_CONTROL_PAUSED;
    avfao_cx_start(&CX);
    tc_step(AVFAO_TIME_CONTROL_PLAYING, AVFAO_WAITING_NO_REASON);
    for (int i = 0; i < 200; i++)
        avfao_cx_step(&CX);
    CHECK(count_prefix(TC_LINE) == 2, "seek: %d", count_prefix(TC_LINE));
    clear_lines();
    tc_step(AVFAO_TIME_CONTROL_PAUSED, AVFAO_WAITING_NO_REASON);  // the stream played out
    avfao_cx_reset(&CX);
    CHECK(count_prefix(TC_LINE) == 1, "end: %d", count_prefix(TC_LINE));
    cx_finish();
    vector_end();
}

// ------------------------------------------- frames to ns against CoreMedia

static void test_rounding(void)
{
    vector_begin("frames to nanoseconds: half away from zero");
    CHECK(avfao_frames_to_ns(1536, 44100) == 34829932, "%" PRId64,
          avfao_frames_to_ns(1536, 44100));
    CHECK(avfao_frames_to_ns(1, 3) == 333333333, "1/3");
    CHECK(avfao_frames_to_ns(2, 3) == 666666667, "2/3");
    CHECK(avfao_frames_to_ns(1, 2000000000) == 1, "half rounds up");
    CHECK(avfao_frames_to_ns(INT64_C(192000) * 86400, 192000) == SEC(86400), "a day");
    vector_end();

#if defined(__APPLE__)
    vector_begin("frames to nanoseconds: identical to CMTimeConvertScale");
    static const int rates[] = {8000, 22050, 32000, 44100, 48000, 88200, 96000, 176400,
                                192000, 3, 7, 1000001};
    int mismatches = 0;
    for (size_t r = 0; r < sizeof(rates) / sizeof(rates[0]); r++) {
        for (int64_t f = 0; f < 5000; f += 1) {
            int64_t frames = f * 7919 + (f % 13);
            CMTime t = CMTimeConvertScale(CMTimeMake(frames, rates[r]), 1000000000,
                                          kCMTimeRoundingMethod_Default);
            if (t.value != avfao_frames_to_ns(frames, rates[r]))
                mismatches++;
        }
    }
    CHECK(mismatches == 0, "%d mismatches", mismatches);
    vector_end();
#endif
}

int main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    test_supervision();
    test_start_anchoring();
    test_resume();
    test_prefetch_compressed();
    test_prefetch_pcm();
    test_bounded_pcm();
    test_session();
    test_eof_restart();
    test_unwrapping();
    test_feed_details();
    test_review();
    test_stall();
    test_block();
    test_time_control();
    test_rounding();

    printf("audio output vectors: %d run, %d failed\n", vectors_run, vectors_failed);
    if (vectors_run == 0)
        return 2;
    return vectors_failed ? 1 : 0;
}
