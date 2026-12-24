"""Debug output: an environment report (`karaoke-gen doctor`) and per-import log files.

Both are plain text meant to be pasted into a bug report or a chat as is.
"""

from __future__ import annotations

import importlib
import importlib.metadata as md
import logging
import os
import platform
import shutil
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

from . import __version__

log = logging.getLogger("karaoke_gen")

PACKAGES = ["numpy", "tinytag", "pyphen", "yt-dlp", "torch", "torchaudio", "audio-separator",
            "onnxruntime", "onnxruntime-gpu", "torchcrepe", "whisperx", "faster-whisper",
            "librosa"]


def _pkg_version(name: str) -> str | None:
    try:
        return md.version(name)
    except md.PackageNotFoundError:
        return None


def _cmd_version(args: list[str]) -> str | None:
    exe = shutil.which(args[0])
    if not exe:
        return None
    try:
        out = subprocess.run([exe, *args[1:]], capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"error: {e}"
    text = (out.stdout or out.stderr).strip().splitlines()
    return text[0] if text else f"exit {out.returncode}"


def _gpu() -> dict:
    info: dict = {}
    try:
        torch = importlib.import_module("torch")
    except ImportError:
        return {"torch": "not installed"}
    except Exception as e:  # broken CUDA DLLs etc.
        return {"torch": f"import failed: {type(e).__name__}: {e}"}
    info["cuda_available"] = bool(torch.cuda.is_available())
    info["torch_cuda_build"] = torch.version.cuda
    if info["cuda_available"]:
        props = torch.cuda.get_device_properties(0)
        info["device"] = props.name
        info["vram_gb"] = round(props.total_memory / 2**30, 1)
    return info


def _ffmpeg() -> dict:
    info = {"ffmpeg": _cmd_version(["ffmpeg", "-version"]),
            "ffprobe": _cmd_version(["ffprobe", "-version"])}
    exe = shutil.which("ffmpeg")
    if exe:
        try:
            enc = subprocess.run([exe, "-hide_banner", "-encoders"], capture_output=True,
                                 text=True, timeout=20).stdout
            info["libvorbis"] = "libvorbis" in enc
            info["libtheora"] = "libtheora" in enc
        except (OSError, subprocess.TimeoutExpired) as e:
            info["encoders"] = f"error: {e}"
    return info


def _reach(url: str) -> str:
    from .lrclib import USER_AGENT

    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT}, method="GET")
    t0 = time.monotonic()
    try:
        with urllib.request.urlopen(req, timeout=8) as r:
            return f"HTTP {r.status} in {int((time.monotonic() - t0) * 1000)} ms"
    except Exception as e:
        return f"FAILED: {type(e).__name__}: {e}"


def environment(check_network: bool = True, out_dir: Path | None = None) -> dict:
    report: dict = {
        "karaoke-gen": __version__,
        "os": platform.platform(),
        "python": f"{sys.version.split()[0]} ({sys.executable})",
        "packages": {p: _pkg_version(p) or "missing" for p in PACKAGES},
        "gpu": _gpu(),
        "tools": {
            **_ffmpeg(),
            "yt-dlp (PATH)": _cmd_version(["yt-dlp", "--version"]),
            "nvidia-smi": _cmd_version(["nvidia-smi", "--query-gpu=name,driver_version",
                                        "--format=csv,noheader"]),
            "deno": _cmd_version(["deno", "--version"]),
            "node": _cmd_version(["node", "--version"]),
        },
    }
    if out_dir is not None:
        target = out_dir if out_dir.exists() else Path.cwd()
        free = shutil.disk_usage(target).free
        report["disk_free_gb"] = f"{free / 2**30:.1f} at {target}"
    if check_network:
        report["network"] = {
            "lrclib.net": _reach("https://lrclib.net/api/search?q=test"),
            "youtube.com": _reach("https://www.youtube.com/robots.txt"),
        }
    return report


