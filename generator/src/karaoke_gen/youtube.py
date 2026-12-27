"""Downloading from YouTube with yt-dlp (personal use)."""

from __future__ import annotations

import json
import logging
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

log = logging.getLogger("karaoke_gen")


class YouTubeError(RuntimeError):
    """An actionable download/search failure, rather than an empty result."""


class AuthenticationRequired(YouTubeError):
    pass


@dataclass
class Download:
    media: Path
    info: dict
    subtitles: dict[str, Path]  # language -> .vtt path
    manual_subtitle_langs: set[str]  # creator-uploaded, not auto-generated
    thumbnail: Path | None = None  # cover for audio-only downloads


def is_url(source: str) -> bool:
    return bool(re.match(r"https?://", source))


_YT_ID = re.compile(
    r"(?:youtube\.com/(?:watch\?(?:.*&)?v=|shorts/|embed/|live/|v/)|youtu\.be/)"
    r"([A-Za-z0-9_-]{11})")


def video_key(url: str) -> str | None:
    """"youtube:<id>" for a YouTube video link in any of its forms, else None."""
    m = _YT_ID.search(url)
    return f"youtube:{m.group(1)}" if m else None


UPDATE_EVERY_S = 24 * 3600


def _standalone() -> Path | None:
    """The self-updating yt-dlp executable an installer bundles (KARAOKE_YTDLP)."""
    exe = os.environ.get("KARAOKE_YTDLP", "").strip()
    return Path(exe) if exe and Path(exe).is_file() else None


_updated = False


def _keep_current(exe: Path) -> None:
    """YouTube changes often and an old yt-dlp then fails, often with a
    sign-in or bot-check error. Update the bundled one at most once a day."""
    global _updated
    if _updated:
        return
    _updated = True
    stamp = exe.with_name(".yt-dlp-updated")
    try:
        if stamp.exists() and time.time() - stamp.stat().st_mtime < UPDATE_EVERY_S:
            return
        log.info("updating %s", exe)
        proc = subprocess.run([str(exe), "-U"], capture_output=True, text=True,
                              encoding="utf-8", errors="replace", timeout=120)
        log.info("yt-dlp -U: %s", (proc.stdout or proc.stderr).strip()[-500:])
        if proc.returncode == 0:
            stamp.touch()
    except (OSError, subprocess.SubprocessError) as e:
        log.warning("could not update yt-dlp: %s", e)


def _ytdlp_cmd() -> list[str]:
    """Prefer an installer's self-updating yt-dlp, then the one installed with
    karaoke-gen (it has the extras we pin), then one on PATH."""
    exe = _standalone()
    if exe is not None:
        _keep_current(exe)
        return [str(exe)]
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


def _base_args() -> list[str]:
    args = ["--no-playlist", "--no-progress", "--socket-timeout", "20", "--retries", "2"]
    # Node is supported but is not enabled by yt-dlp's defaults. Supply an
    # explicit path so both search and download use the detected runtime.
    for runtime in ("deno", "node"):
        executable = shutil.which(runtime)
        if executable:
            args += ["--js-runtimes", f"{runtime}:{executable}"]
            break
    cookies = os.environ.get("KARAOKE_YOUTUBE_COOKIES", "").strip()
    if cookies:
        path = Path(cookies).expanduser()
        if not path.is_file():
            raise YouTubeError("YouTube cookies file not found. Select an existing cookies.txt "
                               "in Settings → Importing → YouTube sign-in file, "
                               "or clear that field.")
        args += ["--cookies", str(path)]
        return args
    # Opt-in only: the sign-in of a browser the player chose in Settings.
    browser = os.environ.get("KARAOKE_YOUTUBE_BROWSER", "").strip().lower()
    if browser:
        if browser not in BROWSERS:
            raise YouTubeError(f"unknown browser {browser!r} for YouTube sign-in; "
                               f"use one of {', '.join(BROWSERS)}")
        args += ["--cookies-from-browser", browser]
    return args


# yt-dlp's --cookies-from-browser names.
BROWSERS = ("firefox", "edge", "chrome", "brave", "chromium", "opera", "vivaldi")


def _needs_sign_in(proc: subprocess.CompletedProcess) -> bool:
    lower = (proc.stderr or proc.stdout or "").casefold()
    return any(hint in lower for hint in
               ("not a bot", "sign in to confirm", "cookies are no longer valid"))


