"""Timing lyrics to the vocal stem.

Two strategies:
- `align_whisperx`: word-level forced alignment with a wav2vec2 model
  (WhisperX). Accurate; needs the `ml` extra.
- `align_by_voicing`: no model; spreads syllables over the voiced frames of
  the pitch curve, inside each line's LRC window when one is known. Used as a
  fallback and in tests.
"""

from __future__ import annotations

import logging
import unicodedata
from collections.abc import Sequence
from dataclasses import dataclass
from difflib import SequenceMatcher

import numpy as np

from .lyrics_text import LyricLine
from .notes import PitchCurve, TimedLine, TimedSyllable
from .syllables import count_vowel_weight, split_line

log = logging.getLogger(__name__)


@dataclass
class TimedWord:
    syllables: list[str]
    start_ms: int
    end_ms: int


def _split_span(sylls: list[str], start: int, end: int) -> list[TimedSyllable]:
    weights = np.array([count_vowel_weight(s) for s in sylls], dtype=float)
    edges = start + np.concatenate([[0], np.cumsum(weights)]) / weights.sum() * (end - start)
    edges = np.round(edges).astype(int)
    return [TimedSyllable(s, int(edges[i]), int(edges[i + 1])) for i, s in enumerate(sylls)]


def words_to_lines(words_per_line: Sequence[Sequence[TimedWord]]) -> list[TimedLine]:
    out = []
    for words in words_per_line:
        sylls: list[TimedSyllable] = []
        for w in words:
            sylls.extend(_split_span(w.syllables, w.start_ms, w.end_ms))
        if sylls:
            out.append(TimedLine(sylls))
    return out


def _voiced_mask(curve: PitchCurve, min_conf: float = 0.5) -> np.ndarray:
    return (curve.hz > 0) & (curve.confidence >= min_conf)


def align_by_voicing(
    lines: Sequence[LyricLine], curve: PitchCurve, lang: str
) -> list[TimedLine]:
    """Spread syllables over voiced time. Lines with LRC start times are kept
    inside their window; untimed lyrics are spread over the whole song."""
    voiced = _voiced_mask(curve)
    hop = curve.hop_ms
    total_ms = int(len(voiced) * hop)
    split = [split_line(line.text, lang) for line in lines]

    timed = all(line.start_ms is not None for line in lines)
    result: list[TimedLine] = []
    if timed:
        for i, (line, words) in enumerate(zip(lines, split, strict=True)):
            start = max(0, int(line.start_ms))  # type: ignore[arg-type]
            end = line.end_ms if line.end_ms is not None else start + 6000
            if i + 1 < len(lines) and lines[i + 1].start_ms is not None:
                end = min(end, int(lines[i + 1].start_ms))  # type: ignore[arg-type]
            end = min(end, total_ms) if total_ms else end
            if end <= start:
                continue
            result.append(_spread(words, voiced, hop, start, end))
        return [r for r in result if r.syllables]
    by_line = _spread_untimed(split, voiced, hop)
    return [TimedLine(by_line[k]) for k in sorted(by_line)]


def _spread_untimed(split, voiced, hop) -> dict[int, list[TimedSyllable]]:
    """Map cumulative syllable weight onto cumulative voiced time. Returns the
    syllables per line index; lines without syllables are absent."""
    flat = [(li, s) for li, words in enumerate(split) for w in words for s in w]
    if not flat or not len(voiced):
        return {}
    if not voiced.any():
        # No pitched frames at all (rap, or a poor vocal stem): spread the
        # lyrics over the whole song; the notes become unscored freestyle.
        log.warning("no voiced frames found; spreading lyrics evenly over the song")
        voiced = np.ones_like(voiced, dtype=bool)
    weights = np.array([count_vowel_weight(s) for _, s in flat])
    cum_w = np.concatenate([[0], np.cumsum(weights)]) / weights.sum()
    voiced_idx = np.where(voiced)[0]
    pos = np.clip((cum_w * len(voiced_idx)).round().astype(int), 0, len(voiced_idx))
    frames = voiced_idx[np.minimum(pos, len(voiced_idx) - 1)]
    by_line: dict[int, list[TimedSyllable]] = {}
    for k, (li, s) in enumerate(flat):
        t0 = int(frames[k] * hop)
        t1 = _voiced_end(voiced_idx, pos, k, 0, hop)
        by_line.setdefault(li, []).append(TimedSyllable(s, t0, max(t1, t0 + int(hop))))
    return by_line


