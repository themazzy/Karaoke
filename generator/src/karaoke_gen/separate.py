"""Vocal separation through python-audio-separator (MDX, VR, Demucs, RoFormer)."""

from __future__ import annotations

import logging
from pathlib import Path

log = logging.getLogger(__name__)

# BS-RoFormer vocals model by viperx, one of the best public vocal models.
DEFAULT_MODEL = "model_bs_roformer_ep_317_sdr_12.9755.ckpt"
CPU_MODEL = "UVR-MDX-NET-Inst_HQ_3.onnx"  # faster on CPU, runs on ONNX Runtime


def gpu_available() -> bool:
    try:
        import torch

        return bool(torch.cuda.is_available())
    except ImportError:
        return False


def resolve_model(model: str | None = None, device: str | None = None) -> str:
    """The model `separate` will load for these arguments."""
    use_gpu = gpu_available() if device is None else device.startswith("cuda")
    return model or (DEFAULT_MODEL if use_gpu else CPU_MODEL)


def separate(wav: Path, outdir: Path, model: str | None = None,
             model_dir: Path | None = None, device: str | None = None) -> tuple[Path, Path]:
    """Return (vocals, instrumental) WAV paths. `device` "cpu" keeps separation
    off the GPU even when one is available; None picks automatically."""
    from audio_separator.separator import Separator

    use_gpu = gpu_available() if device is None else device.startswith("cuda")
    model = resolve_model(model, device)
    kwargs = {"output_dir": str(outdir), "output_format": "WAV"}
    if use_gpu:
        # Bound each RoFormer attention window; its implementation ignores
        # batch_size, so a small batch alone does not bound GPU memory.
        kwargs["mdxc_params"] = {"segment_size": 256, "override_model_segment_size": True,
                                "batch_size": 1, "overlap": None, "pitch_shift": 0}
    if model_dir:
        kwargs["model_file_dir"] = str(model_dir)
    sep = Separator(**kwargs)
    if not use_gpu:
        _force_cpu(sep)
    sep.load_model(model_filename=model)
    outputs = [outdir / Path(p).name for p in sep.separate(str(wav))]
    vocals = next(p for p in outputs if "(vocals)" in p.name.lower())
    other = next(p for p in outputs if p != vocals)
    final_v, final_i = outdir / "vocals.wav", outdir / "instrumental.wav"
    vocals.replace(final_v)
    other.replace(final_i)
    return final_v, final_i


def _force_cpu(sep) -> None:
    """audio-separator picks CUDA by itself; point both of its backends at the CPU
    before a model is loaded."""
    import torch

    sep.torch_device = torch.device("cpu")
    sep.onnx_execution_provider = ["CPUExecutionProvider"]
    log.info("separation forced onto the CPU")
