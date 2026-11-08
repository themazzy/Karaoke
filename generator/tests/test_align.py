from helpers import make_curve

from karaoke_gen.align import TimedWord, _fill_missing, _match_word_times, align_by_voicing
from karaoke_gen.lyrics_text import LyricLine


def test_voicing_alignment_stays_in_lrc_window_and_skips_pauses():
    curve = make_curve([(1000, 2000, 60), (3000, 4000, 62), (6000, 7000, 64)], 9000)
    lines = [LyricLine("po ho da", 900, 5000), LyricLine("ja", 5500, 8000)]
    timed = align_by_voicing(lines, curve, "cs")
    first = timed[0].syllables
    assert [s.text for s in first] == ["po ", "ho ", "da"]
    assert first[0].start_ms == 1000 and first[-1].end_ms == 4000
    # no syllable starts inside the 2000-3000 ms pause
    assert all(not (2000 < s.start_ms < 3000) for s in first)
    assert timed[1].syllables[0].start_ms == 6000


def test_untimed_lyrics_spread_over_voiced_time():
    curve = make_curve([(1000, 3000, 60), (5000, 7000, 62)], 8000)
    timed = align_by_voicing([LyricLine("la la"), LyricLine("da da")], curve, "en")
    assert timed[0].syllables[0].start_ms == 1000
    assert timed[1].syllables[0].start_ms >= 5000


def test_fill_missing_word_times():
    words = [TimedWord(["a"], 0, 100), TimedWord(["1"], -1, -1), TimedWord(["b"], 300, 400)]
    _fill_missing(words, 0, 500)
    assert (words[1].start_ms, words[1].end_ms) == (100, 300)


def test_whisperx_windows_use_known_bounds(monkeypatch):
    import sys
    import types

    import numpy as np

    from karaoke_gen import align

    seen = {}
    fake = types.SimpleNamespace(
        load_audio=lambda path: np.zeros(16000 * 60, dtype=np.float32),
        load_align_model=lambda language_code, device: (None, None),
        align=lambda segs, *a, **k: seen.setdefault("segs", []).extend(segs) or {"segments": [
            {"start": s["start"], "end": s["end"], "words": []} for s in segs]},
    )
    monkeypatch.setitem(sys.modules, "whisperx", fake)
    lines = [LyricLine("long line", 1000, 16000), LyricLine("next", 20000, None),
             LyricLine("last", 40000, None)]
    align.align_whisperx("v.wav", lines, "en", "cpu", 60000)
    ends = [s["end"] for s in seen["segs"]]
    assert ends == [16.0, 40.0, 48.0]


def test_whisperx_sentence_split_keeps_words_on_their_line(monkeypatch):
    import sys
    import types

    import numpy as np

    from karaoke_gen import align

    def fake_align(segs, *a, **k):
        (seg,) = segs  # one line per call
        if seg["text"] == "Hello. Goodbye.":
            return {"segments": [
                {"start": 1.0, "end": 2.0, "words": [{"word": "Hello.", "start": 1.0, "end": 2.0}]},
                {"start": 2.0, "end": 3.0,
                 "words": [{"word": "Goodbye.", "start": 2.0, "end": 3.0}]}]}
        return {"segments": [{"start": 5.0, "end": 6.0,
                              "words": [{"word": "Next", "start": 5.0, "end": 6.0}]}]}

    fake = types.SimpleNamespace(load_audio=lambda p: np.zeros(16000 * 10, dtype=np.float32),
                                 load_align_model=lambda **k: (None, None), align=fake_align)
    monkeypatch.setitem(sys.modules, "whisperx", fake)
    lines = [LyricLine("Hello. Goodbye.", 1000, 4000), LyricLine("Next", 5000, 7000)]
    timed = align.align_whisperx("v.wav", lines, "en", "cpu", 10000)
    assert timed[0].syllables[-1].end_ms == 3000
    assert timed[1].syllables[0].start_ms == 5000


def test_whisperx_untimed_windows_follow_the_vocals(monkeypatch):
    import sys
    import types

    import numpy as np

    from karaoke_gen import align

    seen = []
    fake = types.SimpleNamespace(
        load_audio=lambda path: np.zeros(16000 * 60, dtype=np.float32),
        load_align_model=lambda language_code, device: (None, None),
        align=lambda segs, *a, **k: seen.extend(segs) or {"segments": []},
    )
    monkeypatch.setitem(sys.modules, "whisperx", fake)
    # Two phrases sung at 10-12 s and 20-22 s in a 60 s song.
    curve = make_curve([(10000, 12000, 60), (20000, 22000, 62)], 60000)
    lines = [LyricLine("la la"), LyricLine("da da")]
    align.align_whisperx("v.wav", lines, "en", "cpu", 60000, curve=curve)
    (s0, e0), (s1, e1) = [(s["start"], s["end"]) for s in seen]
    assert s0 <= 10.0 and e0 >= 12.0 and e0 < 20.0
    assert s1 <= 20.0 and e1 >= 22.0 and s1 > 12.0


