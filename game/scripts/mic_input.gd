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
## Each player is a MicVoice reading one channel of an input device. Godot
## records from one device at a time (player 1's); a player on another device
## is recorded by the `karaoke-gen mic-stream` helper, which sends the samples
## over UDP to 127.0.0.1, and goes through the same processing.

signal pitch_detected(midi: float, confidence: float)
## A new pitch value for one player (index into `voices`).
signal voice_pitch(player: int, midi: float, confidence: float)
## Result of measure_delay_end(): speaker-to-mic delay per player in ms, -1 if not heard.
signal delay_measured(lags_ms: Array)
## The helper for other input devices reported something (opened, error).
signal helper_message(text: String, is_error: bool)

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
## Delay calibration: longest delay searched and longest recording kept.
const CAL_MAX_LAG_MS := 1000.0
const CAL_SECONDS := 12.0
## Share of the mic signal explained by the speakers above which it counts as silence.
const BLEED_SILENCE := 0.75
## Stop using a held pitch if a microphone/helper stops delivering audio.
const PITCH_TIMEOUT_MS := 250
## Keep recent audio instead of accumulating latency when DSP falls behind.
const MAX_QUEUED_MS := 200

## One per player; player 1 is voices[0].
var voices: Array[MicVoice] = [MicVoice.new()]
## Window length in ms; the detected pitch describes the middle of it.
var window_ms: float:
	get: return WINDOW / analysis_rate() * 1000.0
## Envelope length kept, in 10 ms blocks.
var env_blocks := int(ENV_SECONDS * 100.0)
## True between measure_delay_begin() and the result.
var measuring_delay := false

## Player 1's values, for single-player code and meters.
var midi: float:
	get: return voices[0].midi
var confidence: float:
	get: return voices[0].confidence
var level: float:
	get: return voices[0].level
var bleed: float:
	get: return voices[0].bleed
var gate_rms: float:
	get: return voices[0].gate_rms
	set(v):
		for vc in voices:
			vc.gate_rms = v
var remove_bleed: bool:
	get: return voices[0].remove_bleed
	set(v):
		for vc in voices:
			vc.remove_bleed = v

var _capture: AudioEffectCapture
var _ref_capture: AudioEffectCapture
var _reverb: AudioEffectReverb
var _player: AudioStreamPlayer
var _ref := PackedFloat32Array()
var _decim := 3
var _ref_acc := 0.0
var _ref_acc_n := 0
var _env_ref := PackedFloat32Array()
var _blk_ref := 0.0
var _blk_ref_n := 0
var _monitor_db := -80.0
# The DSP runs on a worker thread so the game's frames stay smooth.
var _threaded := false
var _thread: Thread
var _sem := Semaphore.new()
var _qlock := Mutex.new()
# Settings changes wait for DSP; the frame's audio queue never does.
var _dsp_lock := Mutex.new()
var _q_mic := PackedVector2Array()
var _q_ref := PackedVector2Array()
var _q_expire_ms := -1
var _quit := false
# Delay calibration requests for the worker: 1 = start recording, 2 = finish.
var _cal_request := 0
# Other input devices: UDP from the helper process.
var _udp: PacketPeerUDP
var _q_ext: Array = []  # [voice index, PackedFloat32Array]
var _helper_pid := -1
var _helper_pipe: FileAccess
var _helper_thread: Thread
var _helper_spec := ""
## Last thing the helper said, for the settings screen.
var helper_status := ""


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
	# Two mics on one receiver arrive hard left and right: hear both in the middle.
	var mono := AudioEffectStereoEnhance.new()
	mono.pan_pullout = 0.0
	AudioServer.add_bus_effect(idx, mono)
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


func configure(channels: Array, gates_db: Array, devices: Array = [], gains: Array = []) -> void:
	## One voice per entry: its input channel (MicVoice.Channel), noise gate and
	## device ("" = system default). Player 1's device is Godot's input; a
	## player on any other device is recorded by the helper.
	_dsp_lock.lock()
	var keep_bleed := remove_bleed
	var main_dev := _dev_name(devices[0] if not devices.is_empty() else "")
	var out: Array[MicVoice] = []
	for i in channels.size():
		var dev := _dev_name(devices[i] if i < devices.size() else devices[0] if not devices.is_empty() else "")
		var gain := clampf(float(gains[i] if i < gains.size() else 100) / 100.0, 0.25, 8.0)
		var v: MicVoice = voices[i] if i < voices.size() else MicVoice.new()
		if v.channel != int(channels[i]) or v.device != dev or not is_equal_approx(v.input_gain, gain):
			v = MicVoice.new()  # fresh buffers: the old ones hold another signal
			v.channel = int(channels[i])
			v.device = dev
		v.external = dev != main_dev
		v.gate_rms = db_to_linear(float(gates_db[i] if i < gates_db.size() else -40))
		v.input_gain = gain
		v.remove_bleed = keep_bleed
		out.append(v)
	voices = out
	_qlock.lock()
	_q_ext.clear()
	_qlock.unlock()
	_dsp_lock.unlock()
	if is_inside_tree():
		var want := AudioServer.get_input_device_list()
		AudioServer.input_device = main_dev if main_dev in want else "Default"
		_update_helper()


