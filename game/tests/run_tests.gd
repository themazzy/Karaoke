extends Node
## Headless tests, run as a scene so the Settings autoload exists:
##   godot --headless --path game --import
##   godot --headless --path game res://tests/run_tests.tscn
## Exits with 1 if anything failed.

const LibraryScreen := preload("res://scripts/ui/library_screen.gd")
const SingScreen := preload("res://scripts/ui/sing_screen.gd")
const NoteHighway := preload("res://scripts/ui/note_highway.gd")
const FIXTURES := "res://tests/fixtures"

var failures := 0
var checks := 0
var _current := ""


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	# Never touch the player's own settings and scores: the tests save both.
	# The in-memory settings keep their loaded values until a test changes them.
	var settings = get_tree().root.get_node_or_null("Settings")
	if settings:
		settings.path = "user://test_settings.cfg"
	Scores.path = "user://test_scores.cfg"
	var real_before := FileAccess.get_md5("user://settings.cfg")
	for f in ["user://test_settings.cfg", "user://test_scores.cfg"]:
		if FileAccess.file_exists(f):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(f))
	for t in [test_pitch_detector, test_mic_input, test_noise_gate, test_bleed_lag, test_bleed_subtract,
			test_bleed_pipeline, test_scorer_perfect, test_scorer_rewind, test_scorer_silent_and_wrong,
			test_scorer_octave_and_types, test_song_map, test_parse_event, test_scores,
			test_library_scan, test_two_mics, test_delay_measure, test_calibration_helpers,
			test_part_choices, test_player_settings, test_external_mic, test_usdb_search,
			test_note_highway, test_malformed_song_map]:
		_current = t.get_method()
		t.call()
	_current = "test_importer_cancel"
	await test_importer_cancel()
	_current = "test_app_smoke"
	await test_app_smoke()
	_current = "test_two_players"
	await test_two_players()
	_current = "test_lyric_wipe"
	await test_lyric_wipe()
	_current = "test_audio_regressions"
	preload("res://tests/audio_regressions.gd").run(check)
	_current = "test_youtube_auth"
	preload("res://tests/auth_regressions.gd").run(check)
	_current = "test_import_device"
	preload("res://tests/device_regressions.gd").run(check)
	_current = "test_lyrics_only"
	await preload("res://tests/lyrics_only_regressions.gd").run(self, check)
	_current = "test_install_cfg"
	preload("res://tests/install_cfg_regressions.gd").run(check)
	_current = "test_mic_sensitivity"
	test_mic_sensitivity()
	_current = "test_voice_test"
	test_voice_test()
	_current = "test_pointer_pipeline"
	await preload("res://tests/pointer_regressions.gd").run(self, check)
	_current = "test_note_labels"
	preload("res://tests/note_label_regressions.gd").run(check)
	_current = "test_word_ribbons"
	preload("res://tests/ribbon_regressions.gd").run(check)
	_current = "test_melisma_text"
	await preload("res://tests/melisma_text_regressions.gd").run(self, check)
	_current = "test_guide_volume"
	await preload("res://tests/guide_volume_regressions.gd").run(self, check)
	_current = "test_calibration_gates"
	await preload("res://tests/calibration_gate_regressions.gd").run(self, check)
	_current = "test_singing_timing"
	await test_singing_timing()
	# Audio playback resources are released on the next audio mix after their
	# nodes leave the tree. Allow that mix before checking shutdown cleanliness.
	await get_tree().create_timer(0.1).timeout
	_current = "isolation"
	check(FileAccess.get_md5("user://settings.cfg") == real_before, "the player's own settings are untouched")
	print("%d checks, %d failed" % [checks, failures])
	get_tree().quit(1 if failures > 0 else 0)


func check(cond: bool, what: String) -> void:
	checks += 1
	if not cond:
		failures += 1
		printerr("FAIL %s: %s" % [_current, what])


func test_voice_test() -> void:
	var mic := MicInput.new()
	mic._decim = 3
	mic.configure([MicVoice.Channel.MIX], [-50])
	var page = preload("res://scripts/ui/settings_dialog.gd").new()
	page.mic = mic
	page._p[0].gate.value = -50
	page._toggle_voice_test()
	check(mic.voice(0).recording_on, "the voice test records the analysed mic")
	var tone := sine(220.0, 48000.0, 480 * 60, 0.3)
	for k in 60:
		var frames := PackedVector2Array()
		for i in range(k * 480, (k + 1) * 480):
			frames.append(Vector2(tone[i], tone[i]))
		mic.feed_stereo(frames)
		page._voice_test_tick(0.01)
	page._vt_left = 0.001
	page._voice_test_tick(0.01)
	check(not mic.voice(0).recording_on, "the voice test stops by itself")
	check(page._vt_status.text.contains("a clear note"), "the voice test reports how often a note was found")
	var wav := ProjectSettings.globalize_path("user://mic-test-1.wav")
	check(FileAccess.file_exists(wav), "the voice test saves the recording")
	DirAccess.remove_absolute(wav)
	page.free()
	mic.free()


func test_mic_sensitivity() -> void:
	var old_gains: Array = Settings.player_gains.duplicate()
	var old_path: String = Settings.path
	Settings.path = "user://test_sensitivity_settings.cfg"
	Settings.player_gains = [200, 300]
	Settings.save_settings()
	Settings.player_gains = [100, 100]
	Settings.load_settings()
	check(Settings.player_gains == [200, 300], "microphone sensitivity is saved per singer")
	var mic := MicInput.new()
	mic.configure([MicVoice.Channel.MIX], [-43], [], [200])
	check(mic.voice(0).input_gain == 2.0, "configured sensitivity reaches the microphone analysis")
	mic.voice(0).midi = 69.0
	mic.voice(0)._update_display_pitch()
	mic.configure([MicVoice.Channel.MIX], [-43], [], [300])
	check(mic.voice(0).input_gain == 3.0 and is_nan(mic.voice(0).display_midi),
			"a sensitivity change discards buffers and display history at the old gain")
	mic.configure([MicVoice.Channel.MIX], [-43], [], [9999])
	check(mic.voice(0).input_gain == 8.0, "microphone gain stays within its supported range")
	mic.free()
	Settings.player_gains = old_gains
	Settings.path = old_path
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_sensitivity_settings.cfg"))


func sine(hz: float, rate: float, n: int, amp := 0.5) -> PackedFloat32Array:
	var a := PackedFloat32Array()
	a.resize(n)
	for i in n:
		a[i] = amp * sin(TAU * hz * i / rate)
	return a


