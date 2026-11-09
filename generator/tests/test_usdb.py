from pathlib import Path

import numpy as np

from karaoke_gen import pipeline, ultrastar, usdb
from karaoke_gen.progress import Progress

ROW = """<tr class="list_tr1" data-songid="{id}" data-lastchange="1700000000">
<td></td><td><img src="covers/{id}.jpg"></td><td>{artist}</td>
<td><a href="?link=detail&id={id}">{title}</a></td>
<td>Pop</td>
<td>1975</td>
<td></td>
<td>{golden}</td>
<td>{lang}</td>
<td>someone</td>
<td>{stars}</td>
<td>{views}</td>
</tr>"""


def _row(id, artist, title, golden="Yes", lang="English", stars=4, views=100):
    star_html = '<img src="images/star.png">' * stars
    return ROW.format(id=id, artist=artist, title=title, golden=golden, lang=lang,
                      stars=star_html, views=views)


def test_parse_list():
    page = "<table>" + _row(17, "Queen", "Bohemian Rhapsody") + \
        _row(18, "Queen &amp; David Bowie", "Under Pressure", golden="No", stars=3, views=7) + \
        "</table>"
    hits = usdb.parse_list(page)
    assert [h.song_id for h in hits] == [17, 18]
    assert hits[0].artist == "Queen" and hits[0].title == "Bohemian Rhapsody"
    assert hits[0].golden and hits[0].rating == 4 and hits[0].language == "English"
    assert hits[1].artist == "Queen & David Bowie" and not hits[1].golden
    assert hits[1].views == 7


def test_parse_txt_page_and_youtube_ids():
    page = ("<form><textarea name='txt'>#TITLE:Rock &amp; Roll\r\n"
            "#VIDEO:v=dQw4w9WgXcQ,co=x.jpg\r\n: 0 4 5 La\r\nE</textarea></form>")
    txt = usdb.parse_txt_page(page)
    assert txt.startswith("#TITLE:Rock & Roll\n")
    assert usdb.youtube_ids(txt) == ["dQw4w9WgXcQ"]
    assert usdb.youtube_ids("#VIDEO:a=https://youtu.be/abcdefghijk") == ["abcdefghijk"]
    assert usdb.youtube_ids("#VIDEO:clip.mp4") == []


def test_best_match():
    hits = [
        usdb.UsdbHit(1, "Queen", "Bohemian Rhapsody (Live Aid)", rating=5),
        usdb.UsdbHit(2, "Queen", "Bohemian Rhapsody", rating=3),
        usdb.UsdbHit(3, "Panic! at the Disco", "Bohemian Rhapsody", rating=5),
    ]
    assert usdb.best_match(hits, "Queen", "Bohemian Rhapsody (Official Video)").song_id == 2
    assert usdb.best_match(hits, "ABBA", "Bohemian Rhapsody") is None
    cz = [usdb.UsdbHit(9, "Lucie Bílá", "Láska je láska")]
    assert usdb.best_match(cz, "Lucie Bila", "Laska je laska").song_id == 9
    feat = [usdb.UsdbHit(5, "K/DA", "POP/STARS")]
    assert usdb.best_match(feat, "K/DA feat. Madison Beer", "POP/STARS").song_id == 5


def _curve_from_notes(notes, shift_ms, hop_ms=10.0, length_ms=40000):
    n = int(length_ms / hop_ms)
    hz = np.zeros(n, dtype=np.float32)
    conf = np.zeros(n, dtype=np.float32)
    for t, d, midi, _ in notes:
        a, b = int((t + shift_ms) / hop_ms), int((t + d + shift_ms) / hop_ms)
        # Sung an octave lower, as men often do: still a match.
        hz[a:b] = 440.0 * 2 ** ((midi - 12 - 69) / 12)
        conf[a:b] = 0.9
    return hz, conf


