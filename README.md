# Karaoke

A personal, open source karaoke game for the PC, played on a TV through Moonlight, with Android phones as microphones.

Import any song (a local file or a YouTube link), and the generator builds a playable "map": separated vocals and backing track, syllable-timed lyrics and a note chart.

## Install on a low-spec PC

Download `Karaoke-LowSpec-Setup-<version>.exe` from the
[latest release](https://github.com/themazzy/karaoke/releases/latest) and run it. It sets
up the game, the song importer in Low-spec mode, FFmpeg and a desktop shortcut; no graphics
card is needed. See [installer/README.md](installer/README.md).

## Repository layout

| Folder | What | Stack |
| --- | --- | --- |
| `generator/` | Offline song import: download, separation, pitch, lyrics, chart | Python 3.11+, PyTorch (CUDA) |
| `game/` | The karaoke game | Godot 4.7, GDScript |
| `core/` | Shared C++ library `karaoke_core`: pitch detection, UDP protocol | C++17, GDExtension + JNI |
| `android/` | Phone-as-microphone app | Kotlin, Oboe |
| `docs/` | [Map format](docs/map-format.md) and protocol specs | |

## Milestones

1. **M1 Generator CLI**: audio or YouTube link to `song.json`
2. **M2 Playable game**: playback, note highway, scoring with a local mic, plus paste-a-link import and the song library (pulled forward from M4)
3. **M3 Phone as mic**: Android app, UDP pitch stream, latency calibration
4. **M4 Chart editor**: fix lyrics, timing and notes in the game
5. **M5 Party features**: up to 4 singers, duets, difficulty
6. **M6 Release 1.0**

## License

MIT. Songs, lyrics and videos you import are your own and are never part of this repository.
