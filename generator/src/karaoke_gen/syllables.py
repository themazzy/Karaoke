"""Splitting lyrics into syllables, one per note.

Czech uses a rule-based splitter (vowel nuclei, diphthongs ou/au/eu, syllabic
r and l as in "vlk", "krk"). Other languages use Pyphen hyphenation with
1-letter minimums, which is close enough for karaoke.
"""

from __future__ import annotations

import re
from functools import lru_cache

CS_VOWELS = set("aáeéěiíoóuúůyýAÁEÉĚIÍOÓUÚŮYÝ")
CS_DIPHTHONGS = ("ou", "au", "eu")
_WORD_RE = re.compile(r"(\w[\w'’-]*)", re.UNICODE)


def _is_vowel(ch: str) -> bool:
    return ch in CS_VOWELS


def _cs_nuclei(word: str) -> list[tuple[int, int]]:
    """Return (start, end) index ranges of syllable nuclei in a Czech word."""
    low = word.lower()
    nuclei: list[tuple[int, int]] = []
    i = 0
    n = len(low)
    while i < n:
        ch = low[i]
        if _is_vowel(ch):
            if low[i : i + 2] in CS_DIPHTHONGS:
                nuclei.append((i, i + 2))
                i += 2
                continue
            nuclei.append((i, i + 1))
        elif ch in "rl":
            prev_cons = i > 0 and low[i - 1].isalpha() and not _is_vowel(low[i - 1])
            next_cons = i + 1 >= n or (low[i + 1].isalpha() and not _is_vowel(low[i + 1]))
            if prev_cons and next_cons:
                nuclei.append((i, i + 1))
        i += 1
    return nuclei


def split_czech(word: str) -> list[str]:
    nuclei = _cs_nuclei(word)
    if len(nuclei) <= 1:
        return [word]
    cuts = []
    for (_, a_end), (b_start, _) in zip(nuclei, nuclei[1:], strict=False):
        cluster = b_start - a_end
        if cluster <= 1:
            cuts.append(a_end)  # V-CV: the consonant opens the next syllable
        else:
            low = word.lower()
            # Keep "ch" together and keep common onsets (st, sk, pr, tr...) on the next syllable.
            cut = a_end + 1
            if low[a_end : a_end + 2] == "ch":
                cut = a_end + 2 if cluster > 2 else a_end
            elif cluster == 2 and low[a_end : b_start] in {"st", "sk", "sp", "šť", "zd", "zv"}:
                cut = a_end
            cuts.append(cut)
    parts = []
    prev = 0
    for c in cuts:
        parts.append(word[prev:c])
        prev = c
    parts.append(word[prev:])
    return [p for p in parts if p]


@lru_cache(maxsize=8)
def _pyphen(lang: str):
    try:
        import pyphen
    except ImportError:  # pragma: no cover - pyphen is a base dependency
        return None
    code = {"en": "en_US", "de": "de_DE", "sk": "sk_SK"}.get(lang, lang)
    if code not in pyphen.LANGUAGES:
        return None
    return pyphen.Pyphen(lang=code, left=1, right=1)


def split_word(word: str, lang: str) -> list[str]:
    if lang == "cs":
        return split_czech(word)
    dic = _pyphen(lang)
    if dic is None:
        return [word]
    return [p for p in dic.inserted(word, hyphen="\x00").split("\x00") if p]


def split_line(text: str, lang: str) -> list[list[str]]:
    """Split a lyric line into words, each a list of syllables. Punctuation
    stays attached to the neighbouring syllable; the last syllable of each
    word carries a trailing space except at the end of the line."""
    words: list[list[str]] = []
    tokens = text.split()
    for wi, token in enumerate(tokens):
        m = _WORD_RE.search(token)
        if not m:
            # Pure punctuation ("-", "...") attaches to the previous word.
            if words:
                words[-1][-1] = words[-1][-1] + token + " "
            continue
        lead, core, tail = token[: m.start()], m.group(1), token[m.end() :]
        sylls = split_word(core, lang) or [core]
        sylls[0] = lead + sylls[0]
        sylls[-1] = sylls[-1] + tail
        if wi < len(tokens) - 1:
            sylls[-1] += " "
        words.append(sylls)
    if words:
        words[-1][-1] = words[-1][-1].rstrip(" ")
    return words


def count_vowel_weight(syllable: str) -> float:
    """Relative sung length of a syllable, used to split a word's time span.
    Long Czech vowels (with čárka or kroužek) are sung longer."""
    long_v = sum(1 for ch in syllable if ch in "áéíóúůýÁÉÍÓÚŮÝ")
    return 1.0 + 0.5 * long_v + 0.05 * len(syllable.strip())
