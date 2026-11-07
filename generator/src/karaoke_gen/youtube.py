"""Downloading from YouTube with yt-dlp (personal use)."""

from __future__ import annotations

import json
import logging
import re
import shlex
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

log = logging.getLogger("karaoke_gen")


@dataclass
class Download:
    media: Path
    info: dict
    subtitles: dict[str, Path]  # language -> .vtt path
    manual_subtitle_langs: set[str]  # creator-uploaded, not auto-generated


def is_url(source: str) -> bool:
    return bool(re.match(r"https?://", source))


def _ytdlp_cmd() -> list[str]:
    exe = shutil.which("yt-dlp")
    if exe:
        return [exe]
    try:
        import yt_dlp  # noqa: F401
    except ImportError as e:
        raise RuntimeError("yt-dlp is not installed: pip install 'karaoke-gen[youtube]'") from e
    return [sys.executable, "-m", "yt_dlp"]


def download(url: str, workdir: Path, langs: tuple[str, ...] = ("cs", "en"),
             max_height: int = 1080) -> Download:
    workdir.mkdir(parents=True, exist_ok=True)
    sub_langs = ",".join(f"{lang}.*" for lang in langs) + "," + ",".join(langs)
    cmd = _ytdlp_cmd() + [
        "--no-playlist", "--no-progress",
        "-f", f"bv*[height<={max_height}]+ba/b",
        "--merge-output-format", "mkv",
        "--write-info-json",
        "--write-subs", "--write-auto-subs", "--sub-langs", sub_langs, "--sub-format", "vtt",
        "-o", str(workdir / "source.%(ext)s"),
        url,
    ]
    log.debug("run: %s", shlex.join(cmd))
    proc = subprocess.run(cmd, capture_output=True, text=True)
    log.debug("yt-dlp stdout:\n%s", proc.stdout.strip()[-4000:])
    if proc.stderr.strip():
        log.debug("yt-dlp stderr:\n%s", proc.stderr.strip()[-4000:])
    if proc.returncode != 0:
        tail = "\n".join(proc.stderr.strip().splitlines()[-6:])
        raise RuntimeError(f"yt-dlp failed (try `yt-dlp -U`):\n{tail}")
    info = json.loads((workdir / "source.info.json").read_text(encoding="utf-8"))
    media = next(p for p in workdir.glob("source.*")
                 if p.suffix in {".mkv", ".mp4", ".webm", ".m4a", ".opus", ".mp3"})
    subs: dict[str, Path] = {}
    for p in workdir.glob("source.*.vtt"):
        lang = p.name.split(".")[1]
        subs.setdefault(lang.split("-")[0], p)
    manual = {k.split("-")[0] for k in (info.get("subtitles") or {})}
    log.info("downloaded %s (%s), subtitles %s, manual %s", media.name,
             info.get("format"), sorted(subs), sorted(manual))
    return Download(media=media, info=info, subtitles=subs, manual_subtitle_langs=manual)


_NOISE = re.compile(
    r"\s*[\(\[][^)\]]*(official|video|audio|lyric|lyrics|hd|4k|hq|remaster|visuali[sz]er|"
    r"klip|oficiální|videoklip)[^)\]]*[\)\]]",
    re.IGNORECASE,
)


def guess_artist_title(info: dict) -> tuple[str, str]:
    """Artist and title from yt-dlp metadata, falling back to "Artist - Title" parsing."""
    artist = info.get("artist") or info.get("creator")
    track = info.get("track")
    if artist and track:
        return artist.split(",")[0].strip(), track.strip()
    title = _NOISE.sub("", info.get("title", "")).strip()
    for sep in (" - ", " – ", " — ", " | "):
        if sep in title:
            a, t = title.split(sep, 1)
            return a.strip(), t.strip().strip('"“”')
    channel = re.sub(r"\s*(VEVO|- Topic)$", "", info.get("channel") or info.get("uploader") or "")
    return channel.strip(), title
