extends AcceptDialog
## Settings in two tabs: General (folders, original vocals) and Microphone
## (device, delay, noise gate with a live meter, speaker-sound removal, hearing
## yourself). Saved to user://settings.cfg on Save.

signal saved

## The app's microphone, for the live meter and to apply changes at once.
var mic: MicInput

var _gen: LineEdit
var _songs: LineEdit
var _uv: LineEdit
var _guide: CheckBox
var _usdb: CheckBox
var _usdb_user: LineEdit
var _usdb_pass: LineEdit
var _guide_vol: HSlider
var _mic: OptionButton
var _latency: SpinBox
var _gate: HSlider
var _meter: ProgressBar
var _meter_label: Label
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

	var m := _grid(tabs, "Microphone")
	_mic = OptionButton.new()
	_mic.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mic.fit_to_longest_item = false
	_row(m, "Microphone", _mic)
	_latency = SpinBox.new()
	_latency.min_value = 0
	_latency.max_value = 500
	_latency.step = 5
	_latency.suffix = "ms"
	_latency.tooltip_text = "Raise it if hits register late, lower it if they register early."
	_row(m, "Mic delay", _latency)
	var meter_row := HBoxContainer.new()
	meter_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_meter = ProgressBar.new()
	_meter.show_percentage = false
	_meter.min_value = -70
	_meter.max_value = -10
	_meter.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_meter.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_meter.custom_minimum_size.y = 22
	meter_row.add_child(_meter)
	_meter_label = Label.new()
	_meter_label.custom_minimum_size.x = 330
	meter_row.add_child(_meter_label)
	_row(m, "Level", meter_row)
	_gate = _slider(m, "Noise gate", -70, -10, 1, "%d dB")
	_gate.tooltip_text = "Sound quieter than this counts as silence. Set it just above the level you see when you are quiet."
	_bleed = _check(m, "Speaker sound", "Ignore the music coming from the speakers")
	_monitor = _check(m, "Hear yourself", "Play my voice through the speakers while singing")
	_monitor_vol = _slider(m, "Voice volume", 0, 100, 5, "%d %%")
	_reverb = _slider(m, "Reverb", 0, 100, 5, "%d %%")
	var note := Label.new()
	note.text = "A low-cut filter always removes hum and rumble below 90 Hz. Hearing yourself through the TV can echo: Moonlight adds delay. Headphones work best."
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
	add_child(_dir_dialog)
	confirmed.connect(_save)


func open() -> void:
	_gen.text = Settings.generator_dir
	_songs.text = Settings.songs_dir
	_uv.text = Settings.uv_command
	_usdb.button_pressed = Settings.use_usdb
	_usdb_user.text = Settings.usdb_user
	_usdb_pass.text = Settings.usdb_password
	_guide.button_pressed = Settings.guide_vocal
	_guide_vol.value = maxi(5, Settings.guide_volume)
	_mic.clear()
	_mic.add_item("System default")
	for d in MicInput.input_devices():
		if d != "Default":
			_mic.add_item(d)
	_mic.select(0)
	for i in _mic.item_count:
		if _mic.get_item_text(i) == Settings.mic_device:
			_mic.select(i)
	_latency.value = Settings.mic_latency_ms
	_gate.value = Settings.mic_gate_db
	_bleed.button_pressed = Settings.remove_bleed
	_monitor.button_pressed = Settings.monitor
	_monitor_vol.value = Settings.monitor_volume
	_reverb.value = Settings.monitor_reverb
	popup_centered()


func _process(_delta: float) -> void:
	if not visible or mic == null:
		return
	var db := linear_to_db(maxf(mic.level, 1e-5))
	_meter.value = lerpf(_meter.value, clampf(db, -70.0, -10.0), 0.3)
	var state := "voice" if not is_nan(mic.midi) else ("quiet" if db < _gate.value else "no clear note")
	_meter_label.text = "%d dB  ·  %s" % [int(round(db)), state]


func _save() -> void:
	Settings.generator_dir = _gen.text.strip_edges()
	Settings.songs_dir = _songs.text.strip_edges()
	Settings.uv_command = _uv.text.strip_edges() if _uv.text.strip_edges() != "" else "uv"
	Settings.use_usdb = _usdb.button_pressed
	Settings.usdb_user = _usdb_user.text.strip_edges()
	Settings.usdb_password = _usdb_pass.text
	Settings.guide_vocal = _guide.button_pressed
	Settings.guide_volume = int(_guide_vol.value)
	Settings.mic_device = "" if _mic.selected <= 0 else _mic.get_item_text(_mic.selected)
	Settings.mic_latency_ms = int(_latency.value)
	Settings.mic_gate_db = int(_gate.value)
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
	var box := VBoxContainer.new()
	margin.add_child(box)
	var grid := GridContainer.new()
	grid.columns = 2
	box.add_child(grid)
	return grid


func _row(grid: GridContainer, label: String, control: Control) -> void:
	var l := Label.new()
	l.text = label
	grid.add_child(l)
	grid.add_child(control)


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


func _path_row(grid: GridContainer, label: String) -> LineEdit:
	var box := HBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var edit := LineEdit.new()
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(edit)
	var b := Button.new()
	b.text = "…"
	b.pressed.connect(func():
		_dir_target = edit
		_dir_dialog.current_dir = edit.text
		_dir_dialog.popup_centered_ratio(0.6))
	box.add_child(b)
	_row(grid, label, box)
	return edit
