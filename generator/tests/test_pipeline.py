"""End-to-end import with FFmpeg but stubbed ML steps (no GPU, no network)."""

import json
import shutil
import subprocess
from pathlib import Path

import pytest
from helpers import make_curve

from karaoke_gen import cli, pipeline, pitch, separate
from karaoke_gen.chart import SongMap

pytestmark = pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="needs FFmpeg")


def _tone(path, video=False):
    args = ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=262:duration=8"]
    if video:
        args += ["-f", "lavfi", "-i", "testsrc=size=320x240:rate=30:duration=8", "-shortest"]
    args += ["-metadata", "artist=Testovací kapela", "-metadata", "title=Píseň", str(path)]
    subprocess.run(args, check=True)


@pytest.fixture
def stub_ml(monkeypatch):
    def fake_separate(wav, outdir, model=None, model_dir=None, device=None):
        shutil.copy(wav, outdir / "vocals.wav")
        shutil.copy(wav, outdir / "instrumental.wav")
        return outdir / "vocals.wav", outdir / "instrumental.wav"

    curve = make_curve([(1000, 2000, 60), (2000, 3000, 62), (4000, 5000, 64), (5000, 6500, 65)],
                       8000)
    monkeypatch.setattr(separate, "separate", fake_separate)
    monkeypatch.setattr(pitch, "extract", lambda *a, **k: curve)


def test_import_local_file_with_sidecar_lrc(tmp_path, stub_ml, capsys):
    src = tmp_path / "in" / "song.flac"
    src.parent.mkdir()
    _tone(src)
    src.with_suffix(".lrc").write_text("[00:01.00]Hvězdo má\n[00:04.00]Zpívej dál\n[00:07.00]\n",
                                       encoding="utf-8")
    out = tmp_path / "Songs"
    code = cli.main(["import", str(src), "--out", str(out), "--aligner", "voicing",
                     "--offline", "--json"])
    events = [json.loads(x) for x in capsys.readouterr().out.splitlines()]
    assert code == 0, events
    assert events[-1]["event"] == "done"
    song_dir = out / "Testovací kapela - Píseň"
    assert song_dir.is_dir()
    song = SongMap.load(song_dir / "song.json")
    assert song.validate() == []
    assert song.meta["language"] == "cs"
    assert song.meta["lyrics_source"] == "file:song.lrc"
    texts = [line.text for line in song.tracks[0].lines]
    assert texts == ["Hvězdo má", "Zpívej dál"]
    pitches = {n.pitch for n in song.tracks[0].notes()}
    assert pitches <= {60, 62, 64, 65}
    for f in ("original.ogg", "instrumental.ogg", "vocals.ogg", "song.txt"):
        assert (song_dir / f).exists(), f
    assert not (out / ".incoming").exists()

    # Second run reuses every cached step.
    capsys.readouterr()
    cli.main(["import", str(src), "--out", str(out), "--aligner", "voicing", "--offline",
              "--json"])
    steps = [json.loads(x) for x in capsys.readouterr().out.splitlines()]
    cached = {e["step"] for e in steps if e["event"] == "step" and e["cached"]}
    assert {"decode", "separate", "pitch", "align"} <= cached

    # Redoing separation must redo everything that depends on the stems.
    capsys.readouterr()
    cli.main(["import", str(src), "--out", str(out), "--aligner", "voicing", "--offline",
              "--json", "--force", "separate"])
    steps = [json.loads(x) for x in capsys.readouterr().out.splitlines()]
    cached = {e["step"] for e in steps if e["event"] == "step" and e["cached"]}
    assert "decode" in cached
    assert not {"separate", "pitch", "align"} & cached


def test_import_video_makes_theora_background(tmp_path, stub_ml, capsys):
    src = tmp_path / "clip.mkv"
    _tone(src, video=True)
    lrc = tmp_path / "words.lrc"
    lrc.write_text("[00:01.00]la la la\n[00:04.00]da da da\n", encoding="utf-8")
    song_dir = pipeline.run(pipeline.ImportOptions(
        source=str(src), out_dir=tmp_path / "Songs", lyrics_file=lrc, offline=True,
        aligner="voicing", artist="A", title="B"))
    song = SongMap.load(song_dir / "song.json")
    assert song.video == {"file": "background.ogv", "offset_ms": 0}
    assert (song_dir / "background.ogv").stat().st_size > 0
    assert (song_dir / "cover.jpg").exists()
    assert song.meta["language"] == "en"


def test_missing_ml_dependency_reports_install_hint(tmp_path, monkeypatch, capsys):
    src = tmp_path / "s.wav"
    _tone(src)

    def boom(*a, **k):
        raise ImportError("no audio_separator", name="audio_separator")

    monkeypatch.setattr(separate, "separate", boom)
    code = cli.main(["import", str(src), "--out", str(tmp_path / "S"), "--offline", "--json"])
    last = json.loads(capsys.readouterr().out.splitlines()[-1])
    assert code == 2 and last["event"] == "error" and "karaoke-gen[ml]" in last["message"]


