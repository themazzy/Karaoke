"""Hand-made UltraStar charts from USDB (usdb.animux.de), the community database.

Searching and downloading need a (free) USDB account. The login comes from the
environment (USDB_USER, USDB_PASSWORD), set by the game from its settings, so it
never appears on a command line or in a log.

USDB has no API: this reads its web pages (search results table and the
"gettxt" text area). Charts are timed to some recording of the song, usually the
YouTube video named in the chart's #VIDEO tag; `align_offset` shifts a chart to
the recording actually imported by matching its notes against the sung pitch.
"""

from __future__ import annotations

import html
import http.cookiejar
import logging
import os
import re
import unicodedata
import urllib.parse
import urllib.request
from dataclasses import dataclass
from difflib import SequenceMatcher

import numpy as np

from . import __version__

log = logging.getLogger("karaoke_gen")

BASE_URL = "https://usdb.animux.de/"
LOGIN_INVALID = "Login or Password invalid"
NOT_LOGGED_IN = "You are not logged in"


class UsdbError(RuntimeError):
    pass


@dataclass
class UsdbHit:
    song_id: int
    artist: str
    title: str
    language: str = ""
    golden: bool = False
    rating: float = 0.0
    views: int = 0


def credentials() -> tuple[str, str] | None:
    user = os.environ.get("USDB_USER", "").strip()
    password = os.environ.get("USDB_PASSWORD", "")
    return (user, password) if user and password else None


class Client:
    def __init__(self, user: str, password: str, timeout: float = 20.0):
        self.user = user
        self._password = password
        self.timeout = timeout
        self._jar = http.cookiejar.CookieJar()
        self._opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self._jar))
        self._opener.addheaders = [("User-Agent", f"karaoke-gen/{__version__}")]
        self._logged_in = False

    def _post(self, params: dict, data: dict) -> str:
        url = BASE_URL + ("index.php?" + urllib.parse.urlencode(params) if params else "")
        body = urllib.parse.urlencode(data).encode()
        req = urllib.request.Request(url, data=body, headers={
            "Content-Type": "application/x-www-form-urlencoded"})
        with self._opener.open(req, timeout=self.timeout) as r:
            return decode_page(r.read(), r.headers.get_content_charset())

    def login(self) -> None:
        page = self._post({}, {"user": self.user, "pass": self._password, "login": "Login"})
        if LOGIN_INVALID in page:
            raise UsdbError("USDB login failed: check the username and password in Settings")
        self._logged_in = True

    def _page(self, params: dict, data: dict) -> str:
        if not self._logged_in:
            self.login()
        page = self._post(params, data)
        if NOT_LOGGED_IN in page:
            self.login()
            page = self._post(params, data)
            if NOT_LOGGED_IN in page:
                raise UsdbError("USDB did not accept the login")
        return page

    def search(self, artist: str = "", title: str = "", limit: int = 50) -> list[UsdbHit]:
        page = self._page({"link": "list"}, {
            "interpret": artist, "title": title, "details": "1", "limit": str(limit),
            "order": "rating", "ud": "desc"})
        return parse_list(page)

    def get_txt(self, song_id: int) -> str:
        page = self._page({"link": "gettxt", "id": str(int(song_id))}, {"wd": "1"})
        return parse_txt_page(page)


_ROW = re.compile(r'<tr[^>]*data-songid="(\d+)"[^>]*>(.*?)</tr>', re.S | re.I)
_CELL = re.compile(r"<td[^>]*>(.*?)</td>", re.S | re.I)
_TAG = re.compile(r"<[^>]+>")


def _text(cell: str) -> str:
    return fix_mojibake(html.unescape(_TAG.sub("", cell)).strip())


# A UTF-8 lead byte seen as Windows-1252 (Â Ã â) followed by a continuation
# byte seen the same way (\x80-\xbf, or the cp1252 letters those bytes become).
_MOJIBAKE = re.compile("[ÂÃâ][\u0080-¿ŒœŠšŸ"
                       "Žžƒˆ˜–-›€™]")


def decode_page(raw: bytes, charset: str | None) -> str:
    """USDB pages mix encodings: some are UTF-8, some Windows-1252 whatever
    the header says. Strict UTF-8 first, then the stated charset, then
    Windows-1252, which maps every byte (so an apostrophe never becomes �)."""
    for enc in ("utf-8", charset, "cp1252"):
        if not enc:
            continue
        try:
            return raw.decode(enc)
        except (UnicodeDecodeError, LookupError):
            continue
    return raw.decode("latin-1")


