extends Control
## Full-screen settings page, shown over the library. Sections on the left:
## Singers & mics (a card per singer with device, channel, live level, mic
## sensitivity, noise gate and delay), Calibration (a guided three-step check),
## Sound (original vocals, speaker-sound removal, hearing yourself), Importing
## (GPU/CPU, USDB login, YouTube sign-in) and Folders. Help text sits under each
## setting instead of in tooltips, so it can be read on a TV.
## Saved to user://settings.cfg on Save; mic changes apply live while the page
## is open and are undone on Cancel (or Esc).

const Main := preload("res://scripts/ui/main.gd")
const PLAYER_COLORS := [Color("#7df9c8"), Color("#ff9f43")]
const SECTIONS := ["Singers & mics", "Calibration", "Sound", "Importing", "Folders"]

signal saved
signal closed

## The app's microphone, for the live meter and to apply changes at once.
var mic: MicInput

var _gen: LineEdit
var _songs: LineEdit
var _uv: LineEdit
var _youtube_cookies: LineEdit
var _youtube_browser: OptionButton
const YOUTUBE_BROWSERS := ["", "firefox", "edge", "chrome", "brave"]
var _import_device: OptionButton
var _lyrics_source: OptionButton
var _guide: CheckButton
var _usdb: CheckButton
var _usdb_user: LineEdit
var _usdb_pass: LineEdit
var _guide_vol: HSlider
var _singers: OptionButton
## Per player: {card, name: LineEdit, device, channel: OptionButton,
## channel_row, gain, gate: HSlider, delay: SpinBox, meter: LevelMeter,
## state: Label}
var _p: Array = []
var _calibrate: Button
var _cal_status: Label
var _cal_steps: Array = []  # per step: {panel: PanelContainer, num: Label, text: Label}
var _cal: Calibration
var _bleed: CheckButton
var _monitor: CheckButton
var _monitor_vol: HSlider
var _reverb: HSlider
var _dir_dialog: FileDialog
var _dir_target: LineEdit
var _nav: Array[Button] = []
var _pages: Array[Control] = []
var _scroll: ScrollContainer
var _section := 0
const VOICE_TEST_S := 10.0
var _vt_btn: Button
var _vt_status: Label
var _vt_left := 0.0
var _vt_stats: Array = []  # per voice: {sound, note, conf}


class LevelMeter extends Control:
	## Live input level in dBFS with the noise gate marked: below the line is
	## silence. Green while a note is detected.
	var value := -70.0
	var gate := -40.0
	var lo := -70.0
	var hi := -10.0
	var voiced := false

	func _init() -> void:
		custom_minimum_size = Vector2(200, 22)
		mouse_filter = MOUSE_FILTER_IGNORE

	func _process(_d: float) -> void:
		queue_redraw()

	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		draw_rect(r, Main.FIELD)
		var k := clampf((value - lo) / (hi - lo), 0.0, 1.0)
		var g := clampf((gate - lo) / (hi - lo), 0.0, 1.0)
		var fill: Color = Main.GOOD if voiced else (Main.ACCENT_2 if value >= gate else Main.FAINT)
		draw_rect(Rect2(Vector2.ZERO, Vector2(size.x * k, size.y)), fill)
		var gx := size.x * g
		draw_line(Vector2(gx, -4), Vector2(gx, size.y + 4), Main.GOLD, 3.0)


