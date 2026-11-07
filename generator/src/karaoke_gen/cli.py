"""Command line: `karaoke-gen import <file-or-url>` and helpers."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from . import __version__, lrclib, ultrastar
from .chart import SongMap
from .progress import Progress


def _cmd_import(args) -> int:
    from .pipeline import ImportOptions, run

    p = Progress(json_mode=args.json)
    opt = ImportOptions(
        source=args.source,
        out_dir=Path(args.out).expanduser(),
        artist=args.artist,
        title=args.title,
        lang=args.lang,
        lyrics_file=Path(args.lyrics) if args.lyrics else None,
        offline=args.offline,
        separation_model=args.model,
        pitch_method=args.pitch,
        aligner=args.aligner,
        device=args.device,
        ultrastar=not args.no_ultrastar,
        force=set(args.force or []),
    )
    try:
        run(opt, p)
    except ImportError as e:
        p.error(f"missing dependency ({e.name}); install the ML extra: "
                "pip install 'karaoke-gen[ml]' (see generator/README.md)")
        return 2
    except Exception as e:  # report every failure to the game as an event
        p.error(f"{type(e).__name__}: {e}")
        if args.debug:
            raise
        return 1
    return 0


def _cmd_lyrics(args) -> int:
    try:
        hit = lrclib.find(args.title, args.artist, duration_s=args.duration)
    except OSError as e:
        print(f"LRCLIB lookup failed: {e}", file=sys.stderr)
        return 1
    if not hit:
        print("not found", file=sys.stderr)
        return 1
    print(hit.synced or hit.plain)
    return 0


def _cmd_export(args) -> int:
    song_json = Path(args.song)
    if song_json.is_dir():
        song_json = song_json / "song.json"
    song = SongMap.load(song_json)
    out = Path(args.out) if args.out else song_json.with_name("song.txt")
    ultrastar.export(song, out)
    print(out)
    return 0


def _cmd_convert(args) -> int:
    src = Path(args.txt)
    song = ultrastar.load(src)
    out = Path(args.out) if args.out else src.with_name("song.json")
    song.save(out)
    problems = song.validate()
    print(json.dumps({"out": str(out), "problems": problems[:20]}, ensure_ascii=False))
    return 0


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="karaoke-gen", description=__doc__)
    ap.add_argument("--version", action="version", version=__version__)
    sub = ap.add_subparsers(dest="cmd", required=True)

    imp = sub.add_parser("import", help="import a song file or YouTube link")
    imp.add_argument("source", help="audio/video file or https:// URL")
    imp.add_argument("--out", default="Songs", help="song library folder (default: Songs)")
    imp.add_argument("--artist")
    imp.add_argument("--title")
    imp.add_argument("--lang", help="lyrics language code, e.g. cs or en (default: detect)")
    imp.add_argument("--lyrics", help=".lrc or .txt lyrics file to use")
    imp.add_argument("--offline", action="store_true", help="skip LRCLIB lookups")
    imp.add_argument("--model", help="separation model file name (audio-separator)")
    imp.add_argument("--pitch", choices=["auto", "crepe", "pyin"], default="auto")
    imp.add_argument("--aligner", choices=["auto", "whisperx", "voicing"], default="auto")
    imp.add_argument("--device", help="cuda or cpu (default: cuda when available)")
    imp.add_argument("--no-ultrastar", action="store_true", help="do not write song.txt")
    imp.add_argument("--force", nargs="*", metavar="STEP",
                     choices=["decode", "separate", "pitch", "align", "encode"],
                     help="redo these cached steps")
    imp.add_argument("--json", action="store_true",
                     help="machine-readable progress (one JSON object per line)")
    imp.add_argument("--debug", action="store_true", help="show full tracebacks")
    imp.set_defaults(func=_cmd_import)

    lyr = sub.add_parser("lyrics", help="look up lyrics on LRCLIB")
    lyr.add_argument("artist")
    lyr.add_argument("title")
    lyr.add_argument("--duration", type=float, help="song length in seconds")
    lyr.set_defaults(func=_cmd_lyrics)

    exp = sub.add_parser("export-ultrastar", help="write song.txt from song.json")
    exp.add_argument("song", help="song folder or song.json")
    exp.add_argument("--out")
    exp.set_defaults(func=_cmd_export)

    conv = sub.add_parser("convert-ultrastar", help="UltraStar .txt to song.json")
    conv.add_argument("txt")
    conv.add_argument("--out")
    conv.set_defaults(func=_cmd_convert)
    return ap


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