def test_different_recording_same_name_is_not_reused(tmp_path, stub_ml, capsys):
    out = tmp_path / "Songs"
    lrc = tmp_path / "w.lrc"
    lrc.write_text("[00:01.00]la la\n", encoding="utf-8")
    a, b = tmp_path / "a.wav", tmp_path / "b.wav"
    for path, freq in ((a, 262), (b, 330)):
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i",
                        f"sine=frequency={freq}:duration=8", str(path)], check=True)
    args = ["--out", str(out), "--offline", "--aligner", "voicing", "--json",
            "--lyrics", str(lrc), "--artist", "X", "--title", "Y"]
    cli.main(["import", str(a), *args])
    capsys.readouterr()
    cli.main(["import", str(b), *args])
    events = [json.loads(x) for x in capsys.readouterr().out.splitlines()]
    cached = {e["step"] for e in events if e["event"] == "step" and e["cached"]}
    assert not {"decode", "separate", "pitch", "align"} & cached
    assert any("source differs" in e["message"] for e in events if e["event"] == "warning")


def test_interrupted_reimport_never_reuses_old_stems(tmp_path, stub_ml, monkeypatch, capsys):
    out = tmp_path / "Songs"
    lrc = tmp_path / "w.lrc"
    lrc.write_text("[00:01.00]la la\n", encoding="utf-8")
    a, b = tmp_path / "a.wav", tmp_path / "b.wav"
    for path, freq in ((a, 262), (b, 330)):
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i",
                        f"sine=frequency={freq}:duration=8", str(path)], check=True)
    args = ["--out", str(out), "--offline", "--aligner", "voicing", "--json",
            "--lyrics", str(lrc), "--artist", "X", "--title", "Y"]
    assert cli.main(["import", str(a), *args]) == 0
    user_file = out / "X - Y" / "custom.lrc"
    user_file.write_text("[00:01.00]mine\n", encoding="utf-8")

    real = separate.separate

    def fail(*a, **k):
        raise MemoryError("CUDA out of memory")

    monkeypatch.setattr(separate, "separate", fail)
    assert cli.main(["import", str(b), *args]) == 1
    assert not (out / "X - Y" / ".cache" / "vocals.wav").exists()
    assert user_file.exists()  # only generated files are removed

    calls = []
    monkeypatch.setattr(separate, "separate", lambda *a, **k: calls.append(1) or real(*a, **k))
    capsys.readouterr()
    assert cli.main(["import", str(b), *args]) == 0
    assert calls == [1]


def test_failed_decode_leaves_no_cached_file(tmp_path, monkeypatch):
    from karaoke_gen import media

    src = tmp_path / "s.wav"
    _tone(src)
    dst = tmp_path / "original.wav"

    def crash(args):
        Path(args[-1]).write_bytes(b"RIFF partial")  # FFmpeg died mid-write
        raise RuntimeError("No space left on device")

    monkeypatch.setattr(media, "_run", crash)
    with pytest.raises(RuntimeError):
        media.to_wav(src, dst)
    assert not dst.exists()
    assert not list(tmp_path.glob("*.part.*"))


def test_timestamped_txt_sidecar_keeps_timing(tmp_path):
    from karaoke_gen.pipeline import ImportOptions, find_lyrics
    from karaoke_gen.progress import Progress

    src = tmp_path / "song.flac"
    src.with_suffix(".txt").write_text("[00:10.00]Hello world\n", encoding="utf-8")
    choice = find_lyrics(ImportOptions(source=str(src), out_dir=tmp_path, offline=True),
                         src, {}, None, 60.0, Progress())
    assert [(x.start_ms, x.text) for x in choice.lines] == [(10000, "Hello world")]


def test_cached_alignment_is_redone_for_another_aligner(tmp_path, stub_ml, monkeypatch, capsys):
    import sys
    import types

    from karaoke_gen import align

    src = tmp_path / "s.wav"
    _tone(src)
    lrc = tmp_path / "w.lrc"
    lrc.write_text("[00:01.00]la la\n", encoding="utf-8")
    args = ["--out", str(tmp_path / "S"), "--offline", "--json", "--lyrics", str(lrc),
            "--artist", "X", "--title", "Y"]
    assert cli.main(["import", str(src), "--aligner", "voicing", *args]) == 0

    calls = []
    monkeypatch.setitem(sys.modules, "whisperx", types.ModuleType("whisperx"))
    seen = {}
    monkeypatch.setattr(align, "align_whisperx",
                        lambda *a, **k: calls.append(1) or seen.update(k) or
                        align.align_by_voicing(a[1], pitch.extract(), "en"))
    # Heard 6 s later than the LRC says.
    monkeypatch.setattr(align, "transcribe_words", lambda *a, **k: (
        [{"text": "la", "start_ms": 7000, "end_ms": 7300},
         {"text": "la", "start_ms": 7400, "end_ms": 7700}], [], "en"))
    capsys.readouterr()
    assert cli.main(["import", str(src), "--aligner", "whisperx", *args]) == 0
    assert calls == [1]
    assert seen["windows"][0][0] < 7000 < seen["windows"][0][1]
    assert (tmp_path / "S" / "X - Y" / ".cache" / "asr.json").exists()


