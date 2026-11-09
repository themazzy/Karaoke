extends RefCounted
## Synthetic audio through the real worker and singing UI. Never opens an input.

const SingScreen := preload("res://scripts/ui/sing_screen.gd")

class TestApp:
	extends RefCounted
	var mic: MicInput


static func run(root: Node, check: Callable) -> void:
	_test_voice_processing(check)
	var settings = root.get_tree().root.get_node("Settings")
	var old_count: int = settings.player_count
	var old_delays: Array = settings.player_delays.duplicate()
	settings.player_count = 1
	settings.player_delays = [0, 0]
	# Keep MicInput outside the tree: _ready() would open a real microphone.
	var mic := MicInput.new()
	mic._decim = maxi(1, int(round(AudioServer.get_mix_rate() / MicInput.RATE)))
	mic.remove_bleed = false
	var events := []
	mic.voice_pitch.connect(func(player, pitch, confidence): events.append([player, pitch, confidence]))
	mic._threaded = true
	mic._thread = Thread.new()
	var started := mic._thread.start(mic._worker) == OK
	check.call(started, "the synthetic microphone worker starts")
	if not started:
		mic._threaded = false
		mic.free()
		settings.player_count = old_count
		settings.player_delays = old_delays
		return
	var app := TestApp.new()
	app.mic = mic
	var sing: Control = SingScreen.new()
	sing.app = app
	sing.song = SongMap.load_dir(ProjectSettings.globalize_path("res://tests/fixtures/Test Artist - Sine Song"))
	# Suppress the delayed start and all playback; drive the screen's clock below.
	sing._ended = true
	root.add_child(sing)
	sing.set_process(false)
	await root.get_tree().process_frame
	sing._started = true
	sing._last_audio_ms = 350.0
	var highway: Control = sing.lanes[0].highway
	var pointer: Dictionary = highway.singers[0]
	check.call(highway._pointer_color(pointer) == highway.IDLE_POINTER,
			"the highway pointer starts grey before any voice")
	var first_ready := await _feed_tone(root, mic, 440.0, 69.0, events)
	check.call(first_ready, "a synthetic A4 reaches the main thread from the DSP worker")
	_tick(sing)
	check.call(not is_nan(pointer.now) and absf(pointer.now - 69.0) < 0.2,
			"detected microphone MIDI reaches the highway's shared pointer state")
	check.call(highway._pointer_color(pointer) == pointer.color,
			"the detected voice lights the drawn pointer in the singer's colour")
	var first_position: Vector2 = highway._pointer_position(pointer)
	var second_ready := await _feed_tone(root, mic, 523.2511, 72.0, events)
	check.call(second_ready, "a different sung pitch reaches the main thread")
	_tick(sing)
	var second_position: Vector2 = highway._pointer_position(pointer)
	check.call(not is_nan(pointer.now) and absf(pointer.now - 72.0) < 0.2
			and is_equal_approx(first_position.x, second_position.x)
			and second_position.y < first_position.y - 1.0,
			"a higher non-octave pitch moves the same highway pointer upward")
	var quiet_ready := await _feed_tone(root, mic, 0.0, NAN, events)
	check.call(quiet_ready, "synthetic silence clears pitch through the worker handoff")
	_tick(sing)
	check.call(not is_nan(pointer.now), "a short gap keeps the pointer lit")
	await root.get_tree().create_timer(0.3).timeout
	_tick(sing)
	check.call(is_nan(pointer.now) and highway._pointer_color(pointer) == highway.IDLE_POINTER,
			"silence returns the pointer to grey")
	check.call(highway._pointer_position(pointer).is_equal_approx(second_position),
			"the quiet pointer holds the last detected height")
	sing.queue_free()
	await root.get_tree().process_frame
	mic._quit = true
	mic._sem.post()
	mic._thread.wait_to_finish()
	mic._threaded = false
	mic.free()
	settings.player_count = old_count
	settings.player_delays = old_delays


