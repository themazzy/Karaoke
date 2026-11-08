extends AcceptDialog
## Paths, microphone and timing. Saved to user://settings.cfg on OK.

signal saved

var _gen: LineEdit
var _songs: LineEdit
var _uv: LineEdit
var _mic: OptionButton
var _latency: SpinBox
var _guide: CheckBox
var _guide_vol: HSlider
var _guide_vol_label: Label
var _dir_dialog: FileDialog
var _dir_target: LineEdit


func _init() -> void:
	title = "Settings"
	ok_button_text = "Save"
	add_cancel_button("Cancel")
	min_size = Vector2i(1300, 0)
	var grid := GridContainer.new()
	grid.columns = 2
	add_child(grid)
	_gen = _path_row(grid, "Generator folder")
	_songs = _path_row(grid, "Songs folder")
	_uv = LineEdit.new()
	_uv.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_uv.tooltip_text = "uv, or its full path if it is not on PATH"
	_row(grid, "uv command", _uv)
	_mic = OptionButton.new()
	_mic.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mic.fit_to_longest_item = false
	_row(grid, "Microphone", _mic)
	_latency = SpinBox.new()
	_latency.min_value = 0
	_latency.max_value = 500
	_latency.step = 5
	_latency.suffix = "ms"
	_latency.tooltip_text = "Raise it if hits register late, lower it if they register early."
	_row(grid, "Mic delay", _latency)
	_guide = CheckBox.new()
	_guide.text = "Keep the original singer in the music (V while singing)"
	_row(grid, "Original vocals", _guide)
	var vol_row := HBoxContainer.new()
	vol_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_guide_vol = HSlider.new()
	_guide_vol.min_value = 5
	_guide_vol.max_value = 100
	_guide_vol.step = 5
	_guide_vol.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_guide_vol.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_guide_vol.custom_minimum_size.y = 32
	_guide_vol_label = Label.new()
	_guide_vol_label.custom_minimum_size.x = 110
	_guide_vol.value_changed.connect(func(v): _guide_vol_label.text = "%d %%" % int(v))
	vol_row.add_child(_guide_vol)
	vol_row.add_child(_guide_vol_label)
	_row(grid, "Their volume", vol_row)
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
	_guide.button_pressed = Settings.guide_vocal
	_guide_vol.value = maxi(5, Settings.guide_volume)
	_guide_vol_label.text = "%d %%" % int(_guide_vol.value)
	popup_centered()


func _save() -> void:
	Settings.generator_dir = _gen.text.strip_edges()
	Settings.songs_dir = _songs.text.strip_edges()
	Settings.uv_command = _uv.text.strip_edges() if _uv.text.strip_edges() != "" else "uv"
	Settings.mic_device = "" if _mic.selected <= 0 else _mic.get_item_text(_mic.selected)
	Settings.mic_latency_ms = int(_latency.value)
	Settings.guide_vocal = _guide.button_pressed
	Settings.guide_volume = int(_guide_vol.value)
	Settings.save_settings()
	Settings.apply_mic_device()
	saved.emit()


func _row(grid: GridContainer, label: String, control: Control) -> void:
	var l := Label.new()
	l.text = label
	grid.add_child(l)
	grid.add_child(control)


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