def problems(report: dict) -> list[str]:
    """Plain-language list of what will break, based on the report."""
    out = []
    tools, pk, gpu = report["tools"], report["packages"], report["gpu"]
    if not tools.get("ffmpeg"):
        out.append("FFmpeg is not on PATH: nothing can be imported.")
    elif not tools.get("libvorbis") or not tools.get("libtheora"):
        out.append("This FFmpeg build lacks libvorbis or libtheora: use a full build.")
    no_ml = pk["audio-separator"] == "missing" and pk["torch"] == "missing"
    if no_ml:
        # A low-spec install: fine for Low-spec import mode, which uses neither.
        out.append("No machine-learning packages (audio-separator, PyTorch): only the Low-spec "
                   "import mode works (USDB charts, original mix). Install the ml extra for "
                   "the CPU and GPU modes.")
    elif pk["audio-separator"] == "missing":
        out.append("audio-separator missing: vocal separation will fail (install the ml extra).")
    if no_ml:
        pass  # said above
    elif pk["torch"] == "missing":
        out.append("PyTorch missing: install it with CUDA before the ml extra (see README).")
    elif not gpu.get("cuda_available"):
        if tools.get("nvidia-smi") and "+cu" not in pk["torch"]:
            out.append(f"PyTorch {pk['torch']} is the CPU-only build although an NVIDIA GPU is "
                       "present (installing whisperx can swap it). Fix: uv pip install --reinstall "
                       "torch torchaudio --index-url https://download.pytorch.org/whl/cu128")
        else:
            out.append("CUDA not available to PyTorch: imports will run on the CPU (slow). "
                       "Check that the CUDA build of torch is installed.")
    if pk.get("onnxruntime", "missing") != "missing" and \
            pk.get("onnxruntime-gpu", "missing") != "missing":
        out.append("Both onnxruntime and onnxruntime-gpu are installed; separation may silently "
                   "run on the CPU. Fix: uv pip uninstall onnxruntime && "
                   "uv pip install --reinstall onnxruntime-gpu")
    if not no_ml and pk["torchcrepe"] == "missing" and pk["librosa"] == "missing":
        out.append("No pitch detector: install the ml extra (torchcrepe) or lite (librosa).")
    if not no_ml and pk["whisperx"] == "missing":
        out.append("WhisperX missing: lyrics timing falls back to the less precise method.")
    if pk["yt-dlp"] == "missing" and not tools.get("yt-dlp (PATH)"):
        out.append("yt-dlp missing: YouTube links will fail.")
    elif not tools.get("deno") and not tools.get("node"):
        out.append("No JavaScript runtime (Deno or Node): yt-dlp may fail on YouTube.")
    for host, result in report.get("network", {}).items():
        if result.startswith("FAILED"):
            out.append(f"Cannot reach {host}: {result}")
    return out


def format_report(report: dict, extra: list[str] | None = None) -> str:
    lines = ["karaoke-gen debug report", "=" * 24]

    def walk(d: dict, indent: int = 0) -> None:
        for k, v in d.items():
            if isinstance(v, dict):
                lines.append(" " * indent + f"{k}:")
                walk(v, indent + 2)
            else:
                lines.append(" " * indent + f"{k}: {v}")

    walk(report)
    found = problems(report)
    lines.append("problems:" if found else "problems: none found")
    lines += [f"  - {x}" for x in found]
    if extra:
        lines += extra
    return "\n".join(lines)


_handlers: list[logging.Handler] = []


class _Formatter(logging.Formatter):
    def __init__(self):
        super().__init__("%(asctime)s.%(msecs)03d %(levelname)-7s %(name)s: %(message)s",
                         "%H:%M:%S")


def start_log(log_dir: Path, argv: list[str], verbose: bool = False) -> Path:
    """Open a fresh log file for one import and write the environment header."""
    log_dir.mkdir(parents=True, exist_ok=True)
    path = (log_dir / time.strftime("import-%Y%m%d-%H%M%S.log")).resolve()
    # Attach to the root logger so messages from audio-separator, WhisperX and
    # Python warnings land in the same file; our own logger is more detailed.
    root = logging.getLogger()
    handler = logging.FileHandler(path, encoding="utf-8")
    handler.setFormatter(_Formatter())
    root.addHandler(handler)
    root.setLevel(logging.INFO)
    log.setLevel(logging.DEBUG)
    logging.captureWarnings(True)
    _handlers.append(handler)
    if verbose:
        console = logging.StreamHandler(sys.stderr)
        console.setFormatter(_Formatter())
        root.addHandler(console)
        _handlers.append(console)
    log.info("command: karaoke-gen %s", " ".join(argv))
    log.info("cwd: %s", os.getcwd())
    log.info("\n%s", format_report(environment(check_network=False, out_dir=log_dir.parent)))
    return path


def stop_log() -> None:
    root = logging.getLogger()
    while _handlers:
        h = _handlers.pop()
        root.removeHandler(h)
        h.close()
    logging.captureWarnings(False)


def prune_logs(log_dir: Path, keep: int = 30) -> None:
    logs = sorted(log_dir.glob("import-*.log"))
    for old in logs[:-keep]:
        try:
            old.unlink()
        except OSError:
            pass
