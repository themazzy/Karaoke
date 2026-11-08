"""Parsing lyrics text: LRC (line-synced), plain text, WebVTT and SRT subtitles."""

from __future__ import annotations

import html
import re
from dataclasses import dataclass


@dataclass
class LyricLine:
    text: str
    start_ms: int | None = None  # None when the source has no timing
    end_ms: int | None = None


_LRC_TIME = re.compile(r"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]")
_LRC_TAG = re.compile(r"^\[(ar|ti|al|by|offset|length|re|ve|au|#):", re.IGNORECASE)
_LRC_OFFSET = re.compile(r"^\[offset:\s*([+-]?\d+)\s*\]", re.IGNORECASE)
_LRC_WORD_TIME = re.compile(r"<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>")
_SECTION = re.compile(
    r"\((?:verse|chorus|pre[- ]?chorus|post[- ]?chorus|refrain|bridge|intro|outro|"
    r"interlude|instrumental|solo|hook)(?:\s+\d+)?\)", re.IGNORECASE
)
_NON_VOCAL = re.compile(
    r"\((?:music|instrumental|applause|cheering|laughter|silence)(?:\s+[^)]*)?\)",
    re.IGNORECASE,
)


def _frac_to_ms(frac: str | None) -> int:
    if not frac:
        return 0
    # "5" -> 500 ms, "12" -> 120 ms, "123" -> 123 ms
    return int(frac.ljust(3, "0")[:3])


def parse_lrc(text: str) -> list[LyricLine]:
    """Parse an LRC file into timed lines, sorted by time. Empty lines are kept
    as line ends (they close the previous line) but are not returned."""
    text = text.lstrip("\ufeff")
    offset = 0
    stamped: list[tuple[int, str]] = []
    for raw in text.splitlines():
        raw = raw.strip()
        if not raw:
            continue
        m_off = _LRC_OFFSET.match(raw)
        if m_off:
            offset = int(m_off.group(1))
            continue
        if _LRC_TAG.match(raw):
            continue
        times = []
        pos = 0
        while m := _LRC_TIME.match(raw, pos):
            minutes, seconds, frac = m.groups()
            times.append((int(minutes) * 60 + int(seconds)) * 1000 + _frac_to_ms(frac))
            pos = m.end()
        if not times:
            continue
        lyric = _LRC_WORD_TIME.sub("", raw[pos:]).strip()
        for t in times:
            stamped.append((t, lyric))
    stamped.sort(key=lambda x: x[0])
    # LRC [offset] is positive when lyrics should appear sooner.
    stamped = [(max(0, t - offset), s) for t, s in stamped]
    lines: list[LyricLine] = []
    for i, (t, lyric) in enumerate(stamped):
        nxt = stamped[i + 1][0] if i + 1 < len(stamped) else None
        if lyric:
            lines.append(LyricLine(text=lyric, start_ms=t, end_ms=nxt))
    return lines


def parse_plain(text: str) -> list[LyricLine]:
    """Plain lyrics: one line per sung line; blank lines and [Chorus]-style labels dropped."""
    out = []
    for raw in text.lstrip("\ufeff").splitlines():
        s = raw.strip()
        if not s or re.fullmatch(r"\[.*\]", s) or _SECTION.fullmatch(s):
            continue
        out.append(LyricLine(text=s))
    return out


_CUE_TIME = re.compile(
    r"(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{3})\s*-->\s*(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{3})"
)
_TAGS = re.compile(r"<[^>]+>")


def _hms(h: str | None, m: str, s: str, ms: str) -> int:
    return ((int(h or 0) * 60 + int(m)) * 60 + int(s)) * 1000 + int(ms)


def parse_subtitles(text: str) -> list[LyricLine]:
    """Parse WebVTT or SRT. YouTube auto-captions repeat each phrase across
    rolling cues; consecutive duplicates are merged."""
    lines: list[LyricLine] = []
    blocks = re.split(r"\n\s*\n", text.lstrip("\ufeff").replace("\r\n", "\n"))
    for block in blocks:
        rows = [r for r in block.strip().split("\n") if r.strip()]
        for i, row in enumerate(rows):
            m = _CUE_TIME.search(row)
            if not m:
                continue
            g = m.groups()
            start, end = _hms(*g[0:4]), _hms(*g[4:8])
            body = [html.unescape(_TAGS.sub("", r)).strip(" \t♪♫") for r in rows[i + 1 :]]
            # Musical-note markers enclose sung lyrics, not stage directions.
            # Parenthesized backing vocals are lyrics too.
            body = [b for b in body if b and not re.fullmatch(r"\[.*\]", b)
                    and not _NON_VOCAL.fullmatch(b)]
            if not body:
                break
            # Rolling auto-captions repeat rows already shown; keep only new rows.
            # Only cues that touch in time count as rolling, so a chorus sung
            # again later is kept.
            recent = {x.text for x in lines[-len(body):]
                      if x.end_ms is not None and start - x.end_ms <= 100}
            new_rows = [b for b in body if b not in recent]
            if not new_rows:
                lines[-1].end_ms = max(lines[-1].end_ms or end, end)
                break
            # Several new rows in one cue: one lyric line each, sharing the cue time.
            step = (end - start) / len(new_rows)
            for k, row in enumerate(new_rows):
                lines.append(LyricLine(row, int(start + k * step), int(start + (k + 1) * step)))
            break
    return lines


def looks_czech(text: str) -> bool:
    return bool(re.search(r"[ěščřžýáíéůúťďňĚŠČŘŽÝÁÍÉŮÚŤĎŇ]", text))
