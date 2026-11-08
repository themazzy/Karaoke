from karaoke_gen.anchor import AsrWord, line_windows, match_words
from karaoke_gen.lyrics_text import LyricLine

# Made-up words, so the tests carry no real lyrics.
LINES = [
    "alpha bravo charlie delta",
    "echo foxtrot golf hotel",
    "india juliet kilo lima",
    "mike november oscar papa",
]


def _asr(texts, start_ms, per_word=400, gap_ms=1500):
    out, t = [], start_ms
    for line in texts:
        for w in line.split():
            out.append(AsrWord(w, t, t + per_word - 50))
            t += per_word
        t += gap_ms
    return out


def test_match_words_keeps_order_and_is_fuzzy():
    lyric = ["alpha", "bravo", "charlie", "delta"]
    asr = ["um", "alpah", "bravo", "x", "delta", "charlie"]
    m = match_words(lyric, asr)
    assert m[0] == 1 and m[1] == 2
    # charlie and delta are swapped in the transcription: only one can match.
    assert sum(x is not None for x in m[2:]) == 1


def test_constant_offset_is_found():
    # LRC says the song starts at 20 s, the recording sings it 6 s earlier.
    lines = [LyricLine(t, 20000 + i * 3100, 20000 + i * 3100 + 3000) for i, t in enumerate(LINES)]
    asr = _asr(LINES, 14000)
    w = line_windows(lines, asr, 60000)
    assert w.confidence == 1.0
    for i, win in enumerate(w.windows):
        assert win is not None
        sung = 14000 + i * (4 * 400 + 1500)
        assert win[0] <= sung <= win[0] + 1000, (i, win, sung)


def test_unmatched_line_placed_by_shifted_lrc():
    lines = [LyricLine(t, 20000 + i * 3100, 20000 + i * 3100 + 3000) for i, t in enumerate(LINES)]
    heard = [LINES[0], "zzz qqq www vvv", LINES[2], LINES[3]]
    w = line_windows(lines, _asr(heard, 14000), 60000)
    assert w.matched_lines == 3
    win = w.windows[1]
    assert win is not None
    # Shifted by about -6 s like its neighbours.
    assert abs(win[0] - (23100 - 6000)) < 1500, win


def test_line_not_sung_is_dropped():
    lines = [LyricLine(t) for t in LINES]
    heard = [LINES[0], LINES[2], LINES[3]]
    asr = _asr(heard, 5000, gap_ms=200)
    w = line_windows(lines, asr, 60000)
    assert w.windows[1] is None
    assert all(w.windows[i] is not None for i in (0, 2, 3))
    assert w.confidence == 0.75


def test_untimed_lyrics_get_windows():
    lines = [LyricLine(t) for t in LINES]
    w = line_windows(lines, _asr(LINES, 30000), 120000)
    starts = [x[0] for x in w.windows]
    assert starts == sorted(starts)
    assert starts[0] >= 28000


def test_wrong_lyrics_have_low_confidence():
    lines = [LyricLine(t) for t in LINES]
    asr = _asr(["one two three four", "five six seven eight"], 1000)
    w = line_windows(lines, asr, 60000)
    assert w.confidence < 0.25