func _init() -> void:
	set_anchors_preset(PRESET_FULL_RECT)
	visible = false
	mouse_filter = MOUSE_FILTER_STOP
	add_child(Main._backdrop())
	var margin := MarginContainer.new()
	margin.set_anchors_preset(PRESET_FULL_RECT)
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, 72)
	for side in ["top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 44)
	add_child(margin)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 28)
	margin.add_child(col)

	var head := HBoxContainer.new()
	col.add_child(head)
	var title := Label.new()
	title.theme_type_variation = "Title"
	title.text = "Settings"
	head.add_child(title)
	head.add_child(Main.spacer())
	head.add_child(Main.button("Cancel", cancel, "Ghost"))
	head.add_child(Main.button("Save", save_and_close, "Primary"))

	var body := HBoxContainer.new()
	body.size_flags_vertical = SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 40)
	col.add_child(body)
	var nav := VBoxContainer.new()
	nav.custom_minimum_size.x = 360
	nav.add_theme_constant_override("separation", 8)
	body.add_child(nav)
	var group := ButtonGroup.new()
	for i in SECTIONS.size():
		var b := Button.new()
		b.theme_type_variation = "Nav"
		b.text = SECTIONS[i]
		b.toggle_mode = true
		b.button_group = group
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.pressed.connect(show_section.bind(i))
		b.focus_entered.connect(show_section.bind(i))
		nav.add_child(b)
		_nav.append(b)
	_scroll = ScrollContainer.new()
	_scroll.size_flags_horizontal = SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.follow_focus = true
	body.add_child(_scroll)
	var holder := VBoxContainer.new()
	holder.size_flags_horizontal = SIZE_EXPAND_FILL
	_scroll.add_child(holder)
	for s in SECTIONS:
		var page := VBoxContainer.new()
		page.size_flags_horizontal = SIZE_EXPAND_FILL
		page.add_theme_constant_override("separation", 24)
		page.visible = false
		holder.add_child(page)
		_pages.append(page)

	_build_singers(_pages[0])
	_build_calibration(_pages[1])
	_build_sound(_pages[2])
	_build_importing(_pages[3])
	_build_folders(_pages[4])

	_dir_dialog = FileDialog.new()
	_dir_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_dir_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_dir_dialog.use_native_dialog = true
	_dir_dialog.dir_selected.connect(func(p): if _dir_target: _dir_target.text = p)
	_dir_dialog.file_selected.connect(func(p): if _dir_target: _dir_target.text = p)
	add_child(_dir_dialog)
	show_section(0)


# --- Sections -----------------------------------------------------------------


func _build_singers(page: VBoxContainer) -> void:
	var c := _card(page, "")
	_singers = OptionButton.new()
	_singers.add_item("1 singer")
	_singers.add_item("2 singers, a mic each")
	_singers.item_selected.connect(func(_i): _apply_live())
	_field(c, "Singers", "Two singers need a mic each: two inputs, or one stereo input with a mic on the left and one on the right.", _singers)
	for i in Settings.MAX_PLAYERS:
		_p.append(_player_card(page, i))


func _player_card(page: VBoxContainer, i: int) -> Dictionary:
	var p := {}
	var c := _card(page, "")
	p.card = c.get_parent()
	var head := HBoxContainer.new()
	c.add_child(head)
	var dot := ColorRect.new()
	dot.color = PLAYER_COLORS[i]
	dot.custom_minimum_size = Vector2(14, 40)
	dot.size_flags_vertical = SIZE_SHRINK_CENTER
	head.add_child(dot)
	var h := Label.new()
	h.theme_type_variation = "Heading"
	h.text = "Microphone %d" % (i + 1)
	head.add_child(h)
	head.add_child(Main.spacer())
	p.name = LineEdit.new()
	p.name.custom_minimum_size.x = 320
	p.name.placeholder_text = "Player %d" % (i + 1)
	head.add_child(p.name)

	p.device = OptionButton.new()
	p.device.fit_to_longest_item = false
	p.device.clip_text = true
	p.device.item_selected.connect(func(_i): _apply_live())
	_field(c, "Input", "The input this mic is plugged into.", p.device)
	p.channel = OptionButton.new()
	for name in MicVoice.CHANNEL_NAMES:
		p.channel.add_item(name)
	p.channel.item_selected.connect(func(_i): _apply_live())
	p.channel_row = _field(c, "Channel", "Two mics on one stereo input: usually mic 1 left, mic 2 right.", p.channel)

	var lvl := VBoxContainer.new()
	lvl.add_theme_constant_override("separation", 6)
	p.meter = LevelMeter.new()
	p.meter.size_flags_horizontal = SIZE_EXPAND_FILL
	lvl.add_child(p.meter)
	p.state = Label.new()
	p.state.theme_type_variation = "Subtle"
	p.state.clip_text = true
	lvl.add_child(p.state)
	_field(c, "Live level", "Sing to check it. The gold line is the noise gate: quieter sound counts as silence.", lvl)
	p.gain = _slider(c, "Mic sensitivity", "Raise it if quiet singing is not detected, then calibrate again.", 25, 800, 25, "%d %%")
	p.gain.value_changed.connect(func(_v): _apply_live())
	p.gate = _slider(c, "Noise gate", "Set it just above your level when you are quiet, or use Calibration.", -70, -10, 1, "%d dB")
	p.gate.value_changed.connect(func(_v): _apply_live())
	p.delay = SpinBox.new()
	p.delay.min_value = 0
	p.delay.max_value = 1000
	p.delay.step = 5
	p.delay.suffix = "ms"
	p.delay.size_flags_horizontal = SIZE_SHRINK_BEGIN
	p.delay.custom_minimum_size.x = 220
	_field(c, "Mic delay", "Raise it if hits register late, lower it if early. Calibration measures it.", p.delay)
	return p