def test_failed_forced_rerun_does_not_leave_stale_downstream(tmp_path, stub_ml, monkeypatch,
                                                             capsys):
    src = tmp_path / "s.wav"
    _tone(src)
    lrc = tmp_path / "w.lrc"
    lrc.write_text("[00:01.00]la la\n", encoding="utf-8")
    args = ["--out", str(tmp_path / "S"), "--offline", "--json", "--lyrics", str(lrc),
            "--artist", "X", "--title", "Y", "--aligner", "voicing"]
    assert cli.main(["import", str(src), *args]) == 0
    song = tmp_path / "S" / "X - Y"
    assert (song / ".cache" / "vocals_pitch.f32").exists()

    good = pitch.extract

    def boom(*a, **k):
        raise RuntimeError("pitch failed")

    monkeypatch.setattr(pitch, "extract", boom)
    assert cli.main(["import", str(src), "--force", "separate", *args]) != 0
    for name in (".cache/vocals_pitch.f32", ".cache/alignment.json", "vocals.ogg"):
        assert not (song / name).exists(), name
    assert (song / ".cache" / "original.wav").exists()

    calls = []
    monkeypatch.setattr(pitch, "extract", lambda *a, **k: calls.append(1) or good())
    capsys.readouterr()
    assert cli.main(["import", str(src), *args]) == 0
    assert calls == [1]


def test_bom_lrc_keeps_first_line(tmp_path):
    from karaoke_gen.pipeline import ImportOptions, find_lyrics
    from karaoke_gen.progress import Progress

    src = tmp_path / "song.flac"
    src.with_suffix(".lrc").write_bytes(
        "[00:01.00]First line\n[00:03.00]Second line\n".encode("utf-8-sig"))
    choice = find_lyrics(ImportOptions(source=str(src), out_dir=tmp_path, offline=True),
                         src, {}, None, 60.0, Progress())
    assert [(x.start_ms, x.text) for x in choice.lines] == [(1000, "First line"),
                                                             (3000, "Second line")]


def test_cpu_device_keeps_separation_off_the_gpu(tmp_path, monkeypatch):
    import sys
    import types

    seen = {}

    class FakeSeparator:
        def __init__(self, **kw):
            self.torch_device, self.onnx_execution_provider = "cuda", ["CUDAExecutionProvider"]

        def load_model(self, model_filename):
            seen["model"] = model_filename
            seen["devices"] = (str(self.torch_device), self.onnx_execution_provider)

        def separate(self, wav):
            for n in ("x_(Vocals).wav", "x_(Instrumental).wav"):
                (tmp_path / n).write_bytes(b"")
            return ["x_(Vocals).wav", "x_(Instrumental).wav"]

    mod = types.ModuleType("audio_separator.separator")
    mod.Separator = FakeSeparator
    monkeypatch.setitem(sys.modules, "audio_separator", types.ModuleType("audio_separator"))
    monkeypatch.setitem(sys.modules, "audio_separator.separator", mod)
    fake_torch = types.SimpleNamespace(device=lambda name: name,
                                       cuda=types.SimpleNamespace(is_available=lambda: True))
    monkeypatch.setitem(sys.modules, "torch", fake_torch)
    separate.separate(tmp_path / "in.wav", tmp_path, device="cpu")
    assert seen["model"] == separate.CPU_MODEL
    assert seen["devices"] == ("cpu", ["CPUExecutionProvider"])


def test_subtitle_failure_does_not_stop_youtube_download(tmp_path, monkeypatch):
    from karaoke_gen import youtube

    calls = []

    def fake_run(cmd):
        calls.append(cmd)
        if "--skip-download" in cmd:
            return subprocess.CompletedProcess(cmd, 1, "", "ERROR: HTTP Error 429")
        (tmp_path / "source.info.json").write_text('{"title": "A - B"}', encoding="utf-8")
        (tmp_path / "source.mkv").write_bytes(b"")
        return subprocess.CompletedProcess(cmd, 0, "", "")

    monkeypatch.setattr(youtube, "_run", fake_run)
    monkeypatch.setattr(youtube, "_ytdlp_cmd", lambda: ["yt-dlp"])
    dl = youtube.download("https://youtu.be/x", tmp_path)
    assert dl.media.name == "source.mkv" and dl.subtitles == {}
    sub_cmd = calls[1]
    langs = sub_cmd[sub_cmd.index("--sub-langs") + 1].split(",")
    assert "cs" in langs and "cs.*" not in langs
    assert not any("[" in x for x in langs)  # no patterns: yt-dlp ignores case


