import numpy as np

from karaoke_gen.notes import PitchCurve


def midi_to_hz(m):
    return 440.0 * 2 ** ((m - 69) / 12)


def make_curve(segments, total_ms, hop_ms=10.0):
    """segments: list of (start_ms, end_ms, midi) voiced regions."""
    n = int(total_ms / hop_ms)
    hz = np.zeros(n, dtype=np.float32)
    conf = np.zeros(n, dtype=np.float32)
    for a, b, m in segments:
        hz[int(a / hop_ms):int(b / hop_ms)] = midi_to_hz(m)
        conf[int(a / hop_ms):int(b / hop_ms)] = 0.95
    return PitchCurve(hop_ms, hz, conf)
