#ifndef VIVID_AUDIO_FILTER_C_H
#define VIVID_AUDIO_FILTER_C_H

/// Asks the linked Lucid Engine which FFmpeg filters it was built with.
///
/// Lucid's FFmpeg enables an explicit list of filters, and a later engine
/// release can add to it. mpv builds a `lavfi` graph only when playback
/// starts and disables the whole graph when it names a missing filter, so
/// Vivid checks for a filter before it puts one in a graph.

#ifdef __cplusplus
extern "C" {
#endif

/// 1 when the linked libavfilter registers a filter with this name, 0 when
/// it doesn't or `name` is NULL. It reads FFmpeg's constant filter table, so
/// it's safe to call from any thread.
int vivid_audio_filter_available(const char *name);

#ifdef __cplusplus
}
#endif

#endif