def test_rate_limited_video_falls_back_to_audio_only(tmp_path, monkeypatch):
    from karaoke_gen import youtube

    calls = []

    def fake_run(cmd):
        calls.append(cmd)
        if "--skip-download" in cmd:
            return subprocess.CompletedProcess(cmd, 0, "", "")
        if "--merge-output-format" in cmd:
            return subprocess.CompletedProcess(cmd, 1, "", "ERROR: HTTP Error 429: Too Many")
        (tmp_path / "source.info.json").write_text('{"title": "A - B"}', encoding="utf-8")
        (tmp_path / "source.m4a").write_bytes(b"")
        return subprocess.CompletedProcess(cmd, 0, "", "")

    monkeypatch.setattr(youtube, "_run", fake_run)
    monkeypatch.setattr(youtube, "_ytdlp_cmd", lambda: ["yt-dlp"])
    dl = youtube.download("https://youtu.be/x", tmp_path)
    assert dl.media.name == "source.m4a"
    assert calls[1][calls[1].index("-f") + 1].startswith("bestaudio")


def test_creator_subtitles_win_over_auto_captions(tmp_path):
    from karaoke_gen.youtube import _pick_subtitles

    for code in ("en", "en-orig", "cs-orig", "cs-CZ"):
        (tmp_path / f"source.{code}.vtt").write_text("WEBVTT", encoding="utf-8")
    subs, manual = _pick_subtitles(tmp_path, {"en"})
    assert subs["en"].name == "source.en.vtt" and manual == {"en"}
    assert subs["cs"].name == "source.cs-CZ.vtt"
    subs, manual = _pick_subtitles(tmp_path, set())
    assert subs["en"].name == "source.en.vtt" and manual == set()


def test_cached_pitch_is_redone_for_another_detector(tmp_path, stub_ml, monkeypatch, capsys):
    src = tmp_path / "s.wav"
    _tone(src)
    lrc = tmp_path / "w.lrc"
    lrc.write_text("[00:01.00]la la\n", encoding="utf-8")
    args = ["--out", str(tmp_path / "S"), "--offline", "--json", "--lyrics", str(lrc),
            "--artist", "X", "--title", "Y", "--aligner", "voicing"]
    assert cli.main(["import", str(src), "--pitch", "pyin", *args]) == 0
    good = pitch.extract
    calls = []
    monkeypatch.setattr(pitch, "extract", lambda *a, **k: calls.append(a[2]) or good())
    capsys.readouterr()
    assert cli.main(["import", str(src), "--pitch", "pyin", *args]) == 0
    assert calls == []
    assert cli.main(["import", str(src), "--pitch", "crepe", *args]) == 0
    assert calls == ["crepe"]


def test_cached_stems_are_redone_for_another_model(tmp_path, stub_ml, monkeypatch, capsys):
    src = tmp_path / "s.wav"
    _tone(src)
    lrc = tmp_path / "w.lrc"
    lrc.write_text("[00:01.00]la la\n", encoding="utf-8")
    args = ["--out", str(tmp_path / "S"), "--offline", "--json", "--lyrics", str(lrc),
            "--artist", "X", "--title", "Y", "--aligner", "voicing", "--device", "cpu"]
    assert cli.main(["import", str(src), *args]) == 0
    good = separate.separate
    models = []
    monkeypatch.setattr(separate, "separate",
                        lambda wav, out, model=None, **k: models.append(model) or good(wav, out))
    capsys.readouterr()
    assert cli.main(["import", str(src), *args]) == 0
    assert models == []
    assert cli.main(["import", str(src), "--model", "other.onnx", *args]) == 0
    assert models == ["other.onnx"]


def test_old_caches_without_method_files_are_kept(tmp_path, stub_ml, monkeypatch, capsys):
    src = tmp_path / "s.wav"
    _tone(src)
    lrc = tmp_path / "w.lrc"
    lrc.write_text("[00:01.00]la la\n", encoding="utf-8")
    args = ["--out", str(tmp_path / "S"), "--offline", "--json", "--lyrics", str(lrc),
            "--artist", "X", "--title", "Y", "--aligner", "voicing"]
    assert cli.main(["import", str(src), *args]) == 0
    cache = tmp_path / "S" / "X - Y" / ".cache"
    (cache / "stems.json").unlink()
    (cache / "vocals_pitch.json").unlink()
    calls = []
    monkeypatch.setattr(separate, "separate", lambda *a, **k: calls.append("sep"))
    monkeypatch.setattr(pitch, "extract", lambda *a, **k: calls.append("pitch"))
    capsys.readouterr()
    assert cli.main(["import", str(src), *args]) == 0
    assert calls == [] and (cache / "stems.json").exists()


