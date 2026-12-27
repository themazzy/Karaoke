"""The import pipeline: source file or URL in, playable song folder out.

Every step caches its output in <song>/.cache, so re-running after a failure
or with a different option only redoes what is needed.
"""

from __future__ import annotations

import hashlib
import importlib.util
import json
import logging
import re
import shutil
import threading
import uuid
from dataclasses import dataclass, field, replace
from pathlib import Path

from . import (
    __version__,
    align,
    anchor,
    lrclib,
    lyrics_only,
    media,
    pitch,
    separate,
    ultrastar,
    usdb,
    youtube,
)
from .chart import SongMap, Track
from .lyrics_text import LyricLine, looks_czech, parse_lrc, parse_plain, parse_subtitles
from .notes import TimedLine, TimedSyllable, build_notes
from .progress import Progress

log = logging.getLogger("karaoke_gen")

# Bump these when timing changes so existing songs receive the correction on
# reimport while their decoded audio, stems and pitch remain cached.
ALIGNMENT_METHODS = {"whisperx": "whisperx-anchored-3", "voicing": "voicing-2"}


@dataclass
class ImportOptions:
    source: str
    out_dir: Path
    artist: str | None = None
    title: str | None = None
    lang: str | None = None
    lyrics_file: Path | None = None
    offline: bool = False
    separation_model: str | None = None
    pitch_method: str = "auto"  # auto | crepe | pyin
    aligner: str = "auto"  # auto | whisperx | voicing
    device: str | None = None  # None: cuda when available
    # Low-spec mode: no machine learning at all (no separation, pitch model or
    # speech recognition). Only songs with a hand-made USDB chart import; the
    # game plays the original mix.
    light: bool = False
    ultrastar: bool = True
    usdb: bool = True  # look for a hand-made chart on USDB first (needs a login)
    usdb_id: int | None = None  # use this USDB chart
    # Where lyrics may come from: auto (USDB chart, then LRCLIB, then YouTube
    # subtitles), or only one of usdb, lrclib, youtube. A lyrics file the user
    # gave (--lyrics, a sidecar .lrc/.txt) is always used.
    lyrics_source: str = "auto"
    force: set[str] = field(default_factory=set)  # step names to redo


@dataclass
class LyricsChoice:
    lines: list[LyricLine]
    source: str
    language: str | None = None  # known from the source (e.g. a subtitle track)


def safe_name(text: str) -> str:
    text = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "", text).strip(" .")
    return re.sub(r"\s+", " ", text)[:120] or "Unknown"


def _device(opt: ImportOptions) -> str:
    if opt.device:
        return opt.device
    return "cuda" if separate.gpu_available() else "cpu"


def _read_tags(path: Path) -> dict:
    try:
        from tinytag import TinyTag
    except ImportError:
        return {}
    try:
        tag = TinyTag.get(str(path), image=True)
    except Exception:
        return {}
    out = {"artist": tag.artist, "title": tag.title, "album": tag.album,
           "duration_s": tag.duration}
    other = getattr(tag, "other", {}) or {}
    lyr = other.get("lyrics")
    if isinstance(lyr, list):
        lyr = lyr[0] if lyr else None
    out["lyrics"] = lyr
    images = getattr(tag, "images", None)
    cover = getattr(images, "front_cover", None) if images else None
    out["cover"] = getattr(cover, "data", None)
    return {k: v for k, v in out.items() if v}


