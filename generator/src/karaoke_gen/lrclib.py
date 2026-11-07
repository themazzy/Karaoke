"""Client for LRCLIB (https://lrclib.net), a free lyrics database.

No API key is needed. The service asks clients to send an identifying
User-Agent and to honour Retry-After on HTTP 429.
"""

from __future__ import annotations

import json
import logging
import time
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


def find(track: str, artist: str, album: str | None = None,
         duration_s: float | None = None) -> LrclibResult | None:
    """`get`, then a search fallback filtered by duration."""
    hit = get(track, artist, album, duration_s)
    if hit and (hit.synced or hit.plain) and not hit.instrumental:
        return hit
    results = search(track=track, artist=artist) or search(query=f"{artist} {track}")
    best = best_match(results, duration_s)
    log.info("LRCLIB: %d search results, picked %s", len(results),
             f"{best.id} ({best.artist} - {best.track}, {best.duration_s}s)" if best else None)
    return best
