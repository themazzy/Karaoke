"""JSON-lines progress on stdout, read by the game's import screen."""

from __future__ import annotations

import json
import logging
import sys
import time

log = logging.getLogger("karaoke_gen")

STEPS = ["download", "metadata", "usdb", "decode", "separate", "pitch", "lyrics", "align", "chart",
         "encode"]


class Progress:
    def __init__(self, json_mode: bool = True, stream=None):
        self.json_mode = json_mode
        self.stream = stream or sys.stdout
        self._t0 = time.monotonic()

    def _emit(self, payload: dict) -> None:
        payload["elapsed_s"] = round(time.monotonic() - self._t0, 2)
        level = {"error": logging.ERROR, "warning": logging.WARNING}.get(payload["event"],
                                                                           logging.INFO)
        log.log(level, "%s", json.dumps(payload, ensure_ascii=False))
        if self.json_mode:
            # ASCII JSON remains lossless after parsing and works even when a
            # Windows terminal/launcher supplies a legacy stdout code page.
            self.stream.write(json.dumps(payload, ensure_ascii=True) + "\n")
        else:
            label = payload.get("step", payload["event"])
            msg = payload.get("message", "")
            self.stream.write(f"[{payload['elapsed_s']:7.1f}s] {label}: {msg}\n")
        self.stream.flush()

    def step(self, step: str, message: str = "", cached: bool = False) -> None:
        idx = STEPS.index(step) if step in STEPS else -1
        self._emit({"event": "step", "step": step, "index": idx, "total": len(STEPS),
                    "message": message, "cached": cached})

    def info(self, message: str, **extra) -> None:
        self._emit({"event": "info", "message": message, **extra})

    def warn(self, message: str) -> None:
        self._emit({"event": "warning", "message": message})

    def done(self, song_dir: str, **extra) -> None:
        self._emit({"event": "done", "song_dir": song_dir, "message": song_dir, **extra})

    def error(self, message: str, **extra) -> None:
        self._emit({"event": "error", "message": message, **extra})
