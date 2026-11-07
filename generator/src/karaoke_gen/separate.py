"""Vocal separation through python-audio-separator (MDX, VR, Demucs, RoFormer)."""

from __future__ import annotations

from pathlib import Path

# BS-RoFormer vocals model by viperx, one of the best public vocal models.
DEFAULT_MODEL = "model_bs_roformer_ep_317_sdr_12.9755.ckpt"
CPU_MODEL = "UVR-MDX-NET-Inst_HQ_3.onnx"  # faster on CPU, runs on ONNX Runtime


def gpu_available() -> bool:
    try:
        import torch

        return bool(torch.cuda.is_available())
    except ImportError:
        return False


def separate(wav: Path, outdir: Path, model: str | None = None,
             model_dir: Path | None = None) -> tuple[Path, Path]:
    """Return (vocals, instrumental) WAV paths."""
    from audio_separator.separator import Separator

    model = model or (DEFAULT_MODEL if gpu_available() else CPU_MODEL)
    kwargs = {"output_dir": str(outdir), "output_format": "WAV"}
    if model_dir:
        kwargs["model_file_dir"] = str(model_dir)
    sep = Separator(**kwargs)
    sep.load_model(model_filename=model)
    outputs = [outdir / Path(p).name for p in sep.separate(str(wav))]
    vocals = next(p for p in outputs if "(vocals)" in p.name.lower())
    other = next(p for p in outputs if p != vocals)
    final_v, final_i = outdir / "vocals.wav", outdir / "instrumental.wav"
    vocals.replace(final_v)
    other.replace(final_i)
    return final_v, final_i
