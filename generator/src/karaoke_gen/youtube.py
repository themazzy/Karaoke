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


_YT_ID = re.compile(
    r"(?:youtube\.com/(?:watch\?(?:.*&)?v=|shorts/|embed/|live/|v/)|youtu\.be/)"
    r"([A-Za-z0-9_-]{11})")


def video_key(url: str) -> str | None:
    """"youtube:<id>" for a YouTube video link in any of its forms, else None."""
    m = _YT_ID.search(url)
    return f"youtube:{m.group(1)}" if m else None


def _ytdlp_cmd() -> list[str]:
    """Prefer the yt-dlp installed with karaoke-gen (it has the extras we pin),
    then one on PATH."""
    try:
        import yt_dlp  # noqa: F401

        return [sys.executable, "-m", "yt_dlp"]
    except ImportError:
        pass
    exe = shutil.which("yt-dlp")
    if exe:
        return [exe]
    raise RuntimeError("yt-dlp is not installed: pip install 'karaoke-gen[youtube]'")


def _check_js_runtime() -> None:
    """YouTube needs a JavaScript challenge solver: the yt-dlp-ejs scripts (part
    of yt-dlp[default]) run in Deno or Node."""
    if not (shutil.which("deno") or shutil.which("node")):
        log.warning("no Deno or Node found: YouTube downloads may fail or miss formats")


def _run(cmd: list[str]) -> subprocess.CompletedProcess:
    log.debug("run: %s", shlex.join(cmd))
    proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8",
                          errors="replace")
    log.debug("yt-dlp stdout:\n%s", proc.stdout.strip()[-4000:])
    if proc.stderr.strip():
        log.debug("yt-dlp stderr:\n%s", proc.stderr.strip()[-4000:])
    return proc


def _sub_langs(langs: tuple[str, ...]) -> str:
    """Exact tracks only: the language, its main regional variants and the
    original of auto captions. A loose `cs.*` also matches dozens of machine
    translations (e.g. cs-zh-Hant), which gets the download rate-limited (HTTP
    429). yt-dlp matches case-insensitively, so a `cs-[A-Z][A-Z]` pattern would
    still catch translations such as cs-en; the regions are listed instead."""
    out = []
    for lang in langs:
        out += [lang, f"{lang}-orig", *REGIONS.get(lang, ())]
    return ",".join(out)


REGIONS = {"cs": ("cs-CZ",), "en": ("en-US", "en-GB", "en-AU", "en-CA")}


def search_url(query: str) -> str | None:
    """Link to the first YouTube search result for `query`, None if none."""
    _check_js_runtime()
    proc = _run(_ytdlp_cmd() + ["--no-playlist", "--no-progress", "--skip-download",
                                "--print", "id", f"ytsearch1:{query}"])
    vid = (proc.stdout or "").strip().splitlines()
    if proc.returncode != 0 or not vid or not re.fullmatch(r"[\w-]{11}", vid[0].strip()):
        return None
    return f"https://www.youtube.com/watch?v={vid[0].strip()}"


def download(url: str, workdir: Path, langs: tuple[str, ...] = ("cs", "en"),
             max_height: int = 1080) -> Download:
    workdir.mkdir(parents=True, exist_ok=True)
    _check_js_runtime()
    base = _ytdlp_cmd() + ["--no-playlist", "--no-progress"]
    out_tpl = str(workdir / "source.%(ext)s")
    proc = _run(base + [
        "-f", f"bv*[height<={max_height}]+ba/b",
        "--merge-output-format", "mkv",
        "--write-info-json",
        "-o", out_tpl,
        url,
    ])
    if proc.returncode != 0:
        tail = "\n".join(proc.stderr.strip().splitlines()[-6:])
        raise RuntimeError(f"yt-dlp failed (try `uv pip install -U yt-dlp`):\n{tail}")
    info = json.loads((workdir / "source.info.json").read_text(encoding="utf-8"))
    media = next(p for p in workdir.glob("source.*")
                 if p.suffix in {".mkv", ".mp4", ".webm", ".m4a", ".opus", ".mp3"})

    # Subtitles are only one of several lyrics sources, so failing to get them
    # (rate limits are common) must not stop the import.
    sub = _run(base + [
        "--skip-download", "--write-subs", "--write-auto-subs",
        "--sub-langs", _sub_langs(langs), "--sub-format", "vtt", "--sleep-subtitles", "1",
        "-o", out_tpl, url,
    ])
    if sub.returncode != 0:
        last = (sub.stderr.strip().splitlines() or ["unknown error"])[-1]
        log.warning("subtitles not downloaded, continuing without them: %s", last)
    subs, manual = _pick_subtitles(workdir, set(info.get("subtitles") or {}))
    log.info("downloaded %s (%s), subtitles %s, manual %s", media.name,
             info.get("format"), sorted(subs), sorted(manual))
    return Download(media=media, info=info, subtitles=subs, manual_subtitle_langs=manual)


def _pick_subtitles(workdir: Path, creator: set[str]) -> tuple[dict[str, Path], set[str]]:
    """One track per base language. Creator-uploaded tracks win over automatic
    captions; among the rest an exact code beats a regional one beats `-orig`.
    Returns (base language -> file, base languages whose pick is creator-made)."""
    best: dict[str, tuple[tuple[int, int, str], Path, bool]] = {}
    for p in workdir.glob("source.*.vtt"):
        code = p.name[len("source."):-len(".vtt")]
        base = code.split("-")[0]
        is_creator = code in creator
        rank = (0 if is_creator else 1, 2 if code.endswith("-orig") else (0 if code == base else 1),
                code)
        if base not in best or rank < best[base][0]:
            best[base] = (rank, p, is_creator)
    return ({b: v[1] for b, v in best.items()}, {b for b, v in best.items() if v[2]})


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
