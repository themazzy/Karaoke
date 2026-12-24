from karaoke_gen.lyrics_only import build_track, is_timed
from karaoke_gen.lyrics_text import LyricLine


def test_syllables_share_the_line_and_never_overlap():
    lines = [LyricLine("Raz dva tři", 1000, 3000), LyricLine("čtyři pět", 3000, None)]
    track = build_track(lines, "cs", duration_ms=10_000)
    assert [len(x.notes) for x in track.lines] == [3, 3]
    notes = track.notes()
    assert notes[0].t == 1000
    assert all(a.end <= b.t for a, b in zip(notes, notes[1:], strict=False))
    assert track.lines[0].end_ms <= 3000 - 50
    assert {n.type for n in notes} == {"freestyle"}
    assert "".join(n.text for n in track.lines[0].notes) == "Raz dva tři"


def test_a_line_before_a_long_break_is_not_stretched():
    track = build_track([LyricLine("la", 0, None), LyricLine("la", 30_000, None)], "en")
    assert track.lines[0].end_ms < 2000


def test_untimed_lyrics_are_not_timed():
    assert not is_timed([LyricLine("text")])
    assert is_timed([LyricLine("text", 0)])
