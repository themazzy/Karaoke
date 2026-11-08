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

- Notes of the current line run left to right, higher notes higher up. The pink
  line is the music; the white trail is your voice; hit parts of a note light up.
- Any octave counts. Tolerance is ±1.5 semitones on Easy, ±1 on Normal, ±0.5 on Hard.
- Gold notes are worth double, grey outlined notes are freestyle (not scored),
  purple rap notes only need a voice.
- **Esc** pauses (resume, restart, original vocals, back). **V** turns the original
  singer's voice on or off (the separated vocal track, mixed under the music);
  **-** and **+** change its volume. Settings has the same switch and a volume slider.
- If hits seem to register late, raise **Mic delay** in Settings; lower it if early.

## Code

| File | What it does |
| --- | --- |
| `scripts/settings.gd` | Autoload `Settings`, saved to `user://settings.cfg` |
| `scripts/song_map.gd` | Loads a song folder (`song.json`, see `docs/map-format.md`) |
| `scripts/importer.gd` | Runs the generator and turns its JSON lines into signals |
| `scripts/mic_input.gd` | Microphone capture, 16 kHz, pitch every 40 ms |
| `scripts/pitch_detector.gd` | YIN pitch detection |
| `scripts/scorer.gd` | Scoring rules |
| `scripts/ui/*.gd` | Library, settings, sing screen, note highway, results |

## Tests

```
godot --headless --path game --import
godot --headless --path game res://tests/run_tests.tscn
```