def test_align_offset_finds_the_shift():
    rng = np.random.default_rng(4)
    notes, t = [], 3000
    for _ in range(80):
        d = int(rng.integers(150, 600))
        notes.append((t, d, int(rng.integers(55, 75)), "normal"))
        t += d + int(rng.integers(0, 400))
    hz, conf = _curve_from_notes(notes, 1240, length_ms=t + 5000)
    shift, best, unshifted = usdb.align_offset(notes, hz, conf, 10.0)
    assert abs(shift - 1240) <= 20
    assert best > 0.9 and unshifted < 0.3


def test_align_offset_accepts_either_simultaneous_duet_part():
    first = [(1000 + i * 700, 500, 60 + i % 5, "normal") for i in range(20)]
    second = [(t, d, midi + 5, typ) for t, d, midi, typ in first]
    hz, conf = _curve_from_notes(first, 840, length_ms=18000)
    shift, best, _ = usdb.align_offset(first + second, hz, conf, 10.0)
    assert shift == 840
    assert best > 0.98


def test_align_offset_ignores_rap_and_handles_empty_pitch():
    empty = np.array([], dtype=np.float32)
    assert usdb.align_offset([(0, 1000, 60, "normal")], empty, empty, 10) == (0, 0, 0)
    notes = [(1000, 1000, 60, "rap")]
    hz, conf = _curve_from_notes(notes, 0)
    assert usdb.align_offset(notes, hz, conf, 10) == (0, 0, 0)


def test_align_offset_prefers_no_shift_when_no_match():
    hz = np.zeros(1000, dtype=np.float32)
    assert usdb.align_offset([(1000, 1000, 60, "normal")], hz, hz, 10) == (0, 0, 0)


def test_best_match_preserves_non_latin_titles():
    hits = [usdb.UsdbHit(1, "BTS", "봄날"), usdb.UsdbHit(2, "BTS", "불타오르네")]
    assert usdb.best_match(hits, "BTS", "봄날").song_id == 1
    assert usdb.best_match(hits, "BTS", "日本語") is None


def test_ultrastar_duet_parts():
    txt = "\n".join([
        "#TITLE:Duet", "#ARTIST:Two", "#BPM:300", "#GAP:1000", "#P1:Anna", "#P2:Ben",
        "P1", ": 0 4 0 Hel", ": 4 4 2 lo ", "- 10",
        "P2", ": 12 4 4 Hi ", "- 18",
        "P3", ": 20 4 5 Both ", "E",
    ])
    song = ultrastar.parse(txt, "Duet")
    assert [t.singer for t in song.tracks] == ["Anna", "Ben"]
    p1 = [n.text for n in song.tracks[0].notes()]
    p2 = [n.text for n in song.tracks[1].notes()]
    assert p1 == ["Hel", "lo ", "Both "]
    assert p2 == ["Hi ", "Both "]
    assert song.tracks[0].notes()[0].t == 1000 and song.tracks[0].notes()[0].pitch == 60


def test_lang_code():
    assert pipeline._lang_code("English") == "en"
    assert pipeline._lang_code("Czech, English") == "cs"
    assert pipeline._lang_code("cs") == "cs"
    assert pipeline._lang_code("") == ""


class _FakeClient:
    searches: list = []

    def __init__(self, user, password):
        assert (user, password) == ("jan", "secret")

    def search(self, artist="", title="", limit=50):
        _FakeClient.searches.append((artist, title))
        return [usdb.UsdbHit(42, "Queen", "Bohemian Rhapsody", rating=5)]

    def get_txt(self, song_id):
        assert song_id == 42
        return "#TITLE:Bohemian Rhapsody\n#ARTIST:Queen\n#BPM:300\n#GAP:0\n: 0 4 0 Is \nE\n"