func chart() -> Array:
	## Two lines: normal + golden, then rap + freestyle.
	return SongMap.load_dir(ProjectSettings.globalize_path(FIXTURES.path_join("Test Artist - Sine Song"))).lines


func test_note_highway() -> void:
	var hw := NoteHighway.new()
	hw.size = Vector2(1920, 440)
	var notes := chart().duplicate(true)
	# A later phrase in another register used to make visible notes drift up/down.
	notes.append({"start_ms": 6000, "end_ms": 9000, "notes": [
			{"t": 6000, "d": 3000, "pitch": 88, "type": "normal"}]})
	hw.lines = notes
	var note_y := hw.y_of(69.0)
	var note_x := hw.x_of(6000.0)
	for t in [500.0, 3000.0, 6500.0, 9500.0]:
		hw.time_ms = t
		hw.score_ms = t
		hw.set_line(notes[2], 2)
		hw._process(1.0)
		check(is_equal_approx(hw.y_of(69.0), note_y), "note height stays fixed at %.0f ms" % t)
		check(hw.x_of(6000.0) < note_x, "notes scroll left at %.0f ms" % t)
		note_x = hw.x_of(6000.0)
	check(hw.y_of(88.0) > 0.0 and hw.y_of(64.0) < hw.size.y, "the fixed scale fits the whole part")
	check(is_equal_approx(hw.x_of(hw.score_ms), 640.0), "due notes meet the pointer at one third")
	hw.time_ms = 1000.0
	hw.score_ms = 768.0  # 200 ms TV/mic delay plus the analysis half-window
	check(is_equal_approx(hw.x_of(1000.0), 640.0),
			"a 200 ms TV/mic calibration keeps the note cue on the music clock")
	check(hw.x_of(hw.score_ms) < 640.0,
			"historical scored singing is drawn behind the current playback cue")
	var singer := {"now": NAN, "last": NAN, "color": Color("#7df9c8")}
	var idle := hw._pointer_position(singer)
	check(idle.is_equal_approx(Vector2(640, 220)), "the pointer is visible before the first voice")
	check(hw._pointer_color(singer) == Color("#8a8a8a"), "the quiet pointer is opaque grey")
	singer.now = 69.0
	singer.last = 69.0
	var singing := hw._pointer_position(singer)
	check(singing.x == idle.x and is_equal_approx(singing.y, note_y), "pitch changes only the pointer height")
	check(hw._pointer_color(singer) == Color("#7df9c8"), "detected voice lights the pointer in the singer's colour")
	singer.now = NAN
	check(hw._pointer_position(singer) == singing, "silence holds the last pitch")
	check(hw._pointer_color(singer) == Color("#8a8a8a"), "silence returns the pointer to grey")
	singer.now = 127.0
	check(hw._pointer_position(singer).y >= 19.0, "a high pitch keeps the whole pointer visible")
	singer.now = 0.0
	check(hw._pointer_position(singer).y <= hw.size.y - 19.0, "a low pitch keeps the whole pointer visible")
	hw.size = Vector2(1280, 240)
	check(is_equal_approx(hw._pointer_position(singer).x, 1280.0 / 3.0), "the anchor follows the screen width")
	hw.lines = []
	singer.now = NAN
	singer.last = NAN
	check(hw._pointer_position(singer).is_equal_approx(Vector2(1280.0 / 3.0, 120.0)),
			"an empty chart still has a visible idle pointer")
	hw.free()


func test_pitch_detector() -> void:
	for hz in [110.0, 220.0, 440.0, 880.0]:
		var r := PitchDetector.detect(sine(hz, 16000.0, 1024), 16000.0)
		check(absf(r.x - hz) < hz * 0.01, "sine %.0f Hz detected as %.2f" % [hz, r.x])
		check(r.y > 0.8, "confidence for %.0f Hz is %.2f" % [hz, r.y])
	var quiet := PitchDetector.detect(sine(220.0, 16000.0, 1024, 0.001), 16000.0)
	check(quiet.x == 0.0, "near-silence gives no pitch")
	var noise := PackedFloat32Array()
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for i in 1024:
		noise.append(rng.randf_range(-0.5, 0.5))
	var nr := PitchDetector.detect(noise, 16000.0)
	check(nr.x == 0.0 or nr.y < 0.6, "white noise is not a confident pitch (%.1f Hz, %.2f)" % [nr.x, nr.y])
	check(absf(PitchDetector.hz_to_midi(440.0) - 69.0) < 1e-4, "A4 is MIDI 69")
	check(absf(PitchDetector.hz_to_midi(261.6256) - 60.0) < 1e-3, "C4 is MIDI 60")


func test_mic_input() -> void:
	var mic := MicInput.new()  # not in the tree: no audio bus, just the DSP
	var rate := AudioServer.get_mix_rate()
	mic._decim = maxi(1, int(round(rate / MicInput.RATE)))
	var frames := PackedVector2Array()
	for i in int(rate * 0.3):
		var v := 0.4 * sin(TAU * 330.0 * i / rate)
		frames.append(Vector2(v, v))
	var got := []
	mic.pitch_detected.connect(func(m, _c): got.append(m))
	# Feed in chunks like _process does.
	for start in range(0, frames.size(), 512):
		mic.feed_stereo(frames.slice(start, mini(start + 512, frames.size())))
	check(got.size() >= 3, "detections every hop (%d)" % got.size())
	var expected := PitchDetector.hz_to_midi(330.0)
	check(not got.is_empty() and absf(got[-1] - expected) < 0.3, "330 Hz heard as MIDI %s" % str(got.back()))
	check(mic.level > 0.2, "level meter moves (%.2f)" % mic.level)
	mic.free()


func _sing(s: Scorer, lines: Array, pitch_of: Callable, step := 10.0) -> void:
	var t := 0.0
	var end: float = lines[-1].end_ms + 100.0
	while t <= end:
		# The pitch for (t - step, t] is the one sung in its middle.
		s.feed(t, pitch_of.call(t - step * 0.5))
		t += step


func _pitch_at(lines: Array, t: float) -> float:
	for line in lines:
		for n in line.notes:
			if t >= n.t and t < n.t + n.d:
				return float(n.pitch)
	return NAN


func test_scorer_perfect() -> void:
	var lines := chart()
	for diff in 3:
		var s := Scorer.new()
		s.setup(lines, diff)
		_sing(s, lines, func(t): return _pitch_at(lines, t))
		var sum := s.summary()
		check(absi(sum.score - 10000) <= 2, "perfect singing on %d scores %d" % [diff, sum.score])
		check(sum.notes == 3 and sum.notes_hit == 3, "3 scored notes, all hit (%d/%d)" % [sum.notes_hit, sum.notes])
		check(sum.golden == 1 and sum.golden_hit == 1, "golden note hit")
		check(sum.rating == "Superstar", "rating %s" % sum.rating)
	# Partial: score() before the second line ends leaves its bonus out.
	var s2 := Scorer.new()
	s2.setup(lines, 1)
	_sing(s2, lines, func(t): return _pitch_at(lines, t))
	check(s2.score(950.0) < s2.score(), "line bonus only counts once the line ends")


