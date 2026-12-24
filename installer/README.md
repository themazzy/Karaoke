# Low-spec Windows installer

`Karaoke-LowSpec-Setup-<version>.exe` installs the game on a PC without a strong
graphics card, with no admin rights and nothing else to set up:

- the game (`Karaoke.exe`), exported from `game/`
- the song importer (`generator/`) in Low-spec mode: Python and its packages
  (yt-dlp, no PyTorch) are downloaded by `setup.cmd` during installation, about 250 MB
- FFmpeg, Deno (for YouTube), uv and a standalone yt-dlp in `tools/`; the
  importer updates yt-dlp at most once a day, because YouTube breaks old versions
- desktop and Start menu shortcuts, and an uninstaller (Settings > Apps)

It installs to `%LOCALAPPDATA%\Programs\Karaoke`; songs go to
`Documents\Karaoke Songs`, which the uninstaller leaves alone. `install.cfg`
sets these defaults (Settings still overrides them) and the environment the
game passes to the importer.

After installing, enter a free [USDB](https://usdb.animux.de) login in
Settings, then search songs by name on the Import screen. Songs with a USDB
chart get notes and scoring; songs without one are imported with timed lyrics
only (from LRCLIB or YouTube), shown in time but not scored.

## Building

On Linux with `nsis` installed (`apt install nsis`):

```
installer/build.sh 0.1.0
```

The result is `installer/build/Karaoke-LowSpec-Setup-0.1.0.exe`. Pushing a tag
`v0.1.0` builds it in GitHub Actions and attaches it to that release.
