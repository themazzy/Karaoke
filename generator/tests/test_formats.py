import pytest

from karaoke_gen import lrclib, ultrastar
from karaoke_gen.chart import Line, Note, SongMap, Track
from karaoke_gen.youtube import guess_artist_title


def sample_song():
    lines = [
        Line(1000, 2000, [Note(1000, 400, 62, "Hvě", "normal"),
                          Note(1400, 600, 64, "zdo", "golden")]),
        Line(3000, 4100, [Note(3000, 500, 60, "má ", "normal"),
                          Note(3500, 600, 59, "lá", "freestyle")]),
    ]
    return SongMap(meta={"title": "Test", "artist": "Někdo", "language": "cs"},
                   audio={"original": "original.ogg", "instrumental": "instrumental.ogg",
                          "vocals": "vocals.ogg", "offset_ms": 0},
                   tracks=[Track("P1", lines)])


def test_json_roundtrip(tmp_path):
    song = sample_song()
    song.save(tmp_path / "song.json")
    loaded = SongMap.load(tmp_path / "song.json")
    assert loaded.to_dict() == song.to_dict()
    assert loaded.validate() == []
    assert loaded.tracks[0].lines[0].text == "Hvězdo"


def test_validate_finds_overlap():
    song = sample_song()
    song.tracks[0].lines[0].notes[1].t = 1200
    assert any("overlaps" in p for p in song.validate())


def test_ultrastar_roundtrip(tmp_path):
    song = sample_song()
    ultrastar.export(song, tmp_path / "song.txt")
    text = (tmp_path / "song.txt").read_text(encoding="utf-8")
    assert "#GAP:1000" in text and "* " in text and "F " in text
    back = ultrastar.load(tmp_path / "song.txt")
    a, b = song.tracks[0].notes(), back.tracks[0].notes()
    assert [(n.text, n.pitch, n.type) for n in a] == [(n.text, n.pitch, n.type) for n in b]
    assert all(abs(x.t - y.t) <= 13 and abs(x.d - y.d) <= 26 for x, y in zip(a, b, strict=True))
    assert len(back.tracks[0].lines) == 2


def test_ultrastar_cp1250_and_duet(tmp_path):
    txt = ("#TITLE:Píseň\n#ARTIST:X\n#BPM:300\n#GAP:500\nP1\n: 0 4 0 Ahoj\n- 6\n: 8 4 2 světe\n"
           "P2\n: 0 4 5 jiný\nE\n")
    (tmp_path / "s.txt").write_bytes(txt.encode("cp1250"))
    song = ultrastar.load(tmp_path / "s.txt")
    assert song.meta["title"] == "Píseň"
    notes = song.tracks[0].notes()
    assert [(n.t, n.pitch, n.text) for n in notes] == [(500, 60, "Ahoj"), (900, 62, "světe")]


def r(id, dur, synced=True):
    return lrclib.LrclibResult(id, "t", "a", None, dur, "x", "[00:01.00]x" if synced else None,
                               False)


def test_lrclib_best_match_prefers_close_synced():
    best = lrclib.best_match([r(1, 200, False), r(2, 230), r(3, 201)], 200)
    assert best.id == 3


def test_lrclib_find_falls_back_to_search(monkeypatch):
    calls = []

    def fake(path, params, **kw):
        calls.append(path)
        if path == "/api/get":
            return None
        return [{"id": 9, "trackName": "t", "artistName": "a", "duration": 199.5,
                 "syncedLyrics": "[00:01.00]x", "plainLyrics": "x", "instrumental": False}]

    monkeypatch.setattr(lrclib, "_request", fake)
    assert lrclib.find("t", "a", duration_s=200).id == 9
    assert calls == ["/api/get", "/api/search"]


def test_youtube_title_parsing():
    assert guess_artist_title({"title": "Kabát - Pohoda (Official Video)"}) == ("Kabát", "Pohoda")
    assert guess_artist_title({"artist": "A, B", "track": "Song"}) == ("A", "Song")
    assert guess_artist_title({"title": "Song [HD]", "channel": "Band VEVO"}) == ("Band", "Song")


def test_ultrastar_export_applies_offset(tmp_path):
    song = sample_song()
    song.audio["offset_ms"] = 500
    ultrastar.export(song, tmp_path / "song.txt")
    back = ultrastar.load(tmp_path / "song.txt")
    a, b = song.tracks[0].notes(), back.tracks[0].notes()
    assert all(abs((x.t + 500) - y.t) <= 13 and abs(x.d - y.d) <= 26
               for x, y in zip(a, b, strict=True))


def test_ultrastar_export_preserves_duet_parts(tmp_path):
    song = sample_song()
    song.tracks[0].singer = "Anna"
    song.tracks.append(Track("Ben", [Line(500, 1200, [Note(500, 700, 65, "Hello")])]))
    song.audio["offset_ms"] = 200
    path = tmp_path / "duet.txt"
    ultrastar.export(song, path)
    back = ultrastar.load(path)
    assert [t.singer for t in back.tracks] == ["Anna", "Ben"]
    for original, exported in zip(song.tracks, back.tracks, strict=True):
        assert [(n.text, n.pitch, n.type) for n in exported.notes()] == [
            (n.text, n.pitch, n.type) for n in original.notes()]
        assert all(abs(a.t + 200 - b.t) <= 13
                   for a, b in zip(original.notes(), exported.notes(), strict=True))
    ultrastar.export(song, path, track=1)
    assert len(ultrastar.load(path).tracks) == 1
    assert ultrastar.load(path).tracks[0].notes()[0].text == "Hello"


@pytest.mark.parametrize("bpm,gap", [("0", "0"), ("-1", "0"), ("nan", "0"),
                                     ("300", "inf")])
def test_ultrastar_rejects_invalid_timing(bpm, gap):
    with pytest.raises(ValueError, match="BPM"):
        ultrastar.parse(f"#BPM:{bpm}\n#GAP:{gap}\n: 0 4 0 hello\nE\n")


def test_lrclib_low_spec_keeps_looking_for_synced_lyrics(monkeypatch):
    plain = {"id": 1, "trackName": "Pohoda", "artistName": "Kabát", "duration": 200,
             "plainLyrics": "x", "syncedLyrics": None}
    synced = {"id": 2, "trackName": "Pohoda", "artistName": "Kabat", "duration": 214,
              "plainLyrics": "x", "syncedLyrics": "[00:01.00]x"}
    other = {"id": 3, "trackName": "Pohoda", "artistName": "Někdo jiný", "duration": 214,
             "plainLyrics": "x", "syncedLyrics": "[00:01.00]x"}
    queries = []

    def fake(path, params, **k):
        if path == "/api/get":
            return plain
        queries.append(params.get("q") or params.get("track_name"))
        if params.get("q") == "pohoda":
            return [other, synced]
        return [plain]

    monkeypatch.setattr(lrclib, "_request", fake)
    assert lrclib.find("Pohoda", "Kabát", duration_s=200).id == 1  # plain is fine normally
    hit = lrclib.find("Pohoda", "Kabát", duration_s=200, want_synced=True)
    assert hit.id == 2  # synced, 14 s longer, artist without diacritics
    assert "kabat pohoda" in queries
