"""Finding where each lyric line is really sung.

LRC timings (LRCLIB, subtitles) are often made for another version of the
song than the recording being imported: a radio edit, a music video with an
intro or a spoken part, a different chorus count. Plain lyrics have no times
at all. So before the precise word alignment, the lyrics are matched against
a transcription of the vocal stem:

1. `match_words`: a monotonic (order-keeping) fuzzy match of the lyric words
   to the transcribed words, by dynamic programming.
2. `line_windows`: a search window per line from its matched words. Lines
   with no match get a window between their matched neighbours, placed with
   their LRC times shifted like the neighbours when there are some; lines
   that leave no room there are not sung in this recording and are dropped.

The share of lyric words that matched is the confidence that the lyrics fit
this recording at all.
"""

from __future__ import annotations

import re
import unicodedata
from collections.abc import Sequence
from dataclasses import dataclass
from difflib import SequenceMatcher
from functools import lru_cache

from .lyrics_text import LyricLine

_WORD = re.compile(r"[^\W_]+(?:['’][^\W_]+)*", re.UNICODE)


@dataclass
class AsrWord:
    text: str
    start_ms: int
    end_ms: int


def norm_word(w: str) -> str:
    w = unicodedata.normalize("NFKD", w.lower())
    return "".join(c for c in w if c.isalnum() and not unicodedata.combining(c))


def line_words(text: str) -> list[str]:
    return [n for n in (norm_word(m.group(0)) for m in _WORD.finditer(text)) if n]


_SCRIPTS = (  # script of a lyric line -> the language to also listen for
    ("ko", re.compile(r"[\uac00-\ud7a3\u1100-\u11ff\u3130-\u318f]")),
    ("ja", re.compile(r"[\u3040-\u30ff]")),
    ("zh", re.compile(r"[\u4e00-\u9fff]")),
)


def other_languages(lines: Sequence[LyricLine], lang: str) -> list[str]:
    """Languages besides `lang` that the lyrics are partly written in (Korean
    verses in an English song, say), judged by their script. A transcription
    in one language hears nothing of the others."""
    out = []
    taken: set[int] = set()
    for code, rx in _SCRIPTS:
        hits = {i for i, x in enumerate(lines) if i not in taken and rx.search(x.text)}
        taken |= hits
        if code != lang and hits and len(hits) >= max(2, len(lines) // 20):
            out.append(code)
    return out


@lru_cache(maxsize=16384)
def similar(a: str, b: str) -> bool:
    if a == b:
        return True
    if min(len(a), len(b)) < 3:
        return False
    return SequenceMatcher(None, a, b).ratio() >= 0.75


def match_words(lyric: Sequence[str], asr: Sequence[str]) -> list[int | None]:
    """For each lyric word, the index of the transcribed word it matches, or
    None. Order is kept (longest common subsequence with fuzzy equality)."""
    n, m = len(lyric), len(asr)
    if not n or not m:
        return [None] * n
    eq = [[similar(a, b) for b in asr] for a in lyric]
    # score[i][j]: best match count of lyric[i:] with asr[j:].
    score = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n - 1, -1, -1):
        row, nxt, eqi = score[i], score[i + 1], eq[i]
        for j in range(m - 1, -1, -1):
            best = nxt[j] if nxt[j] > row[j + 1] else row[j + 1]
            if eqi[j] and nxt[j + 1] + 1 > best:
                best = nxt[j + 1] + 1
            row[j] = best
    out: list[int | None] = [None] * n
    i = j = 0
    while i < n and j < m:
        if eq[i][j] and score[i][j] == score[i + 1][j + 1] + 1:
            out[i] = j
            i += 1
            j += 1
        elif score[i + 1][j] >= score[i][j + 1]:
            i += 1
        else:
            j += 1
    return out


@dataclass
class Windows:
    windows: list[tuple[int, int] | None]  # per line, ms; None = not sung here
    confidence: float  # share of lyric words found in the transcription
    matched_lines: int