def test_explicit_language_ignores_other_subtitles(tmp_path):
    from karaoke_gen.pipeline import ImportOptions, find_lyrics
    from karaoke_gen.progress import Progress
    from karaoke_gen.youtube import Download

    vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nalpha beta\n"
    en = tmp_path / "source.en.vtt"
    en.write_text(vtt, encoding="utf-8")
    yt = Download(media=tmp_path / "source.mkv", info={}, subtitles={"en": en},
                  manual_subtitle_langs={"en"})
    src = tmp_path / "source.mkv"
    opt = ImportOptions(source="https://youtu.be/x", out_dir=tmp_path, offline=True, lang="de")
    assert find_lyrics(opt, src, {}, yt, 60.0, Progress()) is None
    opt.lang = None
    assert find_lyrics(opt, src, {}, yt, 60.0, Progress()).source == "youtube-subs:en:manual"


def test_failed_forced_separation_is_retried(tmp_path, stub_ml, monkeypatch, capsys):
    src = tmp_path / "s.wav"
    _tone(src)
    lrc = tmp_path / "w.lrc"
    lrc.write_text("[00:01.00]la la\n", encoding="utf-8")
    args = ["--out", str(tmp_path / "S"), "--offline", "--json", "--lyrics", str(lrc),
            "--artist", "X", "--title", "Y", "--aligner", "voicing"]
    assert cli.main(["import", str(src), *args]) == 0
    good = separate.separate

    def boom(*a, **k):
        raise RuntimeError("separation failed")

    monkeypatch.setattr(separate, "separate", boom)
    assert cli.main(["import", str(src), "--force", "separate", *args]) != 0
    calls = []
    monkeypatch.setattr(separate, "separate",
                        lambda *a, **k: calls.append(1) or good(a[0], a[1]))
    capsys.readouterr()
    assert cli.main(["import", str(src), *args]) == 0
    assert calls == [1]


def test_subtitle_language_picks_the_alignment_language(tmp_path):
    from karaoke_gen.pipeline import ImportOptions, find_lyrics
    from karaoke_gen.progress import Progress
    from karaoke_gen.youtube import Download

    cs = tmp_path / "source.cs.vtt"
    cs.write_text("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nTak pojd sem\n", encoding="utf-8")
    yt = Download(media=tmp_path / "source.mkv", info={}, subtitles={"cs": cs},
                  manual_subtitle_langs={"cs"})
    opt = ImportOptions(source="https://youtu.be/x", out_dir=tmp_path, offline=True)
    choice = find_lyrics(opt, tmp_path / "source.mkv", {}, yt, 60.0, Progress())
    assert choice.language == "cs"


def test_fingerprint_covers_the_tail_of_mid_sized_files(tmp_path):
    a, b = tmp_path / "a.flac", tmp_path / "b.flac"
    head = b"\0" * (1 << 20)
    a.write_bytes(head + b"A" * (512 << 10))
    b.write_bytes(head + b"B" * (512 << 10))
    assert pipeline._fingerprint(a, str(a)) != pipeline._fingerprint(b, str(b))


def test_usdb_chart_is_used_and_shifted_to_the_recording(tmp_path, stub_ml, monkeypatch, capsys):
    from karaoke_gen import usdb

    chart_txt = "\n".join([
        "#TITLE:Píseň", "#ARTIST:Testovací kapela", "#LANGUAGE:Czech", "#BPM:300", "#GAP:500",
        "#P1:Anna", "#P2:Ben",
        # The stub singer sings 60, 62, 64, 65 from 1000 ms; this chart is 500 ms early.
        "P1", ": 0 20 0 Hvěz", ": 20 20 2 do ", "- 45",
        "P2", ": 60 20 4 Zpí", ": 80 30 5 vej ", "E",
    ])

    class FakeClient:
        def __init__(self, user, password):
            pass

        def search(self, artist="", title="", limit=50):
            return [usdb.UsdbHit(42, "Testovací kapela", "Píseň")]

        def get_txt(self, song_id):
            return chart_txt

    monkeypatch.setenv("USDB_USER", "jan")
    monkeypatch.setenv("USDB_PASSWORD", "secret")
    monkeypatch.setattr(usdb, "Client", FakeClient)
    src = tmp_path / "in" / "song.flac"
    src.parent.mkdir()
    _tone(src)
    out = tmp_path / "Songs"
    code = cli.main(["import", str(src), "--out", str(out), "--json"])
    events = [json.loads(x) for x in capsys.readouterr().out.splitlines()]
    assert code == 0, events
    song = SongMap.load(out / "Testovací kapela - Píseň" / "song.json")
    assert song.meta["lyrics_source"] == "usdb:42" and song.meta["language"] == "cs"
    assert [t.singer for t in song.tracks] == ["Anna", "Ben"]
    first = song.tracks[0].notes()[0]
    assert abs(first.t - 1000) <= 20, first
    assert song.tracks[1].lines[0].text == "Zpívej"
    shift = [e for e in events if e.get("shift_ms") is not None][0]["shift_ms"]
    assert abs(shift - 500) <= 20


