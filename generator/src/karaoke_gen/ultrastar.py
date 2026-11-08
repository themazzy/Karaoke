"""UltraStar .txt import and export.

UltraStar counts time in beats: one beat lasts 15 / BPM seconds (the BPM header
is in quarter notes). Notes are relative to #GAP (ms). Pitch 0 is middle C
(MIDI 60). Note marks: ':' normal, '*' golden, 'F' freestyle, 'R' rap.
"""

from __future__ import annotations

import math
import re
from pathlib import Path

from .chart import Line, Note, SongMap, Track

EXPORT_BPM = 1200.0  # 12.5 ms per beat, fine enough for generated timing
_MARK = {"normal": ":", "golden": "*", "freestyle": "F", "rap": "R"}
_TYPE = {v: k for k, v in _MARK.items()} | {"G": "golden"}


def export(song: SongMap, path: Path, track: int | None = None) -> None:
    beat_ms = 15000.0 / EXPORT_BPM
    tracks = song.tracks if track is None else [song.tracks[track]]
    # UltraStar has no separate offset, so the map's sync correction is baked
    # into GAP: every note moves by offset_ms, durations stay the same.
    offset = int(song.audio.get("offset_ms") or 0)
    gap = min((n.t for tr in tracks for n in tr.notes()), default=0) + offset
    meta = song.meta
    out = [
        f"#TITLE:{meta.get('title', '')}",
        f"#ARTIST:{meta.get('artist', '')}",
    ]
    if meta.get("language"):
        out.append(f"#LANGUAGE:{_language_name(meta['language'])}")
    if song.audio.get("original"):
        out.append(f"#MP3:{song.audio['original']}")
        out.append(f"#AUDIO:{song.audio['original']}")
    if song.audio.get("vocals"):
        out.append(f"#VOCALS:{song.audio['vocals']}")
    if song.audio.get("instrumental"):
        out.append(f"#INSTRUMENTAL:{song.audio['instrumental']}")
    if song.video and song.video.get("file"):
        out.append(f"#VIDEO:{song.video['file']}")
    if meta.get("cover"):
        out.append(f"#COVER:{meta['cover']}")
    out += [f"#BPM:{EXPORT_BPM:g}", f"#GAP:{gap}"]

    def beat(ms: int) -> int:
        return int(round((ms + offset - gap) / beat_ms))

    if len(tracks) > 1:
        for i, tr in enumerate(tracks, 1):
            out.append(f"#P{i}:{tr.singer}")
    for i, tr in enumerate(tracks, 1):
        if len(tracks) > 1:
            out.append(f"P{i}")
        for li, line in enumerate(tr.lines):
            for n in line.notes:
                b0 = beat(n.t)
                length = max(1, beat(n.end) - b0)
                out.append(f"{_MARK[n.type]} {b0} {length} {n.pitch - 60} {n.text}")
            if li + 1 < len(tr.lines):
                out.append(f"- {beat(line.end_ms)}")
    out.append("E")
    path.write_text("\n".join(out) + "\n", encoding="utf-8")


def _language_name(code: str) -> str:
    return {"cs": "Czech", "en": "English", "sk": "Slovak", "de": "German"}.get(code, code)


_HEADER = re.compile(r"^#([A-Z0-9]+):(.*)$")
_NOTE = re.compile(r"^([:*FRG])\s+(-?\d+)\s+(\d+)\s+(-?\d+)\s?(.*)$")


def load(path: Path) -> SongMap:
    """Read an UltraStar file. Duets become one track per singer (P1, P2)."""
    raw = path.read_bytes()
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = raw.decode("cp1250")  # old Czech song files
    return parse(text, path.stem, path.parent)


