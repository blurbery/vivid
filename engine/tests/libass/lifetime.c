/*
 * Lucid Engine, libass patch 0011: a renderer keeps nothing of its caller's
 * style, and takes bracket matching being turned on between two tracks.
 * Run under AddressSanitizer; each case crashes without the patch.
 * Copyright (C) 2026 blurbery
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ass.h"

static ASS_Track *make_track(ASS_Library *library)
{
    ASS_Track *track = ass_new_track(library);
    int s = ass_alloc_style(track);
    track->styles[s].Name = strdup("Default");
    track->styles[s].FontName = strdup("Arial");
    track->styles[s].FontSize = 20;
    int e = ass_alloc_event(track);
    track->events[e].Text = strdup("text (in brackets)");
    track->events[e].Duration = 1000;
    return track;
}

int main(int argc, char **argv)
{
    if (argc != 2)
        return 2;
    ASS_Library *library = ass_library_init();
    ASS_Renderer *renderer = ass_renderer_init(library);
    ass_set_frame_size(renderer, 640, 360);
    ass_set_fonts(renderer, NULL, "Arial", ASS_FONTPROVIDER_AUTODETECT, NULL, 1);
    ASS_Track *first = make_track(library), *second = make_track(library);
    int change;

    if (!strcmp(argv[1], "override-style")) {
        ASS_Style *style = calloc(1, sizeof(*style));
        style->Name = strdup("the caller's");
        style->FontName = strdup("Arial");
        style->FontSize = 30;
        ass_set_selective_style_override(renderer, style);
        free(style->Name);
        free(style->FontName);
        free(style);
        ass_render_frame(renderer, first, 10, &change);
    } else if (!strcmp(argv[1], "bracket-matching")) {
        ass_render_frame(renderer, first, 10, &change);
        // Returns -1 where FriBidi is too old to match brackets.
        if (ass_track_set_feature(second, ASS_FEATURE_BIDI_BRACKETS, 1) < 0)
            return 3;
        ass_render_frame(renderer, second, 10, &change);
    } else {
        return 2;
    }
    ass_free_track(first);
    ass_free_track(second);
    ass_renderer_done(renderer);
    ass_library_done(library);
    printf("ok %s\n", argv[1]);
    return 0;
}
