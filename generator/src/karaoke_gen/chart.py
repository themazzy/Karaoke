"""The song map (song.json) data model, format version 1.

Times are integer milliseconds from the start of the audio. Pitches are MIDI
note numbers. See docs/map-format.md for the full specification.
"""

from __future__ import annotations

import json
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

FORMAT_NAME = "karaoke-map"
FORMAT_VERSION = 1
NOTE_TYPES = ("normal", "golden", "freestyle", "rap")


@dataclass
class Note:
    t: int  # start, ms
    d: int  # duration, ms
    pitch: int  # MIDI note number
    text: str  # syllable; a trailing space ends a word; "~" continues the previous syllable
    type: str = "normal"

    @property
    def end(self) -> int:
        return self.t + self.d


@dataclass
class Line:
    start_ms: int
    end_ms: int
    notes: list[Note] = field(default_factory=list)

    @property
    def text(self) -> str:
        return "".join(n.text for n in self.notes if n.text != "~").strip()


@dataclass
class Track:
    singer: str = "P1"
    lines: list[Line] = field(default_factory=list)

    def notes(self) -> list[Note]:
        return [n for line in self.lines for n in line.notes]


@dataclass
class SongMap:
    meta: dict[str, Any]
    audio: dict[str, Any]
    tracks: list[Track]
    pitch_curve: dict[str, Any] | None = None
    video: dict[str, Any] | None = None

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {
            "format": FORMAT_NAME,
            "version": FORMAT_VERSION,
            "meta": self.meta,
            "audio": self.audio,
            "tracks": [asdict(t) for t in self.tracks],
        }
        if self.video:
            out["video"] = self.video
        if self.pitch_curve:
            out["pitch_curve"] = self.pitch_curve
        return out

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> SongMap:
        if data.get("format") != FORMAT_NAME:
            raise ValueError(f"not a {FORMAT_NAME} file")
        if int(data.get("version", 0)) > FORMAT_VERSION:
            raise ValueError(f"song.json version {data['version']} is newer than supported")
        tracks = [
            Track(
                singer=t.get("singer", "P1"),
                lines=[
                    Line(
                        start_ms=int(line["start_ms"]),
                        end_ms=int(line["end_ms"]),
                        notes=[Note(**n) for n in line["notes"]],
                    )
                    for line in t["lines"]
                ],
            )
            for t in data["tracks"]
        ]
        return cls(
            meta=data.get("meta", {}),
            audio=data.get("audio", {}),
            tracks=tracks,
            pitch_curve=data.get("pitch_curve"),
            video=data.get("video"),
        )

    def save(self, path: Path) -> None:
        path.write_text(json.dumps(self.to_dict(), ensure_ascii=False, indent=2), encoding="utf-8")

    @classmethod
    def load(cls, path: Path) -> SongMap:
        return cls.from_dict(json.loads(path.read_text(encoding="utf-8")))

    def validate(self) -> list[str]:
        """Return a list of problems; empty means the map is playable."""
        problems: list[str] = []
        for ti, track in enumerate(self.tracks):
            prev_end = -1
            for li, line in enumerate(track.lines):
                if not line.notes:
                    problems.append(f"track {ti} line {li}: no notes")
                for note in line.notes:
                    if note.type not in NOTE_TYPES:
                        problems.append(f"track {ti} line {li}: bad note type {note.type!r}")
                    if note.d <= 0:
                        problems.append(f"track {ti} line {li}: note at {note.t} ms has no length")
                    if note.t < prev_end:
                        problems.append(f"track {ti} line {li}: note at {note.t} ms overlaps")
                    if not 0 <= note.pitch <= 127:
                        problems.append(f"track {ti} line {li}: pitch {note.pitch} out of range")
                    prev_end = note.end
        return problems
