// PingFang through FreeType against Core Text, for Vivid's Lucid Engine
// (docs/cores/lucid-engine-build.md, "Chinese subtitles").
//
// Opens every weight of PingFang by its PostScript name, as libass does, and
// compares characters' outlines and widths with the ones Core Text gives for
// the same font. Choosing the right weight isn't enough: FreeType has to draw
// it as Apple does. Prints each difference and exits with 1 if there is any.
//
// Usage: pingfang <PingFangUI.ttc>
//
// Licence: ISC, like libass.

#include <ApplicationServices/ApplicationServices.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_MULTIPLE_MASTERS_H
#include FT_OUTLINE_H
#include FT_BBOX_H

#define SIZE 200                // pixels per em
#define TOLERANCE 0.1           // pixels

static const char *const regions[] = { "SC", "TC", "HK", "MO" };
static const char *const weights[] = { "Ultralight", "Thin", "Light", "Regular", "Medium",
                                       "Semibold" };
static const UniChar characters[] = { 0x4E00, 0x4F60, 0x4EEC, 0x5011, 0x754C, 0x7E41, 0x3002, 'A' };

static bool open_named(FT_Library lib, const char *path, const char *name, FT_Face *face)
{
    long faces = 1;
    for (long i = 0; i < faces; i++) {
        if (FT_New_Face(lib, path, i, face))
            return false;
        faces = (*face)->num_faces;
        long instances = ((*face)->style_flags >> 16) & 0x7FFF;
        for (long n = 0; n <= instances; n++) {
            const char *found;
            if ((n == 0 || !FT_Set_Named_Instance(*face, (FT_UInt) n)) &&
                (found = FT_Get_Postscript_Name(*face)) && !strcmp(found, name))
                return true;
        }
        FT_Done_Face(*face);
    }
    return false;
}

int main(int argc, char **argv)
{
    FT_Library lib;
    if (argc != 2 || FT_Init_FreeType(&lib)) {
        fprintf(stderr, "usage: pingfang <PingFangUI.ttc>\n");
        return 2;
    }
    int compared = 0, different = 0;
    for (size_t r = 0; r < sizeof(regions) / sizeof(*regions); r++) {
        for (size_t w = 0; w < sizeof(weights) / sizeof(*weights); w++) {
            char name[64];
            snprintf(name, sizeof(name), "PingFang%s-%s", regions[r], weights[w]);
            FT_Face face;
            if (!open_named(lib, argv[1], name, &face)) {
                printf("%s: FreeType can't open it\n", name);
                different++;
                continue;
            }
            CFStringRef cfname = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
            CTFontRef font = CTFontCreateWithName(cfname, SIZE, NULL);
            CFStringRef got = CTFontCopyPostScriptName(font);
            if (CFStringCompare(got, cfname, 0) != kCFCompareEqualTo) {
                printf("%s: Core Text gives another font\n", name);
                different++;
            }
            FT_Set_Pixel_Sizes(face, 0, SIZE);
            for (size_t c = 0; c < sizeof(characters) / sizeof(*characters); c++) {
                CGGlyph glyph = 0;
                CTFontGetGlyphsForCharacters(font, &characters[c], &glyph, 1);
                CGPathRef path = CTFontCreatePathForGlyph(font, glyph, NULL);
                CGRect a = path ? CGPathGetPathBoundingBox(path) : CGRectZero;
                double width = CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal,
                                                          &glyph, NULL, 1);
                CGPathRelease(path);

                FT_BBox b = { 0 };
                FT_UInt index = FT_Get_Char_Index(face, characters[c]);
                bool loaded = index && !FT_Load_Glyph(face, index,
                                                      FT_LOAD_NO_BITMAP | FT_LOAD_NO_HINTING);
                double advance = loaded ? face->glyph->linearHoriAdvance / 65536.0 : 0;
                // Control points can lie outside the curve, so the exact box.
                if (loaded)
                    FT_Outline_Get_BBox(&face->glyph->outline, &b);
                double off = fmax(fmax(fabs(b.xMin / 64.0 - CGRectGetMinX(a)),
                                       fabs(b.xMax / 64.0 - CGRectGetMaxX(a))),
                                  fmax(fabs(b.yMin / 64.0 - CGRectGetMinY(a)),
                                       fabs(b.yMax / 64.0 - CGRectGetMaxY(a))));
                compared++;
                if (!loaded || CGRectIsEmpty(a) || off > TOLERANCE ||
                    fabs(advance - width) > TOLERANCE) {
                    printf("%s U+%04X: outline off by %.2f px, width %.2f against %.2f\n", name,
                           characters[c], off, advance, width);
                    different++;
                }
            }
            CFRelease(got);
            CFRelease(font);
            CFRelease(cfname);
            FT_Done_Face(face);
        }
    }
    FT_Done_FreeType(lib);
    printf("%d characters compared, %d different\n", compared, different);
    return different != 0;
}
