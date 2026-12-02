# Audio fixtures

Fractions of a second of a 440 Hz tone, tagged, one file per format the iOS
app plays (FLAC for `LocalLibrary`'s scan, which reads it with the FLAC
reader). Made with ffmpeg 8 from `cover.png` (an 8×8 red square):

```bash
TAGS=(-metadata title="Morning Static" -metadata artist="Vera Lindqvist"
      -metadata album_artist="Lindqvist Ensemble" -metadata album="Sound of the Slow Hours"
      -metadata genre="Ambient" -metadata composer="Vera Lindqvist"
      -metadata publisher="Quiet Room Records")
SINE=(-f lavfi -i "sine=frequency=440:duration=0.2")

ffmpeg "${SINE[@]}" -i cover.png -map 0 -map 1 -c:a libmp3lame -b:a 128k -ar 44100 \
  -c:v png -disposition:v attached_pic -id3v2_version 4 "${TAGS[@]}" \
  -metadata track=3/12 -metadata disc=1/2 -metadata date=1999-08-15 -metadata compilation=1 \
  -metadata REPLAYGAIN_TRACK_GAIN="-6.50 dB" -metadata REPLAYGAIN_ALBUM_GAIN="-7.25 dB" tagged.mp3

ffmpeg "${SINE[@]}" -i cover.png -map 0 -map 1 -c:a aac -b:a 128k -ar 48000 \
  -c:v png -disposition:v attached_pic "${TAGS[@]}" \
  -metadata track=3/12 -metadata disc=1/2 -metadata date=1999 -metadata compilation=1 tagged-aac.m4a

ffmpeg -f lavfi -i "sine=frequency=440:duration=0.05:sample_rate=96000" -i cover.png -map 0 -map 1 \
  -c:a alac -sample_fmt s32p -ar 96000 -c:v png -disposition:v attached_pic "${TAGS[@]}" \
  -metadata track=3/12 -metadata disc=1/2 -metadata date=1999 tagged-alac.m4a

ffmpeg -f lavfi -i "sine=frequency=440:duration=0.1" -i cover.png -map 0 -map 1 -c:a flac -ar 44100 \
  -c:v png -disposition:v attached_pic -metadata title="Slow Hours" -metadata artist="Vera Lindqvist" \
  -metadata album_artist="Lindqvist Ensemble" -metadata album="Sound of the Slow Hours" \
  -metadata genre=Ambient -metadata track=4/12 -metadata disc=1/2 -metadata date=1999 tagged.flac

ffmpeg "${SINE[@]}" -c:a pcm_s16le -ar 44100 -map_metadata -1 -fflags +bitexact plain.wav

ffmpeg -f lavfi -i "sine=frequency=440:duration=0.1:sample_rate=48000" -c:a pcm_s24be \
  -write_id3v2 1 "${TAGS[@]}" -metadata track=3/12 -metadata date=1999 tagged.aiff
```

ffmpeg writes `compilation` to an MP3 as `TXXX:TCMP`, not a `TCMP` frame, so
the MP3 checks that it is ignored, as the Mac's reader ignores it; the AAC file
covers the flag. ffmpeg writes no MP4 freeform (`----`) atoms, so ReplayGain is
only covered for ID3.
