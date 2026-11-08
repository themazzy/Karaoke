# game

The karaoke game, Godot 4.7, all GDScript for now. One app: paste a YouTube
link (or pick or drop a file), press **Import**, and sing the song when it is
ready.

## Run it

1. Set up the generator first (see `generator/README.md`); the game runs it with
   `uv run --project ../generator karaoke-gen import <link> --out ../Songs --json`.
2. Open this `game/` folder in Godot 4.7 and press Play (F5), or run
   `godot --path game`.
3. Plug a microphone into the PC. The level bar at the bottom of the song list
   moves when it hears you. (The phone mic app is milestone M3.)

Songs live in `Songs/` next to `game/` and `generator/` by default; change the
folders, the uv command, the microphone and its delay in **Settings**.

## Singing

- Notes scroll from right to left towards your pointer, a third of the way in;
  higher notes are higher up. The trail behind the pointer is your voice; hit
  parts of a note light up.
- Any octave counts. Tolerance is ±1.5 semitones on Easy, ±1 on Normal, ±0.5 on Hard.
- Gold notes are worth double, grey outlined notes are freestyle (not scored),
  purple rap notes only need a voice.
- **Esc** pauses (resume, restart, original vocals, back). **V** turns the original
  singer's voice on or off (the separated vocal track, mixed under the music);
  **-** and **+** change its volume. Settings has the same switch and a volume slider.
- Duets show **Sing as** in the library: pick a singer's part before you start.
- Songs marked **USDB** use a hand-made chart from usdb.animux.de. Enter your free USDB
  login in Settings → General (it is stored only on this PC); without it, songs are
  charted automatically.
- **Find a song by name**: type e.g. `Katy Perry - E.T.` in the import box and press
  Find / Import. Pick a chart from the USDB results; the game downloads the YouTube video
  that chart was timed to, so the lyrics fit from the start. Links and files still work.
- Lyrics fill with colour smoothly through each syllable as it is sung.
- An arrow per singer always shows the pitch you sing (dimmed at your last note
  while you are quiet), on top of the trail of your voice.
- If hits seem to register late, raise **Mic delay** in Settings (or press
  **Calibrate…**); lower it if early.

## Microphones (Settings → Microphones)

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
- **Calibrate…** (about 20 s): stay quiet (sets each noise gate a few dB above the
  room noise), listen to clicks from the speakers (measures the mic delay,
  TV and Moonlight included), then sing (checks every mic hears its singer and
  that the two channels really are different). Press Save to keep the result.
- **Low-cut filter**: always on, removes hum and rumble below 90 Hz.
- **Noise gate**: anything quieter counts as silence. The live level meter shows
  where you are; set the gate just above your level when you are quiet.
- **Ignore the music from the speakers** (on by default): the game knows what it
  plays, finds it in the mic signal (delay and loudness are measured continuously,
  up to 500 ms) and subtracts it before detecting your pitch. Without it, a loud
  TV or the original vocals could score points on their own.
- **Hear yourself**: your voice through the speakers while singing, with its own
  volume and reverb. It is delayed by the audio driver and, on a TV, by Moonlight,
  so headphones work best.

Pitch detection and the speaker-sound removal run on a background thread.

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
