"""Turning a vocal pitch curve plus syllable timings into chart notes."""

from __future__ import annotations

from dataclasses import dataclass
from heapq import heappop, heappush

import numpy as np

from .chart import Line, Note


@dataclass
class PitchCurve:
    hop_ms: float
    hz: np.ndarray  # 0 or NaN where unvoiced
    confidence: np.ndarray  # 0..1 periodicity

    @property
    def times_ms(self) -> np.ndarray:
        return np.arange(len(self.hz)) * self.hop_ms


@dataclass
class TimedSyllable:
    text: str
    start_ms: int
    end_ms: int


@dataclass
class TimedLine:
    syllables: list[TimedSyllable]


def hz_to_midi(hz: np.ndarray) -> np.ndarray:
    hz = np.asarray(hz, dtype=float)
    out = np.full(hz.shape, np.nan)
    ok = np.isfinite(hz) & (hz > 0)
    out[ok] = 69.0 + 12.0 * np.log2(hz[ok] / 440.0)
    return out


def clean_midi(curve: PitchCurve, min_conf: float = 0.5) -> np.ndarray:
    """Fractional MIDI per frame with unvoiced frames as NaN, a ~50 ms median
    filter and short octave jumps folded back."""
    midi = hz_to_midi(curve.hz)
    midi[~(curve.confidence >= min_conf)] = np.nan
    win = max(1, int(round(50 / curve.hop_ms)))
    if win > 1:
        half = win // 2
        padded = np.pad(midi, half, constant_values=np.nan)
        stacked = np.lib.stride_tricks.sliding_window_view(padded, 2 * half + 1)
        with np.errstate(all="ignore"):
            import warnings

            with warnings.catch_warnings():
                warnings.simplefilter("ignore", RuntimeWarning)
                smoothed = np.nanmedian(stacked, axis=1)
        smoothed[np.isnan(midi)] = np.nan
        midi = smoothed
    # Fold octave errors: a run differing from its surroundings by ~12 semitones
    # for under 80 ms is shifted back.
    max_run = int(round(80 / curve.hop_ms))
    ref = _running_reference(midi, int(round(300 / curve.hop_ms)))
    diff = midi - ref
    jump = np.abs(np.abs(diff) - 12) < 1.5
    i = 0
    n = len(midi)
    while i < n:
        if jump[i]:
            j = i
            while j < n and jump[j]:
                j += 1
            if j - i <= max_run:
                midi[i:j] -= 12 * np.sign(diff[i:j])
            i = j
        else:
            i += 1
    return midi


