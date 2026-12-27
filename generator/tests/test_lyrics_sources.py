from karaoke_gen import lrclib, pipeline
from karaoke_gen.progress import Progress


def test_malformed_synced_lyrics_fall_back_to_plain(tmp_path, monkeypatch):
    hit = lrclib.LrclibResult(1, "Title", "Artist", None, 60, "Sing these words",
                              "[ar:Artist]\n[00:01.00]\n", False)
    monkeypatch.setattr(lrclib, "find", lambda *args, **k: hit)
    opt = pipeline.ImportOptions(source="song.wav", out_dir=tmp_path)
    choice = pipeline.find_lyrics(opt, tmp_path / "song.wav",
                                  {"artist": "Artist", "title": "Title"}, None, 60, Progress())
    assert choice.source == "lrclib:1:plain"
    assert [line.text for line in choice.lines] == ["Sing these words"]


def test_empty_lrclib_lyrics_allow_transcription_fallback(tmp_path, monkeypatch):
    hit = lrclib.LrclibResult(1, "Title", "Artist", None, 60, "\n", "[00:01.00]\n", False)
    monkeypatch.setattr(lrclib, "find", lambda *args, **k: hit)
    opt = pipeline.ImportOptions(source="song.wav", out_dir=tmp_path)
    assert pipeline.find_lyrics(opt, tmp_path / "song.wav",
                                 {"artist": "Artist", "title": "Title"}, None, 60,
                                 Progress()) is None