def run(opt: ImportOptions, progress: Progress | None = None) -> Path:
    p = progress or Progress()
    opt.out_dir.mkdir(parents=True, exist_ok=True)
    staging = opt.out_dir / ".incoming" / uuid.uuid4().hex[:8]
    staging.mkdir(parents=True)

    # 0. "usdb:<id>": a chart picked on USDB, with the video it was timed to.
    usdb_txt = None
    urls = [opt.source]
    m = re.fullmatch(r"usdb:(\d+)", opt.source.strip(), re.I)
    if m:
        opt, usdb_txt, urls = _from_usdb(opt, int(m.group(1)), p)
    if opt.lyrics_source in ("lrclib", "youtube") and not m:
        opt = replace(opt, usdb=False)  # the player chose another lyrics provider
    query = re.fullmatch(r"search:(.+)", opt.source.strip(), re.I | re.S)
    if query:
        # A song name: the first YouTube result for it (low-spec lyrics-only imports).
        opt, urls = _from_search(opt, query.group(1).strip())

    # 1. Source
    yt: youtube.Download | None = None
    if youtube.is_url(urls[0]) or urls[0].startswith("ytsearch:"):
        sub_langs = (opt.lang,) if opt.lang else ("cs", "en")
        for k, url in enumerate(urls):
            try:
                if url.startswith("ytsearch:"):
                    url = youtube.search_url(url[len("ytsearch:"):])
                    if url is None:
                        raise RuntimeError("nothing found on YouTube")
                p.step("download", url)
                yt = youtube.download(url, staging, langs=sub_langs, audio_only=opt.light)
                break
            except youtube.AuthenticationRequired:
                # Searching another video cannot resolve an account/bot check,
                # and would hide the useful authentication error from the game.
                raise
            except RuntimeError as e:
                if k + 1 == len(urls):
                    raise
                p.warn(f"could not download {url} ({e}); trying another video")
                for f in staging.iterdir():
                    f.unlink() if f.is_file() else shutil.rmtree(f, ignore_errors=True)
        if m or query:
            opt = replace(opt, source=yt.info.get("webpage_url") or url)
        src = yt.media
    else:
        src = Path(opt.source).expanduser().resolve()
        if not src.exists():
            raise FileNotFoundError(src)
        p.step("download", "local file", cached=True)

    # 2. Metadata
    p.step("metadata")
    tags = _read_tags(src) if not yt else {}
    if yt:
        a, t = youtube.guess_artist_title(yt.info)
        tags.update({"artist": a, "title": t, "duration_s": yt.info.get("duration"),
                     "album": yt.info.get("album")})
    artist = opt.artist or tags.get("artist") or "Unknown artist"
    title = opt.title or tags.get("title") or src.stem
    song_dir = opt.out_dir / safe_name(f"{artist} - {title}")
    new_song_dir = not song_dir.exists()
    cache = song_dir / ".cache"
    cache.mkdir(parents=True, exist_ok=True)
    for f in staging.iterdir():
        shutil.move(str(f), cache / f.name)
    shutil.rmtree(staging, ignore_errors=True)
    try:
        staging.parent.rmdir()  # only succeeds when no other import is running
    except OSError:
        pass
    if usdb_txt is not None:
        (cache / f"usdb_{opt.usdb_id}.txt").write_text(usdb_txt, encoding="utf-8")
    if yt:
        src = cache / yt.media.name
        yt.subtitles = {k: cache / v.name for k, v in yt.subtitles.items()}
        if yt.thumbnail is not None:
            yt.thumbnail = cache / yt.thumbnail.name
            tags.setdefault("cover", yt.thumbnail.read_bytes())
    p.info(f"{artist} - {title}", artist=artist, title=title)

    # 2b. A hand-made chart from USDB replaces lyrics, alignment and charting.
    usdb_chart, usdb_hit_id = _usdb_chart(opt, artist, title, cache, p, src)
    light_lyrics = None
    if opt.light and usdb_chart is None:
        # No chart: line-timed lyrics, shown in time but not scored.
        p.step("usdb", "no USDB chart; looking for timed lyrics")
        light_lyrics = find_lyrics(opt, src, tags, yt, tags.get("duration_s") or 0, p)
        if light_lyrics is None or not lyrics_only.is_timed(light_lyrics.lines):
            if new_song_dir and not (song_dir / "song.json").exists():
                shutil.rmtree(song_dir, ignore_errors=True)  # only the download we just made
            raise RuntimeError(_light_needs_usdb(opt, artist, title,
                                                 untimed=light_lyrics is not None))
        p.info(f"lyrics only, from {light_lyrics.source}: no USDB chart, so the song is "
               "shown with timed lyrics and not scored", lyrics_source=light_lyrics.source)

    # A redone step invalidates every step that consumes its output.
    upstream = {"separate": {"decode"}, "pitch": {"separate"}, "align": {"separate", "pitch"},
                "encode": {"decode", "separate"}, "video": {"decode"}}
    redone: set[str] = set()
    force = set(opt.force)

    def cached(step: str, *paths: Path) -> bool:
        if step in force or upstream.get(step, set()) & redone:
            return False
        return all(x.exists() for x in paths)

    def rerun(step: str) -> None:
        """Mark a step as redone and delete what every later step built from
        its old output, before the step replaces it. A run that fails after
        this point then cannot resume with a mix of old and new files."""
        redone.add(step)
        # The step's own old outputs go too: if it then fails, nothing is left
        # that a later run could mistake for a finished (or pre-metadata) cache.
        for later in {step} | _downstream(step, upstream):
            for name in STEP_OUTPUTS[later]:
                path = song_dir / name
                if path.is_file():
                    log.info("invalidating %s (depends on %s)", name, step)
                    path.unlink()

    # 3. Decode. A different recording under the same artist and title must
    # not reuse the old stems, so the cache remembers which source it came from.
    original_wav = cache / "original.wav"
    source_file = cache / "source.json"
    fingerprint = _fingerprint(src, opt.source)
    previous = (json.loads(source_file.read_text(encoding="utf-8"))
                if source_file.exists() else None)
    if previous is not None and not _same_source(previous, fingerprint):
        log.info("cached source %s, now %s", previous, fingerprint)
        p.warn("source differs from the cached import; redoing every step")
        force |= {"decode", "separate", "pitch", "align", "encode"}
        # Delete the old recording's outputs before recording the new source,
        # so an interrupted run can never resume with stale stems.
        _clear_outputs(song_dir)
    if cached("decode", original_wav):
        p.step("decode", cached=True)
    else:
        p.step("decode", "FFmpeg to 44.1 kHz WAV")
        rerun("decode")
        media.to_wav(src, original_wav)
    if previous != fingerprint:
        source_file.write_text(json.dumps(fingerprint), encoding="utf-8")
    duration_s = media.duration_s(original_wav)
    # The video needs only the source: encode it alongside the GPU steps.
    video_job = _start_video(src, song_dir, cached, force)
    log.info("source %s, fingerprint %s, duration %.1f s", src, fingerprint, duration_s)

    if opt.light:
        p.step("separate", "skipped (low-spec mode)", cached=True)
        p.step("pitch", "skipped (low-spec mode)", cached=True)
        if light_lyrics is not None:
            return _finish_lyrics_only(opt, p, light_lyrics, song_dir, src, yt, tags, artist,
                                       title, duration_s, original_wav, cached, force,
                                       video_job)
        mismatch = _usdb_recording_mismatch(usdb_chart, duration_s, None, opt.source)
        if mismatch:
            p.warn(f"USDB chart #{usdb_hit_id} may use another recording ({mismatch}); "
                   "low-spec mode cannot correct this, check the timing in the game")
        return _finish_usdb(opt, p, usdb_chart, usdb_hit_id, song_dir, src, yt, tags, artist,
                            title, duration_s, None, None, original_wav,
                            cache / "instrumental.wav", cache / "vocals.wav", cached, force,
                            video_job)

    # 4. Separate
    vocals_wav, inst_wav = cache / "vocals.wav", cache / "instrumental.wav"
    stems_meta = cache / "stems.json"
    sep_model = separate.resolve_model(opt.separation_model, _device(opt))
    if cached("separate", vocals_wav, inst_wav) and _method_ok(
            stems_meta, sep_model, legacy_ok=opt.separation_model is None):
        p.step("separate", cached=True)
    else:
        p.step("separate", sep_model)
        rerun("separate")
        stems_meta.unlink(missing_ok=True)
        separate.separate(original_wav, cache, sep_model, device=_device(opt))
        stems_meta.write_text(json.dumps({"method": sep_model}), encoding="utf-8")

    # 5. Pitch
    pitch_file, pitch_meta = cache / "vocals_pitch.f32", cache / "vocals_pitch.json"
    pitch_method = pitch.resolve_method(opt.pitch_method)
    if cached("pitch", pitch_file) and _method_ok(
            pitch_meta, pitch_method, legacy_ok=opt.pitch_method == "auto"):
        p.step("pitch", cached=True)
        curve = pitch.load(pitch_file)
    else:
        p.step("pitch", pitch_method)
        rerun("pitch")
        pitch_meta.unlink(missing_ok=True)
        curve = pitch.extract(vocals_wav, _device(opt), pitch_method)
        pitch.save(curve, pitch_file)
        pitch_meta.write_text(json.dumps({"method": pitch_method}), encoding="utf-8")

    if usdb_chart is not None:
        chart_notes = [(n.t, n.d, n.pitch, n.type)
                       for tr in usdb_chart.tracks for n in tr.notes()]
        chart_fit = usdb.align_offset(chart_notes, curve.hz, curve.confidence, curve.hop_ms)
        mismatch = _usdb_recording_mismatch(usdb_chart, duration_s, chart_fit, opt.source)
        if mismatch and opt.usdb_id is None:
            p.warn(f"USDB chart #{usdb_hit_id} does not fit this recording ({mismatch}); "
                   "generating lyrics and notes from this recording instead")
        else:
            if mismatch:
                p.warn(f"the selected USDB chart #{usdb_hit_id} may use another recording "
                       f"({mismatch}); keeping the chart you selected")
            return _finish_usdb(opt, p, usdb_chart, usdb_hit_id, song_dir, src, yt, tags, artist,
                                title, duration_s, curve, pitch_file, original_wav, inst_wav,
                                vocals_wav, cached, force, video_job, chart_fit)

    # 6. Lyrics
    p.step("lyrics")
    choice = find_lyrics(opt, src, tags, yt, duration_s, p)
    lang = opt.lang or (choice.language if choice else None) or tags.get("language")
    if choice is None:
        p.warn("no lyrics found; transcribing the vocals with Whisper, please check them")
        lines, lang = align.transcribe_whisperx(str(vocals_wav), lang, _device(opt))
        choice = LyricsChoice(lines, "whisper")
    lang = lang or ("cs" if looks_czech(" ".join(x.text for x in choice.lines)) else "en")
    p.info(f"lyrics from {choice.source}, {len(choice.lines)} lines, language {lang}",
           lyrics_source=choice.source, language=lang)
    (cache / "lyrics.json").write_text(json.dumps(
        {"source": choice.source, "language": lang,
         "lines": [x.__dict__ for x in choice.lines]}, ensure_ascii=False, indent=1),
        encoding="utf-8")

    # 7. Align
    align_file = cache / "alignment.json"
    key_text = "\n".join(f"{x.start_ms}|{x.end_ms}|{x.text}" for x in choice.lines)
    lyrics_key = hashlib.sha1(f"{lang}\n{key_text}".encode()).hexdigest()
    # The cache also records which aligner made it: asking for a different one,
    # or installing WhisperX after a fallback run, realigns.
    wanted = opt.aligner if opt.aligner != "auto" else (
        "whisperx" if _installed("whisperx") else "voicing")
    wanted = ALIGNMENT_METHODS[wanted]
    fit_file = cache / "lyrics_fit.json"
    timed = (_load_alignment(align_file, lyrics_key, wanted)
             if cached("align", align_file) else None)
    if timed is not None:
        p.step("align", cached=True)
        if fit_file.exists():
            fit_info = json.loads(fit_file.read_text(encoding="utf-8"))
            if fit_info.get("lyrics_key") == lyrics_key and fit_info.get("source"):
                choice = LyricsChoice(choice.lines, fit_info["source"])
    else:
        method = ALIGNMENT_METHODS["voicing"]
        fit_info = {}
        if opt.aligner in ("auto", "whisperx"):
            try:
                p.step("align", f"WhisperX ({lang})")
                windows = None
                if choice.source != "whisper":
                    try:
                        windows, choice, fit_info = _anchor_lyrics(
                            cache, vocals_wav, choice, lang, int(duration_s * 1000), opt, p)
                    except ImportError:
                        raise
                    except Exception as e:  # noqa: BLE001 - the lyrics' own times still work
                        log.exception("finding the sung lines failed")
                        p.warn(f"could not check where the lines are sung ({e}); "
                               "keeping the lyrics' own timing")
                timed = align.align_whisperx(str(vocals_wav), choice.lines, lang, _device(opt),
                                             int(duration_s * 1000), curve=curve,
                                             windows=windows)
                method = wanted
            except ImportError:
                if opt.aligner == "whisperx":
                    raise
                p.warn("WhisperX not installed; using voicing-based timing (less precise)")
        if timed is None:
            p.step("align", "voicing")
            timed = align.align_by_voicing(choice.lines, curve, lang)
        _save_alignment(align_file, timed, lyrics_key, method)
        fit_file.write_text(json.dumps({"lyrics_key": lyrics_key, "source": choice.source,
                                        **fit_info}), encoding="utf-8")

    # 8. Chart
    p.step("chart")
    voiced = float((curve.confidence >= 0.5).mean()) if len(curve.hz) else 0.0
    log.info("pitch curve: %d frames, %.0f%% voiced; alignment: %d lines, %d syllables",
             len(curve.hz), voiced * 100, len(timed), sum(len(t.syllables) for t in timed))
    lines = build_notes(timed, curve)
    if choice.lines and not lines:
        raise RuntimeError(f"alignment produced no notes for {len(choice.lines)} lyric lines "
                           f"(lyrics from {choice.source}); try --aligner or --lyrics")
    meta = {
        "title": title, "artist": artist, "album": tags.get("album"),
        "language": lang, "duration_ms": int(duration_s * 1000),
        "source": "youtube" if yt else "file", "lyrics_source": choice.source,
        "generator": f"karaoke-gen {__version__}",
    }
    fit_path = cache / "lyrics_fit.json"
    if fit_path.exists():
        fit = json.loads(fit_path.read_text(encoding="utf-8")).get("lyrics_fit")
        if fit is not None:
            meta["lyrics_fit"] = fit
    if yt:
        meta["url"] = yt.info.get("webpage_url", opt.source)

    # 9. Encode for the game
    audio, video = _encode(src, song_dir, original_wav, inst_wav, vocals_wav, cached, force, p,
                           video_job)
    _cover(song_dir, src, tags, video, duration_s, meta)

    song = SongMap(
        meta={k: v for k, v in meta.items() if v is not None},
        audio=audio,
        tracks=[Track("P1", lines)],
        pitch_curve={"file": f".cache/{pitch_file.name}", "hop_ms": curve.hop_ms,
                     "layout": "f32le hz,confidence"},
        video=video,
    )
    problems = song.validate()
    types: dict[str, int] = {}
    for n in song.tracks[0].notes():
        types[n.type] = types.get(n.type, 0) + 1
    log.info("chart: %d lines, note types %s", len(lines), types)
    for msg in problems[:10]:
        p.warn(msg)
    song.save(song_dir / "song.json")
    if opt.ultrastar:
        ultrastar.export(song, song_dir / "song.txt")
    notes = sum(len(x.notes) for x in lines)
    p.done(str(song_dir), lines=len(lines), notes=notes, problems=len(problems))
    return song_dir


