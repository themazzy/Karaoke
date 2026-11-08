class_name MicInput
extends Node
## Live pitch from a microphone on the PC, plus the voice processing around it.
##
## Signal path (the "Mic" bus):  mic -> low-cut -> capture -> reverb -> bus volume
##   - the capture feeds pitch detection (16 kHz, YIN every ~40 ms);
##   - the bus volume is the "hear yourself" level, -80 dB while monitoring is off.
## The game's own music is routed through the "Music" bus, whose capture is the
## reference for bleed removal: what the speakers play is found in the mic signal
## (delay and gain estimated live) and subtracted before the pitch is detected.
## The phone app (M3) will feed the same `pitch` values over Wi-Fi instead.

signal pitch_detected(midi: float, confidence: float)

const BUS := "Mic"
const MUSIC_BUS := "Music"
const RATE := 16000.0
const WINDOW := 1024  # 64 ms at 16 kHz
const HOP := 640  # one detection per 40 ms
const MIN_CONFIDENCE := 0.6
const LOW_CUT_HZ := 90.0
## Bleed removal: speaker-to-mic delays searched, and the envelope block size.
const MAX_LAG_MS := 500.0
const BLOCK := 160  # 10 ms
const ENV_SECONDS := 4.0
## Share of the mic signal explained by the speakers above which it counts as silence.
const BLEED_SILENCE := 0.75

## Last detected MIDI pitch, NAN while silent or unclear.
var midi := NAN
var confidence := 0.0
## RMS of the last window, 0..1, for a level meter (before bleed removal).
var level := 0.0
## Share of the last window that was speaker sound (0..1), for diagnostics.
var bleed := 0.0
## Window length in ms; the detected pitch describes the middle of it.
var window_ms := WINDOW / RATE * 1000.0
## Quieter than this RMS counts as silence (noise gate).
var gate_rms := 0.01
## Subtract the game's music from the mic before detecting.
var remove_bleed := true

var _capture: AudioEffectCapture
var _ref_capture: AudioEffectCapture
var _reverb: AudioEffectReverb
var _player: AudioStreamPlayer
var _buf := PackedFloat32Array()
var _ref := PackedFloat32Array()
var _since := 0
var _decim := 3
var _acc := 0.0
var _acc_n := 0
var _ref_acc := 0.0
var _ref_acc_n := 0
# Bleed removal state: 10 ms energy envelopes of mic and reference.
var _env_mic := PackedFloat32Array()
var _env_ref := PackedFloat32Array()
var _blk_mic := 0.0
var _blk_ref := 0.0
var _blk_n := 0
var _blk_ref_n := 0
var _lag := -1  # samples at 16 kHz, -1 = unknown
var _lag_check := 0
var _monitor_db := -80.0
# The DSP runs on a worker thread so the game's frames stay smooth.
var _threaded := false
var _thread: Thread
var _sem := Semaphore.new()
var _qlock := Mutex.new()
var _q_mic := PackedVector2Array()
var _q_ref := PackedVector2Array()
var _quit := false


func _ready() -> void:
	_setup_buses()
	_decim = maxi(1, int(round(AudioServer.get_mix_rate() / RATE)))
	apply_settings()
	_player = AudioStreamPlayer.new()
	_player.stream = AudioStreamMicrophone.new()
	_player.bus = BUS
	add_child(_player)
	_player.play()
	_threaded = true
	_thread = Thread.new()
	_thread.start(_worker)


func _setup_buses() -> void:
	var idx := _bus(BUS)
	while AudioServer.get_bus_effect_count(idx) > 0:
		AudioServer.remove_bus_effect(idx, 0)
	var hp := AudioEffectHighPassFilter.new()
	hp.cutoff_hz = LOW_CUT_HZ
	AudioServer.add_bus_effect(idx, hp)
	_capture = AudioEffectCapture.new()
	AudioServer.add_bus_effect(idx, _capture)
	_reverb = AudioEffectReverb.new()
	_reverb.room_size = 0.55
	_reverb.damping = 0.6
	_reverb.spread = 0.8
	AudioServer.add_bus_effect(idx, _reverb)
	# Effects run before the bus volume, so -80 dB keeps the capture working
	# while nothing reaches the speakers.
	AudioServer.set_bus_volume_db(idx, -80.0)
	var m := _bus(MUSIC_BUS)
	while AudioServer.get_bus_effect_count(m) > 0:
		AudioServer.remove_bus_effect(m, 0)
	_ref_capture = AudioEffectCapture.new()
	AudioServer.add_bus_effect(m, _ref_capture)


static func _bus(bus_name: String) -> int:
	var idx := AudioServer.get_bus_index(bus_name)
	if idx < 0:
		AudioServer.add_bus()
		idx = AudioServer.bus_count - 1
		AudioServer.set_bus_name(idx, bus_name)
		AudioServer.set_bus_send(idx, "Master")
	return idx