def _voiced_end(idx: np.ndarray, pos: np.ndarray, i: int, offset: int, hop: float) -> int:
    """End (ms) of syllable i, whose voiced frames are idx[pos[i]:pos[i + 1]]:
    one frame past its last voiced frame. Pauses between syllables stay empty."""
    last = min(len(idx) - 1, max(int(pos[i]), int(pos[i + 1]) - 1))
    return int((offset + idx[last] + 1) * hop)


def _guess_windows(
    lines: Sequence[LyricLine], curve: PitchCurve | None, lang: str, dur_s: float,
    pad_s: float = 1.5,
) -> list[tuple[float, float]]:
    """Search windows (seconds) for lines without LRC times.

    With a pitch curve, the lyrics are first spread over the voiced frames, so
    an instrumental intro or a long break does not shift every line; each window
    is that guess padded on both sides. Without a curve, the song is split
    evenly.
    """
    n = len(lines)
    even = [(dur_s * i / n, dur_s * (i + 1) / n) for i in range(n)]
    if curve is None:
        return even
    split = [split_line(line.text, lang) for line in lines]
    voiced = _voiced_mask(curve)
    hop = curve.hop_ms
    by_line = _spread_untimed(split, voiced, hop)
    if not by_line:
        return even
    out = []
    for i in range(n):
        sylls = by_line.get(i)
        if sylls:
            # A line's last syllable ends where the next one starts, which can be
            # after a long break; end it with its own voiced run instead.
            f = int(sylls[-1].start_ms // hop)
            while f < len(voiced) and voiced[f]:
                f += 1
            a, b = sylls[0].start_ms / 1000, max(f * hop, sylls[-1].start_ms + hop) / 1000
            out.append((max(0.0, a - pad_s), min(dur_s, b + pad_s)))
        else:
            out.append(even[i])
    return out


def _spread(words, voiced, hop, start_ms, end_ms) -> TimedLine:
    sylls = [s for w in words for s in w]
    if not sylls:
        return TimedLine([])
    a, b = int(start_ms // hop), int(end_ms // hop)
    window = voiced[a:b]
    idx = np.where(window)[0]
    if len(idx) >= len(sylls):
        lo, hi = int((a + idx[0]) * hop), int((a + idx[-1] + 1) * hop)
        # Map syllable weights onto voiced frames only, so pauses stay empty.
        weights = np.array([count_vowel_weight(s) for s in sylls])
        cum = np.concatenate([[0], np.cumsum(weights)]) / weights.sum()
        pos = np.clip((cum * len(idx)).round().astype(int), 0, len(idx))
        edges = [(a + idx[min(p, len(idx) - 1)]) * hop for p in pos]
        edges[0], edges[-1] = lo, hi
        out = []
        for i, s in enumerate(sylls):
            t0 = int(edges[i])
            # End on the syllable's own last voiced frame, so a pause before the
            # next syllable stays a rest instead of stretching this note.
            t1 = int(edges[-1]) if i == len(sylls) - 1 else _voiced_end(idx, pos, i, a, hop)
            out.append(TimedSyllable(s, t0, max(t1, t0 + int(hop))))
        return TimedLine(out)
    return TimedLine(_split_span(sylls, int(start_ms), int(end_ms * 0.95 + start_ms * 0.05)))


def align_whisperx(
    vocals_wav: str,
    lines: Sequence[LyricLine],
    lang: str,
    device: str = "cuda",
    duration_ms: int | None = None,
    curve: PitchCurve | None = None,
    windows: Sequence[tuple[int, int] | None] | None = None,
) -> list[TimedLine]:
    """Forced alignment of known lyrics with WhisperX's wav2vec2 models.

    Each lyric line becomes one segment. `windows` (ms, from anchor.py) say
    where each line is sung; a None window drops the line (not in this
    recording). Without them, LRC times give the window, which keeps errors
    from spreading; without those each line is searched in a padded window
    around where the voicing-based spread puts it (or an even split).
    """
    import whisperx  # heavy import, ml extra

    audio = whisperx.load_audio(vocals_wav)
    dur = min(duration_ms / 1000, len(audio) / 16000) if duration_ms else len(audio) / 16000
    if windows is not None and len(windows) != len(lines):
        raise ValueError("alignment windows must have one entry per lyric line")
    guesses = None
    segments = []
    kept = []
    for i, line in enumerate(lines):
        if windows is not None:
            if windows[i] is None:
                continue
            start, end = windows[i][0] / 1000, min(dur, windows[i][1] / 1000)
        elif line.start_ms is not None:
            start = line.start_ms / 1000
            # Bound by the line's own end and the next line; fall back to 8 s
            # only when neither is known.
            bounds = []
            if line.end_ms is not None:
                bounds.append(line.end_ms / 1000)
            if i + 1 < len(lines) and lines[i + 1].start_ms is not None:
                bounds.append(lines[i + 1].start_ms / 1000)  # type: ignore[operator]
            end = min(dur, min(bounds) if bounds else start + 8)
        else:
            if guesses is None:
                guesses = _guess_windows(lines, curve, lang, dur)
            start, end = guesses[i]
        start, end = max(0.0, start), min(dur, end)
        if end <= start or not split_line(line.text, lang):
            continue
        segments.append({"start": start, "end": end, "text": line.text})
        kept.append(line)

    if not segments:
        return []
    model, metadata = whisperx.load_align_model(language_code=lang, device=device)
    out_words: list[list[TimedWord]] = []
    for seg_in, line in zip(segments, kept, strict=True):
        # One call per lyric line: WhisperX splits a segment into sentences, so
        # aligning lines together would lose which words belong to which line.
        aligned = whisperx.align([seg_in], model, metadata, audio, device,
                                 return_char_alignments=False)
        out_segs = aligned.get("segments") or []
        wx_words = [w for seg in out_segs for w in seg.get("words", [])]
        words_sylls = split_line(line.text, lang)
        timed = _match_word_times(words_sylls, wx_words)
        seg_start = int(seg_in["start"] * 1000)
        seg_end = int(seg_in["end"] * 1000)
        _fill_missing(timed, seg_start, seg_end)
        out_words.append(timed)
    return words_to_lines(out_words)


def _match_word_times(words_sylls: list[list[str]], aligned: list[dict]) -> list[TimedWord]:
    """Map the aligner's words by text, so a dropped word or punctuation token
    cannot shift the timing of every following word in the lyric line."""
    def key(text: str) -> str:
        return "".join(c for c in unicodedata.normalize("NFKC", text).casefold()
                       if c.isalnum())

    source = [key("".join(sylls)) for sylls in words_sylls]
    candidates = [(key(w.get("word", "")), w) for w in aligned]
    candidates = [(text, w) for text, w in candidates if text]
    result = [TimedWord(sylls, -1, -1) for sylls in words_sylls]
    matcher = SequenceMatcher(None, source, [text for text, _ in candidates], autojunk=False)
    for a, b, size in matcher.get_matching_blocks():
        for offset in range(size):
            w = candidates[b + offset][1]
            start, end = w.get("start"), w.get("end")
            if (isinstance(start, (int, float)) and isinstance(end, (int, float))
                    and np.isfinite(start) and np.isfinite(end) and end > start):
                result[a + offset].start_ms = int(start * 1000)
                result[a + offset].end_ms = int(end * 1000)
    return result


def _fill_missing(words: list[TimedWord], seg_start: int, seg_end: int) -> None:
    """Words WhisperX could not align (numbers, symbols) get the gap between
    their aligned neighbours."""
    i = 0
    n = len(words)
    while i < n:
        if words[i].start_ms >= 0:
            i += 1
            continue
        j = i
        while j < n and words[j].start_ms < 0:
            j += 1
        lo = words[i - 1].end_ms if i > 0 else seg_start
        hi = words[j].start_ms if j < n else seg_end
        needed = sum(len(w.syllables) for w in words[i:j])
        if hi - lo < needed and i > 0:
            # With no gap, share a little of the preceding word rather than
            # creating zero-length syllables that later push the chart late.
            prev = words[i - 1]
            reserve = min(100 * (j - i), max(0, (prev.end_ms - prev.start_ms) // 2))
            lo -= reserve
            prev.end_ms = lo
        if hi - lo < needed and j < n:
            nxt = words[j]
            reserve = min(100 * (j - i), max(0, (nxt.end_ms - nxt.start_ms) // 2))
            hi += reserve
            nxt.start_ms = hi
        # A short gap must stay short: inventing a minimum duration pushes the
        # following correctly aligned word late and can run beyond the audio.
        hi = max(hi, lo)
        step = (hi - lo) / (j - i)
        for k in range(i, j):
            words[k].start_ms = int(lo + step * (k - i))
            words[k].end_ms = int(lo + step * (k - i + 1))
        i = j


def transcribe_words(vocals_wav: str, lang: str | None, device: str = "cuda",
                     model_name: str = "large-v3") -> tuple[list[dict], list[LyricLine], str]:
    """What is sung, with word times: ([{text, start_ms, end_ms}], lines, language).

    Used to find where known lyrics are sung (anchor.py) and as lyrics when
    the known ones turn out not to fit the recording.
    """
    import whisperx

    compute = "float16" if device == "cuda" else "int8"
    model = whisperx.load_model(model_name, device, compute_type=compute, language=lang)
    audio = whisperx.load_audio(vocals_wav)
    result = model.transcribe(audio, batch_size=16, language=lang)
    language = result.get("language", lang or "en")
    del model
    _free_gpu()
    segs = [s for s in result.get("segments", []) if s.get("text", "").strip()]
    lines = [LyricLine(s["text"].strip(), int(s["start"] * 1000), int(s["end"] * 1000))
             for s in segs]
    words: list[dict] = []
    try:
        amodel, meta = whisperx.load_align_model(language_code=language, device=device)
        aligned = whisperx.align(segs, amodel, meta, audio, device, return_char_alignments=False)
        for seg in aligned.get("segments", []):
            for w in seg.get("words", []):
                if "start" in w and "end" in w and w.get("word", "").strip():
                    words.append({"text": w["word"].strip(), "start_ms": int(w["start"] * 1000),
                                  "end_ms": int(w["end"] * 1000)})
        del amodel
    except Exception as e:  # no align model for the language: segment times only
        log.warning("word timing of the transcription failed (%s); using segment times", e)
        for s in segs:
            toks = s["text"].split()
            step = (s["end"] - s["start"]) / max(1, len(toks))
            for k, t in enumerate(toks):
                words.append({"text": t, "start_ms": int((s["start"] + k * step) * 1000),
                              "end_ms": int((s["start"] + (k + 1) * step) * 1000)})
    _free_gpu()
    return words, lines, language


def _free_gpu() -> None:
    try:
        import gc

        import torch
        gc.collect()
        if torch.cuda.is_available():
            torch.cuda.empty_cache()
    except Exception:  # noqa: BLE001 - best effort
        pass


def transcribe_whisperx(vocals_wav: str, lang: str | None, device: str = "cuda",
                        model_name: str = "large-v3") -> tuple[list[LyricLine], str]:
    """Last-resort lyrics: transcribe the vocal stem. Returns (lines, language)."""
    import whisperx

    compute = "float16" if device == "cuda" else "int8"
    model = whisperx.load_model(model_name, device, compute_type=compute, language=lang)
    audio = whisperx.load_audio(vocals_wav)
    result = model.transcribe(audio, batch_size=16, language=lang)
    lines = [
        LyricLine(seg["text"].strip(), int(seg["start"] * 1000), int(seg["end"] * 1000))
        for seg in result["segments"]
        if seg.get("text", "").strip()
    ]
    return lines, result.get("language", lang or "en")