func _build_calibration(page: VBoxContainer) -> void:
	var c := _card(page, "Calibrate the microphones")
	var intro := _text("Takes about 20 seconds. It measures how quiet the room is, how late the microphones hear the speakers, and checks each mic. With Moonlight, connect the stream first so the clicks play through the TV.")
	c.add_child(intro)
	var steps := HBoxContainer.new()
	steps.add_theme_constant_override("separation", 18)
	c.add_child(steps)
	for s in [["1", "Stay quiet", "Sets the noise gate"], ["2", "Listen to clicks", "Point mics at the speakers"],
			["3", "Sing a long note", "Each into their own mic"]]:
		var panel := PanelContainer.new()
		panel.theme_type_variation = "Inset"
		panel.size_flags_horizontal = SIZE_EXPAND_FILL
		steps.add_child(panel)
		var box := HBoxContainer.new()
		panel.add_child(box)
		var num := Label.new()
		num.theme_type_variation = "Heading"
		num.text = s[0]
		num.custom_minimum_size.x = 40
		box.add_child(num)
		var v := VBoxContainer.new()
		v.add_theme_constant_override("separation", 2)
		box.add_child(v)
		var t := Label.new()
		t.text = s[1]
		v.add_child(t)
		var sub := Label.new()
		sub.theme_type_variation = "Subtle"
		sub.text = s[2]
		v.add_child(sub)
		_cal_steps.append({"panel": panel, "num": num, "text": t})
	var row := HBoxContainer.new()
	c.add_child(row)
	_calibrate = Main.button("Start calibration", _toggle_calibration, "Primary")
	row.add_child(_calibrate)
	_cal_status = _text("")
	_cal_status.add_theme_color_override("font_color", Main.GOLD)
	c.add_child(_cal_status)
	_set_cal_step(0)

	c = _card(page, "Test my voice")
	c.add_child(_text("Sing a few lines, as you would in a song, for %d seconds. It shows how often a clear note was found while you were singing, and saves the recording (mic-test-1.wav) so a problem can be looked into." % int(VOICE_TEST_S)))
	_vt_btn = Main.button("Start the voice test", _toggle_voice_test, "Primary")
	_vt_btn.size_flags_horizontal = SIZE_SHRINK_BEGIN
	c.add_child(_vt_btn)
	_vt_status = _text("")
	_vt_status.add_theme_color_override("font_color", Main.GOLD)
	c.add_child(_vt_status)


