from helpers import make_curve

from karaoke_gen.align import TimedWord, _fill_missing, align_by_voicing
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