static func _dev_name(d) -> String:
	var s := str(d)
	return "" if s == "Default" else s


func external_specs() -> PackedStringArray:
	## "device|channel" per voice the helper records (stream i = voices[i]).
	var out := PackedStringArray()
	for v in voices:
		if v.external:
			out.append("%s|%s" % [v.device if v.device != "" else "Default",
					["mix", "left", "right"][v.channel]])
	return out


func apply_settings() -> void:
	## Reads players, gates, bleed removal and monitoring levels from Settings.
	var s = get_node_or_null("/root/Settings")
	if s == null:
		return
	var channels := []
	var gates := []
	var devices := []
	for i in s.player_count:
		channels.append(s.player_channel(i))
		gates.append(s.player_gates[i])
		devices.append(s.player_devices[i])
	configure(channels, gates, devices, s.player_gains)
	remove_bleed = s.remove_bleed
	_monitor_db = linear_to_db(maxf(s.monitor_volume / 100.0, 0.0001)) if s.monitor else -80.0
	if _reverb:
		var wet: float = s.monitor_reverb / 100.0
		_reverb.wet = wet * 0.6
		_reverb.dry = 1.0 - wet * 0.3


func voice(i: int) -> MicVoice:
	return voices[clampi(i, 0, voices.size() - 1)]


func set_monitoring(on: bool) -> void:
	## Hear yourself through the speakers (sing screen only).
	var idx := AudioServer.get_bus_index(BUS)
	if idx >= 0:
		AudioServer.set_bus_volume_db(idx, _monitor_db if on else -80.0)


func _exit_tree() -> void:
	_stop_helper()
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
	expire_pitches(Time.get_ticks_msec())
	# Reference first: it is what the speakers got, so it must not lag the mic.
	var ref := PackedVector2Array()
	if _ref_capture and _ref_capture.get_frames_available() > 0:
		ref = _ref_capture.get_buffer(_ref_capture.get_frames_available())
	var frames := _capture.get_frames_available()
	var m := _capture.get_buffer(frames) if frames > 0 else PackedVector2Array()
	poll_udp()
	_qlock.lock()
	if ref.is_empty() and m.is_empty() and _cal_request == 0 and _q_ext.is_empty():
		_qlock.unlock()
		return
	_q_ref.append_array(ref)
	_q_mic.append_array(m)
	_trim_capture_queues()
	_qlock.unlock()
	_sem.post()


func _trim_capture_queues() -> void:
	## Called with the queue locked. Keep microphone and output equally recent.
	var max_frames := int(AudioServer.get_mix_rate() * MAX_QUEUED_MS / 1000.0)
	if _q_ref.size() > max_frames:
		_q_ref = _q_ref.slice(_q_ref.size() - max_frames)
	if _q_mic.size() > max_frames:
		_q_mic = _q_mic.slice(_q_mic.size() - max_frames)


func _worker() -> void:
	while true:
		_sem.wait()
		if _quit:
			return
		_dsp_lock.lock()
		_qlock.lock()
		var ref := _q_ref
		var m := _q_mic
		var ext := _q_ext
		var expire_ms := _q_expire_ms
		_q_ref = PackedVector2Array()
		_q_mic = PackedVector2Array()
		_q_ext = []
		_q_expire_ms = -1
		_qlock.unlock()
		_handle_calibration()
		if not ref.is_empty():
			feed_reference(ref)
		if not m.is_empty():
			feed_stereo(m)
		for e in ext:
			feed_external(e[0], e[1])
		if expire_ms >= 0:
			_expire_pitches(expire_ms)
		_dsp_lock.unlock()


# --- Delay calibration -------------------------------------------------------

func measure_delay_begin() -> void:
	## Starts recording mic and speaker envelopes from scratch. Play something
	## with sharp, irregular clicks through the Music bus, then call
	## measure_delay_end(); delay_measured follows.
	_cal_request = 1
	measuring_delay = true
	if not _threaded:
		_handle_calibration()