class _Job:
    """A function running on its own thread; join() returns its result or raises."""

    def __init__(self, fn, *args):
        self._result = None
        self._error: BaseException | None = None
        self._thread = threading.Thread(target=self._run, args=(fn, *args), name="video")
        self._thread.start()

    def _run(self, fn, *args):
        try:
            self._result = fn(*args)
        except BaseException as e:  # noqa: BLE001 - re-raised in join()
            self._error = e

    def done(self) -> bool:
        return not self._thread.is_alive()

    def join(self):
        self._thread.join()
        if self._error is not None:
            raise self._error
        return self._result


def _start_video(src, song_dir, cached, force) -> _Job | None:
    """Starts the (slow, single-core) Theora encode in the background."""
    ogv = song_dir / "background.ogv"
    if not media.has_video(src) or ("encode" not in force and cached("video", ogv)):
        return None
    log.info("encoding the background video in the background")
    return _Job(media.to_theora, src, ogv)


def _encode(src, song_dir, original_wav, inst_wav, vocals_wav, cached, force, p,
            video_job: _Job | None = None):
    with_video = media.has_video(src)
    p.step("encode", "Ogg Vorbis stems" + (", Ogg Theora video" if with_video else ""))
    audio = {}
    for name, wav in (("original", original_wav), ("instrumental", inst_wav),
                      ("vocals", vocals_wav)):
        ogg = song_dir / f"{name}.ogg"
        if not cached("encode", ogg):
            if name != "original" and not wav.exists():
                continue  # low-spec mode separates nothing: the game plays the original
            media.to_ogg(wav, ogg)
        audio[name] = ogg.name
    audio["offset_ms"] = 0
    video = None
    if with_video:
        ogv = song_dir / "background.ogv"
        # The video depends only on the source, so redoing the stems does not
        # repeat this slow (single-threaded Theora) encode. It was usually
        # started right after decoding and has been running meanwhile.
        if video_job is not None:
            if not video_job.done():
                p.info("finishing the background video…")
            video_job.join()
        elif "encode" in force or not cached("video", ogv):
            media.to_theora(src, ogv)
        video = {"file": ogv.name, "offset_ms": 0}
    return audio, video


