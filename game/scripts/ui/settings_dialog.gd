extends AcceptDialog
## Settings in two tabs: General (folders, USDB, original vocals) and
## Microphones (device, one or two singers with a channel, noise gate and live
## meter each, mic delay, calibration, speaker-sound removal, hearing
## yourself). Saved to user://settings.cfg on Save; mic changes apply live
## while the dialog is open and are undone on Cancel.

signal saved

## The app's microphone, for the live meter and to apply changes at once.
var mic: MicInput

var _gen: LineEdit
var _songs: LineEdit
var _uv: LineEdit
var _youtube_cookies: LineEdit
var _import_device: OptionButton
var _guide: CheckBox
var _usdb: CheckBox
var _usdb_user: LineEdit
var _usdb_pass: LineEdit
var _guide_vol: HSlider
var _singers: OptionButton
## Per player: {name: LineEdit, device, channel: OptionButton, gate: HSlider,
## delay: SpinBox, meter: ProgressBar, state: Label, rows: [Control]}
var _p: Array = []
var _calibrate: Button
var _cal_status: Label
var _cal: Calibration
var _bleed: CheckBox
var _monitor: CheckBox
var _monitor_vol: HSlider
var _reverb: HSlider
var _dir_dialog: FileDialog
var _dir_target: LineEdit


func _init() -> void:
	title = "Settings"
	ok_button_text = "Save"
	add_cancel_button("Cancel")
	min_size = Vector2i(1400, 0)
	var tabs := TabContainer.new()
	add_child(tabs)

	var general := _grid(tabs, "General")
	_gen = _path_row(general, "Generator folder")
	_songs = _path_row(general, "Songs folder")
	_uv = LineEdit.new()
	_uv.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_uv.tooltip_text = "uv, or its full path if it is not on PATH"
	_row(general, "uv command", _uv)
	_import_device = OptionButton.new()
	_import_device.add_item("CPU (slower, avoids GPU processing)")
	_import_device.add_item("GPU (faster, uses the graphics card)")
	_row(general, "Import processing", _import_device)
	_youtube_cookies = _path_row(general, "YouTube sign-in (optional)", true)
	_youtube_cookies.placeholder_text = "Private cookies.txt file, if YouTube asks you to sign in"
	_youtube_cookies.tooltip_text = "Choose a Netscape cookies.txt file you supply. Keep it private: it can grant access to your account. Leave blank to import without sign-in. Browser cookies are never read automatically."
	var youtube_help := LinkButton.new()
	youtube_help.text = "How to export YouTube sign-in cookies"
	youtube_help.pressed.connect(func():
		OS.shell_open("https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies"))
	_row(general, "", youtube_help)
	_usdb = _check(general, "USDB charts", "Use a hand-made chart from usdb.animux.de when there is one")
	_usdb_user = LineEdit.new()
	_usdb_user.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_usdb_user.placeholder_text = "your USDB username (free account)"
	_row(general, "USDB user", _usdb_user)
	_usdb_pass = LineEdit.new()
	_usdb_pass.secret = true
	_usdb_pass.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_usdb_pass.placeholder_text = "stored only on this PC"
	_row(general, "USDB password", _usdb_pass)
	_guide = _check(general, "Original vocals", "Keep the original singer in the music (V while singing)")
	_guide_vol = _slider(general, "Their volume", 5, 100, 5, "%d %%")

	var m := _grid(tabs, "Microphones")
	_singers = OptionButton.new()
	_singers.add_item("1 singer")
	_singers.add_item("2 singers, a mic each")
	_singers.item_selected.connect(func(_i): _apply_live())
	_row(m, "Singers", _singers)
	for i in Settings.MAX_PLAYERS:
		_p.append(_player_rows(m, i))
	_calibrate = Button.new()
	_calibrate.text = "Calibrate…"
	_calibrate.tooltip_text = "Measures the room's quiet level and the mic delay, and checks each mic (about 20 s). For TV/Moonlight, connect the stream first and play the clicks through the TV speakers."
	_calibrate.pressed.connect(_start_calibration)
	_row(m, "Calibration", _calibrate)
	_calibrate.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_cal_status = Label.new()
	_cal_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_cal_status.custom_minimum_size.x = 900
	_cal_status.add_theme_color_override("font_color", Color("#ffc94d"))
	_row(m, "", _cal_status)
	_bleed = _check(m, "Speaker sound", "Ignore the music coming from the speakers")
	_monitor = _check(m, "Hear yourself", "Play microphones through the speakers (adds delay)")
	_monitor.tooltip_text = "For TV/Moonlight, leave this off and hear each other naturally. For amplified voices, connect the microphones directly to a local mixer or karaoke speaker. Headset sidetone is another option when wearing headphones. Pitch detection works with this off."
	_monitor_vol = _slider(m, "Playback volume", 0, 800, 10, "%d %%")
	_monitor_vol.tooltip_text = "Changes only how loudly you hear your voice. For quiet-voice pitch detection, use Mic sensitivity above."
	_reverb = _slider(m, "Reverb", 0, 100, 5, "%d %%")
	var note := Label.new()
	note.text = "TV / Moonlight: leave Hear yourself off to hear each other naturally. For amplified voices, route microphones directly to a local mixer or karaoke speaker. Calibrate with Moonlight connected and sound playing through the TV; this aligns scoring, not audible voice playback."
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.custom_minimum_size.x = 1200
	note.add_theme_font_size_override("font_size", 22)
	note.add_theme_color_override("font_color", Color("#a59fc0"))
	m.get_parent().add_child(note)

	_dir_dialog = FileDialog.new()
	_dir_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_dir_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_dir_dialog.use_native_dialog = true
	_dir_dialog.dir_selected.connect(func(p): if _dir_target: _dir_target.text = p)
	_dir_dialog.file_selected.connect(func(p): if _dir_target: _dir_target.text = p)
	add_child(_dir_dialog)
	confirmed.connect(_save)
	canceled.connect(_revert_live)