func measure_delay_end() -> void:
	_cal_request = 2
	if not _threaded:
		_handle_calibration()


func _handle_calibration() -> void:
	if _cal_request == 1:
		_cal_request = 0
		env_blocks = int(CAL_SECONDS * 100.0)
		_env_ref = PackedFloat32Array()
		for v in voices:
			v.env = PackedFloat32Array()
	elif _cal_request == 2:
		_cal_request = 0
		# A block is BLOCK decimated samples: 10 ms at 48 kHz, a bit more at 44.1.
		var block_ms := BLOCK * _decim / AudioServer.get_mix_rate() * 1000.0
		var lags := []
		for v in voices:
			var b := lag_blocks(v.env, int(CAL_MAX_LAG_MS / block_ms))
			lags.append(int(round(b * block_ms)) if b >= 0 else -1)
		env_blocks = int(ENV_SECONDS * 100.0)
		measuring_delay = false
		if _threaded:
			delay_measured.emit.call_deferred(lags)
		else:
			delay_measured.emit(lags)


func lag_blocks(env_mic: PackedFloat32Array, max_blocks: int) -> int:
	## Speaker-to-mic delay of one voice's envelope, in blocks, or -1.
	var n := mini(env_mic.size(), _env_ref.size())
	return estimate_lag(env_mic.slice(env_mic.size() - n), _env_ref.slice(_env_ref.size() - n), max_blocks)


# --- Feeding -----------------------------------------------------------------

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
				if _env_ref.size() > env_blocks:
					_env_ref = _env_ref.slice(_env_ref.size() - env_blocks)
	var keep := WINDOW + int(MAX_LAG_MS / 1000.0 * RATE) + 2 * WINDOW
	if _ref.size() > keep * 2:
		_ref = _ref.slice(_ref.size() - keep)


func feed_stereo(frames: PackedVector2Array) -> void:
	## Every player on Godot's input gets the same frames and picks its channel.
	for i in voices.size():
		var v := voices[i]
		if not v.external and v.feed(frames, self):
			_emit_pitch(i, v)


func feed_external(i: int, samples: PackedFloat32Array) -> void:
	## Samples of player i from the helper, at analysis_rate().
	if i >= 0 and i < voices.size() and voices[i].external and voices[i].feed_samples(samples, self):
		_emit_pitch(i, voices[i])


func _emit_pitch(i: int, v: MicVoice) -> void:
	v.last_pitch_ms = Time.get_ticks_msec()
	if _threaded:
		voice_pitch.emit.call_deferred(i, v.midi, v.confidence)
		if i == 0:
			pitch_detected.emit.call_deferred(v.midi, v.confidence)
	else:
		voice_pitch.emit(i, v.midi, v.confidence)
		if i == 0:
			pitch_detected.emit(v.midi, v.confidence)


func expire_pitches(now_ms: int) -> void:
	## A disconnected input must not keep scoring its last note forever.
	if _threaded:
		# Only the DSP worker writes a voice's state. Queueing the check avoids
		# clearing a fresh pitch between _detect() and _emit_pitch().
		var stale := false
		for v in voices:
			stale = stale or (v.last_pitch_ms >= 0 and now_ms - v.last_pitch_ms > PITCH_TIMEOUT_MS)
		if stale:
			_qlock.lock()
			_q_expire_ms = maxi(_q_expire_ms, now_ms)
			_qlock.unlock()
			_sem.post()
		return
	_expire_pitches(now_ms)


func _expire_pitches(now_ms: int) -> void:
	for i in voices.size():
		var v := voices[i]
		if v.last_pitch_ms >= 0 and now_ms - v.last_pitch_ms > PITCH_TIMEOUT_MS:
			v.midi = NAN
			v.reset_display_pitch()
			v.confidence = 0.0
			v.level = 0.0
			v.last_pitch_ms = -1
			if _threaded:
				voice_pitch.emit.call_deferred(i, NAN, 0.0)
				if i == 0:
					pitch_detected.emit.call_deferred(NAN, 0.0)
			else:
				voice_pitch.emit(i, NAN, 0.0)
				if i == 0:
					pitch_detected.emit(NAN, 0.0)


func analysis_rate() -> float:
	## Rate of the decimated mic and speaker signals (16 kHz at 48 kHz output).
	return AudioServer.get_mix_rate() / _decim


# --- Other input devices (mic-stream helper) ----------------------------------

func listen_port() -> int:
	## The UDP port the helper sends to, bound on first use.
	if _udp == null:
		_udp = PacketPeerUDP.new()
		if _udp.bind(0, "127.0.0.1") != OK:
			_udp = null
			return -1
	return _udp.get_local_port()