def _cover(song_dir, src, tags, video, duration_s, meta) -> None:
    cover = song_dir / "cover.jpg"
    if not cover.exists():
        if tags.get("cover"):
            cover.write_bytes(tags["cover"])
        elif video:
            media.video_thumbnail(src, cover, at_s=min(10.0, duration_s / 3))
        else:
            media.extract_cover(src, cover)
    if cover.exists():
        meta["cover"] = cover.name


def _from_usdb(opt: ImportOptions, song_id: int, p: Progress):
    """Options for importing USDB chart `song_id`, its text, and the videos to
    try: the ones its #VIDEO tag names (what it was timed to), then a search."""
    creds = usdb.credentials()
    if creds is None:
        raise usdb.UsdbError("a USDB chart needs the USDB login in Settings")
    p.step("download", f"USDB chart #{song_id}")
    txt = usdb.Client(*creds).get_txt(song_id)
    artist = opt.artist or usdb.header(txt, "ARTIST") or None
    title = opt.title or usdb.header(txt, "TITLE") or None
    urls = [f"https://www.youtube.com/watch?v={v}" for v in usdb.youtube_ids(txt)]
    if not urls:
        p.info("the chart names no video; searching YouTube for it")
        found = youtube.search_url(f"{artist or ''} {title or ''}".strip())
        if found is None:
            raise RuntimeError(f"no video found for USDB chart #{song_id}")
        urls = [found]
    else:
        # A video named by the chart may be gone: a search is the fallback.
        query = f"{artist or ''} {title or ''}".strip()
        if query:
            urls.append(f"ytsearch:{query}")
    opt = replace(opt, usdb=True, usdb_id=song_id, artist=artist, title=title)
    return opt, txt, urls