func apply_settings() -> void:
	## Reads gate, bleed removal and monitoring levels from Settings.
	var s = get_node_or_null("/root/Settings")
	if s == null:
		return
	gate_rms = db_to_linear(float(s.mic_gate_db))
	remove_bleed = s.remove_bleed
	_monitor_db = linear_to_db(maxf(s.monitor_volume / 100.0, 0.0001)) if s.monitor else -80.0
	if _reverb:
		var wet: float = s.monitor_reverb / 100.0
		_reverb.wet = wet * 0.6
		_reverb.dry = 1.0 - wet * 0.3


func set_monitoring(on: bool) -> void:
	## Hear yourself through the speakers (sing screen only).
	var idx := AudioServer.get_bus_index(BUS)
	if idx >= 0:
		AudioServer.set_bus_volume_db(idx, _monitor_db if on else -80.0)


func _exit_tree() -> void:
	set_monitoring(false)
	if _player:
		_player.stop()
	if _thread and _thread.is_started():
		_quit = true
		_sem.post()
		_thread.wait_to_finish()


func _process(_delta: float) -> void:
	if _capture == null:
		return
	# Reference first: it is what the speakers got, so it must not lag the mic.
	var ref := PackedVector2Array()
	if _ref_capture and _ref_capture.get_frames_available() > 0:
		ref = _ref_capture.get_buffer(_ref_capture.get_frames_available())
	var frames := _capture.get_frames_available()
	var m := _capture.get_buffer(frames) if frames > 0 else PackedVector2Array()
	if ref.is_empty() and m.is_empty():
		return
	_qlock.lock()
	_q_ref.append_array(ref)
	_q_mic.append_array(m)
	_qlock.unlock()
	_sem.post()


func _worker() -> void:
	while true:
		_sem.wait()
		if _quit:
			return
		_qlock.lock()
		var ref := _q_ref
		var m := _q_mic
		_q_ref = PackedVector2Array()
		_q_mic = PackedVector2Array()
		_qlock.unlock()
		if not ref.is_empty():
			feed_reference(ref)
		if not m.is_empty():
			feed_stereo(m)


func feed_reference(frames: PackedVector2Array) -> void:
	## The game's own output (music and guide vocal), decimated like the mic.
	for f in frames:
		_ref_acc += (f.x + f.y) * 0.5
		_ref_acc_n += 1
		if _ref_acc_n == _decim:
			var r := _ref_acc / _decim
			_ref.append(r)
			_ref_acc = 0.0
			_ref_acc_n = 0
			_blk_ref += r * r
			_blk_ref_n += 1
			if _blk_ref_n == BLOCK:
				_env_ref.append(sqrt(_blk_ref / BLOCK))
				_blk_ref = 0.0
				_blk_ref_n = 0
				var max_blocks := int(ENV_SECONDS * 100.0)
				if _env_ref.size() > max_blocks:
					_env_ref = _env_ref.slice(_env_ref.size() - max_blocks)
	var keep := WINDOW + int(MAX_LAG_MS / 1000.0 * RATE) + 2 * WINDOW
	if _ref.size() > keep * 2:
		_ref = _ref.slice(_ref.size() - keep)


func feed_stereo(frames: PackedVector2Array) -> void:
	## Mix to mono, decimate (box filter) and detect when a hop has filled.
	for f in frames:
		_acc += (f.x + f.y) * 0.5
		_acc_n += 1
		if _acc_n == _decim:
			var x := _acc / _decim
			_buf.append(x)
			_acc = 0.0
			_acc_n = 0
			_since += 1
			_envelope(x)
	if _buf.size() > WINDOW * 2:
		_buf = _buf.slice(_buf.size() - WINDOW)
	if _since >= HOP and _buf.size() >= WINDOW:
		_since = 0
		var win := _buf.slice(_buf.size() - WINDOW)
		level = PitchDetector.rms(win)
		bleed = 0.0
		if remove_bleed:
			win = _subtract_bleed(win)
		var r := PitchDetector.detect(win, AudioServer.get_mix_rate() / _decim,
				0.15, 70.0, 1100.0, gate_rms)
		confidence = r.y
		midi = PitchDetector.hz_to_midi(r.x) if r.x > 0.0 and r.y >= MIN_CONFIDENCE \
				and bleed < BLEED_SILENCE else NAN
		if _threaded:
			pitch_detected.emit.call_deferred(midi, confidence)
		else:
			pitch_detected.emit(midi, confidence)


