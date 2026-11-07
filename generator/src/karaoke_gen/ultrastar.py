"""UltraStar .txt import and export.

UltraStar counts time in beats: one beat lasts 15 / BPM seconds (the BPM header
is in quarter notes). Notes are relative to #GAP (ms). Pitch 0 is middle C
(MIDI 60). Note marks: ':' normal, '*' golden, 'F' freestyle, 'R' rap.
"""

from __future__ import annotations

import re
from pathlib import Path

from .chart import Line, Note, SongMap, Track

EXPORT_BPM = 1200.0  # 12.5 ms per beat, fine enough for generated timing
_MARK = {"normal": ":", "golden": "*", "freestyle": "F", "rap": "R"}
_TYPE = {v: k for k, v in _MARK.items()} | {"G": "golden"}


def export(song: SongMap, path: Path, track: int = 0) -> None:
    beat_ms = 15000.0 / EXPORT_BPM
    lines = song.tracks[track].lines
    # UltraStar has no separate offset, so the map's sync correction is baked
    # into GAP: every note moves by offset_ms, durations stay the same.
    offset = int(song.audio.get("offset_ms") or 0)
    gap = lines[0].notes[0].t + offset if lines and lines[0].notes else offset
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

    for li, line in enumerate(lines):
        for n in line.notes:
            b0 = beat(n.t)
            length = max(1, beat(n.end) - b0)
            out.append(f"{_MARK[n.type]} {b0} {length} {n.pitch - 60} {n.text}")
        if li + 1 < len(lines):
            out.append(f"- {beat(line.end_ms)}")
    out.append("E")
    path.write_text("\n".join(out) + "\n", encoding="utf-8")


def _language_name(code: str) -> str:
    return {"cs": "Czech", "en": "English", "sk": "Slovak", "de": "German"}.get(code, code)


_HEADER = re.compile(r"^#([A-Z0-9]+):(.*)$")
_NOTE = re.compile(r"^([:*FRG])\s+(-?\d+)\s+(\d+)\s+(-?\d+)\s?(.*)$")


def load(path: Path) -> SongMap:
    """Read an UltraStar file (single-singer or the first singer of a duet)."""
    raw = path.read_bytes()
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = raw.decode("cp1250")  # old Czech song files
    headers: dict[str, str] = {}
    notes_raw: list[tuple[str, int, int, int, str]] = []
    breaks: list[int] = []
    relative = False
    rel_offset = 0
    singer = 1
    for row in text.splitlines():
        row = row.rstrip("\r\n")
        if not row:
            continue
        if m := _HEADER.match(row):
            headers[m.group(1).upper()] = m.group(2).strip()
            if m.group(1).upper() == "RELATIVE" and m.group(2).strip().lower() == "yes":
                relative = True
            continue
        if row.startswith("E"):
            break
        if row.startswith("P"):
            singer = int(re.sub(r"\D", "", row) or 1)
            continue
        if singer != 1:
            continue
        if row.startswith("-"):
            parts = row[1:].split()
            if parts:
                b = int(parts[0]) + rel_offset
                breaks.append(b)
                if relative:
                    rel_offset += int(parts[1]) if len(parts) > 1 else int(parts[0])
            continue
        if m := _NOTE.match(row):
            mark, b0, length, pitch, syl = m.groups()
            notes_raw.append((mark, int(b0) + rel_offset, int(length), int(pitch), syl))

    bpm = float(headers.get("BPM", "300").replace(",", "."))
    gap = float(headers.get("GAP", "0").replace(",", "."))
    beat_ms = 15000.0 / bpm

    def ms(b: float) -> int:
        return int(round(gap + b * beat_ms))

    lines: list[Line] = []
    cur: list[Note] = []
    bi = 0
    for mark, b0, length, pitch, syl in notes_raw:
        while bi < len(breaks) and b0 >= breaks[bi]:
            if cur:
                lines.append(Line(cur[0].t, ms(breaks[bi]), cur))
                cur = []
            bi += 1
        cur.append(Note(ms(b0), max(1, ms(b0 + length) - ms(b0)), pitch + 60, syl,
                        _TYPE.get(mark, "normal")))
    if cur:
        lines.append(Line(cur[0].t, cur[-1].end, cur))
    for line in lines:
        line.end_ms = max(line.end_ms, line.notes[-1].end)

    base = path.parent
    audio = {}
    src = headers.get("AUDIO") or headers.get("MP3")
    if src:
        audio["original"] = src
    if headers.get("INSTRUMENTAL"):
        audio["instrumental"] = headers["INSTRUMENTAL"]
    if headers.get("VOCALS"):
        audio["vocals"] = headers["VOCALS"]
    meta = {
        "title": headers.get("TITLE", path.stem),
        "artist": headers.get("ARTIST", ""),
        "language": headers.get("LANGUAGE", ""),
        "source": "ultrastar",
    }
    if headers.get("COVER") and (base / headers["COVER"]).exists():
        meta["cover"] = headers["COVER"]
    video = {"file": headers["VIDEO"]} if headers.get("VIDEO") else None
    return SongMap(meta=meta, audio=audio, tracks=[Track("P1", lines)], video=video)
