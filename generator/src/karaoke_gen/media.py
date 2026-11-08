"""FFmpeg helpers: probing, decoding and encoding for the game."""

from __future__ import annotations

import json
import logging
import shlex
import shutil
import subprocess
from pathlib import Path

import numpy as np

log = logging.getLogger("karaoke_gen")


class MissingTool(RuntimeError):
    pass


def require(tool: str) -> str:
    path = shutil.which(tool)
    if not path:
        raise MissingTool(f"{tool} not found on PATH; install it (see generator/README.md)")
    return path


def _run(args: list[str]) -> subprocess.CompletedProcess:
    log.debug("run: %s", shlex.join(args))
    proc = subprocess.run(args, capture_output=True, text=True)
    if proc.returncode != 0:
        log.error("exit %s, stderr:\n%s", proc.returncode, proc.stderr.strip()[-4000:])
        tail = "\n".join(proc.stderr.strip().splitlines()[-8:])
        raise RuntimeError(f"{Path(args[0]).name} failed:\n{tail}")
    return proc


def _partial(dst: Path) -> Path:
    """Temporary sibling with the same extension, so FFmpeg picks the right format."""
    return dst.with_name(f"{dst.stem}.part{dst.suffix}")


def _ffmpeg_to(dst: Path, args: list[str]) -> Path:
    """Run FFmpeg into a temporary file and rename it only on success, so a
    crash or a full disk never leaves a half-written file that looks cached."""
    tmp = _partial(dst)
    try:
        _run([*args, str(tmp)])
        tmp.replace(dst)
    finally:
        tmp.unlink(missing_ok=True)
    return dst


def probe(path: Path) -> dict:
    out = _run([require("ffprobe"), "-v", "error", "-print_format", "json",
                "-show_format", "-show_streams", str(path)]).stdout
    return json.loads(out)


def duration_s(path: Path) -> float:
    return float(probe(path)["format"]["duration"])


def has_video(path: Path) -> bool:
    for s in probe(path).get("streams", []):
        if s.get("codec_type") == "video" and not s.get("disposition", {}).get("attached_pic"):
            return True
    return False


def to_wav(src: Path, dst: Path, sample_rate: int = 44100, channels: int = 2) -> Path:
    """Decode any audio/video file to a float WAV for the ML steps."""
    return _ffmpeg_to(dst, [require("ffmpeg"), "-y", "-v", "error", "-i", str(src), "-vn",
                            "-ar", str(sample_rate), "-ac", str(channels), "-c:a", "pcm_f32le"])


def to_ogg(src: Path, dst: Path, quality: int = 6) -> Path:
    """Ogg Vorbis, which Godot loads at runtime with AudioStreamOggVorbis.load_from_file()."""
    return _ffmpeg_to(dst, [require("ffmpeg"), "-y", "-v", "error", "-i", str(src), "-vn",
                            "-c:a", "libvorbis", "-q:a", str(quality)])


def to_theora(src: Path, dst: Path, height: int = 540, quality: int = 6, fps: int = 25) -> Path:
    """Ogg Theora video without audio, the only video format Godot 4 plays.

    libtheora uses one CPU core, so the size is kept modest: the video is a
    dimmed background behind the notes, and 540p at 25 fps encodes about
    2.5 times faster than 720p at 30.
    """
    return _ffmpeg_to(dst, [require("ffmpeg"), "-y", "-v", "error", "-i", str(src), "-an",
                            "-vf", f"scale=-2:'min({height},ih)'", "-r", str(fps),
                            "-c:v", "libtheora", "-q:v", str(quality)])


def extract_cover(src: Path, dst: Path) -> Path | None:
    """Embedded cover art from an audio file, if any."""
    try:
        _run([require("ffmpeg"), "-y", "-v", "error", "-i", str(src),
              "-an", "-map", "0:v:0", "-frames:v", "1", str(dst)])
    except RuntimeError:
        return None
    return dst if dst.exists() and dst.stat().st_size > 0 else None


def video_thumbnail(src: Path, dst: Path, at_s: float = 10.0) -> Path | None:
    try:
        _run([require("ffmpeg"), "-y", "-v", "error", "-ss", str(at_s), "-i", str(src),
              "-frames:v", "1", "-vf", "scale=-2:480", str(dst)])
    except RuntimeError:
        return None
    return dst if dst.exists() else None


def load_mono(src: Path, sample_rate: int = 16000) -> np.ndarray:
    """Decode to mono float32 at the given rate, in memory."""
    proc = subprocess.run(
        [require("ffmpeg"), "-v", "error", "-i", str(src), "-vn", "-ac", "1",
         "-ar", str(sample_rate), "-f", "f32le", "-"],
        capture_output=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(proc.stderr.decode(errors="replace")[-800:])
    return np.frombuffer(proc.stdout, dtype=np.float32).copy()