func test_scorer_rewind() -> void:
	var lines := chart()
	var s := Scorer.new()
	s.setup(lines, 1)
	_sing(s, lines, func(t): return _pitch_at(lines, t))
	var full := s.score()
	s.rewind(0.0)
	check(s.score() == 0, "skipping back to the start clears the score (%d)" % s.score())
	check(s.note_state(0, 0).runs.is_empty(), "skipping back clears the hit marks")
	_sing(s, lines, func(t): return _pitch_at(lines, t))
	check(s.score() == full, "singing again after a skip back does not count twice (%d of %d)" % [s.score(), full])
	s.rewind(lines[1].start_ms)
	check(s.score() > 0 and s.score() < full, "skipping back mid-song keeps the earlier lines")
	var up := Scorer.next_rank(5000, 100, 50)
	check(up.name == "Rising star" and up.at == 6000 and up.points == 1000 and up.notes == 10,
			"the results say what the next rank needs (%s)" % str(up))
	check(Scorer.next_rank(9500, 100, 95).is_empty(), "Superstar has no next rank")
	var a := Scorer.new()
	a.setup(lines, 1)
	_sing(a, lines, func(t): return _pitch_at(lines, t))
	check(is_equal_approx(a.accuracy(), 1.0), "perfect singing is 100 %% of notes hit (%.2f)" % a.accuracy())


func test_scorer_silent_and_wrong() -> void:
	var lines := chart()
	var s := Scorer.new()
	s.setup(lines, 1)
	_sing(s, lines, func(_t): return NAN)
	check(s.score() == 0, "silence scores 0 (got %d)" % s.score())
	check(s.summary().rating == "Warming up", "silent rating")
	var w := Scorer.new()
	w.setup(lines, 0)
	w.slack_ms = 0.0  # tolerance only; the timing slack has its own test
	_sing(w, lines, func(t): return _pitch_at(lines, t) + 3.0)
	# Rap notes only need a voice, so a wrong pitch still earns the rap share.
	var rap_only := 9000.0 * 300.0 / (300.0 + 2.0 * 400.0 + 300.0)
	check(absf(w.score() - rap_only - 500.0) < 3.0, "3 semitones off on easy only scores the rap note (%d)" % w.score())
	# A singer 150 ms late is still on the previous note's pitch at each note's start.
	var late := func(t): return _pitch_at(lines, t - 150.0)
	var easy := Scorer.new()
	easy.setup(lines, 0)
	_sing(easy, lines, late)
	var hard := Scorer.new()
	hard.setup(lines, 2)
	_sing(hard, lines, late)
	check(easy.score() > hard.score() + 500, "Easy forgives singing a little late (%d vs %d on Hard)" % [easy.score(), hard.score()])


func test_scorer_octave_and_types() -> void:
	var lines := chart()
	var s := Scorer.new()
	s.setup(lines, 2)
	_sing(s, lines, func(t): return _pitch_at(lines, t) - 12.0)
	check(absi(s.score() - 10000) <= 2, "an octave lower counts on hard (%d)" % s.score())
	check(absf(Scorer.pitch_distance(70.0, 59.0) - 1.0) < 1e-6, "pitch class distance wraps")
	check(absf(Scorer.display_pitch(45.0, 69.0) - 69.0) < 1e-6, "display moves to the target octave")
	var h := Scorer.new()
	h.setup(lines, 2)
	_sing(h, lines, func(t): return _pitch_at(lines, t) + 0.8)
	var e := Scorer.new()
	e.setup(lines, 0)
	_sing(e, lines, func(t): return _pitch_at(lines, t) + 0.8)
	check(h.score() < e.score() and e.score() > 9990, "0.8 semitones: hit on easy, miss on hard")
	var st := s.note_state(0, 1)
	check(st.runs.size() == 1 and absf(st.runs[0][1] - st.runs[0][0] - 400.0) < 20.0, "one hit run per held note")


func test_song_map() -> void:
	var song := SongMap.load_dir(ProjectSettings.globalize_path(FIXTURES.path_join("Test Artist - Sine Song")))
	check(song.is_valid(), "fixture loads: " + song.error)
	check(song.display_name() == "Test Artist - Sine Song", "display name")
	check(song.lines.size() == 2 and song.lines[0].notes.size() == 2, "two lines")
	check(song.file("instrumental").ends_with("instrumental.ogg"), "instrumental path")
	check(song.file("vocals") == "", "missing vocals give an empty path")
	check(song.line_at(0.0) == 0, "before the first line shows it")
	check(song.line_at(950.0) == 1, "the pause shows the next line")
	check(song.line_at(1800.0) == -1, "after the end there is no line")
	check(song.line_at(300.0, 1) == 0, "the hint can go backwards")
	check(SongMap.line_text(song.lines[0]) == "Hello", "line text '%s'" % SongMap.line_text(song.lines[0]))
	var duet := SongMap.load_dir(ProjectSettings.globalize_path(FIXTURES.path_join("Duo - Two Voices")))
	check(duet.is_duet() and duet.parts.size() == 2, "a duet has two parts")
	check(duet.parts[1].name == "Ben" and duet.lines[0].notes[0].text == "Hi ", "part 1 is selected first")
	duet.select_part(1)
	check(duet.lines[0].notes[0].text == "Yo ", "choosing part 2 switches the lines")
	check(duet.lyrics_source == "usdb:42", "chart source is read")
	check(not song.is_duet(), "a single part is not a duet")
	check(not SongMap.from_dict({"format": "other"}).is_valid(), "wrong format refused")
	check("newer" in SongMap.from_dict({"format": "karaoke-map", "version": 9}).error, "newer version refused")
	check(not SongMap.from_dict({"format": "karaoke-map", "version": 1, "tracks": [{"lines": []}]}).is_valid(),
			"empty chart refused")


func test_parse_event() -> void:
	var ev := Importer.parse_event('{"event": "step", "step": "pitch", "index": 4, "total": 9}\r')
	check(ev.get("step") == "pitch", "step event parsed")
	check(Importer.parse_event("Downloading model...").is_empty(), "plain text is not an event")
	check(Importer.parse_event('{"no_event": 1}').is_empty(), "JSON without event is ignored")
	check(Importer.parse_event("{broken").is_empty(), "broken JSON is ignored")
	var st = get_tree().root.get_node("Settings")
	st.use_usdb = false
	check("--no-usdb" in Importer.command_for("x")[1], "USDB can be turned off")
	st.use_usdb = true
	var cmd := Importer.command_for("https://youtu.be/x")
	check(cmd[1].has("--json") and cmd[1].has("https://youtu.be/x"), "command has the source and --json")