@pytest.mark.parametrize("explicit", [False, True])
def test_mismatched_usdb_chart_falls_back_unless_explicitly_selected(
        tmp_path, stub_ml, monkeypatch, capsys, explicit):
    from karaoke_gen import usdb
    from karaoke_gen.lyrics_text import LyricLine

    txt = ("#TITLE:Píseň\n#ARTIST:Testovací kapela\n#BPM:300\n#GAP:1000\n"
           ": 0 20 0 Start\n: 300 80 0 Wrong version\nE\n")

    class Client:
        def __init__(self, *args):
            pass

        def search(self, *args, **kwargs):
            return [usdb.UsdbHit(42, "Testovací kapela", "Píseň")]

        def get_txt(self, song_id):
            return txt

    monkeypatch.setenv("USDB_USER", "u")
    monkeypatch.setenv("USDB_PASSWORD", "p")
    monkeypatch.setattr(usdb, "Client", Client)
    monkeypatch.setattr(pipeline, "find_lyrics", lambda *args: pipeline.LyricsChoice(
        [LyricLine("la la", 1000, 3000)], "recording-test", "en"))
    src = tmp_path / "song.flac"
    _tone(src)
    args = ["import", str(src), "--out", str(tmp_path / "S"), "--aligner", "voicing", "--json"]
    if explicit:
        args += ["--usdb-id", "42"]
    assert cli.main(args) == 0
    events = [json.loads(line) for line in capsys.readouterr().out.splitlines()]
    song = SongMap.load(tmp_path / "S" / "Testovací kapela - Píseň" / "song.json")
    assert song.meta["lyrics_source"] == ("usdb:42" if explicit else "recording-test")
    assert any(e["event"] == "warning" and "outside the audio" in e.get("message", "")
               for e in events)
    if not explicit:
        assert max(n.end for tr in song.tracks for n in tr.notes()) <= 8000


def test_same_video_under_another_url_is_the_same_source():
    from karaoke_gen import youtube

    a = pipeline._fingerprint(None, "https://www.youtube.com/watch?v=abcdefghijk")
    b = pipeline._fingerprint(None, "https://youtu.be/abcdefghijk?si=xyz")
    c = pipeline._fingerprint(None, "https://www.youtube.com/watch?v=abcdefghijk&list=PL1&index=2")
    d = pipeline._fingerprint(None, "https://www.youtube.com/watch?v=zzzzzzzzzzz")
    assert pipeline._same_source(a, b) and pipeline._same_source(a, c)
    assert not pipeline._same_source(a, d)
    # Caches written before the video key was recorded.
    assert pipeline._same_source({"url": "https://youtube.com/watch?v=abcdefghijk&pp=1"}, a)
    assert youtube.video_key("https://example.com/song.mp3") is None


def test_import_usdb_chart_uses_its_own_video(tmp_path, stub_ml, monkeypatch, capsys):
    from karaoke_gen import usdb, youtube

    src = tmp_path / "s.wav"
    _tone(src)
    txt = ("#TITLE:Song\n#ARTIST:Band\n#VIDEO:v=aaaaaaaaaaa,co=x.jpg\n#BPM:300\n#GAP:1000\n"
           ": 0 8 60 la\n: 10 8 62 la\nE\n")

    class Client:
        def __init__(self, user, password):
            pass

        def get_txt(self, song_id):
            assert song_id == 77
            return txt

    tried = []

    def fake_download(url, workdir, langs=("cs", "en"), max_height=1080, audio_only=False):
        tried.append(url)
        if "aaaaaaaaaaa" in url:
            raise RuntimeError("Video unavailable")
        workdir.mkdir(parents=True, exist_ok=True)
        media = workdir / "source.wav"
        shutil.copy(src, media)
        return youtube.Download(media, {"webpage_url": url, "duration": 8}, {}, set())

    monkeypatch.setenv("USDB_USER", "u")
    monkeypatch.setenv("USDB_PASSWORD", "p")
    monkeypatch.setattr(usdb, "Client", Client)
    monkeypatch.setattr(youtube, "download", fake_download)
    monkeypatch.setattr(youtube, "search_url",
                        lambda q: "https://www.youtube.com/watch?v=bbbbbbbbbbb")
    assert cli.main(["import", "usdb:77", "--out", str(tmp_path / "S"), "--json"]) == 0
    # The chart's own video first, a search when it is gone.
    assert tried == ["https://www.youtube.com/watch?v=aaaaaaaaaaa",
                     "https://www.youtube.com/watch?v=bbbbbbbbbbb"]
    song = json.loads((tmp_path / "S" / "Band - Song" / "song.json").read_text(encoding="utf-8"))
    assert song["meta"]["usdb_id"] == 77
    assert song["meta"]["url"].endswith("bbbbbbbbbbb")


