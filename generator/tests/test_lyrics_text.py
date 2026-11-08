from karaoke_gen.lyrics_text import looks_czech, parse_lrc, parse_plain, parse_subtitles


def test_lrc_basic_and_end_times():
    text = "[ar:Kabát]\n[ti:Pohoda]\n[00:12.04]První řádek\n[00:15.5]Druhý řádek\n[00:20.00]\n"
    lines = parse_lrc(text)
    assert [x.text for x in lines] == ["První řádek", "Druhý řádek"]
    assert lines[0].start_ms == 12040 and lines[0].end_ms == 15500
    assert lines[1].start_ms == 15500 and lines[1].end_ms == 20000


def test_lrc_repeated_stamps_offset_and_word_times():
    text = "[offset:+500]\n[00:10.00][00:30.00]Refrén <00:10.50>slovo\n[00:20.00]Sloka\n"
    lines = parse_lrc(text)
    assert [(x.start_ms, x.text) for x in lines] == [
        (9500, "Refrén slovo"), (19500, "Sloka"), (29500, "Refrén slovo")]


def test_plain_drops_section_labels():
    assert [x.text for x in parse_plain("[Chorus]\nLa la\n\n(Verse 2)\nDa da\n")] == [
        "La la", "Da da"]


def test_vtt_rolling_auto_captions_are_merged():
    vtt = """WEBVTT

00:00:01.000 --> 00:00:02.000
hello world

00:00:02.000 --> 00:00:03.000
hello world
<00:00:02.500><c>again</c>

00:00:03.000 --> 00:00:04.000
again
"""
    lines = parse_subtitles(vtt)
    assert [x.text for x in lines] == ["hello world", "again"]
    assert lines[1].end_ms == 4000


def test_srt():
    srt = "1\n00:00:01,500 --> 00:00:03,000\n[Music]\n\n2\n00:00:03,000 --> 00:00:05,250\nZpívej\n"
    lines = parse_subtitles(srt)
    assert [(x.start_ms, x.end_ms, x.text) for x in lines] == [(3000, 5250, "Zpívej")]


def test_looks_czech():
    assert looks_czech("Hvězdo moje")
    assert not looks_czech("Hello darkness")


def test_multiline_cue_keeps_every_row():
    srt = "1\n00:00:01,000 --> 00:00:03,000\nFirst sung row\nSecond sung row\n"
    lines = parse_subtitles(srt)
    assert [x.text for x in lines] == ["First sung row", "Second sung row"]
    assert (lines[0].start_ms, lines[1].end_ms) == (1000, 3000)


def test_chorus_repeated_later_is_kept():
    srt = ("1\n00:00:01,000 --> 00:00:02,000\nSing again\n\n"
           "2\n00:00:10,000 --> 00:00:11,000\nSing again\n")
    lines = parse_subtitles(srt)
    assert [(x.start_ms, x.end_ms) for x in lines] == [(1000, 2000), (10000, 11000)]


def test_musical_note_markers_preserve_sung_subtitles():
    srt = "1\n00:00:01,000 --> 00:00:03,000\n♪ Sing this line ♪\n(oh oh)\n"
    assert [x.text for x in parse_subtitles(srt)] == ["Sing this line", "(oh oh)"]


def test_plain_preserves_parenthesized_backing_vocals():
    assert [x.text for x in parse_plain("(Chorus)\n(oh oh)\n[Verse 2]\nSing this\n")] == [
        "(oh oh)", "Sing this"]