func _build_sound(page: VBoxContainer) -> void:
	var c := _card(page, "Original vocals")
	_guide = _toggle(c, "Keep the original singer", "Mixed quietly under the music. Press V while singing to switch.")
	_guide_vol = _slider(c, "Their volume", "Up / Down while singing also change it.", 5, 100, 5, "%d %%")
	c = _card(page, "Speakers")
	_bleed = _toggle(c, "Ignore the music from the speakers", "Subtracts what the game plays from the mic, so a loud TV cannot score on its own.")
	c = _card(page, "Hear yourself")
	_monitor = _toggle(c, "Play the mics through the speakers", "Adds a delay. Over Moonlight, leave it off and hear each other in the room.")
	_monitor_vol = _slider(c, "Playback volume", "Only how loud you hear yourself; detection uses Mic sensitivity.", 0, 800, 10, "%d %%")
	_reverb = _slider(c, "Reverb", "", 0, 100, 5, "%d %%")
	c.add_child(_text("For amplified voices, route the mics to a local mixer or karaoke speaker and keep a feed per singer going to the PC. A low-cut filter always removes hum below 90 Hz."))


func _build_importing(page: VBoxContainer) -> void:
	var c := _card(page, "Processing")
	_import_device = OptionButton.new()
	_import_device.add_item("CPU (slower)")
	_import_device.add_item("GPU (graphics card, faster)")
	_import_device.add_item("Low-spec (no AI, USDB charts only)")
	_import_device.size_flags_horizontal = SIZE_SHRINK_BEGIN
	_field(c, "Import processing", "Use CPU only if imports fail with a graphics card or driver error. Low-spec needs no graphics card: it plays the original mix (singer included) with a USDB chart, or with timed lyrics only (no notes or score) when USDB has none.", _import_device)
	_lyrics_source = OptionButton.new()
	for label in ["Auto (USDB, then LRCLIB, then YouTube)", "USDB charts only", "LRCLIB only", "YouTube subtitles only"]:
		_lyrics_source.add_item(label)
	_lyrics_source.size_flags_horizontal = SIZE_SHRINK_BEGIN
	_field(c, "Lyrics from", "USDB charts have notes and scoring. LRCLIB and YouTube subtitles give timed lyrics only in Low-spec; the other modes time them to the singer.", _lyrics_source)
	c = _card(page, "USDB charts")
	_usdb = _toggle(c, "Use hand-made charts", "Look up usdb.animux.de first. Needs a free account.")
	_usdb_user = LineEdit.new()
	_usdb_user.placeholder_text = "Your USDB username"
	_field(c, "Username", "", _usdb_user)
	_usdb_pass = LineEdit.new()
	_usdb_pass.secret = true
	_usdb_pass.placeholder_text = "Stored only on this PC"
	_field(c, "Password", "", _usdb_pass)
	c = _card(page, "YouTube")
	_youtube_browser = OptionButton.new()
	for label in ["Off", "Firefox", "Edge", "Chrome", "Brave"]:
		_youtube_browser.add_item(label)
	_youtube_browser.size_flags_horizontal = SIZE_SHRINK_BEGIN
	_field(c, "Sign in with browser", "If YouTube asks to sign in: use the YouTube sign-in of this browser on this PC (sign in at youtube.com there first). Firefox works best; Chrome and Edge must be closed and may still refuse.", _youtube_browser)
	_youtube_cookies = _path_row(c, "Sign-in file (optional)", "Only if YouTube asks to sign in. Keep this file private: it can open your account.", true)
	_youtube_cookies.placeholder_text = "Private cookies.txt file, if YouTube asks you to sign in"
	var youtube_help := LinkButton.new()
	youtube_help.text = "How to export YouTube sign-in cookies"
	youtube_help.pressed.connect(func():
		OS.shell_open("https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies"))
	_field(c, "", "", youtube_help)


func _build_folders(page: VBoxContainer) -> void:
	var c := _card(page, "Folders")
	_songs = _path_row(c, "Songs folder", "Where imported songs are kept.")
	_gen = _path_row(c, "Generator folder", "The generator/ folder of this project.")
	_uv = LineEdit.new()
	_field(c, "uv command", "uv, or its full path if it is not on PATH.", _uv)
	var version := str(Settings.install_defaults.get("app/version", ""))
	if version != "":
		_field(c, "Installed version", "", Main.big_label(version, 22, Main.MUTED))


# --- Opening, saving ------------------------------------------------------------