func open() -> void:
	_gen.text = Settings.generator_dir
	_songs.text = Settings.songs_dir
	_uv.text = Settings.uv_command
	_import_device.select(1 if Settings.import_device == "cuda" else 0)
	_youtube_cookies.text = Settings.youtube_cookies_file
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
	_show_player_rows()
	_bleed.button_pressed = Settings.remove_bleed
	_monitor.button_pressed = Settings.monitor
	_monitor_vol.value = Settings.monitor_volume
	_reverb.value = Settings.monitor_reverb
	popup_centered()


func _process(_delta: float) -> void:
	if not visible or mic == null:
		return
	for i in mini(_p.size(), mic.voices.size()):
		var v: MicVoice = mic.voices[i]
		var db := linear_to_db(maxf(v.level, 1e-5))
		_p[i].meter.value = lerpf(_p[i].meter.value, clampf(db, -70.0, -10.0), 0.3)
		var state := "voice" if not is_nan(v.midi) else ("quiet" if db < _p[i].gate.value else "no clear note")
		if v.external and v.packets == 0:
			_p[i].state.text = mic.helper_status if mic.helper_status != "" else "starting…"
		else:
			_p[i].state.text = "%d dB · %s" % [int(round(db)), state]


func _player_rows(grid: GridContainer, i: int) -> Dictionary:
	## Rows of one player: name, device and channel; level; noise gate; delay.
	var p := {"rows": []}
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.name = LineEdit.new()
	p.name.custom_minimum_size.x = 220
	p.name.placeholder_text = "Player %d" % (i + 1)
	row.add_child(p.name)
	p.device = OptionButton.new()
	p.device.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.device.fit_to_longest_item = false
	p.device.clip_text = true
	p.device.tooltip_text = "The input this player's mic is plugged into. Two mics can share one stereo input (left and right channel) or use two inputs."
	p.device.item_selected.connect(func(_i): _apply_live())
	row.add_child(p.device)
	p.channel = OptionButton.new()
	for c in MicVoice.CHANNEL_NAMES:
		p.channel.add_item(c)
	p.channel.tooltip_text = "A plain mic: Both channels. Two mics on one stereo input or receiver: usually mic 1 left and mic 2 right."
	p.channel.item_selected.connect(func(_i): _apply_live())
	row.add_child(p.channel)
	p.rows.append(_row(grid, "Player %d" % (i + 1), row))
	p.rows.append(row)
	var lvl := HBoxContainer.new()
	lvl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.meter = ProgressBar.new()
	p.meter.show_percentage = false
	p.meter.min_value = -70
	p.meter.max_value = -10
	p.meter.value = -70
	p.meter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.meter.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	p.meter.custom_minimum_size = Vector2(160, 22)
	lvl.add_child(p.meter)
	p.state = Label.new()
	p.state.custom_minimum_size.x = 420
	p.state.clip_text = true
	lvl.add_child(p.state)
	p.rows.append(_row(grid, "  Level", lvl))
	p.rows.append(lvl)
	p.gain = _slider(grid, "  Mic sensitivity", 25, 800, 25, "%d %%")
	p.gain.tooltip_text = "Raise this if quiet singing is not detected. This changes pitch detection, independently of Hear yourself. Calibrate the noise gate after changing sensitivity."
	p.gain.value_changed.connect(func(_v): _apply_live())
	p.rows.append(p.gain.get_parent())
	p.rows.append(_last_label)
	p.gate = _slider(grid, "  Noise gate", -70, -10, 1, "%d dB")
	p.gate.tooltip_text = "Sound quieter than this counts as silence. Set it just above the level you see when you are quiet, or use Calibrate."
	p.gate.value_changed.connect(func(_v): _apply_live())
	p.rows.append(p.gate.get_parent())
	p.rows.append(_last_label)
	p.delay = SpinBox.new()
	p.delay.min_value = 0
	p.delay.max_value = 1000
	p.delay.step = 5
	p.delay.suffix = "ms"
	p.delay.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	p.delay.tooltip_text = "Raise it if hits register late, lower it if they register early. Calibrate measures it."
	p.rows.append(_row(grid, "  Mic delay", p.delay))
	p.rows.append(p.delay)
	return p


