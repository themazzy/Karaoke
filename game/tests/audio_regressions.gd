extends RefCounted
## Focused regressions, called by the headless test runner.


static func run(check: Callable) -> void:
	var mic := MicInput.new()
	mic.configure([MicVoice.Channel.MIX, MicVoice.Channel.LEFT], [-40, -40], ["", "Other mic"])
	var samples := PackedFloat32Array()
	for i in 2048:
		samples.append(0.4 * sin(TAU * 440.0 * i / mic.analysis_rate()))
	mic.feed_external(-1, samples)
	check.call(mic.voice(1).packets == 0 and is_nan(mic.voice(1).midi),
			"an unknown helper stream cannot feed the last player")
	mic.feed_external(1, samples)
	check.call(not is_nan(mic.voice(1).midi), "a valid external stream detects pitch")
	var detected_at := mic.voice(1).last_pitch_ms
	mic.expire_pitches(detected_at + MicInput.PITCH_TIMEOUT_MS)
	check.call(not is_nan(mic.voice(1).midi), "a recent pitch remains available")
	mic.expire_pitches(detected_at + MicInput.PITCH_TIMEOUT_MS + 1)
	check.call(is_nan(mic.voice(1).midi) and mic.voice(1).level == 0.0,
			"a disconnected helper clears its held pitch and meter")
	check.call(is_equal_approx(mic.window_ms, 1000.0 * MicInput.WINDOW / mic.analysis_rate()),
			"pitch window compensation follows the actual analysis rate")
	mic.feed_external(1, samples)
	var now := Time.get_ticks_msec()
	mic.voice(1).last_pitch_ms = now - MicInput.PITCH_TIMEOUT_MS - 1
	mic._threaded = true
	mic.expire_pitches(now)
	check.call(not is_nan(mic.voice(1).midi) and mic._q_expire_ms == now,
			"the frame queues expiration without mutating DSP state")
	mic._threaded = false
	mic.feed_external(1, samples)
	mic._expire_pitches(now)
	check.call(not is_nan(mic.voice(1).midi), "a queued expiration cannot erase a fresh detection")
	var max_pending := int(mic.analysis_rate() * MicInput.MAX_QUEUED_MS / 1000.0)
	var backlog := PackedFloat32Array()
	backlog.resize(max_pending * 3)
	backlog.fill(0.25)
	mic._q_ext = [[0, backlog], [1, backlog], [1, samples]]
	mic._trim_external_queue()
	var counts := [0, 0]
	for entry in mic._q_ext:
		counts[entry[0]] += entry[1].size()
	check.call(counts == [max_pending, max_pending], "pending audio is bounded independently per singer")
	check.call(mic._q_ext[-1][1] == samples, "queue trimming preserves the newest microphone samples")
	var max_frames := int(AudioServer.get_mix_rate() * MicInput.MAX_QUEUED_MS / 1000.0)
	var frames := PackedVector2Array()
	frames.resize(max_frames * 3)
	frames.fill(Vector2(0.25, 0.25))
	mic._q_mic = frames
	mic._q_ref = frames
	mic._trim_capture_queues()
	check.call(mic._q_mic.size() == max_frames and mic._q_ref.size() == max_frames,
			"local and speaker-reference queues remain bounded during overload")
	mic.free()

	var lines := []
	for li in 200:
		var start := li * 1000
		lines.append({"start_ms": start, "end_ms": start + 1000, "notes": [
			{"t": start, "d": 500, "pitch": 69, "type": "normal"},
			{"t": start + 500, "d": 500, "pitch": 69, "type": "golden"}]})
	var scorer := Scorer.new()
	scorer.setup(lines)
	scorer.feed(0.0, 69.0)
	for t in range(100, 200001, 100):
		scorer.feed(t, 69.0)
	check.call(scorer.score() == 10000, "a long perfect performance still totals 10000")
	check.call(scorer.line_ratio(199) == 1.0 and scorer.note_state(199, 1).hit_ms == 500.0,
			"cached line and note lookups include the final phrase")
	scorer.setup(lines)
	check.call(scorer.score() == 0 and scorer.line_ratio(199) == 0.0,
			"restarting clears cached line progress")
	var rap := [{"start_ms": 0, "end_ms": 100, "notes": [
		{"t": 0, "d": 100, "pitch": 60, "type": "rap"}]}]
	scorer.setup(rap)
	scorer.feed(0.0, INF)
	scorer.feed(100.0, INF)
	check.call(scorer.score() == 0, "a non-finite pitch never scores a rap note")