func open() -> void:
	_gen.text = Settings.generator_dir
	_songs.text = Settings.songs_dir
	_uv.text = Settings.uv_command
	_import_device.select({"cpu": 0, "cuda": 1, "light": 2}.get(Settings.import_device, 1))
	_lyrics_source.select(maxi(0, Settings.LYRICS_SOURCES.find(Settings.lyrics_source)))
	_youtube_cookies.text = Settings.youtube_cookies_file
	_youtube_browser.select(maxi(0, YOUTUBE_BROWSERS.find(Settings.youtube_browser)))
	_usdb.button_pressed = Settings.use_usdb
	_usdb_user.text = Settings.usdb_user
	_usdb_pass.text = Settings.usdb_password
	_guide.button_pressed = Settings.guide_vocal
	_guide_vol.value = maxi(5, Settings.guide_volume)
	var devices := MicInput.input_devices()
	_singers.select(Settings.player_count - 1)
	for i in _p.size():
		var dev: OptionButton = _p[i].device
		dev.clear()
		dev.add_item("System default")
		for d in devices:
			if d != "Default":
				dev.add_item(d)
		dev.select(0)
		for k in dev.item_count:
			if dev.get_item_text(k) == str(Settings.player_devices[i]):
				dev.select(k)
		_p[i].name.text = Settings.player_names[i]
		_p[i].channel.select(Settings.player_channels[i])
		_p[i].gate.value = Settings.player_gates[i]
		_p[i].gain.value = Settings.player_gains[i]
		_p[i].delay.value = Settings.player_delays[i]
	_cal_status.text = ""
	_set_cal_step(0)
	_show_player_rows()
	_bleed.button_pressed = Settings.remove_bleed
	_monitor.button_pressed = Settings.monitor
	_monitor_vol.value = Settings.monitor_volume
	_reverb.value = Settings.monitor_reverb
	show()
	show_section(_section)
	_nav[_section].grab_focus.call_deferred()


func show_section(i: int) -> void:
	_section = clampi(i, 0, _pages.size() - 1)
	for k in _pages.size():
		_pages[k].visible = k == _section
	if not _nav[_section].button_pressed:
		_nav[_section].button_pressed = true
	if _scroll:
		_scroll.scroll_vertical = 0


func cancel() -> void:
	if _vt_left > 0.0:
		_finish_voice_test(false)
	_revert_live()
	hide()
	closed.emit()


func save_and_close() -> void:
	if _vt_left > 0.0:
		_finish_voice_test(false)
	_save()
	hide()
	closed.emit()


func _unhandled_input(event: InputEvent) -> void:
	if visible and event.is_action_pressed("ui_cancel"):
		cancel()
		get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if not visible or mic == null:
		return
	if _vt_left > 0.0:
		_voice_test_tick(delta)
	for i in mini(_p.size(), mic.voices.size()):
		var v: MicVoice = mic.voices[i]
		var db := linear_to_db(maxf(v.level, 1e-5))
		var meter: LevelMeter = _p[i].meter
		meter.value = lerpf(meter.value, clampf(db, -70.0, -10.0), 0.3)
		meter.gate = _p[i].gate.value
		meter.voiced = not is_nan(v.midi)
		var state := "singing %s" % _note_name(v.midi) if not is_nan(v.midi) \
				else ("quiet" if db < _p[i].gate.value else "sound, but no clear note")
		if v.external and v.packets == 0:
			_p[i].state.text = mic.helper_status if mic.helper_status != "" else "starting…"
		else:
			_p[i].state.text = "%d dB · %s" % [int(round(db)), state]


static func _note_name(midi: float) -> String:
	const NAMES := ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
	var m := int(round(midi))
	return "%s%d" % [NAMES[posmod(m, 12)], m / 12 - 1]


func _show_player_rows() -> void:
	var n := _singers.selected + 1
	for i in _p.size():
		_p[i].card.visible = i < n
		_p[i].channel_row.visible = n > 1
		_p[i].name.visible = n > 1


func _device_of(i: int) -> String:
	var dev: OptionButton = _p[i].device
	return "" if dev.selected <= 0 else dev.get_item_text(dev.selected)


