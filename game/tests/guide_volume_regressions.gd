extends RefCounted

const SingScreen := preload("res://scripts/ui/sing_screen.gd")

class TestApp:
	extends RefCounted
	var mic: MicInput


static func run(root: Node, check: Callable) -> void:
	var settings = root.get_tree().root.get_node("Settings")
	var old := {"path": settings.path, "volume": settings.guide_volume,
		"enabled": settings.guide_vocal, "players": settings.player_count}
	var monitoring := [settings.monitor, settings.monitor_volume, settings.monitor_reverb,
		settings.player_gains.duplicate()]
	var test_path := "user://test_guide_volume_%d.cfg" % Time.get_ticks_usec()
	settings.path = test_path
	settings.player_count = 1
	settings.guide_vocal = false
	settings.guide_volume = 40
	var app := TestApp.new()
	app.mic = MicInput.new()  # Outside the tree: no audio input is opened.
	var sing: Control = SingScreen.new()
	sing.app = app
	sing.song = SongMap.load_dir(ProjectSettings.globalize_path("res://tests/fixtures/Test Artist - Sine Song"))
	sing._ended = true  # Prevent the delayed start and all fixture playback.
	root.add_child(sing)
	sing.set_process(false)
	await root.get_tree().process_frame
	var guide := AudioStreamPlayer.new()  # A volume target, never played.
	sing.add_child(guide)
	sing._guide = guide
	sing._apply_guide_volume()
	var backing_db: float = sing._music.volume_db
	_press(sing, KEY_UP)
	check.call(settings.guide_vocal and settings.guide_volume == 45,
			"Up enables the artist guide and increases its volume by five percent")
	check.call(absf(db_to_linear(guide.volume_db) - 0.45) < 0.001,
			"Up changes the actual guide player volume")
	check.call(sing._hint.text.contains("45 %") and sing._hint_left > 0.0,
			"a brief on-screen hint shows the new artist volume")
	_press(sing, KEY_DOWN)
	check.call(settings.guide_volume == 40, "Down decreases artist volume by five percent")
	var cfg := ConfigFile.new()
	check.call(cfg.load(test_path) == OK and cfg.get_value("audio", "guide_volume") == 40
			and cfg.get_value("audio", "guide_vocal"),
			"the adjusted artist volume and enabled state are persisted")
	_press(sing, KEY_PLUS)
	_press(sing, KEY_MINUS)
	_press(sing, KEY_EQUAL)
	_press(sing, KEY_KP_SUBTRACT)
	check.call(settings.guide_volume == 40, "all existing plus/minus aliases remain available")
	_press(sing, KEY_UP, true)
	check.call(settings.guide_volume == 40, "immediate keyboard echo does not cause a volume jump")
	# The game's first frame can include startup time; wait on the same real
	# clock as the shortcut throttle rather than an accumulated frame delta.
	while Time.get_ticks_msec() < sing._guide_repeat_at_ms:
		await root.get_tree().create_timer(0.01).timeout
	_press(sing, KEY_UP, true)
	check.call(settings.guide_volume == 45, "holding a volume key repeats at a controlled rate")
	_press(sing, KEY_UP, false, false)
	check.call(settings.guide_volume == 45, "releasing a volume key does not change volume")
	sing._paused = true
	_press(sing, KEY_UP)
	check.call(settings.guide_volume == 45, "arrow navigation while paused leaves the guide volume alone")
	sing._paused = false
	var editor := LineEdit.new()
	sing.add_child(editor)
	editor.grab_focus()
	await root.get_tree().process_frame
	_press(sing, KEY_DOWN)
	check.call(settings.guide_volume == 45, "editing text does not activate the volume shortcut")
	editor.release_focus()
	editor.queue_free()
	settings.guide_volume = 100
	_press(sing, KEY_UP)
	check.call(settings.guide_volume == 100, "artist volume is capped at one hundred percent")
	settings.guide_volume = 5
	_press(sing, KEY_DOWN)
	check.call(settings.guide_volume == 5, "artist volume retains the existing five-percent minimum")
	_press(sing, KEY_V)
	check.call(not settings.guide_vocal and guide.volume_db == -80.0,
			"V still toggles the artist guide off independently of its saved volume")
	_press(sing, KEY_UP)
	check.call(settings.guide_vocal and settings.guide_volume == 10,
			"raising volume after V unmutes the artist guide")
	check.call([settings.monitor, settings.monitor_volume, settings.monitor_reverb,
		settings.player_gains] == monitoring and sing._music.volume_db == backing_db,
			"artist shortcuts leave microphone playback, sensitivity and backing volume unchanged")
	sing._guide = null
	_press(sing, KEY_DOWN)
	check.call(sing._hint.text.contains("no separated vocal track"),
			"songs without a guide track explain why no artist voice can be heard")
	sing.queue_free()
	await root.get_tree().process_frame
	app.mic.free()
	settings.path = old.path
	settings.guide_volume = old.volume
	settings.guide_vocal = old.enabled
	settings.player_count = old.players
	if FileAccess.file_exists(test_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(test_path))


static func _press(sing: Control, key: int, echo := false, pressed := true) -> void:
	var event := InputEventKey.new()
	event.keycode = key
	event.pressed = pressed
	event.echo = echo
	sing._ended = false
	sing._unhandled_input(event)
	sing._ended = true