def _usdb_chart(opt: ImportOptions, artist: str, title: str, cache: Path, p: Progress,
                src: Path | None = None):
    """(SongMap from a USDB chart, its id) or (None, None) to generate one."""
    # Lyrics the user supplied (--lyrics or a sidecar .lrc/.txt) win over USDB.
    sidecar = src is not None and any(src.with_suffix(x).exists() for x in (".lrc", ".txt"))
    if not opt.usdb or opt.offline or opt.lyrics_file or sidecar:
        p.step("usdb", "skipped", cached=True)
        return None, None
    creds = usdb.credentials()
    if creds is None:
        p.step("usdb", "no USDB login in Settings; generating the chart", cached=True)
        return None, None
    p.step("usdb", f"looking for {artist} - {title}")
    try:
        client = usdb.Client(*creds)
        song_id = opt.usdb_id
        if song_id is None:
            hit = usdb.find(client, artist, title)
            if hit is None:
                p.info("no chart on USDB; generating one")
                return None, None
            song_id = hit.song_id
            p.info(f"USDB chart #{hit.song_id}: {hit.artist} - {hit.title}", usdb_id=hit.song_id)
        txt_file = cache / f"usdb_{song_id}.txt"
        if txt_file.exists():
            txt = txt_file.read_text(encoding="utf-8")
        else:
            txt = client.get_txt(song_id)
            txt_file.write_text(txt, encoding="utf-8")
        chart = ultrastar.parse(txt, title)
        if not any(t.lines for t in chart.tracks):
            p.warn(f"USDB chart #{song_id} has no notes; generating one")
            return None, None
        return chart, song_id
    except (usdb.UsdbError, OSError, ValueError) as e:
        p.warn(f"USDB lookup failed ({e}); generating the chart")
        return None, None


def _usdb_recording_mismatch(chart: SongMap, duration_s: float,
                             fit: tuple[int, float, float] | None, source: str) -> str | None:
    """Reject obvious recording/version mismatches in automatic chart lookup.

    A title/main-artist match does not distinguish a radio edit from an extended
    remix or a version with an extra singer. A constant shift cannot fix that.
    Explicitly selected charts are still kept, with this reason shown as a warning.
    `fit` None (low-spec mode, no pitch curve) checks only the length.
    """
    shift, best, unshifted = fit if fit is not None else (0, 1.0, 1.0)
    applied = shift if best >= 0.2 and best >= unshifted + 0.03 else 0
    duration_ms = int(duration_s * 1000)
    notes = [n for tr in chart.tracks for n in tr.notes()]
    total = sum(n.d for n in notes)
    outside = sum(n.d - max(0, min(duration_ms, n.end + applied) - max(0, n.t + applied))
                  for n in notes)
    if total and outside > max(2000, total * 0.05):
        return f"{outside / total:.0%} of its lyric time falls outside the audio"

    # An exact video ID is stronger evidence than a noisy separated pitch curve.
    video_tag = chart.meta.get("ultrastar_video_tag", "")
    original_videos = usdb.youtube_ids(f"#VIDEO:{video_tag}") if video_tag else []
    same_video = youtube.video_key(source) in {f"youtube:{vid}" for vid in original_videos}
    pitched_ms = sum(n.d for n in notes if n.type in ("normal", "golden"))
    if fit is not None and not same_video and pitched_ms >= 2000 and best < 0.4:
        return f"only {best:.0%} of pitched note time matches the singer"
    return None


