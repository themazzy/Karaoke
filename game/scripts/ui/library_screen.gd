extends Control
## Song list plus import: type a song name to pick a hand-made USDB chart (its
## own video is downloaded), or paste a YouTube link, or pick / drop a file.
## Watch the progress, then sing the new song straight away.

const Main := preload("res://scripts/ui/main.gd")
const SettingsDialog := preload("res://scripts/ui/settings_dialog.gd")
# UltraStar .txt charts are not offered: `karaoke-gen import` takes media only.
const MEDIA_FILTERS := ["*.mp3, *.flac, *.wav, *.ogg, *.m4a, *.opus, *.mp4, *.mkv, *.webm ; Audio or video"]

var app  # main.gd
## Song folder to select once the list is loaded (after an import or a song).
var select_dir := ""

var songs: Array[SongMap] = []
var _link: LineEdit
var _import_btn: Button
var _cancel_btn: Button
var _progress: ProgressBar
var _status: Label
var _log: TextEdit
var _log_box: Control
var _list: ItemList
var _sing_btn: Button
var _difficulty: OptionButton
var _part: OptionButton
var _part_label: Label
var _part_choices: Array = []  # per _part item: the part each player sings
var _players: OptionButton
var _mic_box: HBoxContainer
var _mic_labels: Array = []
var _mic_meters: Array = []
var _empty: Label
var _settings: AcceptDialog
var _file_dialog: FileDialog
var _picker: ConfirmationDialog
var _hits_list: ItemList
var _hits: Array = []


