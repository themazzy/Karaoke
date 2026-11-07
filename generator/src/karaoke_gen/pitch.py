"""Offline pitch extraction from the separated vocal stem."""

from __future__ import annotations

from pathlib import Path

import numpy as np

from .media import load_mono
from .notes import PitchCurve

SAMPLE_RATE = 16000
HOP_MS = 10.0
FMIN, FMAX = 65.0, 1100.0  # C2 to about C#6, covers bass to soprano


def resolve_method(method: str = "auto") -> str:
    """The detector that `extract` will actually use: "crepe" or "pyin"."""
    if method == "pyin":
        return "pyin"
    if method == "crepe":
        return "crepe"
    try:
        import importlib.util

        return "crepe" if importlib.util.find_spec("torchcrepe") else "pyin"
    except (ImportError, ValueError):
        return "pyin"


def extract(vocals: Path, device: str | None = None, method: str = "auto") -> PitchCurve:
    audio = load_mono(vocals, SAMPLE_RATE)
    if method in ("auto", "crepe"):
        try:
            return _torchcrepe(audio, device)
        except ImportError:
            if method == "crepe":
                raise
    return _pyin(audio)


def _torchcrepe(audio: np.ndarray, device: str | None) -> PitchCurve:
    import torch
    import torchcrepe

    device = device or ("cuda" if torch.cuda.is_available() else "cpu")
    hop = int(SAMPLE_RATE * HOP_MS / 1000)
    x = torch.from_numpy(audio).unsqueeze(0)
    pitch, periodicity = torchcrepe.predict(
        x, SAMPLE_RATE, hop, FMIN, FMAX, model="full",
        decoder=torchcrepe.decode.viterbi, return_periodicity=True,
        batch_size=1024, device=device,
    )
    periodicity = torchcrepe.filter.median(periodicity, 3)
    hz = pitch.squeeze(0).cpu().numpy()
    conf = periodicity.squeeze(0).cpu().numpy()
    # Silence gate: CREPE reports a pitch even for near-silent frames.
    rms = _frame_rms(audio, hop, len(hz))
    conf[rms < 0.01] = 0.0
    return PitchCurve(HOP_MS, hz.astype(np.float32), conf.astype(np.float32))


def _pyin(audio: np.ndarray) -> PitchCurve:
    import librosa

    hop = int(SAMPLE_RATE * HOP_MS / 1000)
    f0, voiced, prob = librosa.pyin(audio, fmin=FMIN, fmax=FMAX, sr=SAMPLE_RATE,
                                    frame_length=1024, hop_length=hop)
    hz = np.where(voiced, np.nan_to_num(f0), 0.0)
    return PitchCurve(HOP_MS, hz.astype(np.float32), prob.astype(np.float32))


def _frame_rms(audio: np.ndarray, hop: int, n: int) -> np.ndarray:
    pad = np.pad(audio, (0, max(0, n * hop - len(audio))))
    frames = pad[: n * hop].reshape(n, hop)
    return np.sqrt((frames.astype(np.float64) ** 2).mean(axis=1))


def save(curve: PitchCurve, path: Path) -> None:
    """Raw float32 pairs (hz, confidence) per hop; the game reads this to draw
    the original singer's line."""
    tmp = path.with_name(path.name + ".part")
    np.stack([curve.hz, curve.confidence], axis=1).astype("<f4").tofile(tmp)
    tmp.replace(path)


def load(path: Path, hop_ms: float = HOP_MS) -> PitchCurve:
    data = np.fromfile(path, dtype="<f4").reshape(-1, 2)
    return PitchCurve(hop_ms, data[:, 0].copy(), data[:, 1].copy())
