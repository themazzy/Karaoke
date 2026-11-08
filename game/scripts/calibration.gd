class_name Calibration
extends Node
## Sets up the microphones in three short steps:
##   1. quiet:  everyone stays silent; each mic's noise floor sets its gate;
##   2. clicks: the speakers play irregular clicks that the mics pick up; the
##              time they take to come back is the mic delay (speakers, TV,
##              streaming and the mic all included);
##   3. sing:   each player sings; checks that every mic hears its singer and
##              that the two mics are not the same signal.
## Results arrive with `finished`; nothing is saved here.

signal step(index: int, text: String)
signal finished(result: Dictionary)

const QUIET_S := 3.0
const SING_S := 6.0
const GATE_ABOVE_NOISE_DB := 8.0
## Click times in the click track (s): irregular so no wrong delay lines up.
const CLICKS := [0.6, 1.25, 1.6, 2.45, 2.8, 3.75, 4.3, 4.65, 5.55, 6.0, 6.85, 7.2]
const CLICK_TRACK_S := 8.2

var mic: MicInput
var running := false

var _phase := ""
var _left := 0.0
var _levels: Array = []  # per voice: PackedFloat32Array of window RMS
var _voiced: Array = []  # per voice: count of frames with a pitch
var _player: AudioStreamPlayer
var _result := {}
## Temporary live gates, retained by voice identity so input edits cannot
## restore another singer's old threshold onto a newly configured voice.
var _original_gates: Array = []  # [MicVoice, original RMS]


func start() -> void:
	if mic == null or running:
		return
	_restore_gates()
	running = true
	_result = {"gates_db": [], "noise_db": [], "delay_ms": -1, "delays_ms": [],
			"sing_db": [], "heard": [], "same_signal": false, "messages": []}
	_begin("quiet", QUIET_S)
	step.emit(1, "Step 1 of 3: everyone stay quiet for a moment…")


func cancel() -> void:
	if not running:
		_restore_gates()
		return
	running = false
	_phase = ""
	if _player:
		_player.stop()
	_restore_gates()
	if is_instance_valid(mic) and mic.measuring_delay:
		mic.measure_delay_end()  # discards the recording; the signal is ignored


func _exit_tree() -> void:
	cancel()


func _begin(phase: String, seconds: float) -> void:
	_phase = phase
	_left = seconds
	_levels.clear()
	_voiced.clear()
	for _v in mic.voices:
		_levels.append(PackedFloat32Array())
		_voiced.append(0)


func _process(delta: float) -> void:
	if not running or _phase == "" or _phase == "wait_delay":
		return
	for i in mic.voices.size():
		var v: MicVoice = mic.voices[i]
		_levels[i].append(v.level)
		if not is_nan(v.midi):
			_voiced[i] += 1
	_left -= delta
	if _left > 0.0:
		return
	match _phase:
		"quiet":
			_finish_quiet()
			_start_clicks()
		"clicks":
			_phase = "wait_delay"
			mic.delay_measured.connect(_on_delay, CONNECT_ONE_SHOT)
			mic.measure_delay_end()
		"sing":
			_finish_sing()


func _finish_quiet() -> void:
	for i in mic.voices.size():
		var noise := percentile(_levels[i], 0.9)
		var noise_db := linear_to_db(maxf(noise, 1e-6))
		_result.noise_db.append(int(round(noise_db)))
		_result.gates_db.append(gate_for_noise(noise_db))
	_apply_measured_gates()


func _apply_measured_gates() -> void:
	# Validate singing with the measured threshold, even when the previous
	# gate was too high to hear this singer. Only gates change: reconfiguring
	# the input here could restart helpers or discard calibrated DSP history.
	mic._dsp_lock.lock()
	for i in mini(mic.voices.size(), _result.gates_db.size()):
		var voice: MicVoice = mic.voices[i]
		_original_gates.append([voice, voice.gate_rms])
		voice.gate_rms = db_to_linear(float(_result.gates_db[i]))
	mic._dsp_lock.unlock()


func _restore_gates() -> void:
	if _original_gates.is_empty():
		return
	if is_instance_valid(mic):
		mic._dsp_lock.lock()
		for saved in _original_gates:
			var voice: MicVoice = saved[0]
			voice.gate_rms = saved[1]
		mic._dsp_lock.unlock()
	_original_gates.clear()


