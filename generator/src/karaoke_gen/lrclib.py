"""Client for LRCLIB (https://lrclib.net), a free lyrics database.

No API key is needed. The service asks clients to send an identifying
User-Agent and to honour Retry-After on HTTP 429.
"""

from __future__ import annotations

import json
import logging
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass

from . import __version__

log = logging.getLogger("karaoke_gen")

BASE_URL = "https://lrclib.net"
USER_AGENT = f"karaoke-gen/{__version__} (https://github.com/themazzy/karaoke)"


@dataclass
class LrclibResult:
    id: int
    track: str
    artist: str
    album: str | None
    duration_s: float | None
    plain: str | None
    synced: str | None
    instrumental: bool


def _parse(item: dict) -> LrclibResult:
    return LrclibResult(
        id=int(item["id"]),
        track=item.get("trackName") or "",
        artist=item.get("artistName") or "",
        album=item.get("albumName"),
        duration_s=item.get("duration"),
        plain=item.get("plainLyrics"),
        synced=item.get("syncedLyrics"),
        instrumental=bool(item.get("instrumental")),
    )


def _request(path: str, params: dict, timeout: float = 15, retries: int = 2):
    query = urllib.parse.urlencode({k: v for k, v in params.items() if v not in (None, "")})
    req = urllib.request.Request(f"{BASE_URL}{path}?{query}", headers={"User-Agent": USER_AGENT})
    log.debug("LRCLIB GET %s?%s", path, query)
    for attempt in range(retries + 1):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            log.debug("LRCLIB HTTP %s for %s", e.code, path)
            if e.code == 404:
                return None
            if e.code == 429 and attempt < retries:
                time.sleep(float(e.headers.get("Retry-After", "5")))
                continue
            raise
    return None


def get(track: str, artist: str, album: str | None = None,
        duration_s: float | None = None) -> LrclibResult | None:
    """Exact lookup. Duration (seconds) makes the match much more reliable."""
    data = _request("/api/get", {
        "track_name": track,
        "artist_name": artist,
        "album_name": album,
        "duration": int(round(duration_s)) if duration_s else None,
    })
    return _parse(data) if data else None


def search(query: str | None = None, track: str | None = None,
           artist: str | None = None) -> list[LrclibResult]:
    data = _request("/api/search", {"q": query, "track_name": track, "artist_name": artist})
    return [_parse(d) for d in data or []]


def best_match(results: list[LrclibResult], duration_s: float | None,
               tolerance_s: float = 4.0) -> LrclibResult | None:
    """Prefer synced lyrics with a duration close to the audio's."""
    usable = [r for r in results if (r.synced or r.plain) and not r.instrumental]
    if duration_s:
        close = [r for r in usable
                 if r.duration_s is not None and abs(r.duration_s - duration_s) <= tolerance_s]
        usable = close or [r for r in usable if r.duration_s is None]
    usable.sort(key=lambda r: (r.synced is None,
                               abs((r.duration_s or 0) - (duration_s or 0))))
    return usable[0] if usable else None


def fold(text: str) -> str:
    """Without diacritics and case: "Kabát" and "kabat" compare equal."""
    text = unicodedata.normalize("NFKD", text)
    return "".join(c for c in text if not unicodedata.combining(c)).casefold().strip()


def _same_artist(a: str, b: str) -> bool:
    a, b = fold(a), fold(b)
    return bool(a and b) and (a in b or b in a)


def find(track: str, artist: str, album: str | None = None,
         duration_s: float | None = None, want_synced: bool = False) -> LrclibResult | None:
    """`get`, then search fallbacks filtered by duration.

    With `want_synced` (low-spec mode, which cannot time plain lyrics) a plain
    hit is not the end: more searches run, also without diacritics, and a
    synced version up to 20 s off the audio's length is accepted (a music video
    is often longer than the album track)."""
    hit = get(track, artist, album, duration_s)
    if hit and not hit.instrumental and (hit.synced or (hit.plain and not want_synced)):
        return hit
    results = search(track=track, artist=artist) or search(query=f"{artist} {track}")
    if want_synced and not any(r.synced for r in results):
        seen = {r.id for r in results}
        queries = [f"{artist} {track}", f"{fold(artist)} {fold(track)}", fold(track)]
        for q in dict.fromkeys(queries):
            for r in search(query=q):
                # A title-only search needs the artist to match.
                if r.id not in seen and (q != fold(track) or _same_artist(r.artist, artist)):
                    seen.add(r.id)
                    results.append(r)
            if any(r.synced for r in results):
                break
    best = best_match(results, duration_s)
    if want_synced and (best is None or not best.synced):
        synced = [r for r in results if r.synced and not r.instrumental]
        loose = best_match(synced, duration_s, tolerance_s=20.0)
        best = loose or best
    if best is None and hit and (hit.synced or hit.plain) and not hit.instrumental:
        best = hit
    log.info("LRCLIB: %d search results, picked %s", len(results),
             f"{best.id} ({best.artist} - {best.track}, {best.duration_s}s)" if best else None)
    return best