func _envelope(x: float) -> void:
	# 10 ms energy blocks of the mic. The reference has its own (feed_reference);
	# both end "now", so their tails line up.
	_blk_mic += x * x
	_blk_n += 1
	if _blk_n < BLOCK:
		return
	_env_mic.append(sqrt(_blk_mic / BLOCK))
	_blk_mic = 0.0
	_blk_n = 0
	var max_blocks := int(ENV_SECONDS * 100.0)
	if _env_mic.size() > max_blocks:
		_env_mic = _env_mic.slice(_env_mic.size() - max_blocks)
	_lag_check += 1
	if _lag_check >= 50:  # re-estimate twice a second
		_lag_check = 0
		var n := mini(_env_mic.size(), _env_ref.size())
		var est := estimate_lag(_env_mic.slice(_env_mic.size() - n), _env_ref.slice(_env_ref.size() - n),
				int(MAX_LAG_MS / 10.0))
		if est >= 0:
			_lag = est * BLOCK


static func estimate_lag(env_mic: PackedFloat32Array, env_ref: PackedFloat32Array, max_blocks: int) -> int:
	## Delay (in blocks) at which the reference envelope best matches the mic
	## envelope, or -1 when the speakers are too quiet to tell.
	var n := env_mic.size()
	if n < max_blocks + 50:
		return -1
	var ref_energy := 0.0
	for v in env_ref:
		ref_energy += v
	if ref_energy / n < 1e-4:
		return -1
	var best := -1
	var best_c := 0.2  # weaker matches are not trusted
	var span := n - max_blocks
	for lag in range(0, max_blocks + 1):
		# Correlate mic[k] with ref[k - lag] over the last `span` blocks.
		var sm := 0.0
		var sr := 0.0
		for k in range(n - span, n):
			sm += env_mic[k]
			sr += env_ref[k - lag]
		sm /= span
		sr /= span
		var num := 0.0
		var dm := 0.0
		var dr := 0.0
		for k in range(n - span, n):
			var a := env_mic[k] - sm
			var b := env_ref[k - lag] - sr
			num += a * b
			dm += a * a
			dr += b * b
		if dm <= 0.0 or dr <= 0.0:
			continue
		var c := num / sqrt(dm * dr)
		if c > best_c:
			best_c = c
			best = lag
	return best


func _subtract_bleed(win: PackedFloat32Array) -> PackedFloat32Array:
	## Removes the delayed, scaled speaker signal from the mic window.
	if _lag < 0 or _ref.size() < WINDOW + _lag + 400:
		return win
	var res := subtract_reference(win, _ref, _ref.size() - _lag, 96)
	bleed = res[1]
	return res[0]


static func subtract_reference(win: PackedFloat32Array, ref: PackedFloat32Array, ref_end: int,
		search: int) -> Array:
	## Finds the reference segment ending near ref_end (within +-search samples)
	## that best matches win, subtracts it with the least-squares gain, and
	## returns [residual, share of the window's energy that was removed].
	var n := win.size()
	var e_win := 0.0
	for x in win:
		e_win += x * x
	if e_win <= 1e-9:
		return [win, 0.0]
	# Coarse pass (every 2nd offset, every 4th sample). Music is nearly periodic,
	# so a wrong offset one period away can score close to the right one: keep
	# the three best and refine around each of them on the full window.
	var top: Array = []  # [score, offset]
	var off := -search
	while off <= search:
		var sc := _match(win, ref, ref_end + off - n, 4)
		if sc[0] > 0.0:
			top.append([sc[0], off])
		off += 2
	if top.is_empty():
		return [win, 0.0]
	top.sort_custom(func(a, b): return a[0] > b[0])
	var best_off := 0
	var best_score := 0.0
	var best_gain := 0.0
	for cand in top.slice(0, 3):
		for o in range(cand[1] - 1, cand[1] + 2):
			var sc := _match(win, ref, ref_end + o - n, 1)
			if sc[0] > best_score:
				best_score = sc[0]
				best_off = o
				best_gain = sc[1]
	if best_gain <= 0.0:
		return [win, 0.0]
	var start := ref_end + best_off - n
	var out := PackedFloat32Array()
	out.resize(n)
	var e_out := 0.0
	for i in n:
		var v := win[i] - best_gain * ref[start + i]
		out[i] = v
		e_out += v * v
	return [out, clampf(1.0 - e_out / e_win, 0.0, 1.0)]


static func _match(win: PackedFloat32Array, ref: PackedFloat32Array, start: int, stride: int) -> Array:
	## [energy of win explained by ref[start..] at the best gain, that gain].
	var n := win.size()
	if start < 0 or start + n > ref.size():
		return [0.0, 0.0]
	var num := 0.0
	var den := 0.0
	var i := 0
	while i < n:
		var r := ref[start + i]
		num += win[i] * r
		den += r * r
		i += stride
	if den <= 1e-9 or num <= 0.0:
		return [0.0, 0.0]
	return [num * num / den, num / den]


static func input_devices() -> PackedStringArray:
	return AudioServer.get_input_device_list()
