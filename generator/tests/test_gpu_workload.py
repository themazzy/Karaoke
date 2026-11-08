import json
import sys
import types

import numpy as np

from karaoke_gen import cli, diagnostics, pipeline, pitch, separate


def test_imports_default_to_cpu_without_probing_gpu(monkeypatch, tmp_path):
    monkeypatch.setattr(separate, "gpu_available", lambda: (_ for _ in ()).throw(
        AssertionError("default import must not select a GPU")))
    assert cli.build_parser().parse_args(["import", "song.wav"]).device == "cpu"
    assert pipeline._device(pipeline.ImportOptions("song.wav", tmp_path)) == "cpu"
    assert pipeline._device(pipeline.ImportOptions("song.wav", tmp_path, device=None)) == "cpu"
    assert pipeline._device(pipeline.ImportOptions("song.wav", tmp_path, device="cuda")) == "cuda"


def test_gpu_separation_bounds_roformer_windows(tmp_path, monkeypatch):
    seen = {}

    class FakeSeparator:
        def __init__(self, **kwargs):
            seen.update(kwargs)

        def load_model(self, model_filename):
            pass

        def separate(self, path):
            for name in ("x_(Vocals).wav", "x_(Instrumental).wav"):
                (tmp_path / name).touch()
            return ["x_(Vocals).wav", "x_(Instrumental).wav"]

    module = types.ModuleType("audio_separator.separator")
    module.Separator = FakeSeparator
    monkeypatch.setitem(sys.modules, "audio_separator", types.ModuleType("audio_separator"))
    monkeypatch.setitem(sys.modules, "audio_separator.separator", module)
    separate.separate(tmp_path / "in.wav", tmp_path, device="cuda")
    assert seen["mdxc_params"]["override_model_segment_size"] is True
    assert seen["mdxc_params"]["segment_size"] == 256
    assert seen["mdxc_params"]["batch_size"] == 1


def test_pitch_prediction_uses_bounded_batches(monkeypatch):
    seen = {}

    class Tensor:
        def __init__(self, values):
            self.values = values

        def unsqueeze(self, dim):
            return self

        def squeeze(self, dim):
            return self

        def cpu(self):
            return self

        def numpy(self):
            return self.values

    def predict(*args, **kwargs):
        seen.update(kwargs)
        return Tensor(np.full(2, 440.0)), Tensor(np.ones(2))

    monkeypatch.setitem(sys.modules, "torch", types.SimpleNamespace(from_numpy=Tensor))
    monkeypatch.setitem(sys.modules, "torchcrepe", types.SimpleNamespace(
        predict=predict, decode=types.SimpleNamespace(viterbi="viterbi"),
        filter=types.SimpleNamespace(median=lambda values, width: values)))
    curve = pitch._torchcrepe(np.ones(320, dtype=np.float32), "cpu")
    assert seen["device"] == "cpu" and seen["batch_size"] == 128
    assert list(curve.hz) == [440.0, 440.0]


def test_cuda_failure_explains_safe_retry(tmp_path, monkeypatch, capsys):
    log = tmp_path / "import.log"
    log.touch()
    monkeypatch.setattr(diagnostics, "start_log", lambda *args, **kwargs: log)
    monkeypatch.setattr(pipeline, "run", lambda *args: (_ for _ in ()).throw(
        RuntimeError("CUDA error: an illegal memory access was encountered")))
    assert cli.main(["import", "song.wav", "--out", str(tmp_path), "--json"]) == 1
    event = json.loads(capsys.readouterr().out.strip())
    assert "choose CPU" in event["message"] and event["event"] == "error"
