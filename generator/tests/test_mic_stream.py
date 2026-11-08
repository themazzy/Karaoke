import numpy as np

from karaoke_gen import cli
from karaoke_gen import mic_stream as ms


def test_packet_roundtrip():
    x = np.linspace(-1, 1, 160, dtype=np.float32)
    stream, seq, y = ms.parse_packet(ms.packet(3, 77, x))
    assert (stream, seq) == (3, 77) and np.allclose(x, y)


def test_pick_channel():
    block = np.array([[0.1, 0.5], [0.3, 0.7]], dtype=np.float32)
    assert np.allclose(ms.pick_channel(block, 1), [0.1, 0.3])
    assert np.allclose(ms.pick_channel(block, 2), [0.5, 0.7])
    assert np.allclose(ms.pick_channel(block, 0), [0.3, 0.5])
    mono = np.array([[0.2], [0.4]], dtype=np.float32)
    assert np.allclose(ms.pick_channel(mono, 2), [0.2, 0.4])


def test_resampler_keeps_pitch_and_continuity():
    src, dst = 48000.0, 16000.0
    t = np.arange(48000) / src
    x = np.sin(2 * np.pi * 330 * t).astype(np.float32)
    r = ms.Resampler(src, dst)
    out = np.concatenate([r(x[k:k + 480]) for k in range(0, len(x), 480)])
    assert abs(len(out) - 16000) <= 2
    # The tone is still 330 Hz: zero crossings per second.
    zc = np.count_nonzero(np.diff(np.signbit(out[100:-100]).astype(int)) != 0)
    assert abs(zc / 2 / ((len(out) - 200) / dst) - 330) < 3
    # No jumps at block borders.
    assert np.max(np.abs(np.diff(out))) < 2 * np.pi * 330 / dst * 1.2


def test_resampler_odd_ratio():
    r = ms.Resampler(44100.0, 14700.0)
    n = sum(len(r(np.zeros(441, dtype=np.float32))) for _ in range(100))
    assert abs(n - 14700) <= 2


def test_match_device():
    apis = [{"name": "MME"}, {"name": "Windows WASAPI"}]
    devs = [
        {"name": "Microphone (Realtek(R) Audio)", "hostapi": 0, "max_input_channels": 2},
        {"name": "Microphone (Realtek(R) Audio)", "hostapi": 1, "max_input_channels": 2},
        {"name": "Speakers (Realtek(R) Audio)", "hostapi": 1, "max_input_channels": 0},
        {"name": "Microphone (USB Audio Device", "hostapi": 0, "max_input_channels": 1},
    ]
    assert ms.match_device("Microphone (Realtek(R) Audio)", devs, apis) == 1  # WASAPI first
    assert ms.match_device("Microphone (USB Audio Device)", devs, apis) == 3  # MME cut the name
    assert ms.match_device("Default", devs, apis) == -1
    assert ms.match_device("Nothing", devs, apis) is None


def test_parse_stream_and_cli():
    assert ms.parse_stream("Line In (Realtek)|right") == ("Line In (Realtek)", 2)
    assert ms.parse_stream("Mic") == ("Mic", 0)
    args = cli.build_parser().parse_args(
        ["mic-stream", "--stream", "A|left", "--stream", "B|mix", "--port", "5000"])
    assert args.stream == ["A|left", "B|mix"] and args.port == 5000 and args.rate == 16000.0


class _FakeSD:
    """Stands in for sounddevice: one stereo device that plays a tone on the right."""

    def __init__(self):
        self.closed = 0

    def query_devices(self, dev=None, kind=None):
        d = {"name": "Line In (Realtek)", "hostapi": 0, "max_input_channels": 2,
             "default_samplerate": 48000.0}
        return d if dev is not None or kind else [d]

    def query_hostapis(self):
        return [{"name": "Windows WASAPI"}]

    def InputStream(self, callback, **kw):  # noqa: N802
        fake = self

        class S:
            def start(self):
                t = np.arange(4800) / 48000.0
                block = np.stack([np.zeros_like(t), np.sin(2 * np.pi * 440 * t)], 1)
                for k in range(0, 4800, 480):
                    callback(block[k:k + 480].astype(np.float32), 480, None, None)

            def close(self):
                fake.closed += 1
        return S()


def test_run_sends_the_chosen_channel(monkeypatch, capsys):
    import io
    import socket
    import sys

    fake = _FakeSD()
    monkeypatch.setitem(sys.modules, "sounddevice", fake)
    monkeypatch.setattr(sys, "stdin", io.StringIO(""))  # the game "closes" stdin at once
    rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rx.bind(("127.0.0.1", 0))
    rx.settimeout(1.0)
    assert ms.run(["Line In (Realtek)|right"], rx.getsockname()[1], 16000.0) == 0
    got = []
    while True:
        try:
            got.append(ms.parse_packet(rx.recv(4096)))
        except TimeoutError:
            break
    assert len(got) >= 9 and [g[1] for g in got] == list(range(len(got)))
    samples = np.concatenate([g[2] for g in got])
    assert np.max(np.abs(samples)) > 0.8  # the right channel's tone, not the silent left
    assert fake.closed == 1
    out = capsys.readouterr().out
    assert '"event": "opened"' in out and '"event": "ready"' in out