def test_usdb_download_authentication_failure_does_not_try_search(tmp_path, monkeypatch):
    from karaoke_gen import youtube

    monkeypatch.setattr(pipeline, "_from_usdb", lambda opt, song_id, p: (
        opt, "chart", ["https://youtu.be/abcdefghijk", "ytsearch:Band Song"]))
    tried = []

    def auth_required(url, *args, **kwargs):
        tried.append(url)
        raise youtube.AuthenticationRequired("YouTube needs you to sign in")

    monkeypatch.setattr(youtube, "download", auth_required)
    monkeypatch.setattr(youtube, "search_url", lambda query: pytest.fail("must not search"))
    with pytest.raises(youtube.AuthenticationRequired, match="sign in"):
        pipeline.run(pipeline.ImportOptions(source="usdb:77", out_dir=tmp_path))
    assert tried == ["https://youtu.be/abcdefghijk"]


def test_usdb_search_command(monkeypatch, capsys):
    from karaoke_gen import usdb

    class Client:
        def __init__(self, user, password):
            pass

        def search(self, artist="", title="", limit=50):
            return [usdb.UsdbHit(1, "Band", "Song", rating=3, views=5),
                    usdb.UsdbHit(2, "Band", "Song (Duet)", rating=5)]

    monkeypatch.setenv("USDB_USER", "u")
    monkeypatch.setenv("USDB_PASSWORD", "p")
    monkeypatch.setattr(usdb, "Client", Client)
    assert cli.main(["usdb-search", "Band - Song"]) == 0
    ev = json.loads(capsys.readouterr().out.strip().splitlines()[-1])
    assert ev["event"] == "usdb_results"
    assert [h["song_id"] for h in ev["hits"]] == [2, 1]
    monkeypatch.delenv("USDB_USER")
    assert cli.main(["usdb-search", "x"]) == 1


def _no_ml(monkeypatch):
    def boom(*a, **k):
        raise AssertionError("low-spec mode must not run a machine-learning step")

    monkeypatch.setattr(separate, "separate", boom)
    monkeypatch.setattr(pitch, "extract", boom)


def test_light_import_uses_usdb_chart_without_ml(tmp_path, monkeypatch, capsys):
    from karaoke_gen import usdb, youtube

    _no_ml(monkeypatch)
    src = tmp_path / "s.wav"
    _tone(src)
    txt = ("#TITLE:Song\n#ARTIST:Band\n#VIDEO:v=aaaaaaaaaaa\n#BPM:300\n#GAP:1000\n"
           ": 0 8 60 la\n: 10 8 62 la\nE\n")

    class Client:
        def __init__(self, user, password):
            pass

        def get_txt(self, song_id):
            return txt

    def fake_download(url, workdir, langs=("cs", "en"), max_height=1080, audio_only=False):
        assert audio_only, "low-spec mode downloads only the audio"
        workdir.mkdir(parents=True, exist_ok=True)
        media = workdir / "source.wav"
        shutil.copy(src, media)
        (workdir / "source.jpg").write_bytes(b"\xff\xd8cover")
        return youtube.Download(media, {"webpage_url": url, "duration": 8}, {}, set(),
                                thumbnail=workdir / "source.jpg")

    monkeypatch.setenv("USDB_USER", "u")
    monkeypatch.setenv("USDB_PASSWORD", "p")
    monkeypatch.setattr(usdb, "Client", Client)
    monkeypatch.setattr(youtube, "download", fake_download)
    out = tmp_path / "S"
    assert cli.main(["import", "usdb:77", "--out", str(out), "--json", "--light"]) == 0
    song_dir = out / "Band - Song"
    song = json.loads((song_dir / "song.json").read_text(encoding="utf-8"))
    assert song["meta"]["processing"] == "low-spec"
    assert song["audio"]["original"] == "original.ogg"
    assert "instrumental" not in song["audio"] and "vocals" not in song["audio"]
    assert "pitch_curve" not in song
    assert song["meta"]["cover"] == "cover.jpg" and "video" not in song
    assert (song_dir / "cover.jpg").read_bytes() == b"\xff\xd8cover"
    # The chart keeps its own timing: GAP 1000 ms, first note at beat 0.
    assert SongMap.load(song_dir / "song.json").tracks[0].notes()[0].t == 1000


def test_light_import_without_usdb_chart_fails_and_cleans_up(tmp_path, monkeypatch, capsys):
    _no_ml(monkeypatch)
    src = tmp_path / "in" / "song.flac"
    src.parent.mkdir()
    _tone(src)
    out = tmp_path / "Songs"
    assert cli.main(["import", str(src), "--out", str(out), "--json", "--light",
                     "--offline"]) == 1
    events = [json.loads(x) for x in capsys.readouterr().out.splitlines()]
    assert "Low-spec mode" in events[-1]["message"]
    assert not (out / "Testovací kapela - Píseň").exists()