func _apply_live() -> void:
	## Lets the meters (and calibration) use the settings being edited.
	_show_player_rows()
	if mic == null:
		return
	var n := _singers.selected + 1
	var channels := []
	var gates := []
	var devices := []
	var gains := []
	for i in n:
		channels.append(MicVoice.Channel.MIX if n == 1 else _p[i].channel.selected)
		gates.append(int(_p[i].gate.value))
		devices.append(_device_of(i))
		gains.append(int(_p[i].gain.value))
	mic.configure(channels, gates, devices, gains)


func _revert_live() -> void:
	## Cancel: back to the saved device and players.
	_stop_calibration()
	Settings.apply_mic_device()
	if mic:
		mic.apply_settings()


# --- Calibration ------------------------------------------------------------------


func _toggle_calibration() -> void:
	if _cal and _cal.running:
		_stop_calibration()
		_cal_status.text = "Calibration stopped."
		_set_cal_step(0)
	else:
		_start_calibration()


func _start_calibration() -> void:
	if mic == null:
		return
	_apply_live()
	if _cal == null:
		_cal = Calibration.new()
		_cal.mic = mic
		_cal.step.connect(func(i, text):
			_set_cal_step(i)
			_cal_status.text = text)
		_cal.finished.connect(_on_calibrated)
		add_child(_cal)
	_calibrate.text = "Stop"
	_cal.start()


func _stop_calibration() -> void:
	if _cal and _cal.running:
		_cal.cancel()
	if _calibrate:
		_calibrate.text = "Start calibration"


func _set_cal_step(current: int) -> void:
	## current: 1..3 while running, 0 idle, 4 when finished.
	for k in _cal_steps.size():
		var s: Dictionary = _cal_steps[k]
		var n := k + 1
		var color: Color = Main.GOOD if n < current else (Main.ACCENT if n == current else Main.FAINT)
		s.num.add_theme_color_override("font_color", color)
		s.num.text = "✓" if n < current else str(n)
		s.text.add_theme_color_override("font_color", Main.TEXT if n <= current else Main.MUTED)
		var box := Main._box(Color(color, 0.12) if n <= current else Color(0, 0, 0, 0.22), 14, 22, 18,
				Color(color, 0.8) if n == current else Color(0, 0, 0, 0), 2)
		s.panel.add_theme_stylebox_override("panel", box)


func _on_calibrated(r: Dictionary) -> void:
	_calibrate.text = "Calibrate again"
	_set_cal_step(4)
	var lines := []
	for i in r.gates_db.size():
		_p[i].gate.value = r.gates_db[i]
	var delays := []
	for i in r.delays_ms.size():
		if r.delays_ms[i] >= 0:
			_p[i].delay.value = r.delays_ms[i]
			delays.append("%d ms" % r.delays_ms[i])
		else:
			delays.append("not heard")
	if r.delay_ms >= 0:
		lines.append("Mic delay measured: %s." % ", ".join(delays))
	var gates := ", ".join(r.gates_db.map(func(g): return "%d dB" % g))
	lines.append("Noise gate set to %s (room noise %s)." % [gates,
			", ".join(r.noise_db.map(func(g): return "%d dB" % g))])
	lines.append_array(r.messages)
	if r.messages.is_empty():
		lines.append("Everything sounds right. Press Save to keep it.")
	else:
		lines.append("Press Save to keep what was measured, or fix it and calibrate again.")
	_cal_status.text = "\n".join(lines)


func _toggle_voice_test() -> void:
	if _vt_left > 0.0:
		_finish_voice_test(false)
		return
	if mic == null:
		return
	_apply_live()
	_vt_stats.clear()
	for v in mic.voices:
		_vt_stats.append({"sound": 0, "note": 0, "conf": 0.0, "db": 0.0})
	_set_recording(true)
	_vt_left = VOICE_TEST_S
	_vt_btn.text = "Stop"