def fix_mojibake(text: str) -> str:
    """Repairs UTF-8 text that was decoded as Windows-1252 (e.g. "Donâ€™t").

    Some USDB listings arrive this way. Text without the telltale pairs, or
    that does not round-trip cleanly, is returned unchanged.
    """
    for _ in range(2):  # some titles were garbled twice
        if not _MOJIBAKE.search(text):
            break
        try:
            text = text.encode("cp1252").decode("utf-8")
        except (UnicodeEncodeError, UnicodeDecodeError):
            break
    return text


def parse_list(page: str) -> list[UsdbHit]:
    """Rows of the search results table.

    Columns: sample, cover, artist, title, genre, year, edition, golden notes,
    language, creator, rating (star images), views. Only the leading two are
    optional media cells, so the text columns are counted from the artist one:
    the first cell whose text is not empty and that is not media.
    """
    hits = []
    for song_id, row in _ROW.findall(page):
        cells = _CELL.findall(row)
        # Skip the sample and cover cells (audio/img only, no text).
        start = 0
        while start < len(cells) and not _text(cells[start]) and start < 2:
            start += 1
        texts = [_text(c) for c in cells[start:]]
        if len(texts) < 2:
            continue
        rating_cell = cells[start + 8] if len(cells) > start + 8 else ""
        stars = rating_cell.count("star.png") - rating_cell.count("half_star.png") \
            + 0.5 * rating_cell.count("half_star.png")
        views = texts[9] if len(texts) > 9 else "0"
        hits.append(UsdbHit(
            song_id=int(song_id), artist=texts[0], title=texts[1],
            language=texts[6] if len(texts) > 6 else "",
            golden=(texts[5].lower() in ("yes", "ja", "oui", "1")) if len(texts) > 5 else False,
            rating=float(stars),
            views=int(re.sub(r"\D", "", views) or 0),
        ))
    return hits


def parse_txt_page(page: str) -> str:
    m = re.search(r"<textarea[^>]*>(.*?)</textarea>", page, re.S | re.I)
    if not m:
        raise UsdbError("USDB chart page has no text area (layout changed?)")
    return html.unescape(m.group(1)).replace("\r\n", "\n")


def youtube_ids(txt: str) -> list[str]:
    """YouTube ids named in a chart's #VIDEO tag (e.g. "v=dQw4w9WgXcQ,co=...")."""
    m = re.search(r"^#VIDEO:(.*)$", txt, re.M | re.I)
    if not m:
        return []
    ids = []
    for part in m.group(1).split(","):
        key, _, value = part.strip().partition("=")
        if key.strip().lower() in ("v", "a") and value:
            value = value.strip()
            yt = re.search(r"(?:v=|youtu\.be/|embed/)([\w-]{11})", value)
            if yt:
                ids.append(yt.group(1))
            elif re.fullmatch(r"[\w-]{11}", value):
                ids.append(value)
    return ids


def header(txt: str, key: str) -> str:
    """A chart header value (#ARTIST, #TITLE, ...), "" when missing."""
    m = re.search(rf"^#{re.escape(key)}:(.*)$", txt, re.M | re.I)
    return m.group(1).strip() if m else ""


def search_text(client: Client, query: str, limit: int = 40) -> list[UsdbHit]:
    """Charts for what someone typed: "artist - title", or words of either.
    Best rated first."""
    q = " ".join(query.split())
    if not q:
        return []
    tries = []
    if " - " in q:
        a, t = q.split(" - ", 1)
        tries.append((a.strip(), t.strip()))
    tries += [("", q), (q, "")]
    # USDB mostly stores the typographic apostrophe; a typed ' would miss it.
    tries += [(a.replace("'", "’"), t.replace("'", "’"))
              for a, t in list(tries) if "'" in a + t]
    seen: dict[int, UsdbHit] = {}
    for a, t in tries:
        for h in client.search(a, t, limit):
            seen.setdefault(h.song_id, h)
    hits = sorted(seen.values(), key=lambda h: (h.rating, h.views), reverse=True)
    return hits[:limit]


# --- Matching a search result to the song being imported ---------------------

# Bracketed video-title noise. "(Live ...)" is kept: a live version is timed differently.
_NOISE = re.compile(r"\((?:feat|ft|with|prod)[^)]*\)|\[[^\]]*\]|\((?:official|lyric|video|audio|"
                    r"remaster|hd|4k)[^)]*\)", re.I)
_FEAT = re.compile(r"\s+(?:feat\.?|ft\.?|featuring|&|and|x|,)\s+.*$", re.I)