func _show_player_rows() -> void:
	var n := _singers.selected + 1
	for i in _p.size():
		for c in _p[i].rows:
			c.visible = i < n
		_p[i].channel.visible = n > 1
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


func _start_calibration() -> void:
	if mic == null:
		return
	_apply_live()
	if _cal == null:
		_cal = Calibration.new()
		_cal.mic = mic
		_cal.step.connect(func(_i, text): _cal_status.text = text)
		_cal.finished.connect(_on_calibrated)
		add_child(_cal)
	_calibrate.disabled = true
	_cal.start()


func _stop_calibration() -> void:
	if _cal and _cal.running:
		_cal.cancel()
	if _calibrate:
		_calibrate.disabled = false


func _on_calibrated(r: Dictionary) -> void:
	_calibrate.disabled = false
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


func _save() -> void:
	_stop_calibration()
	Settings.generator_dir = _gen.text.strip_edges()
	Settings.songs_dir = _songs.text.strip_edges()
	Settings.uv_command = _uv.text.strip_edges() if _uv.text.strip_edges() != "" else "uv"
	Settings.youtube_cookies_file = _youtube_cookies.text.strip_edges()
	Settings.import_device = "cuda" if _import_device.selected == 1 else "cpu"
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


func _grid(tabs: TabContainer, tab_name: String) -> GridContainer:
	var margin := MarginContainer.new()
	margin.name = tab_name
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	tabs.add_child(margin)
	# Scrolls when the screen is too short for every row (two singers).
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.custom_minimum_size.y = 720
	margin.add_child(scroll)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(box)
	var grid := GridContainer.new()
	grid.columns = 2
	box.add_child(grid)
	return grid


var _last_label: Label


func _row(grid: GridContainer, label: String, control: Control) -> Label:
	var l := Label.new()
	l.text = label
	grid.add_child(l)
	grid.add_child(control)
	_last_label = l
	return l


func _check(grid: GridContainer, label: String, text: String) -> CheckBox:
	var c := CheckBox.new()
	c.text = text
	_row(grid, label, c)
	return c


func _slider(grid: GridContainer, label: String, lo: float, hi: float, step: float, fmt: String) -> HSlider:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	s.custom_minimum_size.y = 32
	var l := Label.new()
	l.custom_minimum_size.x = 110
	l.text = fmt % int(lo)
	s.value_changed.connect(func(v): l.text = fmt % int(v))
	row.add_child(s)
	row.add_child(l)
	_row(grid, label, row)
	return s


func _path_row(grid: GridContainer, label: String, choose_file := false) -> LineEdit:
	var box := HBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var edit := LineEdit.new()
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(edit)
	var b := Button.new()
	b.text = "…"
	b.pressed.connect(func():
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
	box.add_child(b)
	_row(grid, label, box)
	return edit