def _raise_failure(proc: subprocess.CompletedProcess, action: str) -> None:
    detail = (proc.stderr or proc.stdout or "unknown error").strip()
    lower = detail.casefold()
    browser = os.environ.get("KARAOKE_YOUTUBE_BROWSER", "").strip()
    if browser and any(hint in lower for hint in
                       ("cookie database", "failed to decrypt", "dpapi", "could not find",
                        "cookies from browser")):
        raise AuthenticationRequired(
            f"Could not read the YouTube sign-in from {browser.title()}. Close {browser.title()} "
            "completely and try again. Chrome and Edge on Windows often keep their sign-in "
            "locked: sign in to YouTube in Firefox and choose Firefox in "
            "Settings → Importing → Sign in with browser.")
    if any(hint in lower for hint in
           ("not a bot", "sign in to confirm", "cookies are no longer valid")):
        if browser and not os.environ.get("KARAOKE_YOUTUBE_COOKIES", "").strip():
            help_text = f"YouTube still asks to sign in. Open youtube.com in {browser.title()}, " \
                        "make sure you are signed in, play any video, then retry."
        elif os.environ.get("KARAOKE_YOUTUBE_COOKIES", "").strip():
            help_text = "YouTube rejected the saved sign-in. Export fresh YouTube cookies " \
                        "and select the new cookies.txt in " \
                        "Settings → Importing → YouTube sign-in file."
        else:
            help_text = "YouTube requires sign-in on this connection. Sign in to YouTube in " \
                        "Firefox and choose it in Settings → Importing → Sign in with browser, " \
                        "or select an exported YouTube cookies.txt there."
        raise AuthenticationRequired(help_text)
    if "429" in lower or "too many requests" in lower:
        raise YouTubeError("YouTube is temporarily limiting requests. Wait before retrying. "
                           "Repeated retries or switching videos will not fix this limit.")
    tail = "\n".join(detail.splitlines()[-6:])
    raise YouTubeError(f"{action} failed:\n{tail}")


# Tried in turn when YouTube answers with its bot check and no sign-in is
# configured: these player clients are often let through without one.
FALLBACK_CLIENTS = ("android_vr", "tv_simply", "mweb")


def _signed_in() -> bool:
    return bool(os.environ.get("KARAOKE_YOUTUBE_COOKIES", "").strip()
                or os.environ.get("KARAOKE_YOUTUBE_BROWSER", "").strip())


def _run_yt(cmd: list[str]) -> subprocess.CompletedProcess:
    """`_run`, retried with other YouTube player clients after a bot check."""
    proc = _run(cmd)
    if proc.returncode == 0 or not _needs_sign_in(proc) or _signed_in():
        return proc
    url = cmd[-1]
    for client in FALLBACK_CLIENTS:
        log.warning("YouTube asked to sign in; retrying as the %s client", client)
        retry = _run(cmd[:-1] + ["--extractor-args", f"youtube:player_client={client}", url])
        if retry.returncode == 0:
            return retry
        if not _needs_sign_in(retry):
            proc = retry
            break
    return proc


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
    proc = _run_yt(_ytdlp_cmd() + _base_args() + ["--skip-download",
                                "--print", "id", f"ytsearch1:{query}"])
    vid = (proc.stdout or "").strip().splitlines()
    if proc.returncode != 0:
        _raise_failure(proc, "YouTube search")
    if not vid or not re.fullmatch(r"[A-Za-z0-9_-]{11}", vid[0].strip()):
        return None
    return f"https://www.youtube.com/watch?v={vid[0].strip()}"


AUDIO_FORMAT = "bestaudio[ext=m4a]/140/bestaudio/b"


def download(url: str, workdir: Path, langs: tuple[str, ...] = ("cs", "en"),
             max_height: int = 1080, audio_only: bool = False) -> Download:
    """Video and audio, or only the audio stream (low-spec mode: one small
    download, no slow video encode, and YouTube rate-limits it less)."""
    workdir.mkdir(parents=True, exist_ok=True)
    _check_js_runtime()
    base = _ytdlp_cmd() + _base_args()
    out_tpl = str(workdir / "source.%(ext)s")
    if audio_only:
        proc = _run_yt(base + ["-f", AUDIO_FORMAT, "--write-info-json", "--write-thumbnail",
                            "--convert-thumbnails", "jpg", "-o", out_tpl, url])
    else:
        proc = _run_yt(base + [
            "-f", f"bv*[height<={max_height}]+ba/b",
            "--merge-output-format", "mkv",
            "--write-info-json",
            "-o", out_tpl,
            url,
        ])
    if proc.returncode != 0 and not audio_only and not _needs_sign_in(proc):
        # Video streams are rate-limited (HTTP 429) far more often than the
        # single audio stream; the song still works without a background video.
        log.warning("video download failed, trying audio only: %s",
                    (proc.stderr.strip().splitlines() or ["unknown error"])[-1])
        for f in workdir.glob("source.*"):
            f.unlink(missing_ok=True)
        proc = _run_yt(base + [
            "-f", AUDIO_FORMAT,
            "--write-info-json",
            "-o", out_tpl,
            url,
        ])
    if proc.returncode != 0:
        _raise_failure(proc, "YouTube download")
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
    thumb = workdir / "source.jpg"
    return Download(media=media, info=info, subtitles=subs, manual_subtitle_langs=manual,
                    thumbnail=thumb if thumb.is_file() else None)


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
