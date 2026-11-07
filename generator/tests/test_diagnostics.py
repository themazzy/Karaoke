import json
import shutil
import subprocess

import pytest

from karaoke_gen import cli, diagnostics, separate


def test_doctor_report_lists_problems(capsys):
    code = cli.main(["doctor", "--no-network"])
    out = capsys.readouterr().out
    assert out.startswith("karaoke-gen debug report")
    assert "packages:" in out and "tools:" in out and "problems:" in out
    assert code in (0, 1)


def test_doctor_json(capsys):
    cli.main(["doctor", "--no-network", "--json"])
    data = json.loads(capsys.readouterr().out)
    assert {"karaoke-gen", "packages", "gpu", "tools", "problems"} <= data.keys()


def test_problems_explain_missing_pieces():
    report = {"tools": {"ffmpeg": None}, "gpu": {"torch": "not installed"},
              "packages": {k: "missing" for k in diagnostics.PACKAGES}}
    found = " ".join(diagnostics.problems(report))
    assert "FFmpeg" in found and "audio-separator" in found and "yt-dlp" in found


def test_problems_flag_cpu_torch_and_duplicate_onnxruntime():
    pk = {k: "1.0" for k in diagnostics.PACKAGES}
    pk["torch"] = "2.8.0"
    report = {"tools": {"ffmpeg": "x", "libvorbis": True, "libtheora": True,
                        "nvidia-smi": "RTX 3090", "deno": "x"},
              "gpu": {"cuda_available": False}, "packages": pk}
    found = " ".join(diagnostics.problems(report))
    assert "CPU-only build" in found and "whl/cu128" in found
    assert "onnxruntime-gpu" in found
    pk["torch"], pk["onnxruntime"] = "2.8.0+cu128", "missing"
    report["gpu"]["cuda_available"] = True
    assert diagnostics.problems(report) == []


@pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="needs FFmpeg")
def test_failed_import_writes_log_with_traceback(tmp_path, monkeypatch, capsys):
    src = tmp_path / "s.wav"
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i",
                    "sine=frequency=440:duration=2", str(src)], check=True)

    def boom(*a, **k):
        raise RuntimeError("model download failed")

    monkeypatch.setattr(separate, "separate", boom)
    out = tmp_path / "Songs"
    code = cli.main(["import", str(src), "--out", str(out), "--offline"])
    captured = capsys.readouterr()
    assert code == 1
    assert "karaoke-gen doctor" in captured.err
    logs = list((out / ".logs").glob("import-*.log"))
    assert len(logs) == 1
    text = logs[0].read_text(encoding="utf-8")
    assert "karaoke-gen debug report" in text  # environment header
    assert "Traceback" in text and "model download failed" in text
    assert "run: " in text  # FFmpeg command lines are logged