def test_light_import_without_chart_uses_timed_lyrics(tmp_path, monkeypatch, capsys):
    _no_ml(monkeypatch)
    src = tmp_path / "in" / "song.flac"
    src.parent.mkdir()
    _tone(src)
    src.with_suffix(".lrc").write_text("[00:01.00]Raz dva\n[00:03.50]Tři čtyři\n",
                                       encoding="utf-8")
    out = tmp_path / "Songs"
    assert cli.main(["import", str(src), "--out", str(out), "--json", "--light",
                     "--offline"]) == 0
    song_dir = next(d for d in out.iterdir() if d.is_dir() and not d.name.startswith("."))
    data = json.loads((song_dir / "song.json").read_text(encoding="utf-8"))
    assert data["meta"]["lyrics_only"] is True and data["meta"]["processing"] == "low-spec"
    assert data["meta"]["lyrics_source"] == "file:song.lrc"
    notes = SongMap.load(song_dir / "song.json").tracks[0].notes()
    assert {n.type for n in notes} == {"freestyle"}
    assert notes[0].t == 1000
    assert "instrumental" not in data["audio"]


def test_light_search_import_finds_lyrics_on_lrclib(tmp_path, monkeypatch, capsys):
    from karaoke_gen import lrclib, youtube

    _no_ml(monkeypatch)
    src = tmp_path / "s.wav"
    _tone(src)
    searched = []

    def fake_search(query):
        searched.append(query)
        return "https://www.youtube.com/watch?v=bbbbbbbbbbb"

    def fake_download(url, workdir, langs=("cs", "en"), max_height=1080, audio_only=False):
        workdir.mkdir(parents=True, exist_ok=True)
        media = workdir / "source.wav"
        shutil.copy(src, media)
        return youtube.Download(media, {"webpage_url": url, "duration": 8,
                                        "title": "Kapela - Písnička (Official Audio)"}, {}, set())

    asked = []

    def fake_find(track, artist, album=None, duration_s=None, want_synced=False):
        asked.append((artist, track))
        return lrclib.LrclibResult(5, track, artist, None, 8, None,
                                   "[00:00.50]Jedna\n[00:02.00]Dvě\n", False)

    monkeypatch.delenv("USDB_USER", raising=False)
    monkeypatch.setattr(youtube, "search_url", fake_search)
    monkeypatch.setattr(youtube, "download", fake_download)
    monkeypatch.setattr(lrclib, "find", fake_find)
    out = tmp_path / "S"
    assert cli.main(["import", "search:Kapela - Písnička", "--out", str(out), "--json",
                     "--light"]) == 0
    assert searched == ["Kapela - Písnička"]
    assert asked == [("Kapela", "Písnička")]
    data = json.loads((out / "Kapela - Písnička" / "song.json").read_text(encoding="utf-8"))
    assert data["meta"]["lyrics_source"] == "lrclib:5:synced"
    assert data["meta"]["url"] == "https://www.youtube.com/watch?v=bbbbbbbbbbb"


def test_lyrics_source_youtube_skips_usdb_and_lrclib(tmp_path, monkeypatch, capsys):
    from karaoke_gen import lrclib, usdb, youtube

    _no_ml(monkeypatch)
    src = tmp_path / "s.wav"
    _tone(src)

    def fake_download(url, workdir, langs=("cs", "en"), max_height=1080, audio_only=False):
        workdir.mkdir(parents=True, exist_ok=True)
        media = workdir / "source.wav"
        shutil.copy(src, media)
        vtt = workdir / "source.cs.vtt"
        vtt.write_text("WEBVTT\n\n00:00:01.000 --> 00:00:02.500\nJedna dva\n",
                       encoding="utf-8")
        return youtube.Download(media, {"webpage_url": url, "duration": 8,
                                        "title": "Kapela - Písnička"}, {"cs": vtt}, {"cs"})

    def boom(*a, **k):
        raise AssertionError("not the chosen lyrics provider")

    monkeypatch.setenv("USDB_USER", "u")
    monkeypatch.setenv("USDB_PASSWORD", "p")
    monkeypatch.setattr(usdb, "Client", boom)
    monkeypatch.setattr(lrclib, "find", boom)
    monkeypatch.setattr(youtube, "download", fake_download)
    out = tmp_path / "S"
    assert cli.main(["import", "https://youtu.be/ccccccccccc", "--out", str(out), "--json",
                     "--light", "--lyrics-source", "youtube"]) == 0
    data = json.loads((out / "Kapela - Písnička" / "song.json").read_text(encoding="utf-8"))
    assert data["meta"]["lyrics_source"] == "youtube-subs:cs:manual"
    assert data["meta"]["lyrics_only"] is True


def test_lyrics_source_usdb_only_fails_without_chart(tmp_path, monkeypatch, capsys):
    from karaoke_gen import lrclib

    _no_ml(monkeypatch)
    src = tmp_path / "in" / "song.flac"
    src.parent.mkdir()
    _tone(src)
    monkeypatch.delenv("USDB_USER", raising=False)
    monkeypatch.setattr(lrclib, "find", lambda *a, **k: (_ for _ in ()).throw(
        AssertionError("LRCLIB was not chosen")))
    out = tmp_path / "Songs"
    assert cli.main(["import", str(src), "--out", str(out), "--json", "--light",
                     "--lyrics-source", "usdb"]) == 1
    events = [json.loads(x) for x in capsys.readouterr().out.splitlines()]
    assert "Lyrics from" in events[-1]["message"]