func test_scores() -> void:
	var dir := "/tmp/nowhere/Scores Test %d" % Time.get_ticks_usec()
	check(Scores.best(dir) == -1, "no best yet")
	check(Scores.record(dir, 5000), "first score is a best")
	check(not Scores.record(dir, 4000), "lower is not")
	check(Scores.record(dir, 6000) and Scores.best(dir) == 6000, "higher replaces it")


func test_library_scan() -> void:
	var found := LibraryScreen.scan(ProjectSettings.globalize_path(FIXTURES))
	check(found.size() == 2 and found[1].title == "Sine Song", "scan finds the fixtures")
	check(LibraryScreen.scan("/does/not/exist").is_empty(), "missing folder is empty")
	check(LibraryScreen.note_name(60.0) == "C4" and LibraryScreen.note_name(69.4) == "A4", "note names")


func test_app_smoke() -> void:
	var root := get_tree().root
	var settings = root.get_node_or_null("Settings")
	check(settings != null, "Settings autoload is present")
	if settings == null:
		return
	settings.songs_dir = ProjectSettings.globalize_path(FIXTURES)
	var old_vol: int = settings.guide_volume
	settings.guide_volume = 55
	settings.save_settings()
	settings.guide_volume = 0
	settings.load_settings()
	check(settings.guide_volume == 55, "original vocal volume is saved (%d)" % settings.guide_volume)
	settings.guide_volume = old_vol
	settings.songs_dir = ProjectSettings.globalize_path(FIXTURES)
	var main: Control = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await get_tree().process_frame
	await get_tree().process_frame
	check(main.screen is LibraryScreen, "starts on the library")
	check(main.screen.songs.size() == 2, "library lists the fixtures")
	main.screen._sing()
	check(main.screen._duet.visible and main.screen is LibraryScreen,
			"Sing! on a duet first asks who sings which part")
	main.screen.close_duet()
	main.screen.select_song(1)
	main.screen._update_buttons()
	main.screen.show_hits([{"song_id": 5, "artist": "A", "title": "B", "rating": 4.0},
			{"song_id": 6, "artist": "C", "title": "D"}])
	check(main.screen._picker.visible and main.screen._hits_list.item_count == 2,
			"USDB results are offered to pick from")
	main.screen._picker.hide()
	main.screen._sing()
	await get_tree().process_frame
	check(main.screen is SingScreen, "Sing opens the sing screen")
	var sing = main.screen
	var guide_was: bool = settings.guide_vocal
	var vol_was: int = settings.guide_volume
	settings.guide_volume = 95
	sing.change_guide_volume(10)
	check(settings.guide_vocal and settings.guide_volume == 100, "+ turns the original vocals on and clamps at 100 %")
	settings.guide_vocal = guide_was
	settings.guide_volume = vol_was
	settings.save_settings()
	# The fixture is 2 s long, plus a 1 s lead-in.
	var saw_line := false
	var last_scored := NAN
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 8000 and main.screen == sing:
		await get_tree().process_frame
		if is_instance_valid(sing):
			last_scored = sing.scorer._last_t
		if is_instance_valid(sing) and sing._started and not sing._ended and sing._music:
			var pos: float = sing._music.get_playback_position()
			if pos > 0.5 and pos < 1.5:
				saw_line = saw_line or sing._line >= 0
	check(saw_line, "a line is on screen while playing")
	# Scoring trails the music by the mic delay; it must still reach the end of the 2 s audio.
	check(last_scored >= 1990.0, "scoring runs to the end of the audio (%.0f ms)" % last_scored)
	var reached: bool = main.screen != sing and main.screen.get_script().resource_path.ends_with("results_screen.gd")
	check(reached, "the song ends on the results screen")
	if reached:
		check(main.screen.summary.score == 0, "no mic in tests: score 0")
		main.screen.app.show_library(main.screen.song.dir)
		await get_tree().process_frame
		check(main.screen is LibraryScreen, "back to the library")
	await _video_offset(main)
	main.queue_free()
	for i in 3:
		await get_tree().process_frame