def norm(text: str) -> str:
    text = _NOISE.sub(" ", text or "")
    text = unicodedata.normalize("NFKD", text)
    text = "".join(c for c in text if not unicodedata.combining(c)).lower()
    text = "".join(c if c.isalnum() else " " for c in text)
    return " ".join(text.split())


def main_artist(artist: str) -> str:
    return _FEAT.sub("", (artist or "").strip())


def similarity(a: str, b: str) -> float:
    a, b = norm(a), norm(b)
    if not a or not b:
        return 0.0
    if a == b:
        return 1.0
    return SequenceMatcher(None, a, b).ratio()


def best_match(hits: list[UsdbHit], artist: str, title: str) -> UsdbHit | None:
    """The best-rated hit whose title and (main) artist match closely enough."""
    good = []
    for h in hits:
        t = similarity(h.title, title)
        a = max(similarity(h.artist, artist),
                similarity(main_artist(h.artist), main_artist(artist)))
        if t >= 0.85 and a >= 0.6:
            good.append((t + a, h.golden, h.rating, h.views, h))
    if not good:
        return None
    good.sort(key=lambda x: (round(x[0], 1), x[1], x[2], x[3]), reverse=True)
    return good[0][4]


def find(client: Client, artist: str, title: str) -> UsdbHit | None:
    """Searches by title (USDB matches substrings), then filters by artist."""
    queries = [(main_artist(artist), _NOISE.sub("", title).strip()),
               ("", _NOISE.sub("", title).strip())]
    seen: dict[int, UsdbHit] = {}
    for a, t in queries:
        if not t:
            continue
        for h in client.search(a, t):
            seen.setdefault(h.song_id, h)
        hit = best_match(list(seen.values()), artist, title)
        if hit:
            return hit
    return None


# --- Lining a chart up with the imported recording ----------------------------

def align_offset(notes: list[tuple[int, int, int, str]], hz: np.ndarray, conf: np.ndarray,
                 hop_ms: float, search_ms: int = 15000) -> tuple[int, float, float]:
    """Shift (ms) to add to every chart note so it matches the sung pitch.

    notes: (t_ms, d_ms, midi, type). The chart is compared with the vocal pitch
    curve of the imported recording on a 20 ms grid: for every shift, the share
    of note time where the voice is within a semitone of the note (any octave).
    Returns (shift, score at the shift, score with no shift).
    """
    if hop_ms <= 0 or not np.isfinite(hop_ms) or search_ms < 0:
        raise ValueError("hop_ms must be positive and search_ms must be nonnegative")
    if len(hz) != len(conf):
        raise ValueError("pitch and confidence must have the same length")
    if not len(hz):
        return 0, 0.0, 0.0
    step = 20.0
    idx = (np.arange(0, len(hz) * hop_ms, step) / hop_ms).astype(int)
    n = len(idx)
    voiced = (conf[idx] >= 0.5) & np.isfinite(hz[idx]) & (hz[idx] > 0)
    sung_midi = 69.0 + 12.0 * np.log2(hz[idx][voiced] / 440.0)
    # A bit per pitch class keeps simultaneous duet notes instead of allowing
    # the last singer's part to overwrite the other. Precompute the tolerance
    # once, rather than repeating pitch arithmetic for every candidate shift.
    sung = np.zeros(n, dtype=np.uint16)
    for chroma in range(12):
        distance = np.abs((sung_midi - chroma + 6) % 12 - 6)
        sung[voiced] |= (distance <= 1.0).astype(np.uint16) << chroma
    target = np.zeros(n + 2 * int(search_ms / step) + 1, dtype=np.uint16)
    pad = int(search_ms / step)
    for t, d, midi, typ in notes:
        if typ in ("freestyle", "rap"):
            continue
        a = pad + int(round(t / step))
        b = pad + int(round((t + d) / step))
        a, b = max(0, a), min(b, len(target))
        if a < b:
            target[a:b] |= np.uint16(1 << (midi % 12))
    total = np.count_nonzero(target)
    if total == 0:
        return 0, 0.0, 0.0

    def score(shift_steps: int) -> float:
        # Chart moved later by shift_steps: sung[k] compared with target[k + pad - shift].
        seg = target[pad - shift_steps: pad - shift_steps + n]
        return float(np.count_nonzero(seg & sung)) / total

    shifts = range(-pad, pad + 1)
    scores = np.array([score(s) for s in shifts])
    # Repeated notes can fit several shifts equally well; keep the smallest
    # correction rather than arbitrarily choosing the earliest candidate.
    best = min(np.flatnonzero(scores == scores.max()), key=lambda i: abs(shifts[i]))
    return int(round(shifts[best] * step)), float(scores[best]), float(scores[pad])