def parse(text: str, name: str = "", base: Path | None = None) -> SongMap:
    """Parse UltraStar text (e.g. downloaded from USDB) into a SongMap."""
    text = text.lstrip("\ufeff")
    headers: dict[str, str] = {}
    # Per singer: notes (mark, beat, length, pitch, syllable) and line breaks.
    notes_raw: dict[int, list[tuple[str, int, int, int, str]]] = {}
    breaks: dict[int, list[int]] = {}
    rel_offset: dict[int, int] = {}
    relative = False
    singers = [1]
    for row in text.splitlines():
        row = row.rstrip("\r\n")
        if not row.strip():
            continue
        if m := _HEADER.match(row):
            headers[m.group(1).upper()] = m.group(2).strip()
            if m.group(1).upper() == "RELATIVE" and m.group(2).strip().lower() == "yes":
                relative = True
            continue
        if row.startswith("E"):
            break
        if row.startswith("P") and row[1:].strip().isdigit():
            n = int(row[1:].strip())
            # "P3" in some duet files means both singers.
            singers = [1, 2] if n == 3 else [n]
            continue
        if row.startswith("-"):
            parts = row[1:].split()
            if parts:
                for sg in singers:
                    off = rel_offset.get(sg, 0)
                    breaks.setdefault(sg, []).append(int(parts[0]) + off)
                    if relative:
                        rel_offset[sg] = off + (int(parts[1]) if len(parts) > 1 else int(parts[0]))
            continue
        if m := _NOTE.match(row):
            mark, b0, length, pitch, syl = m.groups()
            for sg in singers:
                notes_raw.setdefault(sg, []).append(
                    (mark, int(b0) + rel_offset.get(sg, 0), int(length), int(pitch), syl))

    bpm = float(headers.get("BPM", "300").replace(",", "."))
    gap = float(headers.get("GAP", "0").replace(",", "."))
    if not math.isfinite(bpm) or bpm <= 0 or not math.isfinite(gap):
        raise ValueError("UltraStar BPM must be positive and BPM/GAP must be finite")
    beat_ms = 15000.0 / bpm

    def ms(b: float) -> int:
        return int(round(gap + b * beat_ms))

    tracks: list[Track] = []
    for sg in sorted(notes_raw):
        raw_notes = sorted(notes_raw[sg], key=lambda n: n[1])
        brk = sorted(breaks.get(sg, []))
        lines: list[Line] = []
        cur: list[Note] = []
        bi = 0
        for mark, b0, length, pitch, syl in raw_notes:
            while bi < len(brk) and b0 >= brk[bi]:
                if cur:
                    lines.append(Line(cur[0].t, ms(brk[bi]), cur))
                    cur = []
                bi += 1
            cur.append(Note(ms(b0), max(1, ms(b0 + length) - ms(b0)), pitch + 60, syl,
                            _TYPE.get(mark, "normal")))
        if cur:
            lines.append(Line(cur[0].t, cur[-1].end, cur))
        for line in lines:
            line.end_ms = max(line.end_ms, line.notes[-1].end)
        label = headers.get(f"P{sg}") or headers.get(f"DUETSINGERP{sg}") or f"P{sg}"
        tracks.append(Track(label, lines))
    if not tracks:
        tracks = [Track("P1", [])]

    base = base or Path(".")
    audio = {}
    src = headers.get("AUDIO") or headers.get("MP3")
    if src:
        audio["original"] = src
    if headers.get("INSTRUMENTAL"):
        audio["instrumental"] = headers["INSTRUMENTAL"]
    if headers.get("VOCALS"):
        audio["vocals"] = headers["VOCALS"]
    meta = {
        "title": headers.get("TITLE", name),
        "artist": headers.get("ARTIST", ""),
        "language": headers.get("LANGUAGE", ""),
        "source": "ultrastar",
    }
    if headers.get("COVER") and (base / headers["COVER"]).exists():
        meta["cover"] = headers["COVER"]
    video = {"file": headers["VIDEO"]} if headers.get("VIDEO") else None
    if headers.get("VIDEO"):
        meta["ultrastar_video_tag"] = headers["VIDEO"]
    return SongMap(meta=meta, audio=audio, tracks=tracks, video=video)
