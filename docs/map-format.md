# Song map format (`song.json`), version 1

One folder per song. The game reads `song.json`; everything else is referenced from it.

```
Songs/Artist - Title/
  song.json          this file
  song.txt           the same chart in UltraStar format (optional)
  original.ogg       full mix
  instrumental.ogg   backing track
  vocals.ogg         separated lead vocal (guide vocal)
  background.ogv     optional video, Ogg Theora (the only video codec Godot 4 plays)
  cover.jpg          optional
  .cache/            generator working files; safe to delete except the pitch curve
```

## Fields

| Field | Type | Meaning |
| --- | --- | --- |
| `format` | `"karaoke-map"` | File type marker |
| `version` | int | Format version, currently 1; the game refuses newer versions |
| `meta.title`, `meta.artist`, `meta.album` | string | Display data |
| `meta.language` | string | ISO 639-1 code of the lyrics (`cs`, `en`) |
| `meta.duration_ms` | int | Audio length |
| `meta.source` | string | `file`, `youtube` or `ultrastar` |
| `meta.lyrics_source` | string | Where the lyrics came from, e.g. `lrclib:123:synced`, `file:song.lrc`, `whisper` |
| `meta.cover` | string | Cover image file name |
| `meta.processing` | string | `low-spec` when imported without AI (original mix only) |
| `meta.lyrics_only` | bool | Timed lyrics without a note chart: every note is `freestyle`, the game shows no notes or score |
| `audio.original` / `instrumental` / `vocals` | string | Ogg Vorbis file names |
| `audio.offset_ms` | int | Added to every note time; per-song manual sync fix |
| `video.file`, `video.offset_ms` | string, int | Background video and its offset to the audio |
| `tracks[]` | list | One per singer; `tracks[0]` is the main part, a second track makes a duet |
| `tracks[].lines[]` | list | Lyric lines as shown on screen |
| `lines[].start_ms`, `end_ms` | int | Line on-screen span |
| `lines[].notes[]` | list | Notes in time order, never overlapping |
| `notes[].t`, `notes[].d` | int | Start and duration in ms |
| `notes[].pitch` | int | MIDI note number (60 = middle C) |
| `notes[].text` | string | Syllable. A trailing space ends a word. `~` continues the previous syllable on a new pitch (melisma) |
| `notes[].type` | string | `normal`, `golden` (double score), `freestyle` (not scored), `rap` (timing only) |
| `pitch_curve.file` | string | Raw curve of the original singer: little-endian float32 pairs (Hz, confidence) every `hop_ms` |

## Scoring rules (game/scripts/scorer.gd)

- Pitch is compared as pitch class (pitch mod 12), so singing an octave lower still counts.
- Tolerance: plus or minus 1.5 semitones on easy, 1 on normal, 0.5 on hard.
- Maximum 10,000 points per song: notes 9,000 split by duration (golden notes count double),
  line bonus 1,000 split evenly over lines with scored notes, by the share of the line hit.
- Freestyle notes are not scored; rap notes only need a voice.
- A note counts as hit in the summary when at least half its length was sung in tune.

## UltraStar compatibility

`karaoke-gen export-ultrastar` writes `song.txt` with `#BPM:1200` (one beat = 12.5 ms) and
`#GAP` at the first note. Note marks map 1:1 (`:` normal, `*` golden, `F` freestyle, `R` rap).
`karaoke-gen convert-ultrastar` reads UltraStar files, including old cp1250-encoded Czech ones.
Duets (`P1`/`P2`, `P3` = both) become one track per singer, named from `#P1`/`#P2`.