func _voice_test_tick(delta: float) -> void:
	_vt_left -= delta
	for i in mini(_vt_stats.size(), mic.voices.size()):
		var v: MicVoice = mic.voices[i]
		var db := linear_to_db(maxf(v.level, 1e-5))
		# Frames where the mic hears more than the room: the singer is singing.
		if db >= _p[i].gate.value + 6.0:
			var s: Dictionary = _vt_stats[i]
			s.sound += 1
			s.db += db
			s.conf += v.confidence
			if not is_nan(v.midi):
				s.note += 1
	_vt_status.text = "Sing now… %d s left" % ceili(maxf(_vt_left, 0.0))
	if _vt_left <= 0.0:
		_finish_voice_test(true)


func _finish_voice_test(complete: bool) -> void:
	_vt_left = 0.0
	_vt_btn.text = "Start the voice test"
	_set_recording(false)
	if not complete:
		_vt_status.text = "Voice test stopped."
		return
	var lines := []
	for i in _vt_stats.size():
		var s: Dictionary = _vt_stats[i]
		var who := "Mic %d: " % (i + 1) if _vt_stats.size() > 1 else ""
		if s.sound < 10:
			lines.append(who + "almost nothing above the noise gate. Raise Mic sensitivity or lower the noise gate, and check the input.")
			continue
		var share: float = float(s.note) / s.sound
		lines.append(who + "a clear note %d %% of the time you sang (level %d dB, clarity %d %%)." % [
				int(round(share * 100.0)), int(round(s.db / s.sound)), int(round(s.conf / s.sound * 100.0))])
		if share < 0.5:
			lines.append("That is low: try singing closer to the mic, and turn off noise suppression or voice effects for this mic in Windows or the headset's app.")
	var saved := _save_recordings()
	if saved != "":
		lines.append("Recording saved: " + saved)
	_vt_status.text = "\n".join(lines)


func _set_recording(on: bool) -> void:
	mic._dsp_lock.lock()
	for v in mic.voices:
		v.recording_on = on
		if on:
			v.recording = PackedFloat32Array()
	mic._dsp_lock.unlock()


func _save_recordings() -> String:
	## Writes each mic's analysed signal as a 16-bit WAV next to settings.cfg.
	var paths := []
	mic._dsp_lock.lock()
	for i in mic.voices.size():
		var xs: PackedFloat32Array = mic.voices[i].recording
		if xs.is_empty():
			continue
		var data := PackedByteArray()
		data.resize(xs.size() * 2)
		for k in xs.size():
			data.encode_s16(k * 2, int(clampf(xs[k], -1.0, 1.0) * 32767.0))
		var wav := AudioStreamWAV.new()
		wav.format = AudioStreamWAV.FORMAT_16_BITS
		wav.mix_rate = int(mic.analysis_rate())
		wav.stereo = false
		wav.data = data
		var path := ProjectSettings.globalize_path("user://mic-test-%d.wav" % (i + 1))
		if wav.save_to_wav(path) == OK:
			paths.append(path)
		mic.voices[i].recording = PackedFloat32Array()
	mic._dsp_lock.unlock()
	return ", ".join(paths)


func _save() -> void:
	_stop_calibration()
	Settings.generator_dir = _gen.text.strip_edges()
	Settings.songs_dir = _songs.text.strip_edges()
	Settings.uv_command = _uv.text.strip_edges() if _uv.text.strip_edges() != "" else "uv"
	Settings.youtube_cookies_file = _youtube_cookies.text.strip_edges()
	Settings.youtube_browser = YOUTUBE_BROWSERS[clampi(_youtube_browser.selected, 0, YOUTUBE_BROWSERS.size() - 1)]
	Settings.import_device = ["cpu", "cuda", "light"][clampi(_import_device.selected, 0, 2)]
	Settings.lyrics_source = Settings.LYRICS_SOURCES[clampi(_lyrics_source.selected, 0, Settings.LYRICS_SOURCES.size() - 1)]
	Settings.use_usdb = _usdb.button_pressed
	Settings.usdb_user = _usdb_user.text.strip_edges()
	Settings.usdb_password = _usdb_pass.text
	Settings.guide_vocal = _guide.button_pressed
	Settings.guide_volume = int(_guide_vol.value)
	Settings.player_count = _singers.selected + 1
	for i in _p.size():
		Settings.player_devices[i] = _device_of(i)
		Settings.player_delays[i] = int(_p[i].delay.value)
		Settings.player_names[i] = _p[i].name.text.strip_edges()
		Settings.player_channels[i] = _p[i].channel.selected
		Settings.player_gates[i] = int(_p[i].gate.value)
		Settings.player_gains[i] = int(_p[i].gain.value)
	Settings.remove_bleed = _bleed.button_pressed
	Settings.monitor = _monitor.button_pressed
	Settings.monitor_volume = int(_monitor_vol.value)
	Settings.monitor_reverb = int(_reverb.value)
	Settings.save_settings()
	Settings.apply_mic_device()
	if mic:
		mic.apply_settings()
	saved.emit()