static func _test_voice_processing(check: Callable) -> void:
	var voice := MicVoice.new()
	voice.midi = 69.0
	voice._update_display_pitch()
	check.call(voice.display_midi == 69.0, "a new voice appears without median-filter startup delay")
	voice.midi = 81.0
	voice._update_display_pitch()
	check.call(voice.display_midi == 69.0 and voice.midi == 81.0,
			"an isolated octave error is removed from display while raw pitch stays unchanged")
	voice.midi = 69.0
	voice._update_display_pitch()
	voice._update_display_pitch()
	voice.midi = 72.0
	voice._update_display_pitch()
	check.call(voice.display_midi == 69.0, "the first isolated pitch jump is rejected")
	var scorer := Scorer.new()
	scorer.setup([{"start_ms": 0, "end_ms": 100, "notes": [
		{"t": 0, "d": 100, "pitch": 69, "type": "normal"}]}])
	scorer.feed(0.0, voice.midi)
	scorer.feed(100.0, voice.midi)
	check.call(scorer.score() == 0, "visual smoothing does not grant points for an incorrect raw pitch")
	voice._update_display_pitch()
	check.call(voice.display_midi == 72.0, "a sustained new pitch is displayed within two estimates")
	voice.midi = NAN
	voice._update_display_pitch()
	check.call(is_nan(voice.display_midi) and voice._display_history.is_empty(),
			"silence immediately clears display pitch and its history")
	voice.midi = 65.0
	voice._update_display_pitch()
	check.call(voice.display_midi == 65.0, "a fresh phrase does not inherit the previous phrase's median")
	voice.reset_display_pitch()
	check.call(is_nan(voice.display_midi), "a stale-input reset also clears the visual pitch")
	var mic := MicInput.new()
	mic.remove_bleed = false
	var weak := _tone(440.0, mic.analysis_rate(), MicInput.WINDOW * 2, 0.004)
	mic.voices[0].feed_samples(weak, mic)
	check.call(is_nan(mic.midi), "a quiet tone initially falls below the unboosted gate")
	mic.voices[0].input_gain = 4.0
	mic.voices[0].feed_samples(weak, mic)
	check.call(is_finite(mic.midi) and absf(mic.midi - 69.0) < 0.2 and mic.level > 0.01,
			"microphone gain makes a quiet helper-stream tone detectable")
	# RMS falls below the opening gate but stays above its 70% closing level.
	mic.voices[0].input_gain = 1.0
	var fading := _tone(440.0, mic.analysis_rate(), MicInput.WINDOW * 2, 0.012)
	mic.voices[0].feed_samples(fading, mic)
	check.call(is_finite(mic.midi), "a sustained quiet note survives a small dip below the opening gate")
	var silence := PackedFloat32Array()
	silence.resize(MicInput.WINDOW * 2)
	silence.fill(0.0)
	mic.voices[0].feed_samples(silence, mic)
	check.call(is_nan(mic.midi) and is_nan(mic.voice(0).display_midi),
			"the quieter closing gate never holds pitch through actual silence")
	mic.voices[0].feed_samples(fading, mic)
	check.call(is_nan(mic.midi), "a fresh quiet sound must still exceed the opening gate")
	mic.free()
	var local := MicInput.new()
	local.remove_bleed = false
	local._decim = maxi(1, int(round(AudioServer.get_mix_rate() / MicInput.RATE)))
	local.voices[0].input_gain = 4.0
	var xs := _tone(440.0, AudioServer.get_mix_rate(), int(AudioServer.get_mix_rate() * 0.12), 0.004)
	var frames := PackedVector2Array()
	for x in xs:
		frames.append(Vector2(x, x))
	local.feed_stereo(frames)
	check.call(is_finite(local.midi) and absf(local.midi - 69.0) < 0.2,
			"the same microphone gain works on local stereo input")
	local.free()


static func _tone(hz: float, rate: float, count: int, amplitude: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(count)
	for i in count:
		out[i] = amplitude * sin(TAU * hz * i / rate)
	return out


static func _feed_tone(root: Node, mic: MicInput, hz: float, expected: float, events: Array) -> bool:
	# Each feed yields one estimate, even when it contains several audio hops.
	for _pass in 3:
		var before := events.size()
		_queue_tone(mic, hz)
		if not await _wait_for_pitch(root, mic, expected, events, before):
			return false
	return true


static func _queue_tone(mic: MicInput, hz: float) -> void:
	var rate := AudioServer.get_mix_rate()
	var frames := PackedVector2Array()
	frames.resize(int(rate * 0.12))
	for i in frames.size():
		var x := 0.4 * sin(TAU * hz * i / rate)
		frames[i] = Vector2(x, x)
	mic._qlock.lock()
	mic._q_mic.append_array(frames)
	mic._qlock.unlock()
	mic._sem.post()


static func _wait_for_pitch(root: Node, mic: MicInput, expected: float, events: Array,
		after_events := 0) -> bool:
	for _attempt in 100:
		await root.get_tree().create_timer(0.01).timeout
		if events.size() <= after_events:
			continue
		var heard: float = mic.midi
		if (is_nan(expected) and is_nan(heard)) or (is_finite(heard) and absf(heard - expected) < 0.2):
			return true
	return false


static func _tick(sing: Control) -> void:
	sing._tail_ms = INF
	sing._ended = false
	for _frame in 10:
		sing._process(0.016)
	sing._ended = true
