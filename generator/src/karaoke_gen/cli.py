"""Command line: `karaoke-gen import <file-or-url>` and helpers."""

from __future__ import annotations

import argparse
import json
import logging
import shutil
import sys
from pathlib import Path

from . import __version__, diagnostics, lrclib, ultrastar
from .chart import SongMap
from .progress import Progress

log = logging.getLogger("karaoke_gen")


def _cmd_import(args, argv: list[str]) -> int:
    from .pipeline import ImportOptions, run

    p = Progress(json_mode=args.json)
    out_dir = Path(args.out).expanduser()
    log_dir = out_dir / ".logs"
    log_path = diagnostics.start_log(log_dir, argv, verbose=args.verbose)
    opt = ImportOptions(
        source=args.source,
        out_dir=out_dir,
        artist=args.artist,
        title=args.title,
        lang=args.lang,
        lyrics_file=Path(args.lyrics) if args.lyrics else None,
        offline=args.offline,
        separation_model=args.model,
        pitch_method=args.pitch,
        aligner=args.aligner,
        device=args.device,
        light=args.light,
        ultrastar=not args.no_ultrastar,
        usdb=not args.no_usdb,
        usdb_id=args.usdb_id,
        lyrics_source=args.lyrics_source,
        force=set(args.force or []),
    )
    try:
        song_dir = run(opt, p)
    except ImportError as e:
        log.exception("missing dependency")
        p.error(f"missing dependency ({e.name}); install the ML extra: "
                "pip install 'karaoke-gen[ml]' (see generator/README.md), or on a PC without "
                "it choose Low-spec in Settings > Importing > Import processing",
                log=str(log_path))
        _failure_hint(args, log_path)
        return 2
    except Exception as e:  # report every failure to the game as an event
        log.exception("import failed")
        message = f"{type(e).__name__}: {e}"
        if any(hint in str(e).lower() for hint in ("cuda error", "cuda out of memory", "cublas")):
            message = ("Graphics-card processing failed. Restart the game and choose CPU in "
                       "Settings > Importing > Import processing before retrying. "
                       "Completed steps are cached; the failed step will be retried safely.")
        p.error(message, log=str(log_path))
        _failure_hint(args, log_path)
        if args.debug:
            raise
        return 1
    finally:
        diagnostics.stop_log()
        diagnostics.prune_logs(log_dir)
    try:
        shutil.copy(log_path, song_dir / ".cache" / "import.log")
    except OSError:
        pass
    if not args.json:
        print(f"Log: {log_path}")
    return 0


def _failure_hint(args, log_path: Path) -> None:
    if args.json:
        return
    print(
        "\nImport failed. To get help, paste these two things:\n"
        f"  1. the log file: {log_path}\n"
        "  2. the output of: karaoke-gen doctor",
        file=sys.stderr,
    )


def _cmd_doctor(args, argv: list[str]) -> int:
    report = diagnostics.environment(check_network=not args.no_network,
                                     out_dir=Path(args.out).expanduser())
    if args.json:
        report["problems"] = diagnostics.problems(report)
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        print(diagnostics.format_report(report))
    return 1 if diagnostics.problems(report) else 0


def _cmd_lyrics(args, argv: list[str]) -> int:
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


def _cmd_export(args, argv: list[str]) -> int:
    song_json = Path(args.song)
    if song_json.is_dir():
        song_json = song_json / "song.json"
    song = SongMap.load(song_json)
    out = Path(args.out) if args.out else song_json.with_name("song.txt")
    ultrastar.export(song, out)
    print(out)
    return 0


