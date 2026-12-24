# karaoke-gen

Turns a song file or a YouTube link into a playable song folder for the karaoke game:
separated vocals and backing track, syllable-timed lyrics and a note chart (`song.json`).

```
karaoke-gen import "https://www.youtube.com/watch?v=..."
karaoke-gen import "~/Music/Kabát - Pohoda.flac" --lang cs
```

## Install (Windows or Linux, NVIDIA GPU)

Requirements: Python 3.11 or newer, [FFmpeg](https://ffmpeg.org/download.html) on `PATH`,
and an NVIDIA driver. For YouTube links, a JavaScript runtime such as [Deno](https://deno.com)
is also needed by yt-dlp.

```
cd generator
uv venv
uv pip install -e ".[ml,youtube]"
# Then put the CUDA build of PyTorch over the CPU build that whisperx pulls in. Keep the
# versions whisperx chose (see `uv pip list`), e.g. torch==2.8.0 torchaudio==2.8.0.
uv pip install --reinstall torch==<version> torchaudio==<version> --index-url https://download.pytorch.org/whl/cu128
# audio-separator[gpu] needs onnxruntime-gpu alone; the plain package hides the GPU.
uv pip uninstall onnxruntime
uv pip install --reinstall onnxruntime-gpu
uv run karaoke-gen doctor   # should end with "problems: none found"
```

Reinstalling the `ml` extra later swaps PyTorch back to the CPU build; `doctor` flags this and
prints the fix.

## Low-spec install (any PC, no graphics card)

For a weak PC, skip the `ml` extra entirely: no PyTorch, no model downloads (about 8 GB less).

```
cd generator
uv venv
uv pip install -e ".[youtube]"
uv run karaoke-gen doctor   # reports that only the Low-spec mode works, which is expected
```

Then choose **Low-spec** in the game under Settings > Importing > Import processing (or pass
`--light` to `import`). Low-spec imports use hand-made [USDB](https://usdb.animux.de)
charts (USDB login needed) and download only the audio of the video the chart was timed to
(plus its thumbnail as the cover), so search by song name on the Import screen. There is no
vocal separation, pitch analysis, speech recognition or background video: the chart keeps its
own timing and the game plays the original mix with the singer. An import takes about as long
as the audio download.

When USDB has no chart, a low-spec import becomes **lyrics only**: it takes line-timed
lyrics (a sidecar `.lrc`, [LRCLIB](https://lrclib.net) synced lyrics or YouTube subtitles),
splits each line's time over its syllables and writes them as freestyle notes with
`meta.lyrics_only` set. The game shows and wipes them in time but draws no notes and gives no
score. Searching a name with no USDB hit imports `search:<artist - title>`, the first YouTube
result for it. Songs with only untimed lyrics still cannot be imported.

Without a GPU the full mode still works, just slower: separation uses an ONNX model and alignment runs
on the CPU. `pip install -e ".[lite]"` adds pYIN pitch detection when PyTorch is not installed.

The first import downloads model weights (separation about 600 MB, alignment about 1.2 GB per
language); later imports reuse them.

## What `import` does

| Step | Tool | Output in the song folder |
| --- | --- | --- |
| download | yt-dlp (URLs only) | `.cache/source.mkv`, `source.info.json`, subtitles |
| metadata | tinytag, yt-dlp info | artist, title, album, cover |
| usdb | [USDB](https://usdb.animux.de) (needs a free account) | `.cache/usdb_<id>.txt` |
| decode | FFmpeg | `.cache/original.wav` |
| separate | audio-separator, BS-RoFormer (GPU) or MDX-Net (CPU) | `.cache/vocals.wav`, `.cache/instrumental.wav` |
| pitch | torchcrepe (full, Viterbi), pYIN fallback | `.cache/vocals_pitch.f32`, `vocals_pitch.json` |
| lyrics | see below | `.cache/lyrics.json` |
| align | WhisperX wav2vec2, voicing fallback | `.cache/alignment.json` |
| chart | `notes.py` | `song.json`, `song.txt` (UltraStar) |
| encode | FFmpeg | `original.ogg`, `instrumental.ogg`, `vocals.ogg`, `background.ogv`, `cover.jpg` |

`--lyrics-source usdb|lrclib|youtube` (the game's Settings > Importing > Lyrics from) limits
the lookup to one provider; the default `auto` tries USDB, LRCLIB, then YouTube subtitles. A
lyrics file you give is always used.

Each step is cached; run the same import again to resume, or use `--force align` (etc.) to
redo a step. Lyrics are tried in this order: `--lyrics` file, a `.lrc`/`.txt` next to the
song, lyrics in the file's tags, [LRCLIB](https://lrclib.net), YouTube creator subtitles,
YouTube auto captions, and finally a Whisper transcription.

Imports default to `--device cpu`. Use `--device cuda` only to explicitly opt
into GPU processing. CPU mode uses the lighter MDX separator by default; an
explicit `--model` still selects another model. GPU mode bounds RoFormer window
sizes and pitch batches, but this does not guarantee driver stability. After a
CUDA illegal-memory-access error, stop that process and retry on CPU in a fresh
process; do not retry GPU inference within the failed CUDA context.

### Hand-made charts from USDB

When `USDB_USER` and `USDB_PASSWORD` are set (the game sets them from Settings; never put
them on the command line), `import` first searches USDB for the artist and title. If a
chart matches, its notes, lyrics and duet parts replace the generated ones: the lyrics,
align and chart steps are skipped. The chart is shifted to fit the imported recording by
matching its notes against the sung pitch (up to ±15 s). `--usdb-id N` picks a chart,
`--no-usdb` turns the lookup off; `--offline`, `--lyrics` and a sidecar lyrics file skip it too.

`karaoke-gen usdb-search "artist - title"` prints the matching charts as one JSON line.
`karaoke-gen import usdb:<id>` imports a chart with the video its `#VIDEO` tag names (the
recording it was timed to), falling back to a YouTube search for artist and title.

## When something fails

### YouTube asks you to sign in

If an import says **Sign in to confirm you're not a bot**, YouTube is rejecting
anonymous requests from the current connection. This also affects search; a
different song link or an already-current yt-dlp installation cannot by itself
remove that sign-in requirement.

Open the video in your browser and complete YouTube's check. If imports still
require authentication, the simplest fix is **Settings → Importing → Sign in with browser**:
sign in to YouTube in that browser on the same PC and the import reads that sign-in
(`--cookies-from-browser`; `KARAOKE_YOUTUBE_BROWSER` for the CLI). Firefox works best on
Windows; Chrome and Edge lock their cookies while open and may refuse even when closed.
Nothing is read from a browser unless you choose one. Otherwise, follow yt-dlp's official
[YouTube cookie export instructions](https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies),
then select the exported Netscape `cookies.txt` in the game's
**Settings → Importing → YouTube sign-in file** and save. Keep this file
private; it contains sign-in data. The game stores its path, never reads browser
profiles automatically, and clearing the setting disables its use. Authentication
does not guarantee that YouTube will allow a download.

For the CLI, set `KARAOKE_YOUTUBE_COOKIES` to the private file's absolute path.
The same authentication applies to video downloads, search and subtitles. If
YouTube rejects a saved sign-in, export fresh cookies. HTTP 429 means to wait
before retrying, rather than repeatedly searching for other videos.

### Diagnosing other failures

1. Run `karaoke-gen doctor`. It checks Python packages, PyTorch and CUDA, your GPU and driver,
   FFmpeg and its encoders, yt-dlp, and whether LRCLIB and YouTube are reachable, and lists
   problems in plain words.
2. Every import writes a detailed log to `Songs/.logs/import-<date>-<time>.log`: the setup
   report, every step with timings, each FFmpeg and yt-dlp command with its error output, what
   LRCLIB returned, messages from the ML libraries, and the full traceback. A failed import
   prints the log's path. A successful one also keeps a copy in `<song>/.cache/import.log`.
3. Paste both, the `doctor` output and the log file, into the chat or an issue.

`--verbose` prints the same log to the console while importing; `--debug` also re-raises the
error with a Python traceback. The last 30 logs are kept.

## Other commands

```
karaoke-gen doctor                                     # setup check, paste when asking for help
karaoke-gen lyrics "Kabát" "Pohoda" --duration 215    # print LRCLIB lyrics
karaoke-gen export-ultrastar "Songs/Kabát - Pohoda"     # song.json -> song.txt
karaoke-gen mic-stream --stream "Line In (Realtek(R) Audio)|mix" --port 5000  # started by the game for a 2nd mic input
karaoke-gen convert-ultrastar path/to/song.txt          # UltraStar -> song.json
```

`--json` prints one JSON object per line (`step`, `info`, `warning`, `error`, `done`), which is
what the game's import screen reads.

## Development

```
uv pip install -e ".[dev]"
pytest
ruff check src tests
```

The unit tests cover parsing, syllables, note building, alignment fallback, UltraStar and a
pipeline run with stubbed ML steps; they need FFmpeg but no GPU or network.