def _finish_usdb(opt, p, chart: SongMap, song_id: int, song_dir: Path, src: Path, yt, tags,
                 artist: str, title: str, duration_s: float, curve, pitch_file: Path | None,
                 original_wav: Path, inst_wav: Path, vocals_wav: Path, cached, force,
                 video_job: _Job | None = None,
                 chart_fit: tuple[int, float, float] | None = None) -> Path:
    """Lines a USDB chart up with the imported recording and writes the song.
    `curve` None (low-spec mode) keeps the chart's own timing, which fits the
    video the chart names."""
    p.step("lyrics", f"from USDB chart #{song_id}", cached=True)
    if curve is None:
        p.step("align", "kept the chart's own timing (low-spec mode)", cached=True)
        applied = 0
    else:
        p.step("align", "matching the chart to this recording")
        notes = [(n.t, n.d, n.pitch, n.type) for tr in chart.tracks for n in tr.notes()]
        shift, best, unshifted = (chart_fit if chart_fit is not None else
                                 usdb.align_offset(notes, curve.hz, curve.confidence,
                                                   curve.hop_ms))
        if best >= 0.2 and best >= unshifted + 0.03:
            applied = shift
        else:
            applied = 0
        if best < 0.2:
            p.warn(f"the USDB chart matches this recording poorly ({best:.0%} of notes); "
                   "check the timing in the game")
        p.info(f"chart shifted by {applied} ms ({best:.0%} of note time matches the singer)",
               shift_ms=applied, match=round(best, 3))
    for tr in chart.tracks:
        for line in tr.lines:
            line.start_ms += applied
            line.end_ms += applied
            for n in line.notes:
                n.t += applied
    p.step("chart", f"{len(chart.tracks)} part(s) from USDB")
    lang = chart.meta.get("language", "")
    meta = {
        "title": chart.meta.get("title") or title, "artist": chart.meta.get("artist") or artist,
        "album": tags.get("album"), "language": _lang_code(lang),
        "duration_ms": int(duration_s * 1000),
        "source": "youtube" if yt else "file", "lyrics_source": f"usdb:{song_id}",
        "usdb_id": song_id, "generator": f"karaoke-gen {__version__}",
        "processing": "low-spec" if curve is None else None,
    }
    pitch_curve = None if curve is None else {
        "file": f".cache/{pitch_file.name}", "hop_ms": curve.hop_ms,
        "layout": "f32le hz,confidence"}
    return _write_song(opt, p, song_dir, src, yt, tags, duration_s, meta, chart.tracks,
                       pitch_curve, original_wav, inst_wav, vocals_wav, cached, force,
                       video_job)


def _finish_lyrics_only(opt, p, choice: LyricsChoice, song_dir: Path, src: Path, yt, tags,
                        artist: str, title: str, duration_s: float, original_wav: Path,
                        cached, force, video_job: _Job | None = None) -> Path:
    """Low-spec import without a USDB chart: timed lyrics as unscored notes."""
    lang = opt.lang or choice.language or tags.get("language") or (
        "cs" if looks_czech(" ".join(x.text for x in choice.lines)) else "en")
    p.step("lyrics", f"from {choice.source}", cached=True)
    p.step("align", f"kept the line timing from {choice.source} (low-spec mode)", cached=True)
    track = lyrics_only.build_track(choice.lines, lang, int(duration_s * 1000))
    if not track.lines:
        raise RuntimeError(f"the lyrics from {choice.source} have no usable timing")
    p.step("chart", f"{len(track.lines)} lyric lines, not scored")
    meta = {
        "title": title, "artist": artist, "album": tags.get("album"), "language": lang,
        "duration_ms": int(duration_s * 1000), "source": "youtube" if yt else "file",
        "lyrics_source": choice.source, "generator": f"karaoke-gen {__version__}",
        "processing": "low-spec", "lyrics_only": True,
    }
    cache = song_dir / ".cache"
    return _write_song(opt, p, song_dir, src, yt, tags, duration_s, meta, [track], None,
                       original_wav, cache / "instrumental.wav", cache / "vocals.wav", cached,
                       force, video_job)


def _write_song(opt, p, song_dir: Path, src: Path, yt, tags, duration_s: float, meta: dict,
                tracks, pitch_curve, original_wav: Path, inst_wav: Path, vocals_wav: Path,
                cached, force, video_job: _Job | None) -> Path:
    if yt:
        meta["url"] = yt.info.get("webpage_url", opt.source)
    audio, video = _encode(src, song_dir, original_wav, inst_wav, vocals_wav, cached, force, p,
                           video_job)
    _cover(song_dir, src, tags, video, duration_s, meta)
    song = SongMap(
        meta={k: v for k, v in meta.items() if v not in (None, "")},
        audio=audio, tracks=tracks, pitch_curve=pitch_curve, video=video,
    )
    problems = song.validate()
    for msg in problems[:10]:
        p.warn(msg)
    song.save(song_dir / "song.json")
    if opt.ultrastar:
        ultrastar.export(song, song_dir / "song.txt")
    lines = sum(len(t.lines) for t in song.tracks)
    notes_n = sum(len(t.notes()) for t in song.tracks)
    p.done(str(song_dir), lines=lines, notes=notes_n, problems=len(problems),
           parts=len(song.tracks))
    return song_dir


def _light_needs_usdb(opt: ImportOptions, artist: str, title: str,
                      untimed: bool = False) -> str:
    if _installed("audio_separator"):
        switch = ("or set Settings > Importing > Import processing to CPU or GPU to generate "
                  "a chart.")
    else:  # the low-spec install has no AI packages, so CPU or GPU cannot help
        switch = ("or put a timed .lrc lyrics file next to an audio file of the song and "
                  "import that file.")
    lyrics = ("only untimed lyrics were found" if untimed
              else "no timed lyrics were found on LRCLIB or YouTube")
    need = (f"Low-spec mode needs a USDB chart or timed lyrics, and for {artist} - {title} "
            f"{lyrics}")
    if opt.offline:
        return need + ". Go online, " + switch
    if opt.lyrics_source != "auto":
        return need + (". Set Settings > Importing > Lyrics from to Auto to try every "
                       "provider, ") + switch
    if not opt.usdb:
        return need + ". Turn USDB lookups on, " + switch
    if usdb.credentials() is None:
        return need + ". Add your USDB login in Settings > Importing, " + switch
    return need + ". Try another spelling of the artist and title, " + switch


