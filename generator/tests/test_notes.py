import numpy as np
from helpers import make_curve, midi_to_hz

from karaoke_gen.notes import TimedLine, TimedSyllable, build_notes, clean_midi


def test_one_note_per_syllable():
    curve = make_curve([(1000, 1400, 60), (1400, 1800, 62), (1800, 2600, 64)], 4000)
    line = TimedLine([TimedSyllable("Hvě", 1000, 1400), TimedSyllable("zdo ", 1400, 1800),
                      TimedSyllable("má", 1800, 2600)])
    lines = build_notes([line], curve)
    assert len(lines) == 1
    assert [(n.text, n.pitch) for n in lines[0].notes] == [("Hvě", 60), ("zdo ", 62), ("má", 64)]
    assert lines[0].notes[0].t == 1000 and lines[0].notes[-1].end == 2600


def test_melisma_splits_into_continuation_notes():
    curve = make_curve([(0, 300, 60), (300, 700, 65)], 1000)
    lines = build_notes([TimedLine([TimedSyllable("ah", 0, 700)])], curve)
    notes = lines[0].notes
    assert [(n.text, n.pitch) for n in notes] == [("ah", 60), ("~", 65)]
    assert notes[1].t == 300


def test_unvoiced_syllable_becomes_freestyle():
    curve = make_curve([(0, 400, 67)], 2000)
    lines = build_notes([TimedLine([TimedSyllable("la", 0, 400),
                                    TimedSyllable("shh", 1000, 1500)])], curve)
    assert [n.type for n in lines[0].notes] == ["normal", "freestyle"]
    assert lines[0].notes[1].pitch == 67


def test_short_octave_error_is_folded():
    curve = make_curve([(0, 1000, 60)], 1000)
    curve.hz[50:55] = midi_to_hz(72)  # 50 ms octave jump
    midi = clean_midi(curve)
    assert np.nanmax(np.abs(midi - 60)) < 0.5


def test_long_steady_notes_become_golden():
    segs = [(i * 500, i * 500 + 450, 60 + i % 5) for i in range(30)]
    segs.append((15000, 17000, 67))
    curve = make_curve(segs, 18000)
    sylls = [TimedSyllable(f"s{i} ", a, b) for i, (a, b, _) in enumerate(segs)]
    lines = build_notes([TimedLine(sylls)], curve)
    golden = [n for n in lines[0].notes if n.type == "golden"]
    assert golden and golden[0].t == 15000


def test_notes_never_overlap_across_lines():
    curve = make_curve([(1000, 4000, 60)], 5000)
    lines = [TimedLine([TimedSyllable("la ", 1000, 1600), TimedSyllable("la", 1500, 2200)]),
             TimedLine([TimedSyllable("da ", 2000, 2600), TimedSyllable("da", 1900, 3000)])]
    out = build_notes(lines, curve)
    notes = [n for line in out for n in line.notes]
    assert all(b.t >= a.end for a, b in zip(notes, notes[1:], strict=False))
    assert all(n.d > 0 for n in notes)
    assert out[1].start_ms == out[1].notes[0].t
