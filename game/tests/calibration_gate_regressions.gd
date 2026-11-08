extends RefCounted
## Exercises quiet-singer calibration without opening inputs or playing clicks.


static func run(root: Node, check: Callable) -> void:
	var mic := MicInput.new()  # Keep outside the tree: no microphone recording.
	mic.configure([MicVoice.Channel.RIGHT], [-20], ["Synthetic input"], [250])
	mic.remove_bleed = false
	var voice := mic.voice(0)
	voice.lag = 321
	var original_gate := voice.gate_rms
	var quiet := PackedFloat32Array()
	quiet.resize(MicInput.WINDOW * 2)
	for i in quiet.size():
		quiet[i] = 0.003 * sin(TAU * 440.0 * i / mic.analysis_rate())
	voice.feed_samples(quiet, mic)
	check.call(is_nan(voice.midi), "the old high gate rejects the quiet synthetic singer")
	var calibration := Calibration.new()
	calibration.mic = mic
	root.add_child(calibration)
	calibration.set_process(false)
	calibration.start()
	_measure_quiet(calibration)
	check.call(voice.gate_rms < original_gate and calibration._result.gates_db == [-60],
			"quiet measurement applies its proposed gate for live singing validation")
	check.call(mic.voice(0) == voice and voice.channel == MicVoice.Channel.RIGHT
			and voice.device == "Synthetic input" and voice.input_gain == 2.5 and voice.lag == 321,
			"temporary calibration preserves the input, gain, voice object and measured delay")
	# Skip acoustic clicks; begin the ordinary singing validation phase directly.
	calibration._on_delay([-1])
	voice.feed_samples(quiet, mic)
	check.call(is_finite(voice.midi) and absf(voice.midi - 69.0) < 0.2,
			"the same quiet singer is detected using the measured gate")
	for _frame in 12:
		calibration._process(0.01)
	var results := []
	var restored_at_signal := []
	calibration.finished.connect(func(result):
		results.append(result)
		restored_at_signal.append(voice.gate_rms == original_gate))
	calibration._finish_sing()
	check.call(results.size() == 1 and results[0].heard == [true] and results[0].gates_db == [-60],
			"validation accepts the quiet singer and returns measured gates for Save")
	check.call(voice.gate_rms == original_gate and restored_at_signal == [true],
			"completion restores the exact original gate before announcing results")
	# Running the wizard again must restore the gate when cancelled, too.
	calibration.start()
	_measure_quiet(calibration)
	check.call(voice.gate_rms < original_gate, "a second calibration temporarily applies its gate")
	calibration.cancel()
	check.call(voice.gate_rms == original_gate and not calibration.running,
			"cancelling restores the original live gate")
	calibration.start()
	_measure_quiet(calibration)
	calibration.queue_free()
	await root.get_tree().process_frame
	check.call(voice.gate_rms == original_gate,
			"closing the calibration node also restores the original live gate")
	check.call(voice.channel == MicVoice.Channel.RIGHT and voice.device == "Synthetic input"
			and voice.input_gain == 2.5 and voice.lag == 321,
			"restoration never changes channel, device, gain or timing")
	mic.free()


static func _measure_quiet(calibration: Calibration) -> void:
	# The 90th percentile of this noise floor proposes the -60 dB minimum gate.
	var noise := PackedFloat32Array()
	noise.resize(30)
	noise.fill(0.0001)
	calibration._levels[0] = noise
	calibration._finish_quiet()