def line_windows(lines: Sequence[LyricLine], asr: Sequence[AsrWord], duration_ms: int,
                 pad_ms: int = 400, per_word_ms: int = 350) -> Windows:
    words = [line_words(x.text) for x in lines]
    flat = [w for ws in words for w in ws]
    match = match_words(flat, [norm_word(a.text) for a in asr])
    # Per line: (first matched asr word, last), plus how many words lead/trail it.
    spans: list[tuple[int, int, int, int] | None] = []
    k = 0
    found = 0
    for ws in words:
        idx = [(wi, match[k + wi]) for wi in range(len(ws)) if match[k + wi] is not None]
        k += len(ws)
        idx = _densest(idx, asr, len(ws), per_word_ms)
        # A single short matched word ("oh", "I") is not evidence enough.
        strong = len(idx) >= 2 or (len(idx) == 1 and len(ws) <= 2 and len(ws[idx[0][0]]) >= 3)
        if idx and strong:
            found += len(idx)
            first_wi, first = idx[0]
            last_wi, last = idx[-1]
            spans.append((first, last, first_wi, len(ws) - 1 - last_wi))
        else:
            spans.append(None)
    windows: list[tuple[int, int] | None] = [None] * len(lines)
    for i, sp in enumerate(spans):
        if sp is None:
            continue
        first, last, lead, trail = sp
        windows[i] = (max(0, asr[first].start_ms - pad_ms - lead * per_word_ms),
                      min(duration_ms, asr[last].end_ms + pad_ms + trail * per_word_ms))
    anchored = [i for i in range(len(lines)) if windows[i] is not None]
    _fill_gaps(lines, words, windows, anchored, duration_ms, per_word_ms)
    # Neighbouring windows must not overlap by more than the padding.
    prev_end = 0
    for i, w in enumerate(windows):
        if w is None:
            continue
        a, b = w
        a = max(a, prev_end - pad_ms)
        windows[i] = (a, max(b, a + 300))
        prev_end = windows[i][1]
    conf = found / len(flat) if flat else 0.0
    return Windows(windows, conf, len(anchored))


def _densest(idx, asr, n_words, per_word_ms):
    """A line's matched words that belong together in time. Words of one line
    matched across two chorus repeats would stretch its window over both and
    squeeze out the lines in between, so only the biggest cluster is kept."""
    if len(idx) < 2:
        return idx
    max_gap = max(3000, n_words * per_word_ms)
    groups = [[idx[0]]]
    for a, b in zip(idx, idx[1:], strict=False):
        if asr[b[1]].start_ms - asr[a[1]].end_ms > max_gap:
            groups.append([])
        groups[-1].append(b)
    return max(groups, key=len)  # the first of equal ones


def _fill_gaps(lines, words, windows, anchored, duration_ms, per_word_ms) -> None:
    """Windows for unmatched lines, between their matched neighbours."""
    if not anchored:
        return
    i = 0
    n = len(lines)
    while i < n:
        if windows[i] is not None:
            i += 1
            continue
        j = i
        while j < n and windows[j] is None:
            j += 1
        prev = i - 1 if i > 0 else None
        nxt = j if j < n else None
        lo = windows[prev][1] if prev is not None else 0
        hi = windows[nxt][0] if nxt is not None else duration_ms
        need = sum(max(1, len(words[x])) for x in range(i, j)) * per_word_ms * 0.5
        if hi - lo < need:
            i = j  # no room: these lines are not sung in this recording
            continue
        placed = _by_lrc(lines, windows, i, j, prev, nxt, lo, hi)
        if not placed:
            # Spread over the gap by word count.
            total = sum(max(1, len(words[x])) for x in range(i, j))
            t = lo
            for x in range(i, j):
                d = (hi - lo) * max(1, len(words[x])) / total
                windows[x] = (int(t), int(t + d))
                t += d
        i = j


def _by_lrc(lines, windows, i, j, prev, nxt, lo, hi) -> bool:
    """Place lines i..j-1 at their LRC times, shifted like their neighbours."""
    if any(lines[x].start_ms is None for x in range(i, j)):
        return False
    shifts = []
    for a in (prev, nxt):
        if a is not None and lines[a].start_ms is not None:
            shifts.append(windows[a][0] - lines[a].start_ms)
    if not shifts:
        return False
    shift = sum(shifts) / len(shifts)
    for x in range(i, j):
        s = lines[x].start_ms + shift
        e = (lines[x].end_ms if lines[x].end_ms is not None else lines[x].start_ms + 5000) + shift
        if x + 1 < len(lines) and lines[x + 1].start_ms is not None:
            e = min(e, lines[x + 1].start_ms + shift)
        s, e = max(lo, s), min(hi, e)
        if e - s < 300:
            return False
    for x in range(i, j):
        s = lines[x].start_ms + shift
        e = (lines[x].end_ms if lines[x].end_ms is not None else lines[x].start_ms + 5000) + shift
        if x + 1 < len(lines) and lines[x + 1].start_ms is not None:
            e = min(e, lines[x + 1].start_ms + shift)
        windows[x] = (int(max(lo, s)), int(min(hi, e)))
    return True