func _ready() -> void:
	var margin := MarginContainer.new()
	margin.set_anchors_preset(PRESET_FULL_RECT)
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, 80)
	for side in ["top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 50)
	add_child(margin)
	var col := VBoxContainer.new()
	margin.add_child(col)

	var head := HBoxContainer.new()
	col.add_child(head)
	head.add_child(Main.big_label("Karaoke", 64, Main.ACCENT))
	head.add_child(_spacer())
	head.add_child(_button("Settings", _open_settings))
	head.add_child(_button("Quit", quit_app))

	# Import row
	var panel := PanelContainer.new()
	col.add_child(panel)
	var imp := VBoxContainer.new()
	panel.add_child(imp)
	imp.add_child(Main.big_label("Add a song: type its name to find a hand-made chart, or paste a YouTube link, or pick a file", 26, Main.MUTED))
	var row := HBoxContainer.new()
	imp.add_child(row)
	_link = LineEdit.new()
	_link.placeholder_text = "Song name, e.g. Katy Perry - E.T., or a YouTube link"
	_link.size_flags_horizontal = SIZE_EXPAND_FILL
	_link.clear_button_enabled = true
	_link.text_submitted.connect(func(_t): _start_import())
	row.add_child(_link)
	row.add_child(_button("File…", _browse))
	_import_btn = _button("Find / Import", _start_import)
	_import_btn.add_theme_color_override("font_color", Main.ACCENT)
	row.add_child(_import_btn)
	_cancel_btn = _button("Cancel", _cancel_import)
	_cancel_btn.visible = false
	row.add_child(_cancel_btn)
	_progress = ProgressBar.new()
	_progress.custom_minimum_size.y = 26
	_progress.max_value = 100
	_progress.visible = false
	imp.add_child(_progress)
	_status = Main.big_label("", 24, Main.MUTED)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	imp.add_child(_status)
	_log_box = VBoxContainer.new()
	_log_box.visible = false
	imp.add_child(_log_box)
	_log = TextEdit.new()
	_log.editable = false
	_log.custom_minimum_size.y = 170
	_log.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_log_box.add_child(_log)
	var log_row := HBoxContainer.new()
	_log_box.add_child(log_row)
	log_row.add_child(_button("Copy details", func(): DisplayServer.clipboard_set(_log.text)))
	log_row.add_child(_button("Open logs folder", func():
		OS.shell_open(Settings.songs_dir.path_join(".logs"))))
	log_row.add_child(_button("Hide", func(): _log_box.visible = false))

	# Song list
	var list_head := HBoxContainer.new()
	col.add_child(list_head)
	list_head.add_child(Main.big_label("Songs", 40))
	list_head.add_child(_spacer())
	list_head.add_child(_button("Refresh", refresh))
	list_head.add_child(_button("Open folder", func():
		DirAccess.make_dir_recursive_absolute(Settings.songs_dir)
		OS.shell_open(Settings.songs_dir)))
	_list = ItemList.new()
	_list.size_flags_vertical = SIZE_EXPAND_FILL
	_list.add_theme_font_size_override("font_size", 32)
	_list.item_activated.connect(func(_i): _sing())
	_list.item_selected.connect(func(_i): _update_buttons())
	col.add_child(_list)
	_empty = Main.big_label("", 26, Main.MUTED)
	_empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(_empty)

	# Bottom bar
	var bar := HBoxContainer.new()
	col.add_child(bar)
	_mic_box = HBoxContainer.new()
	bar.add_child(_mic_box)
	_build_meters()
	bar.add_child(_spacer())
	_part_label = Main.big_label("Sing as", 26, Main.MUTED)
	bar.add_child(_part_label)
	_part = OptionButton.new()
	bar.add_child(_part)
	_players = OptionButton.new()
	_players.add_item("1 singer")
	_players.add_item("2 singers")
	_players.select(Settings.player_count - 1)
	_players.item_selected.connect(func(i):
		Settings.player_count = i + 1
		Settings.save_settings()
		app.mic.apply_settings()
		_build_meters()
		_update_buttons())
	bar.add_child(_players)
	bar.add_child(Main.big_label("Difficulty", 26, Main.MUTED))
	_difficulty = OptionButton.new()
	for d in Settings.DIFFICULTIES:
		_difficulty.add_item(d)
	_difficulty.select(Settings.difficulty)
	_difficulty.item_selected.connect(func(i):
		Settings.difficulty = i
		Settings.save_settings())
	bar.add_child(_difficulty)
	_sing_btn = _button("Sing!", _sing)
	_sing_btn.add_theme_font_size_override("font_size", 40)
	_sing_btn.add_theme_color_override("font_color", Main.GOLD)
	bar.add_child(_sing_btn)

	_file_dialog = FileDialog.new()
	_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_file_dialog.use_native_dialog = true
	_file_dialog.filters = PackedStringArray(MEDIA_FILTERS)
	_file_dialog.file_selected.connect(func(p): _link.text = p)
	add_child(_file_dialog)

	_picker = ConfirmationDialog.new()
	_picker.title = "Pick a chart from USDB"
	_picker.ok_button_text = "Import"
	_hits_list = ItemList.new()
	_hits_list.custom_minimum_size = Vector2(1100, 600)
	_hits_list.add_theme_font_size_override("font_size", 26)
	_hits_list.item_activated.connect(func(_i): _picker.hide(); _import_hit())
	_picker.add_child(_hits_list)
	_picker.confirmed.connect(_import_hit)
	add_child(_picker)

	_settings = SettingsDialog.new()
	_settings.mic = app.mic
	_settings.saved.connect(func():
		_players.select(Settings.player_count - 1)
		_build_meters()
		refresh())
	add_child(_settings)

	var imp_node: Importer = app.importer
	imp_node.progress.connect(_on_progress)
	imp_node.message.connect(_on_message)
	imp_node.finished.connect(_on_finished)
	imp_node.failed.connect(_on_failed)
	imp_node.search_done.connect(_on_search_done)
	get_window().files_dropped.connect(_on_files_dropped)
	if imp_node.running:
		_set_importing(true)
		_progress.value = imp_node.last_ratio * 100.0
		_status.text = imp_node.last_status
	refresh()
	_link.grab_focus()


func _exit_tree() -> void:
	if get_window().files_dropped.is_connected(_on_files_dropped):
		get_window().files_dropped.disconnect(_on_files_dropped)


func _build_meters() -> void:
	## A small level meter and note per player's mic.
	for c in _mic_box.get_children():
		c.queue_free()
	_mic_meters.clear()
	_mic_labels.clear()
	var n: int = Settings.player_count
	for i in n:
		_mic_box.add_child(Main.big_label("Mic" if n == 1 else Settings.player_name(i), 24,
				Main.MUTED if n == 1 else Main.SingScreen.PLAYER_COLORS[i]))
		var meter := ProgressBar.new()
		meter.show_percentage = false
		meter.max_value = 1.0
		meter.custom_minimum_size = Vector2(240 if n == 1 else 140, 18)
		meter.size_flags_vertical = SIZE_SHRINK_CENTER
		_mic_box.add_child(meter)
		var label := Main.big_label("", 24, Main.MUTED)
		label.custom_minimum_size.x = 260 if n == 1 else 120
		_mic_box.add_child(label)
		_mic_meters.append(meter)
		_mic_labels.append(label)


func _process(_delta: float) -> void:
	var mic: MicInput = app.mic
	for i in _mic_meters.size():
		var v := mic.voice(i)
		# Log scale: -50 dBFS empty, -10 dBFS full.
		var db := linear_to_db(maxf(v.level, 1e-5))
		_mic_meters[i].value = lerpf(_mic_meters[i].value, clampf((db + 50.0) / 40.0, 0.0, 1.0), 0.3)
		var solo := _mic_meters.size() == 1
		_mic_labels[i].text = ("silent" if solo else "–") if is_nan(v.midi) \
				else ("singing %s" % note_name(v.midi) if solo else note_name(v.midi))


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel") and _settings.visible:
		_settings.hide()
		_settings._revert_live()


static func note_name(midi: float) -> String:
	const NAMES := ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
	var m := int(round(midi))
	return "%s%d" % [NAMES[posmod(m, 12)], m / 12 - 1]


static func scan(songs_dir: String) -> Array[SongMap]:
	## Every song folder under songs_dir, sorted by name. Broken ones are kept
	## (with .error set) so the list can say what is wrong with them.
	var found: Array[SongMap] = []
	if not DirAccess.dir_exists_absolute(songs_dir):
		return found
	for name in DirAccess.get_directories_at(songs_dir):
		if name.begins_with("."):
			continue
		var path := songs_dir.path_join(name)
		if FileAccess.file_exists(path.path_join("song.json")):
			found.append(SongMap.load_dir(path))
	found.sort_custom(func(a: SongMap, b: SongMap):
		return a.display_name().naturalnocasecmp_to(b.display_name()) < 0)
	return found


func refresh() -> void:
	var keep := select_dir
	var sel := _list.get_selected_items()
	if keep == "" and not sel.is_empty() and sel[0] < songs.size():
		keep = songs[sel[0]].dir
	songs = scan(Settings.songs_dir)
	_list.clear()
	for s in songs:
		var text := s.display_name()
		if not s.is_valid():
			text += "   (can't play: %s)" % s.error
		else:
			if s.is_duet():
				text += "   · duet"
			if s.lyrics_source.begins_with("usdb:"):
				text += "   · USDB"
			var best := Scores.best(s.dir)
			if best >= 0:
				text += "   ★ %d" % best
		var i := _list.add_item(text)
		if not s.is_valid():
			_list.set_item_custom_fg_color(i, Main.MUTED.darkened(0.2))
		if s.dir.simplify_path() == keep.simplify_path():
			_list.select(i)
			_list.ensure_current_is_visible()
	if _list.get_selected_items().is_empty() and _list.item_count > 0:
		_list.select(0)
	select_dir = ""
	_empty.visible = songs.is_empty()
	_empty.text = "No songs in %s yet. Paste a link above and press Import, or change the songs folder in Settings." % Settings.songs_dir
	_update_buttons()


func _selected_song() -> SongMap:
	var sel := _list.get_selected_items()
	return songs[sel[0]] if not sel.is_empty() and sel[0] < songs.size() else null


func _update_buttons() -> void:
	var s := _selected_song()
	_sing_btn.disabled = s == null or not s.is_valid()
	var duet := s != null and s.is_valid() and s.is_duet()
	_part.visible = duet
	_part_label.visible = duet
	if duet:
		var keep := _part.selected
		_part.clear()
		_part_choices = part_choices(s.parts.map(func(p): return p.name), Settings.player_count)
		for c in _part_choices:
			_part.add_item(c.label)
		_part.select(clampi(keep, 0, _part_choices.size() - 1) if keep >= 0 else 0)


static func part_choices(names: Array, players: int) -> Array:
	## Ways to share a duet's parts: {label, parts: part index per player}.
	## Two singers take different parts first, then both may sing one part.
	var out := []
	if players == 1:
		for i in names.size():
			out.append({"label": names[i], "parts": [i]})
		return out
	for a in names.size():
		for b in names.size():
			if a != b:
				out.append({"label": "%s & %s" % [names[a], names[b]], "parts": [a, b]})
	for i in names.size():
		out.append({"label": "Both: %s" % names[i], "parts": [i, i]})
	return out


func _sing() -> void:
	var s := _selected_song()
	if s == null or not s.is_valid():
		return
	var parts := []
	if s.is_duet() and _part.selected >= 0 and _part.selected < _part_choices.size():
		parts = _part_choices[_part.selected].parts
		s.select_part(parts[0])
	app.show_sing(s, parts)


func _browse() -> void:
	_file_dialog.popup_centered_ratio(0.6)


func _on_files_dropped(files: PackedStringArray) -> void:
	if not files.is_empty():
		_link.text = files[0]


func quit_app() -> void:
	## Stops an import first, so no generator is left running in the background.
	if app.importer.running:
		app.importer.cancel()
	get_tree().quit()


func _open_settings() -> void:
	_settings.open()


func _start_import() -> void:
	var src := _link.text.strip_edges()
	if src == "":
		_status.text = "Type a song name, paste a YouTube link or pick a file first."
		return
	if not Importer.is_source(src):
		if app.importer.search(src) == OK:
			_import_btn.disabled = true
			_status.text = "Searching USDB for \"%s\"…" % src
		return
	_run_import(src)


func _on_search_done(query: String, hits: Array, error: String) -> void:
	_import_btn.disabled = app.importer.running
	if error != "":
		_status.text = error
		return
	if hits.is_empty():
		_status.text = "No chart for \"%s\" on USDB. Paste a YouTube link to generate one." % query
		return
	_status.text = "%d chart(s) found: pick one." % hits.size()
	show_hits(hits)


func show_hits(hits: Array) -> void:
	_hits = hits
	_hits_list.clear()
	for h in hits:
		_hits_list.add_item(Importer.hit_label(h))
	_hits_list.select(0)
	_picker.popup_centered()
	_hits_list.grab_focus()


func _import_hit() -> void:
	var sel := _hits_list.get_selected_items()
	if sel.is_empty():
		return
	var h: Dictionary = _hits[sel[0]]
	_link.text = "%s - %s" % [h.get("artist", ""), h.get("title", "")]
	_run_import("usdb:%d" % int(h.song_id))


func _run_import(src: String) -> void:
	_log.text = ""
	var err: Error = app.importer.start(src)
	if err == OK:
		_set_importing(true)
		_progress.value = 0
		_status.text = "Starting the generator…"
		_log_box.visible = true
	elif err == ERR_BUSY:
		_status.text = "An import is already running."


func _cancel_import() -> void:
	app.importer.cancel()
	_status.text = "Cancelling…"


func _set_importing(on: bool) -> void:
	_import_btn.disabled = on
	_cancel_btn.visible = on
	_progress.visible = on or _progress.value > 0
	_link.editable = not on


func _append_log(text: String) -> void:
	_log.text += text + "\n"
	_log.scroll_vertical = _log.get_line_count()


func _on_progress(index: int, total: int, step: String, msg: String, cached: bool) -> void:
	_progress.value = clampf(float(index) / maxf(1.0, float(total)), 0.0, 1.0) * 100.0
	var text := "Step %d of %d: %s" % [index + 1, total, msg if msg != "" else step]
	if cached:
		text += " (already done)"
	_status.text = text
	_append_log(text)


func _on_message(level: String, text: String) -> void:
	_append_log(("⚠ " if level == "warning" else "") + text)


func _on_finished(song_dir: String) -> void:
	_set_importing(false)
	_progress.value = 100
	_status.text = "Ready! Pick it below and press Sing."
	_append_log("Done: " + song_dir)
	_link.text = ""
	select_dir = song_dir
	refresh()


func _on_failed(text: String, log_path: String) -> void:
	_set_importing(false)
	_status.text = "Import failed: " + text.get_slice("\n", 0)
	_append_log("ERROR: " + text)
	if log_path != "":
		_append_log("Full log: " + log_path)
	_log_box.visible = true


func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(cb)
	return b


func _spacer() -> Control:
	var c := Control.new()
	c.size_flags_horizontal = SIZE_EXPAND_FILL
	return c
