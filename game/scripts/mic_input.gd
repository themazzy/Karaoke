class_name MicInput
extends Node
## Live pitch from a microphone on the PC. Records into a silent "Mic" bus
## through AudioEffectCapture, downsamples to 16 kHz and runs YIN every ~40 ms.
## The phone app (M3) will feed the same `pitch` values over Wi-Fi instead.

signal pitch_detected(midi: float, confidence: float)

const BUS := "Mic"
const RATE := 16000.0
const WINDOW := 1024  # 64 ms at 16 kHz
const HOP := 640  # one detection per 40 ms
const MIN_CONFIDENCE := 0.6

## Last detected MIDI pitch, NAN while silent or unclear.
var midi := NAN
var confidence := 0.0
## RMS of the last window, 0..1, for a level meter.
var level := 0.0
## Window length in ms; the detected pitch describes the middle of it.
var window_ms := WINDOW / RATE * 1000.0

var _capture: AudioEffectCapture
var _player: AudioStreamPlayer
var _buf := PackedFloat32Array()
var _since := 0
var _decim := 3
var _acc := 0.0
var _acc_n := 0


func _ready() -> void:
	var idx := AudioServer.get_bus_index(BUS)
	if idx < 0:
		AudioServer.add_bus()
		idx = AudioServer.bus_count - 1
		AudioServer.set_bus_name(idx, BUS)
		AudioServer.add_bus_effect(idx, AudioEffectCapture.new())
		# Keep the bus silent without muting it: effects run before the volume.
		AudioServer.set_bus_volume_db(idx, -80.0)
	for e in AudioServer.get_bus_effect_count(idx):
		if AudioServer.get_bus_effect(idx, e) is AudioEffectCapture:
			_capture = AudioServer.get_bus_effect(idx, e)
	_decim = maxi(1, int(round(AudioServer.get_mix_rate() / RATE)))
	_player = AudioStreamPlayer.new()
	_player.stream = AudioStreamMicrophone.new()
	_player.bus = BUS
	add_child(_player)
	_player.play()


func _exit_tree() -> void:
	if _player:
		_player.stop()


func _process(_delta: float) -> void:
	if _capture == null:
		return
	var frames := _capture.get_frames_available()
	if frames <= 0:
		return
	feed_stereo(_capture.get_buffer(frames))


func feed_stereo(frames: PackedVector2Array) -> void:
	## Mix to mono, decimate (box filter) and detect when a hop has filled.
	for f in frames:
		_acc += (f.x + f.y) * 0.5
		_acc_n += 1
		if _acc_n == _decim:
			_buf.append(_acc / _decim)
			_acc = 0.0
			_acc_n = 0
			_since += 1
	if _buf.size() > WINDOW * 2:
		_buf = _buf.slice(_buf.size() - WINDOW)
	if _since >= HOP and _buf.size() >= WINDOW:
		_since = 0
		var win := _buf.slice(_buf.size() - WINDOW)
		level = PitchDetector.rms(win)
		var r := PitchDetector.detect(win, AudioServer.get_mix_rate() / _decim)
		confidence = r.y
		midi = PitchDetector.hz_to_midi(r.x) if r.x > 0.0 and r.y >= MIN_CONFIDENCE else NAN
		pitch_detected.emit(midi, confidence)


static func input_devices() -> PackedStringArray:
	return AudioServer.get_input_device_list()