def _cmd_convert(args, argv: list[str]) -> int:
    src = Path(args.txt)
    song = ultrastar.load(src)
    out = Path(args.out) if args.out else src.with_name("song.json")
    song.save(out)
    problems = song.validate()
    print(json.dumps({"out": str(out), "problems": problems[:20]}, ensure_ascii=True))
    return 0


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="karaoke-gen", description=__doc__)
    ap.add_argument("--version", action="version", version=__version__)
    sub = ap.add_subparsers(dest="cmd", required=True)

    imp = sub.add_parser("import", help="import a song file or YouTube link")
    imp.add_argument("source", help="audio/video file, https:// URL or usdb:<chart id>")
    imp.add_argument("--out", default="Songs", help="song library folder (default: Songs)")
    imp.add_argument("--artist")
    imp.add_argument("--title")
    imp.add_argument("--lang", help="lyrics language code, e.g. cs or en (default: detect)")
    imp.add_argument("--lyrics", help=".lrc or .txt lyrics file to use")
    imp.add_argument("--offline", action="store_true", help="skip LRCLIB and USDB lookups")
    imp.add_argument("--no-usdb", action="store_true",
                     help="always generate the chart, never use a USDB one")
    imp.add_argument("--usdb-id", type=int,
                     help="use this USDB chart (needs USDB_USER and USDB_PASSWORD)")
    imp.add_argument("--lyrics-source", choices=["auto", "usdb", "lrclib", "youtube"],
                     default="auto",
                     help="where lyrics may come from (default auto: USDB chart, LRCLIB, "
                          "then YouTube subtitles)")
    imp.add_argument("--model", help="separation model file name (audio-separator)")
    imp.add_argument("--pitch", choices=["auto", "crepe", "pyin"], default="auto")
    imp.add_argument("--aligner", choices=["auto", "whisperx", "voicing"], default="auto")
    imp.add_argument("--device", choices=["cpu", "cuda"], default=None,
                     help="processing device (default: cuda when available, else cpu)")
    imp.add_argument("--light", action="store_true",
                     help="low-spec mode: no machine learning (no GPU, PyTorch not needed); "
                          "imports only songs with a USDB chart and keeps the original mix")
    imp.add_argument("--no-ultrastar", action="store_true", help="do not write song.txt")
    imp.add_argument("--force", nargs="*", metavar="STEP",
                     choices=["decode", "separate", "pitch", "align", "encode"],
                     help="redo these cached steps")
    imp.add_argument("--json", action="store_true",
                     help="machine-readable progress (one JSON object per line)")
    imp.add_argument("--verbose", action="store_true",
                     help="print the detailed log to the console as well")
    imp.add_argument("--debug", action="store_true", help="show full tracebacks")
    imp.set_defaults(func=_cmd_import)

    doc = sub.add_parser("doctor", help="check the setup and print a report to paste")
    doc.add_argument("--out", default="Songs", help="song library folder (for disk space)")
    doc.add_argument("--no-network", action="store_true", help="skip the network checks")
    doc.add_argument("--json", action="store_true")
    doc.set_defaults(func=_cmd_doctor)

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

    us = sub.add_parser("usdb-search", help="search USDB charts (needs USDB_USER/PASSWORD)")
    us.add_argument("query", help='"artist - title" or words of either')
    us.add_argument("--limit", type=int, default=40)
    us.set_defaults(func=_cmd_usdb_search)

    mic = sub.add_parser("mic-stream", help="stream extra microphones to the game (UDP)")
    mic.add_argument("--stream", action="append", required=True, metavar="DEVICE|CHANNEL",
                     help='input device name and channel (mix, left or right), repeatable')
    mic.add_argument("--port", type=int, required=True, help="game's UDP port on 127.0.0.1")
    mic.add_argument("--rate", type=float, default=16000.0, help="sample rate to send")
    mic.set_defaults(func=_cmd_mic_stream)
    return ap


def _cmd_usdb_search(args, argv) -> int:
    """USDB charts for a typed query, as one JSON line for the game."""
    from dataclasses import asdict

    from . import usdb

    def say(**data) -> None:
        # ASCII with \u escapes: the game reads this pipe in the Windows code
        # page, which would garble any non-ASCII character such as ’ or ö.
        print(json.dumps(data, ensure_ascii=True), flush=True)

    creds = usdb.credentials()
    if creds is None:
        say(event="error", message="Enter your USDB login in Settings to search charts")
        return 1
    try:
        hits = usdb.search_text(usdb.Client(*creds), args.query, args.limit)
    except (usdb.UsdbError, OSError, ValueError) as e:
        say(event="error", message=f"USDB search failed: {e}")
        return 1
    say(event="usdb_results", query=args.query, hits=[asdict(h) for h in hits])
    return 0


def _cmd_mic_stream(args, argv) -> int:
    from . import mic_stream
    return mic_stream.run(args.stream, args.port, args.rate)


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    args = build_parser().parse_args(argv)
    return args.func(args, argv)


if __name__ == "__main__":
    raise SystemExit(main())