# --- Building blocks -------------------------------------------------------------


func _card(page: VBoxContainer, heading: String) -> VBoxContainer:
	var panel := PanelContainer.new()
	panel.theme_type_variation = "Card"
	page.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 22)
	panel.add_child(box)
	if heading != "":
		var h := Label.new()
		h.theme_type_variation = "Heading"
		h.text = heading
		box.add_child(h)
	return box


func _text(text: String) -> Label:
	var l := Label.new()
	l.theme_type_variation = "Subtle"
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = 300
	return l


func _field(box: VBoxContainer, label: String, help: String, control: Control) -> HBoxContainer:
	## One setting: its name and help on the left, the control on the right.
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 32)
	box.add_child(row)
	var left := VBoxContainer.new()
	left.custom_minimum_size.x = 460
	left.add_theme_constant_override("separation", 4)
	left.size_flags_vertical = SIZE_SHRINK_CENTER
	row.add_child(left)
	if label != "":
		var l := Label.new()
		l.text = label
		left.add_child(l)
	if help != "":
		left.add_child(_text(help))
	if control.size_flags_horizontal == SIZE_FILL:
		control.size_flags_horizontal = SIZE_EXPAND_FILL
	control.size_flags_vertical = SIZE_SHRINK_CENTER
	row.add_child(control)
	return row


func _toggle(box: VBoxContainer, label: String, help: String) -> CheckButton:
	var c := CheckButton.new()
	c.size_flags_horizontal = SIZE_SHRINK_END
	_field(box, label, help, c)
	return c


func _slider(box: VBoxContainer, label: String, help: String, lo: float, hi: float,
		step: float, fmt: String) -> HSlider:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 20)
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.size_flags_horizontal = SIZE_EXPAND_FILL
	s.size_flags_vertical = SIZE_SHRINK_CENTER
	s.custom_minimum_size.y = 36
	var l := Label.new()
	l.custom_minimum_size.x = 120
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	l.text = fmt % int(lo)
	s.value_changed.connect(func(v): l.text = fmt % int(v))
	row.add_child(s)
	row.add_child(l)
	_field(box, label, help, row)
	return s


func _path_row(box: VBoxContainer, label: String, help: String, choose_file := false) -> LineEdit:
	var row := HBoxContainer.new()
	var edit := LineEdit.new()
	edit.size_flags_horizontal = SIZE_EXPAND_FILL
	row.add_child(edit)
	var b := Main.button("Browse…", func():
		_dir_target = edit
		_dir_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE if choose_file else FileDialog.FILE_MODE_OPEN_DIR
		_dir_dialog.filters = PackedStringArray(["*.txt ; Netscape cookies.txt"]) if choose_file else PackedStringArray()
		_dir_dialog.title = "Choose private YouTube cookies.txt" if choose_file else "Choose folder"
		if edit.text != "":
			if choose_file:
				_dir_dialog.current_path = edit.text
			else:
				_dir_dialog.current_dir = edit.text
		_dir_dialog.popup_centered_ratio(0.6))
	row.add_child(b)
	_field(box, label, help, row)
	return edit