func _video_offset(main: Control) -> void:
	# A song whose video starts 600 ms into the music.
	var dir := ProjectSettings.globalize_path("user://test_video_song")
	DirAccess.make_dir_recursive_absolute(dir)
	var fx := ProjectSettings.globalize_path(FIXTURES)
	DirAccess.copy_absolute(fx.path_join("Test Artist - Sine Song/instrumental.ogg"), dir.path_join("instrumental.ogg"))
	DirAccess.copy_absolute(fx.path_join("media/background.ogv"), dir.path_join("background.ogv"))
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(
			fx.path_join("Test Artist - Sine Song/song.json")))
	data["video"] = {"file": "background.ogv", "offset_ms": 600}
	var f := FileAccess.open(dir.path_join("song.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(data))
	f.close()
	main.show_sing(SongMap.load_dir(dir))
	await get_tree().process_frame
	var sing = main.screen
	check(sing._video != null, "the video loads")
	var early_ok := true
	var started_at := -1.0
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 6000 and main.screen == sing and is_instance_valid(sing):
		await get_tree().process_frame
		if not is_instance_valid(sing) or not sing._started or sing._ended:
			continue
		var pos: float = sing._last_audio_ms
		if pos < 500.0 and sing._video.is_playing():
			early_ok = false
		if started_at < 0.0 and sing._video.is_playing():
			started_at = pos
	check(early_ok, "the video waits for its offset")
	check(started_at >= 590.0 and started_at < 900.0, "the video starts at its offset (%.0f ms)" % started_at)


func test_importer_cancel() -> void:
	# A fake uv whose child keeps the stdout pipe open, like uv -> python -> ffmpeg.
	if OS.get_name() == "Windows":
		return
	var settings = get_tree().root.get_node_or_null("Settings")
	if settings == null:
		return
	var dir := ProjectSettings.globalize_path("user://fake_uv")
	DirAccess.make_dir_recursive_absolute(dir)
	var script := dir.path_join("uv.sh")
	var f := FileAccess.open(script, FileAccess.WRITE)
	f.store_string("#!/bin/sh\necho '{\"event\": \"info\", \"message\": \"started\"}'\nsleep 30 &\nwait\n")
	f.close()
	OS.execute("chmod", ["+x", script])
	var old_uv: String = settings.uv_command
	var old_gen: String = settings.generator_dir
	var old_songs: String = settings.songs_dir
	settings.uv_command = script
	settings.generator_dir = dir
	settings.songs_dir = dir.path_join("Songs")
	var imp := Importer.new()
	add_child(imp)
	var got := {"started": false, "failed": false}
	imp.message.connect(func(_l, t): if t == "started": got.started = true)
	imp.failed.connect(func(_t, _p): got.failed = true)
	check(imp.start("song.mp3") == OK, "fake generator starts")
	var t0 := Time.get_ticks_msec()
	while not got.started and Time.get_ticks_msec() - t0 < 5000:
		await get_tree().process_frame
	check(got.started, "its output arrives")
	imp.cancel()
	t0 = Time.get_ticks_msec()
	while imp.running and Time.get_ticks_msec() - t0 < 5000:
		await get_tree().process_frame
	check(not imp.running and got.failed, "cancel ends the import even with a child holding the pipe")
	var out := []
	# The bracket keeps grep from matching its own command line.
	OS.execute("sh", ["-c", "ps -eo stat,args | grep '^[^Z].*sleep 3[0]'"], out)
	check(str(out[0]).strip_edges() == "", "the child process is gone too")
	settings.uv_command = old_uv
	settings.generator_dir = old_gen
	settings.songs_dir = old_songs
	imp.queue_free()


func music(rate: float, n: int, seed := 3) -> PackedFloat32Array:
	## Stand-in for what the speakers play: a sung-like 220 Hz tone (the worst
	## case, like the guide vocal), a quieter second note and noise.
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var a := PackedFloat32Array()
	a.resize(n)
	for i in n:
		var t := i / rate
		var saw := fposmod(220.0 * t, 1.0) * 2.0 - 1.0
		var saw2 := fposmod(277.18 * t, 1.0) * 2.0 - 1.0
		# Slow loudness changes give the envelope something to lock on to.
		var amp := 0.5 + 0.4 * sin(TAU * 1.3 * t) * sin(TAU * 0.37 * t)
		a[i] = amp * (0.35 * saw + 0.05 * saw2 + rng.randf_range(-0.03, 0.03))
	return a


func test_noise_gate() -> void:
	var quiet := sine(220.0, 16000.0, 1024, 0.02)  # about -37 dBFS RMS
	check(PitchDetector.detect(quiet, 16000.0).x > 0.0, "default gate lets -37 dB through")
	check(PitchDetector.detect(quiet, 16000.0, 0.15, 70.0, 1100.0, db_to_linear(-30.0)).x == 0.0,
			"a -30 dB gate silences it")


func test_bleed_lag() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var env_ref := PackedFloat32Array()
	for i in 400:
		env_ref.append(absf(rng.randf_range(0.0, 1.0)) * (1.0 + sin(i * 0.2)))
	var env_mic := PackedFloat32Array()
	for i in 400:
		env_mic.append((env_ref[i - 17] if i >= 17 else 0.0) * 0.4 + rng.randf_range(0.0, 0.05))
	check(MicInput.estimate_lag(env_mic, env_ref, 50) == 17, "speaker delay found (%d blocks)" % MicInput.estimate_lag(env_mic, env_ref, 50))
	var silent := PackedFloat32Array()
	silent.resize(400)
	check(MicInput.estimate_lag(env_mic, silent, 50) == -1, "no delay without speaker sound")


func test_bleed_subtract() -> void:
	var ref := music(16000.0, 8000)
	var d := 3000 + 37  # speaker delay; ref_end is given 37 samples off
	var win := PackedFloat32Array()
	win.resize(1024)
	var end := 7000
	for i in 1024:
		win[i] = 0.35 * ref[end - d + 37 - 1024 + i]
	var res: Array = MicInput.subtract_reference(win, ref, end - d, 96)
	check(res[1] > 0.95, "pure speaker sound is almost all removed (%.2f)" % res[1])
	check(PitchDetector.rms(res[0]) < 0.1 * PitchDetector.rms(win), "residual is quiet")
	var voice := sine(330.0, 16000.0, 1024, 0.3)
	var mix := PackedFloat32Array()
	mix.resize(1024)
	for i in 1024:
		mix[i] = win[i] + voice[i]
	var res2: Array = MicInput.subtract_reference(mix, ref, end - d, 96)
	check(res2[1] < MicInput.BLEED_SILENCE, "a voice over the music is not treated as bleed (%.2f)" % res2[1])
	var r := PitchDetector.detect(res2[0], 16000.0)
	check(absf(r.x - 330.0) < 4.0, "the voice is found after subtraction (%.1f Hz)" % r.x)
	var before := PitchDetector.detect(win, 16000.0)
	check(before.x > 0.0, "without subtraction the music itself has a pitch (%.1f Hz)" % before.x)


func _run_pipeline(remove: bool, with_voice: bool) -> Array:
	var mic := MicInput.new()
	var rate := AudioServer.get_mix_rate()
	mic._decim = maxi(1, int(round(rate / MicInput.RATE)))
	mic.remove_bleed = remove
	var n := int(rate * 4.0)
	var ref := music(rate, n)
	var delay := int(rate * 0.12)  # speakers -> mic
	var voice := sine(330.0, rate, n, 0.25)
	var got := []
	mic.pitch_detected.connect(func(m, _c): got.append(m))
	var chunk := 480  # 10 ms
	var us := 0
	for start in range(0, n - chunk, chunk):
		var rf := PackedVector2Array()
		var mf := PackedVector2Array()
		for i in range(start, start + chunk):
			rf.append(Vector2(ref[i], ref[i]))
			var m := 0.4 * ref[i - delay] if i >= delay else 0.0
			if with_voice:
				m += voice[i]
			mf.append(Vector2(m, m))
		var t0 := Time.get_ticks_usec()
		mic.feed_reference(rf)
		mic.feed_stereo(mf)
		us += Time.get_ticks_usec() - t0
	mic.free()
	# Only the last 2 s, once the delay has been found.
	return [got.slice(got.size() / 2), us]


func test_bleed_pipeline() -> void:
	var off: Array = _run_pipeline(false, false)
	var off_hits: int = off[0].filter(func(m): return not is_nan(m)).size()
	check(off_hits > off[0].size() / 2, "without removal the speakers give a pitch (%d/%d)" % [off_hits, off[0].size()])
	var on: Array = _run_pipeline(true, false)
	var on_hits: int = on[0].filter(func(m): return not is_nan(m)).size()
	check(on_hits <= on[0].size() / 10, "with removal the speakers alone are silence (%d/%d)" % [on_hits, on[0].size()])
	var voice: Array = _run_pipeline(true, true)
	var good: int = voice[0].filter(func(m): return not is_nan(m) and absf(m - PitchDetector.hz_to_midi(330.0)) < 0.5).size()
	check(good >= voice[0].size() * 0.8, "a voice over the speakers is still heard (%d/%d)" % [good, voice[0].size()])
	var ms_per_s: float = voice[1] / 4000.0
	print("mic DSP: %.0f ms/s without bleed removal, %.0f ms/s with it" % [off[1] / 4000.0, ms_per_s])
	# It runs on its own thread; this guards against it becoming far too slow.
	check(ms_per_s < 2.0 * (off[1] / 4000.0) + 20.0, "bleed removal costs less than the pitch detection itself")


func test_two_mics() -> void:
	# One stereo receiver: mic 1 on the left, mic 2 on the right.
	var mic := MicInput.new()
	var rate := AudioServer.get_mix_rate()
	mic._decim = maxi(1, int(round(rate / MicInput.RATE)))
	mic.configure([MicVoice.Channel.LEFT, MicVoice.Channel.RIGHT], [-40, -40])
	check(mic.voices.size() == 2, "two voices")
	var frames := PackedVector2Array()
	for i in int(rate * 0.4):
		frames.append(Vector2(0.4 * sin(TAU * 330.0 * i / rate), 0.4 * sin(TAU * 440.0 * i / rate)))
	var got := {0: [], 1: []}
	mic.voice_pitch.connect(func(p, m, _c): got[p].append(m))
	for start in range(0, frames.size(), 512):
		mic.feed_stereo(frames.slice(start, mini(start + 512, frames.size())))
	check(not got[0].is_empty() and absf(got[0][-1] - PitchDetector.hz_to_midi(330.0)) < 0.3,
			"player 1 hears the left channel (%s)" % str(got[0].back()))
	check(not got[1].is_empty() and absf(got[1][-1] - PitchDetector.hz_to_midi(440.0)) < 0.3,
			"player 2 hears the right channel (%s)" % str(got[1].back()))
	# Silence on one side: that player is silent, the other still sings.
	mic.configure([MicVoice.Channel.LEFT, MicVoice.Channel.RIGHT], [-40, -40])
	var half := PackedVector2Array()
	for i in int(rate * 0.4):
		half.append(Vector2(0.4 * sin(TAU * 330.0 * i / rate), 0.0))
	for start in range(0, half.size(), 512):
		mic.feed_stereo(half.slice(start, mini(start + 512, half.size())))
	check(is_nan(mic.voice(1).midi) and not is_nan(mic.voice(0).midi), "a silent channel is a silent player")
	mic.configure([MicVoice.Channel.LEFT], [-40])
	check(mic.voices.size() == 1, "back to one voice")
	mic.free()


func test_delay_measure() -> void:
	# Clicks through the speakers come back 700 ms later (TV + streaming + mic).
	var mic := MicInput.new()
	var rate := AudioServer.get_mix_rate()
	mic._decim = maxi(1, int(round(rate / MicInput.RATE)))
	mic.configure([MicVoice.Channel.MIX, MicVoice.Channel.RIGHT], [-40, -40])
	var wav := Calibration.click_track(rate)
	var n := wav.data.size() / 2
	var clicks := PackedFloat32Array()
	clicks.resize(n)
	for i in n:
		clicks[i] = wav.data.decode_s16(i * 2) / 32768.0
	var delay := int(rate * 0.7)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var lags := []
	mic.delay_measured.connect(func(l): lags.append_array(l))
	mic.measure_delay_begin()
	check(mic.measuring_delay, "measuring")
	var chunk := 480
	for start in range(0, n - chunk, chunk):
		var rf := PackedVector2Array()
		var mf := PackedVector2Array()
		for i in range(start, start + chunk):
			rf.append(Vector2(clicks[i], clicks[i]))
			var m := 0.3 * clicks[i - delay] if i >= delay else 0.0
			m += rng.randf_range(-0.01, 0.01)
			mf.append(Vector2(m, 0.0))  # nothing on the right channel
		mic.feed_reference(rf)
		mic.feed_stereo(mf)
	mic.measure_delay_end()
	check(lags.size() == 2, "a result per player")
	if lags.size() == 2:
		check(absf(lags[0] - 700) <= 20, "the delay is measured (%d ms)" % lags[0])
		check(lags[1] == -1, "a mic that hears nothing reports no delay")
	check(not mic.measuring_delay, "measuring ends")
	mic.free()


func test_calibration_helpers() -> void:
	check(Calibration.gate_for_noise(-62.0) == -54, "gate sits above the room noise")
	check(Calibration.gate_for_noise(-90.0) == -60, "gate never goes below -60 dB")
	check(Calibration.gate_for_noise(-5.0) == -10, "gate never goes above -10 dB")
	var a := PackedFloat32Array([0.1, 0.2, 0.05, 0.3, 0.1])
	check(Calibration.same_signal(a, a), "identical channels are spotted")
	var b := PackedFloat32Array([0.0, 0.01, 0.2, 0.0, 0.3])
	check(not Calibration.same_signal(a, b), "different channels are not")
	check(Calibration.percentile(PackedFloat32Array([5, 1, 3, 2, 4]), 0.5) == 3.0, "median")
	var wav := Calibration.click_track(48000.0)
	check(wav.data.size() == int(Calibration.CLICK_TRACK_S * 48000.0) * 2, "click track length")


func test_part_choices() -> void:
	var fixtures := LibraryScreen.scan(ProjectSettings.globalize_path(FIXTURES))
	var duet_song: SongMap = fixtures.filter(func(s): return s.is_duet())[0]
	check(LibraryScreen.preview_lines(duet_song, 0) != "" and LibraryScreen.preview_lines(duet_song, 0)
			!= LibraryScreen.preview_lines(duet_song, 1), "each part previews its own lines")
	var duet: SongMap = fixtures.filter(func(s): return s.is_duet())[0]
	var solo: SongMap = fixtures.filter(func(s): return not s.is_duet())[0]
	check(LibraryScreen.mode_text(solo, 2).contains("both sing all of it"), "two singers on a solo song sing it together")
	check(LibraryScreen.mode_text(duet, 2).contains("who sings which part"), "two singers on a duet can split the parts")
	check(LibraryScreen.mode_text(solo, 1) == "", "one singer on a solo song needs no explanation")


func test_player_settings() -> void:
	var settings = get_tree().root.get_node_or_null("Settings")
	if settings == null:
		return
	var old := [settings.player_count, settings.player_names.duplicate(),
			settings.player_channels.duplicate(), settings.player_gates.duplicate()]
	settings.player_count = 2
	settings.player_names[1] = "Ben"
	settings.player_channels[1] = MicVoice.Channel.MIX
	settings.player_gates[1] = -52
	var old_dev: Array = settings.player_devices.duplicate()
	var old_delay: Array = settings.player_delays.duplicate()
	settings.player_devices[1] = "Line In (Realtek)"
	settings.player_delays[1] = 145
	settings.save_settings()
	settings.player_devices[1] = ""
	settings.player_delays[1] = 0
	settings.player_count = 1
	settings.player_names[1] = ""
	settings.player_gates[1] = 0
	settings.load_settings()
	check(settings.player_count == 2 and settings.player_name(1) == "Ben", "players are saved")
	check(settings.player_gates[1] == -52 and settings.player_channel(1) == MicVoice.Channel.MIX,
			"gate and channel per player are saved")
	check(settings.player_devices[1] == "Line In (Realtek)" and settings.player_delay(1) == 145,
			"device and mic delay per player are saved")
	check(settings.max_delay() >= 145, "the longest delay counts for the end of the song")
	settings.player_devices = old_dev
	settings.player_delays = old_delay
	settings.player_count = 1
	check(settings.player_channel(0) == MicVoice.Channel.MIX, "a single singer hears both channels")
	settings.player_count = old[0]
	settings.player_names = old[1]
	settings.player_channels = old[2]
	settings.player_gates = old[3]
	settings.save_settings()


func test_two_players() -> void:
	var settings = get_tree().root.get_node_or_null("Settings")
	if settings == null:
		return
	var old_count: int = settings.player_count
	settings.player_count = 2
	settings.songs_dir = ProjectSettings.globalize_path(FIXTURES)
	var main: Control = load("res://scenes/main.tscn").instantiate()
	get_tree().root.add_child(main)
	await get_tree().process_frame
	check(main.mic.voices.size() == 2, "the mic has a voice per player")
	var lib = main.screen
	lib.select_song(0)
	lib._update_buttons()
	check(lib._mic_meters.size() == 2, "a meter per player")
	lib._sing()
	check(lib._duet.visible and lib.duet_parts == [0, 1] and lib._duet_columns.get_child_count() == 2,
			"two singers see their own part side by side")
	lib.swap_duet_parts()
	check(lib.duet_parts == [1, 0], "Swap exchanges the parts")
	lib.start_duet()
	await get_tree().process_frame
	var sing = main.screen
	check(sing is SingScreen and sing.players.size() == 2, "two players sing")
	check(sing.lanes.size() == 2, "different parts get a lane each")
	check(sing.players[0].lane.part == 1 and sing.players[1].lane.part == 0, "Ben & Anna: player 1 sings Ben")
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 8000 and main.screen == sing:
		await get_tree().process_frame
	var res = main.screen
	var ok: bool = res != sing and res.get_script().resource_path.ends_with("results_screen.gd")
	check(ok, "the duet ends on the results screen")
	if ok:
		check(res.results.size() == 2 and res.results[1].name == settings.player_name(1), "a score per player")
		check(res.parts == [1, 0], "sing again keeps the parts")
	# Same part for both: one lane, both singers on it.
	main.show_sing(SongMap.load_dir(ProjectSettings.globalize_path(FIXTURES).path_join("Duo - Two Voices")), [0, 0])
	await get_tree().process_frame
	check(main.screen.lanes.size() == 1 and main.screen.lanes[0].players.size() == 2, "one part: one shared lane")
	main.queue_free()
	settings.player_count = old_count
	settings.save_settings()
	for i in 3:
		await get_tree().process_frame


func test_lyric_wipe() -> void:
	var l: Control = load("res://scripts/ui/lyric_line.gd").new()
	l.size = Vector2(1600, 120)
	get_tree().root.add_child(l)
	await get_tree().process_frame
	l.set_notes([{"t": 0, "d": 1000, "text": "Hel", "type": "normal"},
			{"t": 1000, "d": 1000, "text": "lo ", "type": "normal"},
			{"t": 2000, "d": 500, "text": "world", "type": "golden"}])
	l.set_time(-10.0)
	check(l.fill_x() == 0.0, "nothing filled before the line")
	l.set_time(500.0)
	var half: float = l.fill_x()
	l.set_time(1000.0)
	var one: float = l.fill_x()
	check(half > 0.0 and absf(half - one * 0.5) < 1.0, "the fill moves smoothly through a syllable (%.0f of %.0f)" % [half, one])
	l.set_time(9999.0)
	check(absf(l.fill_x() - l._total) < 0.5, "the whole line fills at its end")
	var melisma := [{"t": 0, "d": 200, "text": "Hold", "type": "normal"},
			{"t": 200, "d": 800, "text": "~", "type": "normal"}]
	l.set_notes(melisma)
	l.set_time(500.0)
	check(absf(l.fill_x() - l._total * 0.5) < 0.5, "melisma wipe spans the entire held syllable")
	check(melisma[0].d == 200, "lyric display preserves the original scoring durations")
	l.font_size = 400
	l._layout()
	check(l._total <= l.size.x, "a long line shrinks to fit (%.0f px)" % l._total)
	l.queue_free()


func test_singing_timing() -> void:
	var settings = get_tree().root.get_node("Settings")
	var old_count: int = settings.player_count
	var old_delays: Array = settings.player_delays.duplicate()
	settings.player_count = 2
	settings.player_delays = [40, 300]
	var main: Control = load("res://scenes/main.tscn").instantiate()
	get_tree().root.add_child(main)
	main.show_sing(SongMap.load_dir(ProjectSettings.globalize_path(FIXTURES).path_join("Duo - Two Voices")), [0, 1])
	await get_tree().process_frame
	var sing = main.screen
	# Drive the screen with a fixed audio clock, independently of real hardware.
	sing._started = true
	sing._music.stream_paused = true
	sing._music.play()
	sing._last_audio_ms = 1000.0
	sing._process(0.0)
	check(is_equal_approx(sing.lanes[0].highway.score_ms - sing.lanes[1].highway.score_ms, 260.0),
			"each duet lane uses its own microphone delay")
	for lane in sing.lanes:
		check(is_equal_approx(lane.highway.time_ms, lane.now._time),
				"note cues and lyric highlighting use the same playback clock")
		check(is_equal_approx(lane.highway.x_of(1000.0), lane.highway.size.x * NoteHighway.NOW_AT),
				"a due note reaches the pointer on time with different calibrated microphones")
	check(is_equal_approx(sing.players[0].pointer.score_ms - sing.players[1].pointer.score_ms, 260.0),
			"voice feedback keeps each singer's compensated historical timestamp")
	# Playback has entered a new register while the arriving mic still describes
	# the preceding phrase. The historic trail must not jump up an octave.
	var lane: Dictionary = sing.lanes[0]
	lane.lines = [
		{"start_ms": 0, "end_ms": 1000, "notes": [
			{"t": 0, "d": 1000, "pitch": 69, "text": "Hold ", "type": "normal"}]},
		{"start_ms": 1000, "end_ms": 2000, "notes": [
			{"t": 1000, "d": 1000, "pitch": 81, "text": "High", "type": "normal"}]}]
	lane.line = 0
	lane.hint = 0
	settings.player_delays[0] = 200
	main.mic.voices[0].midi = 69.0
	main.mic.voices[0].display_midi = 69.0
	sing.players[0].pointer.now = NAN
	sing._last_audio_ms = 1050.0
	sing._process(0.0)
	sing._process(0.0)
	check(lane.line == 1 and not sing.players[0].trail.is_empty()
			and is_equal_approx(sing.players[0].trail[-1].y, 69.0),
			"delayed singing keeps the preceding phrase's pitch at a register boundary")
	sing._last_audio_ms = sing.song.end_ms() + sing.song.offset_ms + 150.0
	check(not sing._scoring_complete(), "results wait for the slower singer's final syllable")
	sing._last_audio_ms += 1000.0
	check(sing._scoring_complete(), "results are available after both scoring clocks finish")
	sing._ended = false
	sing.skipped = false
	sing._first_note_ms = 60000.0
	sing._last_audio_ms = 0.0
	check(sing.can_skip_intro(), "a long intro can be skipped with Enter")
	sing.skip_intro()
	check(not sing.skipped, "skipping the intro is not a practice run")
	sing._first_note_ms = 6000.0
	sing._last_audio_ms = 1500.0
	check(not sing.can_skip_intro(), "no intro skip within 7 s of the singing")
	sing.skip(-5.0)
	check(sing.skipped and is_equal_approx(sing._last_audio_ms, 0.0) and sing.players[0].trail.is_empty(),
			"Left skips back, clamped to the start, and clears the voice trail")
	main.queue_free()
	await get_tree().process_frame
	settings.player_count = old_count
	settings.player_delays = old_delays


func test_malformed_song_map() -> void:
	var valid := {"format": "karaoke-map", "version": 1, "meta": {"title": "Test"},
		"audio": {}, "tracks": [{"lines": [{"notes": [
			{"t": 100, "d": 100, "pitch": 60, "text": "Test", "type": "normal"}]}]}]}
	check(SongMap.from_dict(valid).is_valid(), "a minimal map remains playable")
	for field in ["meta", "audio", "tracks"]:
		var broken: Dictionary = valid.duplicate(true)
		broken[field] = "broken"
		check(not SongMap.from_dict(broken).is_valid(), "malformed %s is reported safely" % field)
	for value in [null, "broken", [1]]:
		var broken: Dictionary = valid.duplicate(true)
		broken.tracks[0].lines[0].notes[0] = value
		check(not SongMap.from_dict(broken).is_valid(), "malformed note is reported safely")
	var overlap: Dictionary = valid.duplicate(true)
	overlap.tracks[0].lines[0].notes.append({"t": 150, "d": 100})
	check(not SongMap.from_dict(overlap).is_valid(), "overlapping notes cannot break scoring")


func test_external_mic() -> void:
	# Player 2 on another input: its samples arrive from the helper over UDP.
	var mic := MicInput.new()
	var rate := AudioServer.get_mix_rate()
	mic._decim = maxi(1, int(round(rate / MicInput.RATE)))
	mic.configure([MicVoice.Channel.MIX, MicVoice.Channel.LEFT], [-40, -40],
			["Microphone (Realtek(R) Audio)", "Line In (Realtek(R) Audio)"])
	check(not mic.voices[0].external and mic.voices[1].external, "player 2 is on another device")
	check(mic.external_specs() == PackedStringArray(["Line In (Realtek(R) Audio)|left"]),
			"the helper records player 2's device and channel")
	var cmd: Array = mic.helper_command(5555)
	check("mic-stream" in cmd[1] and "Line In (Realtek(R) Audio)|left" in cmd[1] and "5555" in cmd[1],
			"helper command line")
	var port := mic.listen_port()
	check(port > 0, "listening on a local UDP port (%d)" % port)
	var out := PacketPeerUDP.new()
	out.set_dest_address("127.0.0.1", port)
	var ar := mic.analysis_rate()
	var chunk := int(round(ar / 100.0))
	var seq := 0
	var n := int(ar * 0.4)
	for start in range(0, n, chunk):
		var xs := PackedFloat32Array()
		for i in range(start, start + chunk):
			xs.append(0.4 * sin(TAU * 440.0 * i / ar))
		var pkt := PackedByteArray([75, 77, 0, 0, 0, 0, 0, 0])
		pkt.encode_u32(4, seq)
		seq += 1
		pkt.append_array(xs.to_byte_array())
		out.put_packet(pkt)
	OS.delay_msec(50)
	mic.poll_udp()
	var v := mic.voice(1)
	check(v.packets > 0, "helper packets arrive (%d)" % v.packets)
	check(not is_nan(v.midi) and absf(v.midi - PitchDetector.hz_to_midi(440.0)) < 0.3,
			"player 2 sings A4 through the helper (%s)" % str(v.midi))
	check(is_nan(mic.voice(0).midi), "player 1 stays silent")
	mic.free()


func test_usdb_search() -> void:
	check(Importer.is_source("https://www.youtube.com/watch?v=x"), "a link is imported as is")
	check(Importer.is_source("usdb:11760"), "a picked chart is imported as is")
	check(not Importer.is_source("Katy Perry - E.T."), "a song name is searched")
	var out := 'Resolved 3 packages\n{"event": "usdb_results", "query": "q", "hits": [{"song_id": 7, "artist": "A", "title": "B", "language": "English", "rating": 4.5}]}\n'
	var res := Importer.parse_search(out)
	check(res.error == "" and res.hits.size() == 1 and int(res.hits[0].song_id) == 7, "search results parsed")
	check(Importer.parse_search('{"event": "error", "message": "no login"}').error == "no login",
			"search errors are shown")
	check(Importer.parse_search("garbage").error != "", "no answer is an error")
	var label := Importer.hit_label(res.hits[0])
	check(label.contains("A - B") and label.contains("English") and label.contains("★"), "result label: " + label)
	check(Importer.search_command("x y")[1].has("usdb-search"), "search runs usdb-search")
