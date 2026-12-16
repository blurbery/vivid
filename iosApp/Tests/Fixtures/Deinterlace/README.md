# Deinterlacing fixtures

These files are test input for `LucidDeinterlaceTests`.
They were generated with FFmpeg's own test pattern, so they hold no third-party content.
Each is two seconds of `testsrc2` at 320 by 240 and 25 frames a second.

The two interlaced files weave fields from a 50 frames a second source, so every frame holds two moments in time and combs on motion, as broadcast and DVD video does.
Every frame is coded interlaced, top field first.
They share this pattern, shown here as `$SRC`:

```sh
SRC="testsrc2=size=320x240:rate=50:duration=2,format=yuv420p,tinterlace=mode=interleave_top,setfield=tff"
```

`deinterlace_mpeg2_tff.ts` is interlaced MPEG-2 in MPEG-TS, as broadcast recordings and DVDs carry it:

```sh
ffmpeg -f lavfi -i "$SRC" -c:v mpeg2video -flags:v +ilme+ildct+bitexact -b:v 200k -g 12 -map_metadata -1 -fflags +bitexact deinterlace_mpeg2_tff.ts
```

`deinterlace_h264_tff.mkv` is interlaced H.264 in Matroska, as 1080i broadcasts carry it:

```sh
ffmpeg -f lavfi -i "$SRC" -c:v libx264 -preset medium -b:v 300k -x264-params "tff=1:keyint=25:min-keyint=25:scenecut=0" -pix_fmt yuv420p -bsf:v filter_units=remove_types=6 -map_metadata -1 -fflags +bitexact -flags:v +ilme+ildct+bitexact deinterlace_h264_tff.mkv
```

`deinterlace_h264_progressive.mkv` is the progressive control, the same pattern at 25 frames a second with no interlacing:

```sh
ffmpeg -f lavfi -i "testsrc2=size=320x240:rate=25:duration=2,format=yuv420p" -c:v libx264 -preset medium -b:v 300k -x264-params "keyint=25:min-keyint=25:scenecut=0" -pix_fmt yuv420p -bsf:v filter_units=remove_types=6 -map_metadata -1 -fflags +bitexact -flags:v +bitexact deinterlace_h264_progressive.mkv
```

They were made with FFmpeg 9.1 and its libx264.
`ffprobe -show_frames` reports `interlaced_frame=1` and `top_field_first=1` for all 50 frames of the first two files, and `interlaced_frame=0` for all 50 frames of the third.