def test_usdb_chart_lookup(tmp_path: Path, monkeypatch):
    monkeypatch.setenv("USDB_USER", "jan")
    monkeypatch.setenv("USDB_PASSWORD", "secret")
    monkeypatch.setattr(usdb, "Client", _FakeClient)
    opt = pipeline.ImportOptions(source="x", out_dir=tmp_path)
    chart, song_id = pipeline._usdb_chart(opt, "Queen", "Bohemian Rhapsody (Official Video)",
                                          tmp_path, Progress(json_mode=False,
                                                             stream=open(tmp_path / "log", "w")))
    assert song_id == 42 and chart.tracks[0].notes()[0].text == "Is "
    assert (tmp_path / "usdb_42.txt").exists()  # cached for the next run
    assert _FakeClient.searches[0] == ("Queen", "Bohemian Rhapsody")


def test_usdb_skipped_without_login(tmp_path: Path, monkeypatch):
    monkeypatch.delenv("USDB_USER", raising=False)
    monkeypatch.delenv("USDB_PASSWORD", raising=False)
    opt = pipeline.ImportOptions(source="x", out_dir=tmp_path)
    log = open(tmp_path / "log", "w")
    assert pipeline._usdb_chart(opt, "A", "B", tmp_path, Progress(False, log)) == (None, None)


def test_chart_recording_mismatch_rejects_lyrics_beyond_audio():
    chart = ultrastar.parse("#BPM:300\n#GAP:1000\n: 0 20 0 A\n: 300 80 0 B\nE\n")
    reason = pipeline._usdb_recording_mismatch(chart, 8.0, (0, 0.9, 0.9), "song.wav")
    assert "outside the audio" in reason


def test_chart_recording_mismatch_rejects_near_chance_pitch_agreement():
    chart = ultrastar.parse("#BPM:300\n#GAP:1000\n: 0 100 0 Sing\nE\n")
    reason = pipeline._usdb_recording_mismatch(chart, 8.0, (-500, 0.27, 0.2), "song.wav")
    assert "27%" in reason
    assert pipeline._usdb_recording_mismatch(chart, 8.0, (500, 0.9, 0.1), "song.wav") is None


def test_chart_recording_mismatch_trusts_its_exact_video_and_rap():
    chart = ultrastar.parse(
        "#VIDEO:v=abcdefghijk\n#BPM:300\n#GAP:1000\n: 0 100 0 Sing\nE\n")
    assert pipeline._usdb_recording_mismatch(
        chart, 8.0, (0, 0.1, 0.1), "https://youtu.be/abcdefghijk") is None
    chart.tracks[0].notes()[0].type = "rap"
    assert pipeline._usdb_recording_mismatch(chart, 8.0, (0, 0.0, 0.0), "song.wav") is None


def test_fix_mojibake_repairs_windows_1252_garbled_titles():
    garbled = "Don’t You Want Me".encode("utf-8").decode("cp1252")
    assert usdb.fix_mojibake(garbled) == "Don’t You Want Me"
    assert usdb.fix_mojibake("Der KÃ¶nig der LÃ¶wen") == "Der König der Löwen"
    twice = "Disney’s".encode("utf-8").decode("cp1252").encode("utf-8").decode("cp1252")
    assert usdb.fix_mojibake(twice) == "Disney’s"
    for clean in ["Don't Stop Me Now", "Der König der Löwen", "São Paulo", "Ãgua", "Beyoncé"]:
        assert usdb.fix_mojibake(clean) == clean


def test_decode_page_handles_windows_1252_and_utf8():
    assert usdb.decode_page("Don’t".encode("cp1252"), "utf-8") == "Don’t"
    assert usdb.decode_page("König".encode("utf-8"), "iso-8859-1") == "König"
    assert usdb.decode_page(b"\x81\x8d", None)  # undefined cp1252 bytes still decode


def test_search_text_also_tries_the_typographic_apostrophe():
    asked = []

    class FakeClient:
        def search(self, artist, title, limit):
            asked.append((artist, title))
            return []

    usdb.search_text(FakeClient(), "Human League - Don't You Want Me")
    assert ("Human League", "Don\u2019t You Want Me") in asked
