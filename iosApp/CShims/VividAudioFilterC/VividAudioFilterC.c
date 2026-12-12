// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
#include "VividAudioFilterC.h"

#include <stddef.h>

#include <libavfilter/avfilter.h>

int vivid_audio_filter_available(const char *name) {
    if (name == NULL) return 0;
    return avfilter_get_by_name(name) != NULL;
}