static func gate_for_noise(noise_db: float) -> int:
	## A few dB above the room's noise, never below -60 or above -10 dB.
	return clampi(int(round(noise_db + GATE_ABOVE_NOISE_DB)), -60, -10)


func _start_clicks() -> void:
	step.emit(2, "Step 2 of 3: listen to the clicks. Hold the microphones still, pointing at the speakers.")
	_begin("clicks", CLICK_TRACK_S + 0.4)
	mic.measure_delay_begin()
	if _player == null:
		_player = AudioStreamPlayer.new()
		_player.bus = MicInput.MUSIC_BUS
		add_child(_player)
	_player.stream = click_track(AudioServer.get_mix_rate())
	_player.play()


func _on_delay(lags_ms: Array) -> void:
	if not running:
		return
	var out_ms := AudioServer.get_output_latency() * 1000.0
	var found := []
	for lag in lags_ms:
		# The engine already allows for its own output buffer.
		var d: int = -1 if lag < 0 else maxi(0, int(round(lag - out_ms)))
		_result.delays_ms.append(d)
		if d >= 0:
			found.append(d)
	if found.is_empty():
		_result.messages.append("The microphones didn't pick up the clicks. Turn the volume up or hold the mics closer to the speakers, and try again. The mic delay was left as it was.")
	else:
		found.sort()
		_result.delay_ms = found[found.size() / 2]
	_begin("sing", SING_S)
	if mic.voices.size() > 1:
		step.emit(3, "Step 3 of 3: both players sing or hum a long note, each into their own mic…")
	else:
		step.emit(3, "Step 3 of 3: sing or hum a long note…")


func _finish_sing() -> void:
	var names: Array = []
	var s = get_node_or_null("/root/Settings")
	for i in mic.voices.size():
		names.append(s.player_name(i) if s else "Player %d" % (i + 1))
		var loud := percentile(_levels[i], 0.9)
		var db := linear_to_db(maxf(loud, 1e-6))
		_result.sing_db.append(int(round(db)))
		var heard: bool = _voiced[i] >= 10
		_result.heard.append(heard)
		if not heard:
			var gate: int = _result.gates_db[i] if i < _result.gates_db.size() else -40
			if db < gate:
				_result.messages.append("%s's mic is too quiet (%d dB). Turn the mic or receiver up, or check its channel." % [names[i], int(round(db))])
			else:
				_result.messages.append("%s's mic hears sound but no clear notes. Sing a little closer, or check that the mic is on the right channel." % names[i])
	if mic.voices.size() > 1:
		_result.same_signal = same_signal(_levels[0], _levels[1])
		if _result.same_signal:
			_result.messages.append("Both players get exactly the same sound: the input is mono, or both mics are on one channel. Each mic needs its own channel (left and right).")
	running = false
	_phase = ""
	_restore_gates()
	finished.emit(_result)


static func percentile(values: PackedFloat32Array, q: float) -> float:
	if values.is_empty():
		return 0.0
	var v := values.duplicate()
	v.sort()
	return v[clampi(int(q * (v.size() - 1)), 0, v.size() - 1)]


static func same_signal(a: PackedFloat32Array, b: PackedFloat32Array) -> bool:
	## True when two level traces are practically identical (and not silent).
	var n := mini(a.size(), b.size())
	var diff := 0.0
	var total := 0.0
	for i in n:
		diff += absf(a[i] - b[i])
		total += a[i] + b[i]
	return total > n * 0.002 and diff / total < 0.03


static func click_track(rate: float) -> AudioStreamWAV:
	## Mono 16-bit track: short 2 kHz bursts at CLICKS, silence between them.
	var n := int(CLICK_TRACK_S * rate)
	var data := PackedByteArray()
	data.resize(n * 2)
	data.fill(0)
	var burst := int(0.03 * rate)
	for t in CLICKS:
		var start := int(t * rate)
		for k in burst:
			var env := 1.0 - float(k) / burst
			var v := int(0.8 * 32767.0 * env * sin(TAU * 2000.0 * k / rate))
			data.encode_s16((start + k) * 2, v)
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = int(rate)
	wav.stereo = false
	wav.data = data
	return wav
