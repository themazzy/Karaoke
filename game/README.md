# game

The karaoke game, Godot 4.7, all GDScript for now. One app, made to be used
from the sofa (keyboard, mouse or controller; it works well streamed to a TV):
press **+ Add song**, type a song name or paste a YouTube link (or pick or drop
a file), and sing the song when it is ready.

## Run it

1. Set up the generator first (see `generator/README.md`); the game runs it with
   `uv run --project ../generator karaoke-gen import <link> --out ../Songs --json`.
2. Open this `game/` folder in Godot 4.7 and press Play (F5), or run
   `godot --path game`.
3. Plug a microphone into the PC. The level bar next to the song covers moves
   when it hears you. (The phone mic app is milestone M3.)

Songs live in `Songs/` next to `game/` and `generator/` by default; change the
folders, the uv command, the microphone and its delay in **Settings**.

If YouTube requests sign-in, **Settings → Importing → YouTube sign-in file**
accepts a private exported `cookies.txt` file. See the
[export instructions](../generator/README.md#youtube-asks-you-to-sign-in).
Keep that file private; clearing the setting turns sign-in use off.

Imports use the **graphics card (GPU)** by default. If an import fails with a
GPU or driver error, choose **CPU** in Settings → Importing (slower)
and retry; completed import steps are reused. The 2D game uses Godot's
Compatibility renderer instead of Forward+.

## Library

- Songs show as covers. Arrow keys (or a controller) move between them, Enter
  sings, double-click works too. Search filters by artist and title.
- Every song is tagged **SOLO** or **DUET**. With 2 singers, a solo song is sung
  by both at once (each scored); in a duet each can take a part.
- The panel on the right gets the chosen song ready: singers, the part each one
  sings in a duet, difficulty, a live meter per mic, and **Sing!**
- **+ Add song** opens the import page; an import keeps running while you go
  back to the songs, shown as a progress button at the top.
- **Settings** is a full page: Singers & mics, Calibration, Sound, Importing and
  Folders. Mic changes apply live; Cancel or Esc undoes them.

## Singing

- Notes scroll from right to left towards your pointer, a third of the way in;
  higher notes are higher up. The pitch scale stays fixed for the whole song.
  Each syllable is written inside its note, and notes sung one after another
  join into one continuous noodle that breaks only at pauses over 0.3 s; the full lyric line is shown below. The trail behind
  the pointer is your voice; hit parts of a note light up.
- Any octave counts. Difficulty sets how forgiving the scoring is:

  | | Easy | Normal | Hard |
  |---|---|---|---|
  | Pitch tolerance | ±2.5 semitones | ±1.5 | ±0.75 |
  | Late / early on a neighbouring note | 0.2 s | 0.1 s | none |
  | Detection gap that keeps your pitch | 0.3 s | 0.2 s | 0.12 s |

  Measured on two songs, a sung-along amateur reaches Lead singer or Superstar
  on Easy and Amateur on Hard; humming unrelated notes stays around Shower
  singer on Easy.
- Gold notes are worth double, grey notes are freestyle (not scored),
  purple rap notes only need a voice.
- **← / →** skip back or forward 5 s (hold to keep skipping). Notes you skip
  back over can be sung again; a run with skips is practice and does not set a
  best score.
- The top bar with the song name fills from left to right as the song plays.
  Each score shows the share of note time hit so far.
- **Enter** during a long intro jumps to 5 s before the first sung note (shown
  as a hint); after the last line, Enter shows your score.
- The results show the share of notes hit and what the next rank needs (points
  and about how many more notes).
- **Esc** pauses (resume, restart, original vocals, back). **V** turns the original
  singer's voice on or off (the separated vocal track, mixed under the music);
  **↑ / ↓** raise/lower its volume; **- / +** also work. A brief message shows
  the current volume. Settings has the same switch and a volume slider.
- **Duets:** pressing **Sing!** opens a "Who sings what?" screen: each player's
  part and its first lines side by side, with **Swap parts** (or swap mics) and
  "Both sing ...". One singer picks their part there. While singing, each duet
  lane is labelled with its singer and part.
- Songs marked **USDB** use a hand-made chart from usdb.animux.de. Enter your free USDB
  login in Settings → Importing (it is stored only on this PC); without it, songs are
  charted automatically.
- **Find a song by name**: type e.g. `Katy Perry - E.T.` in the import box and press
  **+ Add song**, then Find / Import. Pick a chart from the USDB results; the game downloads the YouTube video
  that chart was timed to, so the lyrics fit from the start. Links and files still work.
- Lyrics fill with colour smoothly through each syllable as it is sung.
- An arrow per singer stays a third of the way from the left and moves up and
  down with your pitch. It is grey while you are quiet and lights up in your
  colour, with a glow, while your voice is detected (it stays lit through short
  gaps such as consonants).
- If the pointer rarely lights up, use Settings → Calibration → **Test my voice**:
  it shows how often a clear note is found and saves the recording.
- If hits seem to register late, raise **Mic delay** in Settings (or press
  Settings → Calibration); lower it if early.

## Microphones (Settings → Singers & mics)

- Each player picks the **input** their mic is plugged into and a **channel**:
  "Both channels" for a plain mic, left/right when two mics share one stereo
  input (a wireless receiver, a Y-splitter). Two mics on two inputs (front and
  rear jack, a USB adapter) work too: Godot records player 1's input itself and
  starts `karaoke-gen mic-stream` (in the generator) for the other one, which
  sends its sound to the game over 127.0.0.1. On Realtek boards, the rear and
  front jacks show up as separate inputs only with "separate all input jacks"
  (Realtek Audio Console → device advanced settings).
- Each player has a name, a noise gate, a mic delay and a live meter. The library's
  bottom bar switches between 1 and 2 singers; in a duet, choose who sings which
  part (or both the same part).
- **Calibration** (Settings → Calibration, about 20 s): stay quiet (sets each noise gate a few dB above the
  room noise), listen to clicks from the speakers (measures the mic delay,
  TV and Moonlight included), then sing (checks every mic hears its singer and
  that the two channels really are different). Press Save to keep the result.
- **Low-cut filter**: always on, removes hum and rumble below 90 Hz.
- **Noise gate**: anything quieter counts as silence. The live level meter shows
  where you are; set the gate just above your level when you are quiet.
- **Mic sensitivity**: raises the microphone signal used for pitch detection.
  If only loud singing registers, try 200 %, then calibrate the noise gate. This
  is independent of the volume at which you hear yourself. Short pitch glitches
  are filtered for the pointer; scoring still uses the raw detected pitch.
- **Ignore the music from the speakers** (on by default): the game knows what it
  plays, finds it in the mic signal (delay and loudness are measured continuously,
  up to 500 ms) and subtracts it before detecting your pitch. Without it, a loud
  TV or the original vocals could score points on their own.
- **Hear yourself**: software playback of your voice, off by default. Leave it
  off if delayed feedback disrupts singing; detection/scoring still work. For
  immediate feedback use headset sidetone or an audio interface's direct monitor.
  The playback-volume and reverb controls affect this delayed playback only.
  Mic delay calibration compensates scoring; it cannot remove audible delay.

Pitch detection and the speaker-sound removal run on a background thread.

## Singing together on a TV through Moonlight

Stream the game's music and picture to the TV. Leave **Hear yourself** off so
everyone hears their own voices naturally in the room without an additional
delayed copy from the TV. Microphone analysis, pitch pointers and scoring still
work. The original artist's guide vocal is a separate backing-track control.

Connect Moonlight and select the TV's final audio output before running
**Settings → Calibration**. During the clicks step, point the microphones at the TV speakers.
This measures the streaming/output/input timing for scoring; it cannot make live
microphone playback arrive earlier. Repeat calibration if the audio route changes.
Note arrival and lyric highlighting follow the music together; microphone delay
only compensates scoring and the historical voice trail, not the cue to sing.

For amplified live vocals, use a local microphone receiver/mixer or karaoke
speaker that plays the microphones directly, alongside the game music. A separate
microphone feed still needs to reach the PC for scoring, with an independent
channel/input for each singer. Avoid feeding the same mixed pair of singers into
both player inputs. The current game supports two PC microphone inputs/channels;
the Android phone-microphone app and four-player support remain planned work.

## Code

| File | What it does |
| --- | --- |
| `scripts/settings.gd` | Autoload `Settings`, saved to `user://settings.cfg` |
| `scripts/song_map.gd` | Loads a song folder (`song.json`, see `docs/map-format.md`) |
| `scripts/importer.gd` | Runs the generator and turns its JSON lines into signals |
| `scripts/mic_input.gd` | Mic buses and effects, speaker-sound removal, pitch every 40 ms (worker thread) |
| `scripts/pitch_detector.gd` | YIN pitch detection |
| `scripts/scorer.gd` | Scoring rules |
| `scripts/ui/*.gd` | Library, settings, sing screen, note highway, results |

## Tests

```
godot --headless --path game --import
godot --headless --path game res://tests/run_tests.tscn
```
