"""Lyrics-only charts for low-spec imports without a USDB chart.

Line-timed lyrics (LRCLIB synced lyrics, an .lrc file or subtitles) become
freestyle notes: the game shows and wipes them in time but scores nothing.
Each line's syllables share the time the line is sung, weighted by length.
"""

from __future__ import annotations

from .chart import Line, Note, Track
from .lyrics_text import LyricLine
from .syllables import count_vowel_weight, split_line

PITCH = 60  # freestyle notes are drawn flat; the value is never scored
MIN_LINE_MS = 500
LINE_GAP_MS = 60  # keeps a line's last note clear of the next line
# A line's last timestamp is often the start of a long instrumental: the wipe
# would crawl. Lines are sung at most this fast per syllable plus a little.
MS_PER_SYLLABLE = 420
EXTRA_MS = 700
DEFAULT_LAST_LINE_MS = 4000


def is_timed(lines: list[LyricLine]) -> bool:
    return bool(lines) and all(x.start_ms is not None for x in lines)


def build_track(lines: list[LyricLine], lang: str, duration_ms: int | None = None) -> Track:
    """One freestyle track from timed lines (see is_timed)."""
    timed = sorted((x for x in lines if x.text.strip()), key=lambda x: x.start_ms)
    track = Track()
    for i, src in enumerate(timed):
        start = int(src.start_ms)
        nxt = int(timed[i + 1].start_ms) if i + 1 < len(timed) else None
        words = split_line(src.text, lang)
        sylls = [s for w in words for s in w]
        if not sylls:
            continue
        end = int(src.end_ms) if src.end_ms is not None else (
            nxt if nxt is not None else start + DEFAULT_LAST_LINE_MS)
        if nxt is not None:
            end = min(end, nxt - LINE_GAP_MS)
        if duration_ms:
            end = min(end, duration_ms)
        end = min(end, start + len(sylls) * MS_PER_SYLLABLE + EXTRA_MS)
        if end - start < MIN_LINE_MS:
            end = start + MIN_LINE_MS
            if nxt is not None:
                end = min(end, nxt - LINE_GAP_MS)
        if end - start < len(sylls):  # crammed timestamps: at least 1 ms a syllable
            continue
        weights = [count_vowel_weight(s) for s in sylls]
        total = sum(weights)
        notes: list[Note] = []
        t = float(start)
        span = end - start
        for k, (s, w) in enumerate(zip(sylls, weights, strict=True)):
            t_next = end if k == len(sylls) - 1 else t + span * w / total
            a, b = int(round(t)), int(round(t_next))
            notes.append(Note(t=a, d=max(1, b - a), pitch=PITCH, text=s, type="freestyle"))
            t = t_next
        if track.lines and notes[0].t < track.lines[-1].notes[-1].end:
            continue  # overlapping timestamps (duplicate lines): keep the first
        track.lines.append(Line(start_ms=notes[0].t, end_ms=notes[-1].end, notes=notes))
    return track