def _from_search(opt: ImportOptions, query: str):
    """Options and the YouTube search for a song typed by name ("Artist - Title")."""
    artist, sep, title = query.partition(" - ")
    if sep and artist.strip() and title.strip():
        opt = replace(opt, artist=opt.artist or artist.strip(), title=opt.title or title.strip())
    return opt, [f"ytsearch:{query}"]


_LANGS = {"czech": "cs", "english": "en", "german": "de", "slovak": "sk", "polish": "pl",
          "french": "fr", "spanish": "es", "italian": "it", "japanese": "ja", "korean": "ko"}


def _lang_code(name: str) -> str:
    name = (name or "").strip()
    if len(name) == 2:
        return name.lower()
    first = name.split(",")[0].split("/")[0].strip().lower()
    return _LANGS.get(first, first[:2] if first else "")


# Files the generator writes; nothing else in a song folder is ever deleted.
GENERATED_FILES = ("song.json", "song.txt", "original.ogg", "instrumental.ogg", "vocals.ogg",
                   "background.ogv", "cover.jpg")
GENERATED_CACHE_FILES = ("original.wav", "vocals.wav", "instrumental.wav", "vocals_pitch.f32",
                         "vocals_pitch.json", "stems.json", "lyrics.json", "alignment.json",
                         "import.log")


# Outputs of each cached step, relative to the song folder.
STEP_OUTPUTS = {
    "decode": (".cache/original.wav",),
    "separate": (".cache/vocals.wav", ".cache/instrumental.wav", ".cache/stems.json"),
    "pitch": (".cache/vocals_pitch.f32", ".cache/vocals_pitch.json"),
    "align": (".cache/alignment.json", ".cache/asr.json", ".cache/lyrics_fit.json"),
    "encode": ("original.ogg", "instrumental.ogg", "vocals.ogg"),
    "video": ("background.ogv",),
}


def _downstream(step: str, upstream: dict[str, set[str]]) -> set[str]:
    """Every step that, directly or not, consumes `step`'s output."""
    out: set[str] = set()
    todo = [step]
    while todo:
        cur = todo.pop()
        for later, deps in upstream.items():
            if cur in deps and later not in out:
                out.add(later)
                todo.append(later)
    return out


def _stored_method(meta: Path) -> str | None:
    try:
        return json.loads(meta.read_text(encoding="utf-8")).get("method")
    except (OSError, ValueError, AttributeError):
        return None


def _method_ok(meta: Path, wanted: str, legacy_ok: bool) -> bool:
    """Whether a cached step was made by `wanted`. Caches from before the method
    was recorded are accepted for a default request (and stamped), so updating
    the generator does not redo every finished import."""
    stored = _stored_method(meta)
    if stored is None and legacy_ok:
        meta.write_text(json.dumps({"method": wanted}), encoding="utf-8")
        return True
    return stored == wanted


def _installed(module: str) -> bool:
    try:
        return importlib.util.find_spec(module) is not None
    except (ImportError, ValueError):
        return False


def _clear_outputs(song_dir: Path) -> None:
    """Remove a previous recording's generated outputs, leaving user files alone."""
    cache = song_dir / ".cache"
    for path in [*(song_dir / n for n in GENERATED_FILES),
                 *(cache / n for n in GENERATED_CACHE_FILES)]:
        if path.is_file():
            path.unlink()


def _fingerprint(src: Path, source: str) -> dict:
    """Identity of the imported recording: the URL for downloads, otherwise
    size plus a hash of the first and last MiB of the file (the whole file
    when it is 2 MiB or smaller)."""
    if youtube.is_url(source):
        vid = youtube.video_key(source)
        return {"url": source, "video": vid} if vid else {"url": source}
    h = hashlib.sha1()
    size = src.stat().st_size
    with src.open("rb") as f:
        h.update(f.read(1 << 20))
        if size > 2 << 20:
            f.seek(-(1 << 20), 2)
        # The rest of a small file, or the last MiB of a large one.
        h.update(f.read())
    return {"size": size, "sha1": h.hexdigest()}


def _same_source(previous: dict, now: dict) -> bool:
    """The same recording: equal fingerprints, or links to the same video
    (another URL form, tracking parameters, a playlist around it)."""
    if previous == now:
        return True
    a = previous.get("video") or (youtube.video_key(previous["url"]) if "url" in previous else None)
    return a is not None and a == now.get("video")


