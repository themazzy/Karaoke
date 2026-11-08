"""Streams extra microphones to the game.

Godot records from one input device at a time. When players' mics are on
different devices (a second jack, a USB adapter), the game starts
`karaoke-gen mic-stream` and gets the other devices from here: each stream is
one channel of one device, resampled to the game's analysis rate and sent as
small UDP packets to 127.0.0.1. The game does all the pitch work itself.

Packet: b"KM", stream index (u8), 0 (u8), sequence number (u32 LE), then
float32 LE samples (10 ms each). Status goes to stdout as JSON lines. The
helper exits when its stdin closes, i.e. when the game quits or stops it.
"""

from __future__ import annotations

import json
import socket
import struct
import sys
import threading

import numpy as np

MAGIC = b"KM"
HEADER = struct.Struct("<2sBBI")
CHANNELS = {"mix": 0, "left": 1, "right": 2}


def emit(event: str, **data) -> None:
    print(json.dumps({"event": event, **data}, ensure_ascii=False), flush=True)


def packet(stream: int, seq: int, samples: np.ndarray) -> bytes:
    return HEADER.pack(MAGIC, stream, 0, seq & 0xFFFFFFFF) + \
        np.asarray(samples, dtype="<f4").tobytes()


def parse_packet(data: bytes) -> tuple[int, int, np.ndarray]:
    magic, stream, _, seq = HEADER.unpack_from(data)
    if magic != MAGIC:
        raise ValueError("not a mic packet")
    return stream, seq, np.frombuffer(data, dtype="<f4", offset=HEADER.size)


def pick_channel(block: np.ndarray, channel: int) -> np.ndarray:
    """block: frames x channels. 0 = mix, 1 = left, 2 = right (mono: the one)."""
    if block.ndim == 1 or block.shape[1] == 1:
        return block.reshape(-1).astype(np.float32)
    if channel == 1:
        return block[:, 0].astype(np.float32)
    if channel == 2:
        return block[:, 1].astype(np.float32)
    return block[:, :2].mean(axis=1).astype(np.float32)


class Resampler:
    """Streaming resampler: box-filter average down to the rate, then linear.

    Keeps its position between blocks so the output is continuous.
    """

    def __init__(self, src_rate: float, dst_rate: float):
        self.step = src_rate / dst_rate
        self.pos = 0.0  # next output position, in input samples (relative to buffer)
        self.buf = np.zeros(0, dtype=np.float32)
        self.width = max(1, int(round(self.step)))

    def __call__(self, x: np.ndarray) -> np.ndarray:
        buf = np.concatenate([self.buf, x.astype(np.float32)])
        if self.width > 1:
            # Moving average over about one output period, against aliasing.
            k = np.ones(self.width, dtype=np.float32) / self.width
            smooth = np.convolve(buf, k, mode="full")[:len(buf)]
        else:
            smooth = buf
        n_out = int(max(0.0, (len(buf) - 1 - self.pos) / self.step)) + 1 \
            if len(buf) - 1 >= self.pos else 0
        if n_out <= 0:
            self.buf = buf
            return np.zeros(0, dtype=np.float32)
        t = self.pos + np.arange(n_out) * self.step
        i = np.floor(t).astype(int)
        frac = (t - i).astype(np.float32)
        j = np.minimum(i + 1, len(buf) - 1)
        out = smooth[i] * (1 - frac) + smooth[j] * frac
        next_pos = self.pos + n_out * self.step
        # Keep enough history for the filter and the next interpolation.
        keep_from = max(0, int(np.floor(next_pos)) - self.width)
        self.buf = buf[keep_from:]
        self.pos = next_pos - keep_from
        return out.astype(np.float32)


def match_device(name: str, devices: list[dict], hostapis: list[dict]) -> int | None:
    """Index of the input device the game calls `name` (Godot uses the Windows
    names, as WASAPI does; MME cuts them to 31 characters). None if not found;
    "" or "Default" means the system default input (-1)."""
    if name in ("", "Default"):
        return -1
    inputs = [(i, d) for i, d in enumerate(devices) if d.get("max_input_channels", 0) > 0]

    def api(d: dict) -> str:
        h = d.get("hostapi", -1)
        return hostapis[h]["name"] if 0 <= h < len(hostapis) else ""

    order = ("Windows WASAPI", "Windows DirectSound", "MME", "Windows WDM-KS")

    def rank(item):
        a = api(item[1])
        return order.index(a) if a in order else len(order)

    inputs.sort(key=rank)
    low = name.lower()
    for i, d in inputs:
        if d["name"] == name:
            return i
    for i, d in inputs:
        if d["name"].lower() == low:
            return i
    for i, d in inputs:
        n = d["name"].lower()
        if len(n) >= 20 and low.startswith(n):  # MME's truncated names
            return i
    for i, d in inputs:
        if low in d["name"].lower() or d["name"].lower() in low:
            return i
    return None


def parse_stream(spec: str) -> tuple[str, int]:
    """"<device name>|<mix|left|right>" -> (name, channel)."""
    name, _, ch = spec.rpartition("|")
    if not _:
        return spec, 0
    return name, CHANNELS.get(ch.strip().lower(), 0)


def run(specs: list[str], port: int, rate: float, host: str = "127.0.0.1") -> int:
    try:
        import sounddevice as sd
    except Exception as e:  # PortAudio missing (Linux without libportaudio2)
        emit("error", message=f"Cannot record extra mics: {e}")
        return 1
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    chunk = max(1, int(round(rate / 100.0)))  # 10 ms packets
    devices = [dict(d) for d in sd.query_devices()]
    hostapis = [dict(h) for h in sd.query_hostapis()]
    streams = []
    for idx, spec in enumerate(specs):
        name, channel = parse_stream(spec)
        dev = match_device(name, devices, hostapis)
        if dev is None:
            emit("error", stream=idx, message=f"Input device not found: {name}")
            continue
        dev_arg = None if dev < 0 else dev
        info = sd.query_devices(dev_arg, "input")
        sr = float(info["default_samplerate"])
        nch = max(1, min(2, int(info["max_input_channels"])))
        res = Resampler(sr, rate)
        state = {"seq": 0, "pending": np.zeros(0, dtype=np.float32)}

        def callback(indata, frames, t, status, idx=idx, channel=channel, res=res, state=state):
            x = res(pick_channel(indata, channel))
            buf = np.concatenate([state["pending"], x])
            n = len(buf) // chunk * chunk
            for k in range(0, n, chunk):
                sock.sendto(packet(idx, state["seq"], buf[k:k + chunk]), (host, port))
                state["seq"] += 1
            state["pending"] = buf[n:]

        try:
            st = sd.InputStream(device=dev_arg, channels=nch, samplerate=sr, dtype="float32",
                                blocksize=int(sr / 100), latency="low", callback=callback)
            st.start()
        except Exception as e:
            emit("error", stream=idx, message=f"Could not open {info['name']}: {e}")
            continue
        streams.append(st)
        emit("opened", stream=idx, device=info["name"], rate=sr, channels=nch,
             channel=channel)
    if not streams:
        emit("error", message="No microphone could be opened")
        return 1
    emit("ready", streams=len(streams))
    # Run until the game closes our stdin (or the process is killed).
    done = threading.Event()

    def watch_stdin():
        try:
            while sys.stdin.read(1):
                pass
        finally:
            done.set()

    threading.Thread(target=watch_stdin, daemon=True).start()
    done.wait()
    for st in streams:
        st.close()
    return 0