def test_syllable_before_a_pause_ends_with_its_voiced_run():
    curve = make_curve([(1000, 2000, 60), (10000, 11000, 62)], 12000)
    timed = align_by_voicing([LyricLine("la la", 0, 12000)], curve, "en")
    first, second = timed[0].syllables
    assert first.start_ms == 1000 and first.end_ms <= 2100
    assert second.start_ms == 10000 and second.end_ms == 11000
    untimed = align_by_voicing([LyricLine("la la")], curve, "en")
    assert untimed[0].syllables[0].end_ms <= 2100


def test_untimed_lyrics_survive_a_curve_without_voiced_frames():
    curve = make_curve([], 6000)
    timed = align_by_voicing([LyricLine("la la"), LyricLine("da da")], curve, "en")
    assert len(timed) == 2 and all(t.syllables for t in timed)
    assert timed[1].syllables[0].start_ms > timed[0].syllables[0].start_ms


def test_untimed_last_syllable_includes_the_last_voiced_frame():
    curve = make_curve([(1000, 2000, 60)], 3000)
    timed = align_by_voicing([LyricLine("la la")], curve, "en")
    assert timed[0].syllables[-1].end_ms == 2000


def test_voicing_fallback_does_not_invent_notes_past_the_recording():
    curve = make_curve([(1000, 2000, 60)], 2000)
    timed = align_by_voicing([LyricLine("last", 1900, 3000),
                             LyricLine("outside", 5000, 6000)], curve, "en")
    assert len(timed) == 1
    assert timed[0].syllables[-1].end_ms <= 2000


def test_word_timing_survives_punctuation_and_dropped_words():
    sylls = [["alpha "], ["beta "], ["gamma"]]
    aligned = [{"word": "alpha", "start": 1.0, "end": 1.4},
               {"word": "-", "start": 1.4, "end": 1.5},
               {"word": "gamma", "start": 2.0, "end": 2.5}]
    words = _match_word_times(sylls, aligned)
    _fill_missing(words, 1000, 3000)
    assert [(w.start_ms, w.end_ms) for w in words] == [(1000, 1400), (1400, 2000), (2000, 2500)]


def test_missing_words_do_not_overrun_the_next_aligned_word():
    words = [TimedWord(["a"], 0, 100), TimedWord(["b"], -1, -1),
             TimedWord(["c"], -1, -1), TimedWord(["d"], 120, 200)]
    _fill_missing(words, 0, 200)
    assert words[2].end_ms == words[3].start_ms == 120


def test_missing_word_with_no_gap_shares_a_neighbor_without_delaying_next():
    words = [TimedWord(["a"], 0, 100), TimedWord(["b"], -1, -1),
             TimedWord(["c"], 100, 200)]
    _fill_missing(words, 0, 200)
    assert [(w.start_ms, w.end_ms) for w in words] == [(0, 50), (50, 100), (100, 200)]


def test_missing_initial_word_with_no_intro_shares_the_first_aligned_word():
    words = [TimedWord(["a"], -1, -1), TimedWord(["b"], 0, 200)]
    _fill_missing(words, 0, 200)
    assert [(w.start_ms, w.end_ms) for w in words] == [(0, 100), (100, 200)]


def test_whisperx_ignores_windows_outside_audio(monkeypatch):
    import sys
    import types

    import numpy as np

    from karaoke_gen import align

    seen = []
    fake = types.SimpleNamespace(
        load_audio=lambda path: np.zeros(16000 * 2, dtype=np.float32),
        load_align_model=lambda **k: (None, None),
        align=lambda segs, *a, **k: seen.extend(segs) or {"segments": []},
    )
    monkeypatch.setitem(sys.modules, "whisperx", fake)
    result = align.align_whisperx("v.wav", [LyricLine("last", 1900, 3000),
                                          LyricLine("outside", 5000, 6000)],
                                 "en", "cpu", 6000)
    assert len(result) == 1
    assert seen[0]["end"] == 2.0