def find_lyrics(opt: ImportOptions, src: Path, tags: dict, yt, duration_s: float,
                p: Progress) -> LyricsChoice | None:
    """Lyrics sources in priority order; see docs/map-format.md."""
    # a) explicit file, b) sidecar next to the source
    candidates = [opt.lyrics_file] if opt.lyrics_file else []
    if not youtube.is_url(opt.source):
        candidates += [src.with_suffix(".lrc"), src.with_suffix(".txt")]
    for f in candidates:
        if f and f.exists():
            text = f.read_text(encoding="utf-8-sig", errors="replace")
            # Timestamped lyrics win whatever the extension; plain text otherwise.
            lines = parse_lrc(text) or parse_plain(text)
            if lines:
                return LyricsChoice(lines, f"file:{f.name}")
    # c) embedded tags
    if tags.get("lyrics"):
        lines = parse_lrc(tags["lyrics"]) or parse_plain(tags["lyrics"])
        if lines:
            return LyricsChoice(lines, "tags")
    # d) LRCLIB
    plain = None
    artist = opt.artist or tags.get("artist")
    title = opt.title or tags.get("title")
    if not opt.offline and artist and title and opt.lyrics_source in ("auto", "lrclib"):
        try:
            hit = lrclib.find(title, artist, tags.get("album"), duration_s,
                              want_synced=opt.light)
        except Exception as e:  # network trouble must not stop the import
            p.warn(f"LRCLIB lookup failed: {e}")
            hit = None
        if hit:
            if hit.synced:
                lines = parse_lrc(hit.synced)
                if lines:
                    return LyricsChoice(lines, f"lrclib:{hit.id}:synced")
            if hit.plain:
                lines = parse_plain(hit.plain)
                if lines:
                    plain = LyricsChoice(lines, f"lrclib:{hit.id}:plain")
                    if not opt.light:
                        return plain
                    # Low-spec cannot time plain lyrics: YouTube subtitles may be timed.
    # e) YouTube creator subtitles, then auto captions
    if yt and yt.subtitles and opt.lyrics_source in ("auto", "youtube"):
        # With an explicit --lang, captions in another language would be aligned
        # with the wrong model, so only that language is considered.
        candidates = [k for k in yt.subtitles if not opt.lang or k == opt.lang]
        order = sorted(candidates, key=lambda k: (k not in yt.manual_subtitle_langs,
                                                  k != (opt.lang or "cs"), k != "en"))
        for lang in order:
            lines = parse_subtitles(yt.subtitles[lang].read_text(encoding="utf-8-sig"))
            if lines:
                kind = "manual" if lang in yt.manual_subtitle_langs else "auto"
                return LyricsChoice(lines, f"youtube-subs:{lang}:{kind}", language=lang)
    return plain


def _save_alignment(path: Path, timed: list[TimedLine], key: str, method: str) -> None:
    lines = [[[s.text, s.start_ms, s.end_ms] for s in line.syllables] for line in timed]
    tmp = path.with_name(path.name + ".part")
    data = {"lyrics_key": key, "method": method, "lines": lines}
    tmp.write_text(json.dumps(data, ensure_ascii=False),
                   encoding="utf-8")
    tmp.replace(path)


def _anchor_lyrics(cache: Path, vocals_wav: Path, choice, lang: str, duration_ms: int,
                   opt, p):
    """Finds where each lyric line is sung by matching the lyrics against a
    transcription of the vocals. Returns (windows or None, the lyrics to use,
    fit info for the meta). Lyrics that hardly fit the recording are replaced
    by the transcription."""
    asr_file = cache / "asr.json"
    asr = None
    if asr_file.exists():
        data = json.loads(asr_file.read_text(encoding="utf-8"))
        if data.get("language") == lang:
            asr = data
    if asr is None:
        p.info("listening to the vocals to find where each line is sung")
        words, lines, _ = align.transcribe_words(str(vocals_wav), lang, _device(opt))
        asr = {"language": lang, "words": words,
               "lines": [x.__dict__ for x in lines]}
        asr_file.write_text(json.dumps(asr, ensure_ascii=False), encoding="utf-8")
    # Lyrics partly in another language (Korean verses): listen for that too.
    extra = asr.setdefault("extra", {})
    for other in anchor.other_languages(choice.lines, lang):
        if other not in extra:
            p.info(f"some lines are in another language ({other}); listening for those too")
            extra[other], _, _ = align.transcribe_words(str(vocals_wav), other, _device(opt))
            asr_file.write_text(json.dumps(asr, ensure_ascii=False), encoding="utf-8")
    heard = [w for ws in [asr["words"], *extra.values()] for w in ws]
    heard.sort(key=lambda w: (w["start_ms"], w["end_ms"]))
    words = [anchor.AsrWord(w["text"], int(w["start_ms"]), int(w["end_ms"])) for w in heard]
    if not words:
        p.warn("no words heard in the vocals; keeping the lyrics' own timing")
        return None, choice, {}
    w = anchor.line_windows(choice.lines, words, duration_ms)
    fit = round(w.confidence, 2)
    log.info("lyrics fit: %.0f%% of the words heard, %d of %d lines matched",
             fit * 100, w.matched_lines, len(choice.lines))
    if w.confidence < 0.25 and asr["lines"]:
        p.warn(f"only {fit:.0%} of the lyrics from {choice.source} are sung in this recording; "
               "using a transcription of the vocals instead, please check it")
        lines = [LyricLine(x["text"], x.get("start_ms"), x.get("end_ms")) for x in asr["lines"]]
        return None, LyricsChoice(lines, "whisper"), {"lyrics_fit": fit}
    if w.confidence < 0.6:
        p.warn(f"only {fit:.0%} of the lyrics were heard in this recording: some lines may "
               "belong to another version of the song")
    dropped = sum(1 for x in w.windows if x is None)
    if dropped:
        p.warn(f"{dropped} lyric line(s) are not sung in this recording and were left out")
    return w.windows, choice, {"lyrics_fit": fit}


def _load_alignment(path: Path, key: str, method: str) -> list[TimedLine] | None:
    """Cached alignment, or None when it was made for other lyrics or by another aligner."""
    data = json.loads(path.read_text(encoding="utf-8"))
    if (not isinstance(data, dict) or data.get("lyrics_key") != key
            or data.get("method") != method):
        return None
    return [TimedLine([TimedSyllable(t, int(a), int(b)) for t, a, b in line])
            for line in data["lines"]]