def _running_reference(midi: np.ndarray, win: int) -> np.ndarray:
    import warnings

    half = max(1, win // 2)
    padded = np.pad(midi, half, constant_values=np.nan)
    view = np.lib.stride_tricks.sliding_window_view(padded, 2 * half + 1)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", RuntimeWarning)
        return np.nanmedian(view, axis=1)


def _segments(midi: np.ndarray, hop_ms: float, min_ms: float = 60, step: float = 0.7):
    """Split a run of frames into stable-pitch segments (melisma)."""
    idx = np.where(~np.isnan(midi))[0]
    if len(idx) == 0:
        return []
    segs: list[list[int]] = [[int(idx[0])]]
    # An incremental median avoids copying and sorting the entire growing note
    # for every frame (quadratic work for sustained notes).
    lower, upper = [-float(midi[idx[0]])], []
    rest_frames = max(1, int(np.ceil(80 / hop_ms)))
    for k in idx[1:]:
        cur = segs[-1]
        center = -lower[0] if len(lower) > len(upper) else (upper[0] - lower[0]) / 2
        if k - cur[-1] - 1 >= rest_frames or abs(midi[k] - center) > step:
            segs.append([int(k)])
            lower, upper = [-float(midi[k])], []
        else:
            cur.append(int(k))
            value = float(midi[k])
            if value <= -lower[0]:
                heappush(lower, -value)
            else:
                heappush(upper, value)
            if len(lower) > len(upper) + 1:
                heappush(upper, -heappop(lower))
            elif len(upper) > len(lower):
                heappush(lower, -heappop(upper))
    # Merge segments shorter than min_ms into a neighbour.
    min_frames = max(1, int(round(min_ms / hop_ms)))
    merged: list[list[int]] = []
    for s in segs:
        if (merged and s[0] - merged[-1][-1] - 1 < rest_frames
                and (len(s) < min_frames or len(merged[-1]) < min_frames)):
            merged[-1].extend(s)
        else:
            merged.append(s)
    return merged


def build_notes(
    lines: list[TimedLine],
    curve: PitchCurve,
    min_note_ms: int = 80,
    golden_share: float = 0.06,
) -> list[Line]:
    """Create chart lines from timed syllables and the vocal pitch curve."""
    midi = clean_midi(curve)
    hop = curve.hop_ms
    n_frames = len(midi)
    out_lines: list[Line] = []
    last_pitch = 60
    for tl in lines:
        notes: list[Note] = []
        for syl in tl.syllables:
            a = max(0, int(syl.start_ms // hop))
            b = min(n_frames, max(a + 1, int(np.ceil(syl.end_ms / hop))))
            span = midi[a:b]
            voiced = np.count_nonzero(~np.isnan(span)) / max(1, len(span))
            segs = _segments(span, hop) if voiced >= 0.3 else []
            if not segs:
                # Unvoiced or unclear: keep the text, do not score pitch.
                notes.append(
                    Note(syl.start_ms, max(1, syl.end_ms - syl.start_ms),
                         last_pitch, syl.text, "freestyle")
                )
                continue
            for si, seg in enumerate(segs):
                voiced_start = int(round((a + seg[0]) * hop))
                voiced_end = int(round((a + seg[-1] + 1) * hop))
                t0 = (syl.start_ms if si == 0 and voiced_start - syl.start_ms < 80
                      else voiced_start)
                next_start = (syl.end_ms if si == len(segs) - 1
                              else int(round((a + segs[si + 1][0]) * hop)))
                # Keep actual breaths/rests empty instead of scoring through
                # them; very short voicing dropouts still belong to the note.
                t1 = min(syl.end_ms,
                         voiced_end if next_start - voiced_end >= 80 else next_start)
                pitch = int(round(float(np.median(span[seg]))))
                last_pitch = pitch
                notes.append(Note(t0, max(1, t1 - t0), pitch, syl.text if si == 0 else "~"))
        notes = _merge_and_fix(notes, min_note_ms)
        if notes:
            out_lines.append(Line(notes[0].t, notes[-1].end, notes))
    _resolve_overlaps(out_lines)
    _mark_golden(out_lines, midi, hop, golden_share)
    return out_lines


def _resolve_overlaps(lines: list[Line]) -> None:
    """Make notes strictly sequential across the whole track. Aligned words can
    come back out of order or reach into the next line's padded window; a note
    that starts before the previous one ends is moved to start at that end."""
    prev_end = -1
    for line in lines:
        for n in line.notes:
            if n.t < prev_end:
                end = max(n.end, prev_end + 1)
                n.t, n.d = prev_end, end - prev_end
            prev_end = n.end
        line.start_ms, line.end_ms = line.notes[0].t, line.notes[-1].end


def _merge_and_fix(notes: list[Note], min_note_ms: int) -> list[Note]:
    out: list[Note] = []
    for n in notes:
        if out and n.text == "~" and n.pitch == out[-1].pitch and n.t - out[-1].end < 30:
            out[-1].d = n.end - out[-1].t
            continue
        if out and n.t < out[-1].end:
            # Overlap from alignment: trim the previous note.
            out[-1].d = max(1, n.t - out[-1].t)
        out.append(n)
    # Very short melisma fragments fold into the previous note.
    fixed: list[Note] = []
    for n in out:
        if (fixed and n.text == "~" and n.d < min_note_ms // 2
                and n.t - fixed[-1].end < 30):
            fixed[-1].d = n.end - fixed[-1].t
        else:
            fixed.append(n)
    return fixed


def _mark_golden(lines: list[Line], midi: np.ndarray, hop: float, share: float) -> None:
    """Long, steady, clearly voiced notes become golden (bonus) notes."""
    cands = []
    for line in lines:
        for n in line.notes:
            if n.type != "normal" or n.d < 400:
                continue
            a, b = int(n.t // hop), int(n.end // hop)
            span = midi[a:b]
            span = span[~np.isnan(span)]
            if len(span) < 0.8 * max(1, b - a):
                continue
            steadiness = float(np.std(span)) if len(span) else 9.0
            cands.append((n.d / (1.0 + steadiness), n))
    total = sum(len(line.notes) for line in lines)
    k = int(total * share)
    for _, n in sorted(cands, key=lambda x: -x[0])[:k]:
        n.type = "golden"