func poll_udp() -> void:
	## Moves helper packets to the worker queue: b"KM", stream, 0, seq u32, f32[].
	if _udp == null:
		return
	var got := []
	while _udp.get_available_packet_count() > 0:
		var pkt := _udp.get_packet()
		if pkt.size() < 12 or pkt.size() % 4 != 0 or pkt[0] != 75 or pkt[1] != 77 or pkt[3] != 0:
			continue
		var i := _stream_voice(pkt[2])
		if i >= 0:
			got.append([i, pkt.slice(8).to_float32_array()])
	if got.is_empty():
		return
	_qlock.lock()
	_q_ext.append_array(got)
	_trim_external_queue()
	_qlock.unlock()
	if not _threaded:
		_qlock.lock()
		var ext := _q_ext
		_q_ext = []
		_qlock.unlock()
		for e in ext:
			feed_external(e[0], e[1])


func _trim_external_queue() -> void:
	## Called with the queue locked. Bound each singer independently so one
	## fast stream cannot displace the other singer's microphone samples.
	var max_samples := int(analysis_rate() * MAX_QUEUED_MS / 1000.0)
	var counts := {}
	var recent := []
	for ei in range(_q_ext.size() - 1, -1, -1):
		var e: Array = _q_ext[ei]
		var remaining: int = max_samples - counts.get(e[0], 0)
		if remaining <= 0:
			continue
		var xs: PackedFloat32Array = e[1]
		if xs.size() > remaining:
			xs = xs.slice(xs.size() - remaining)
		recent.append([e[0], xs])
		counts[e[0]] = counts.get(e[0], 0) + xs.size()
	recent.reverse()
	_q_ext = recent


func _stream_voice(stream: int) -> int:
	## Helper stream n is the n-th external voice.
	var k := 0
	for i in voices.size():
		if voices[i].external:
			if k == stream:
				return i
			k += 1
	return -1


func helper_command(port: int) -> Array:
	var s = (Engine.get_main_loop() as SceneTree).root.get_node_or_null("Settings")
	var uv: String = s.uv_command if s else "uv"
	var gen: String = s.generator_dir if s else ""
	var args := ["run", "--project", gen, "karaoke-gen", "mic-stream",
			"--port", str(port), "--rate", str(analysis_rate())]
	for spec in external_specs():
		args.append_array(["--stream", spec])
	return [uv, args]


func _update_helper() -> void:
	var spec := ",".join(external_specs())
	if spec == _helper_spec and (spec == "" or (_helper_pid > 0 and OS.is_process_running(_helper_pid))):
		return
	_stop_helper()
	_helper_spec = spec
	if spec == "":
		helper_status = ""
		return
	var port := listen_port()
	if port < 0:
		_helper_said("Could not open a local port for the second microphone.", true)
		return
	var cmd := helper_command(port)
	OS.set_environment("PYTHONUNBUFFERED", "1")
	var info := OS.execute_with_pipe(cmd[0], cmd[1], true)
	if info.is_empty():
		_helper_said("Could not start '%s' for the second microphone (Settings → Folders → uv command)." % cmd[0], true)
		return
	_helper_pid = info.pid
	_helper_pipe = info.stdio
	helper_status = "Starting the second microphone…"
	_helper_thread = Thread.new()
	_helper_thread.start(_read_helper.bind(info.stdio))


func _read_helper(pipe: FileAccess) -> void:
	while pipe.is_open() and pipe.get_error() == OK:
		var line := pipe.get_line()
		if line == "" and pipe.get_error() != OK:
			break
		var ev := Importer.parse_event(line)
		if ev.is_empty():
			continue
		match str(ev.event):
			"opened":
				_helper_said.call_deferred("Recording %s." % ev.get("device", "?"), false)
			"error":
				_helper_said.call_deferred(str(ev.get("message", "Microphone helper failed")), true)


func _helper_said(text: String, is_error: bool) -> void:
	helper_status = text
	helper_message.emit(text, is_error)


func _stop_helper() -> void:
	# Kill it first: its stdout then ends, which lets the reader thread finish.
	# (If the game itself dies, the helper exits when its stdin closes.)
	if _helper_pid > 0 and OS.is_process_running(_helper_pid):
		Importer.kill_tree(_helper_pid)
	_helper_pid = -1
	if _helper_thread and _helper_thread.is_started():
		_helper_thread.wait_to_finish()
	_helper_thread = null
	if _helper_pipe:
		_helper_pipe.close()
		_helper_pipe = null
	_helper_spec = ""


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
