extends Control
## The library: a grid of song covers with search on the left and, on the
## right, the chosen song ready to sing (who sings which part, difficulty, a
## live meter per mic, and Sing). Add song opens a full-screen import page:
## type a song name to pick a hand-made USDB chart (its own video is
## downloaded), paste a YouTube link, or pick / drop a file, then watch the
## progress. Arrow keys or a controller move between covers; Enter sings.

const Main := preload("res://scripts/ui/main.gd")
const SettingsDialog := preload("res://scripts/ui/settings_dialog.gd")
# UltraStar .txt charts are not offered: `karaoke-gen import` takes media only.
const MEDIA_FILTERS := ["*.mp3, *.flac, *.wav, *.ogg, *.m4a, *.opus, *.mp4, *.mkv, *.webm ; Audio or video"]
const CARD_SIZE := Vector2(300, 292)
const COVER_SIZE := Vector2(276, 155)
const READY_COVER := Vector2(556, 220)

var app  # main.gd
## Song folder to select once the list is loaded (after an import or a song).
var select_dir := ""

var songs: Array[SongMap] = []
var _selected := -1
var _cards: Array[Button] = []
var _grid: HFlowContainer
var _grid_scroll: ScrollContainer
var _search: LineEdit
var _empty: Control
var _empty_text: Label
var _ready_box: Control
var _ready_cover: TextureRect
var _ready_title: Label
var _ready_artist: Label
var _ready_chips: HBoxContainer
var _ready_error: Label
var _ready_mode: Label
var _sing_btn: Button
var _difficulty: OptionButton
# Duet screen: who sings which part, shown when Sing! is pressed on a duet.
var _duet: Control
var _duet_song: SongMap
## The part each player sings (one entry per singer).
var duet_parts: Array = []
var _duet_title: Label
var _duet_columns: HBoxContainer
var _duet_swap: Button
var _duet_both: HBoxContainer
var _duet_start: Button
var _players: OptionButton
var _mic_box: VBoxContainer
var _mic_labels: Array = []
var _mic_meters: Array = []
var _import_pill: Button
var _add_btn: Button

# Import page
var _import_page: Control
var _link: LineEdit
var _import_btn: Button
var _cancel_btn: Button
var _progress: ProgressBar
var _status: Label
var _log: TextEdit
var _log_box: Control
var _done_btn: Button
var _imported_dir := ""

var _settings: Control
var _file_dialog: FileDialog
var _picker: ConfirmationDialog
var _hits_list: ItemList
var _hits: Array = []

static var _covers := {}  # path -> Texture2D (or null when unreadable)


func _ready() -> void:
	var margin := MarginContainer.new()
	margin.set_anchors_preset(PRESET_FULL_RECT)
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, 64)
	for side in ["top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 40)
	add_child(margin)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 28)
	margin.add_child(col)
	_build_top_bar(col)

	var body := HBoxContainer.new()
	body.size_flags_vertical = SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 36)
	col.add_child(body)
	var left := Control.new()
	left.size_flags_horizontal = SIZE_EXPAND_FILL
	body.add_child(left)
	_grid_scroll = ScrollContainer.new()
	_grid_scroll.set_anchors_preset(PRESET_FULL_RECT)
	_grid_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_grid_scroll.follow_focus = true
	left.add_child(_grid_scroll)
	var pad := MarginContainer.new()
	pad.size_flags_horizontal = SIZE_EXPAND_FILL
	for side in ["left", "right", "top", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, 8)  # room for the focus ring
	_grid_scroll.add_child(pad)
	_grid = HFlowContainer.new()
	_grid.size_flags_horizontal = SIZE_EXPAND_FILL
	pad.add_child(_grid)
	_build_empty(left)
	_build_ready_panel(body)

	var hint := Label.new()
	hint.theme_type_variation = "Subtle"
	hint.text = "Arrows: choose a song   ·   Enter: sing   ·   Drop a file here to import it"
	col.add_child(hint)

	_build_import_page()
	_build_duet_screen()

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
	_settings.closed.connect(func(): _focus_library())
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
	_focus_library.call_deferred()


func _build_top_bar(col: VBoxContainer) -> void:
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 20)
	col.add_child(head)
	var logo := Label.new()
	logo.theme_type_variation = "Title"
	logo.text = "Karaoke"
	logo.add_theme_color_override("font_color", Main.ACCENT)
	logo.add_theme_font_size_override("font_size", 52)
	head.add_child(logo)
	var gap := Control.new()
	gap.custom_minimum_size.x = 24
	head.add_child(gap)
	_search = LineEdit.new()
	_search.placeholder_text = "Search songs"
	_search.custom_minimum_size.x = 520
	_search.clear_button_enabled = true
	_search.size_flags_vertical = SIZE_SHRINK_CENTER
	_search.text_changed.connect(func(_t): _apply_filter())
	_search.text_submitted.connect(func(_t): _focus_library())
	head.add_child(_search)
	head.add_child(Main.spacer())
	_import_pill = Main.button("", open_import)
	_import_pill.visible = false
	_import_pill.add_theme_color_override("font_color", Main.ACCENT_2)
	head.add_child(_import_pill)
	_add_btn = Main.button("+  Add song", open_import, "Primary")
	head.add_child(_add_btn)
	head.add_child(Main.button("Settings", _open_settings))
	head.add_child(Main.button("Quit", quit_app, "Ghost"))


func _build_empty(parent: Control) -> void:
	var center := CenterContainer.new()
	center.set_anchors_preset(PRESET_FULL_RECT)
	center.visible = false
	parent.add_child(center)
	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	center.add_child(box)
	var h := Label.new()
	h.theme_type_variation = "Heading"
	h.text = "No songs yet"
	h.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(h)
	_empty_text = Label.new()
	_empty_text.theme_type_variation = "Subtle"
	_empty_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_text.custom_minimum_size.x = 700
	box.add_child(_empty_text)
	var b := Main.button("+  Add your first song", open_import, "Primary")
	b.size_flags_horizontal = SIZE_SHRINK_CENTER
	box.add_child(b)
	_empty = center


func _build_ready_panel(body: HBoxContainer) -> void:
	var panel := PanelContainer.new()
	panel.theme_type_variation = "Card"
	panel.custom_minimum_size.x = 620
	body.add_child(panel)
	_ready_box = panel
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 16)
	panel.add_child(box)
	_ready_cover = TextureRect.new()
	_ready_cover.custom_minimum_size = READY_COVER
	_ready_cover.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_ready_cover.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_ready_cover.clip_contents = true
	box.add_child(_ready_cover)
	_ready_title = Label.new()
	_ready_title.theme_type_variation = "Heading"
	_ready_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_ready_title.max_lines_visible = 2
	_ready_title.custom_minimum_size.x = 300
	box.add_child(_ready_title)
	_ready_artist = Label.new()
	_ready_artist.add_theme_color_override("font_color", Main.MUTED)
	_ready_artist.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_ready_artist.clip_text = true
	box.add_child(_ready_artist)
	_ready_chips = HBoxContainer.new()
	_ready_chips.add_theme_constant_override("separation", 10)
	box.add_child(_ready_chips)
	_ready_error = Label.new()
	_ready_error.add_theme_color_override("font_color", Main.GOLD)
	_ready_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_ready_error.custom_minimum_size.x = 300
	box.add_child(_ready_error)
	_ready_mode = Label.new()
	_ready_mode.add_theme_color_override("font_color", Main.MUTED)
	_ready_mode.add_theme_font_size_override("font_size", 22)
	_ready_mode.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_ready_mode.custom_minimum_size.x = 300
	box.add_child(_ready_mode)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 24)
	box.add_child(grid)
	grid.add_child(_dim_label("Singers"))
	_players = OptionButton.new()
	_players.add_item("1 singer")
	_players.add_item("2 singers")
	_players.select(Settings.player_count - 1)
	_players.size_flags_horizontal = SIZE_EXPAND_FILL
	_players.item_selected.connect(func(i):
		Settings.player_count = i + 1
		Settings.save_settings()
		app.mic.apply_settings()
		_build_meters()
		_update_buttons())
	grid.add_child(_players)
	grid.add_child(_dim_label("Difficulty"))
	_difficulty = OptionButton.new()
	_difficulty.size_flags_horizontal = SIZE_EXPAND_FILL
	for d in Settings.DIFFICULTIES:
		_difficulty.add_item(d)
	_difficulty.select(Settings.difficulty)
	_difficulty.item_selected.connect(func(i):
		Settings.difficulty = i
		Settings.save_settings())
	grid.add_child(_difficulty)

	_mic_box = VBoxContainer.new()
	_mic_box.add_theme_constant_override("separation", 8)
	box.add_child(_mic_box)
	_build_meters()
	box.add_child(Main.spacer(true))
	_sing_btn = Main.button("Sing!", _sing, "Primary")
	_sing_btn.add_theme_font_size_override("font_size", 40)
	box.add_child(_sing_btn)


func _build_import_page() -> void:
	_import_page = Control.new()
	_import_page.set_anchors_preset(PRESET_FULL_RECT)
	_import_page.mouse_filter = MOUSE_FILTER_STOP
	_import_page.visible = false
	add_child(_import_page)
	_import_page.add_child(Main._backdrop())
	var margin := MarginContainer.new()
	margin.set_anchors_preset(PRESET_FULL_RECT)
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, 200)
	for side in ["top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 60)
	_import_page.add_child(margin)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 28)
	margin.add_child(col)
	var head := HBoxContainer.new()
	col.add_child(head)
	var title := Label.new()
	title.theme_type_variation = "Title"
	title.text = "Add a song"
	head.add_child(title)
	head.add_child(Main.spacer())
	head.add_child(Main.button("Back to songs", close_import, "Ghost"))

	var card := PanelContainer.new()
	card.theme_type_variation = "Card"
	col.add_child(card)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 20)
	card.add_child(box)
	var how := HBoxContainer.new()
	how.add_theme_constant_override("separation", 18)
	box.add_child(how)
	for s in [["Song name", "Finds a hand-made chart on USDB and its video"],
			["YouTube link", "Generates lyrics and notes from the video"],
			["Audio or video file", "Choose one, or drop it on the window"]]:
		var p := PanelContainer.new()
		p.theme_type_variation = "Inset"
		p.size_flags_horizontal = SIZE_EXPAND_FILL
		how.add_child(p)
		var v := VBoxContainer.new()
		v.add_theme_constant_override("separation", 4)
		p.add_child(v)
		var t := Label.new()
		t.text = s[0]
		v.add_child(t)
		var sub := Label.new()
		sub.theme_type_variation = "Subtle"
		sub.text = s[1]
		sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		sub.custom_minimum_size.x = 200
		v.add_child(sub)
	var row := HBoxContainer.new()
	box.add_child(row)
	_link = LineEdit.new()
	_link.placeholder_text = "Artist - Title, or a YouTube link"
	_link.size_flags_horizontal = SIZE_EXPAND_FILL
	_link.clear_button_enabled = true
	_link.text_submitted.connect(func(_t): _start_import())
	row.add_child(_link)
	row.add_child(Main.button("Choose file…", _browse))
	_import_btn = Main.button("Find / Import", _start_import, "Primary")
	row.add_child(_import_btn)
	_cancel_btn = Main.button("Cancel import", _cancel_import)
	_cancel_btn.visible = false
	row.add_child(_cancel_btn)

	var prog := PanelContainer.new()
	prog.theme_type_variation = "Card"
	col.add_child(prog)
	var pbox := VBoxContainer.new()
	pbox.add_theme_constant_override("separation", 16)
	prog.add_child(pbox)
	_status = Label.new()
	_status.text = "Nothing is importing."
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.custom_minimum_size.x = 400
	pbox.add_child(_status)
	_progress = ProgressBar.new()
	_progress.custom_minimum_size.y = 22
	_progress.max_value = 100
	_progress.show_percentage = false
	_progress.visible = false
	pbox.add_child(_progress)
	_done_btn = Main.button("Go to the new song", _show_imported, "Primary")
	_done_btn.visible = false
	_done_btn.size_flags_horizontal = SIZE_SHRINK_BEGIN
	pbox.add_child(_done_btn)
	_log_box = VBoxContainer.new()
	_log_box.size_flags_vertical = SIZE_EXPAND_FILL
	_log_box.visible = false
	pbox.add_child(_log_box)
	_log = TextEdit.new()
	_log.editable = false
	_log.size_flags_vertical = SIZE_EXPAND_FILL
	_log.custom_minimum_size.y = 380
	_log.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_log_box.add_child(_log)
	var log_row := HBoxContainer.new()
	_log_box.add_child(log_row)
	log_row.add_child(Main.button("Copy details", func(): DisplayServer.clipboard_set(_log.text), "Ghost"))
	log_row.add_child(Main.button("Open logs folder", func():
		OS.shell_open(Settings.songs_dir.path_join(".logs")), "Ghost"))


func _exit_tree() -> void:
	if get_window().files_dropped.is_connected(_on_files_dropped):
		get_window().files_dropped.disconnect(_on_files_dropped)


func _dim_label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", Main.MUTED)
	return l


func _build_meters() -> void:
	## A level meter and the note being sung, per player's mic.
	for c in _mic_box.get_children():
		c.queue_free()
	_mic_meters.clear()
	_mic_labels.clear()
	var n: int = Settings.player_count
	for i in n:
		var row := HBoxContainer.new()
		_mic_box.add_child(row)
		var name := Label.new()
		name.text = "Mic" if n == 1 else Settings.player_name(i)
		name.custom_minimum_size.x = 150
		name.clip_text = true
		name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		name.add_theme_color_override("font_color", Main.MUTED if n == 1 else Main.SingScreen.PLAYER_COLORS[i])
		name.add_theme_font_size_override("font_size", 22)
		row.add_child(name)
		var meter := ProgressBar.new()
		meter.show_percentage = false
		meter.max_value = 1.0
		meter.custom_minimum_size = Vector2(200, 14)
		meter.size_flags_horizontal = SIZE_EXPAND_FILL
		meter.size_flags_vertical = SIZE_SHRINK_CENTER
		var fill := Main._box(Main.SingScreen.PLAYER_COLORS[i] if n > 1 else Main.ACCENT_2, 7, 0, 0)
		meter.add_theme_stylebox_override("fill", fill)
		row.add_child(meter)
		var label := Label.new()
		label.custom_minimum_size.x = 150
		label.add_theme_color_override("font_color", Main.MUTED)
		label.add_theme_font_size_override("font_size", 22)
		row.add_child(label)
		_mic_meters.append(meter)
		_mic_labels.append(label)


func _process(_delta: float) -> void:
	var mic: MicInput = app.mic
	for i in _mic_meters.size():
		var v := mic.voice(i)
		# Log scale: -50 dBFS empty, -10 dBFS full.
		var db := linear_to_db(maxf(v.level, 1e-5))
		_mic_meters[i].value = lerpf(_mic_meters[i].value, clampf((db + 50.0) / 40.0, 0.0, 1.0), 0.3)
		_mic_labels[i].text = "silent" if is_nan(v.midi) else "singing %s" % note_name(v.midi)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel") and _duet.visible:
		close_duet()
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("ui_cancel") and _import_page.visible:
		close_import()
		get_viewport().set_input_as_handled()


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


static func cover_texture(song: SongMap) -> Texture2D:
	var path := song.cover_path()
	if path == "":
		return null
	if not _covers.has(path):
		var img := Image.load_from_file(path)
		_covers[path] = ImageTexture.create_from_image(img) if img and not img.is_empty() else null
	return _covers[path]


# --- Song grid ----------------------------------------------------------------


func refresh() -> void:
	var keep := select_dir
	if keep == "" and _selected >= 0 and _selected < songs.size():
		keep = songs[_selected].dir
	songs = scan(Settings.songs_dir)
	for c in _cards:
		c.queue_free()
	_cards.clear()
	_selected = -1
	var want := 0
	for i in songs.size():
		var card := _make_card(songs[i], i)
		_grid.add_child(card)
		_cards.append(card)
		if keep != "" and songs[i].dir.simplify_path() == keep.simplify_path():
			want = i
	select_dir = ""
	_empty.visible = songs.is_empty()
	_grid_scroll.visible = not songs.is_empty()
	_ready_box.visible = not songs.is_empty()
	_empty_text.text = "Add a song by name, a YouTube link or a file. Songs are kept in %s (change it in Settings)." % Settings.songs_dir
	_apply_filter()
	if not songs.is_empty():
		select_song(want)
	else:
		_update_buttons()


func _make_card(song: SongMap, i: int) -> Button:
	var card := Button.new()
	card.theme_type_variation = "SongCard"
	card.custom_minimum_size = CARD_SIZE
	card.focus_mode = FOCUS_ALL
	card.focus_entered.connect(func(): select_song(i))
	card.gui_input.connect(func(e: InputEvent):
		if (e is InputEventMouseButton and e.double_click and e.button_index == MOUSE_BUTTON_LEFT) \
				or (e is InputEventKey and e.is_action_pressed("ui_accept")) \
				or (e is InputEventJoypadButton and e.is_action_pressed("ui_accept")):
			card.accept_event()
			select_song(i)
			_sing())
	card.pressed.connect(func(): select_song(i))
	var margin := MarginContainer.new()
	margin.set_anchors_preset(PRESET_FULL_RECT)
	margin.mouse_filter = MOUSE_FILTER_IGNORE
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 12)
	card.add_child(margin)
	var box := VBoxContainer.new()
	box.mouse_filter = MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 6)
	margin.add_child(box)
	box.add_child(_cover(song, COVER_SIZE, 12))
	var title := Label.new()
	title.text = song.title
	title.clip_text = true
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title.add_theme_font_size_override("font_size", 24)
	title.custom_minimum_size.x = COVER_SIZE.x
	box.add_child(title)
	var artist := Label.new()
	artist.theme_type_variation = "Subtle"
	artist.text = song.artist
	artist.clip_text = true
	artist.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	artist.custom_minimum_size.x = COVER_SIZE.x
	box.add_child(artist)
	var chips := HBoxContainer.new()
	chips.add_theme_constant_override("separation", 8)
	chips.mouse_filter = MOUSE_FILTER_IGNORE
	box.add_child(chips)
	_add_chips(chips, song, true)
	if not song.is_valid():
		card.modulate = Color(1, 1, 1, 0.55)
	return card


func _cover(song: SongMap, cover_size: Vector2, radius: int) -> Control:
	## The cover image, or a coloured tile with the title's initial.
	var holder := PanelContainer.new()
	holder.custom_minimum_size = cover_size
	holder.mouse_filter = MOUSE_FILTER_IGNORE
	holder.clip_children = CanvasItem.CLIP_CHILDREN_ONLY
	var hue := float(posmod(hash(song.display_name()), 360)) / 360.0
	holder.add_theme_stylebox_override("panel", Main._box(Color.from_hsv(hue, 0.45, 0.35), radius, 0, 0))
	var tex := cover_texture(song)
	if tex:
		var r := TextureRect.new()
		r.texture = tex
		r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		r.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		r.mouse_filter = MOUSE_FILTER_IGNORE
		holder.add_child(r)
	else:
		var l := Label.new()
		l.text = song.title.substr(0, 1).to_upper() if song.title != "" else "♪"
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		l.add_theme_font_size_override("font_size", int(cover_size.y * 0.45))
		l.add_theme_color_override("font_color", Color(1, 1, 1, 0.75))
		holder.add_child(l)
	return holder


func _add_chips(box: HBoxContainer, song: SongMap, compact: bool) -> void:
	if not song.is_valid():
		box.add_child(Main.chip("CAN'T PLAY", Main.GOLD))
		return
	if song.is_duet():
		box.add_child(Main.chip("DUET" if compact else "DUET · %d PARTS" % song.parts.size(), Main.ACCENT))
	else:
		box.add_child(Main.chip("SOLO", Main.MUTED))
	if song.lyrics_source.begins_with("usdb:"):
		box.add_child(Main.chip("USDB" if compact else "USDB CHART", Main.ACCENT_2))
	elif song.lyrics_only:
		box.add_child(Main.chip("LYRICS" if compact else "LYRICS ONLY", Main.MUTED))
	var best := Scores.best(song.dir)
	if best >= 0:
		box.add_child(Main.chip("★ %d" % best if compact else "BEST ★ %d" % best, Main.GOLD))


func _apply_filter() -> void:
	var q := _search.text.strip_edges().to_lower() if _search else ""
	var first := -1
	for i in _cards.size():
		var show := q == "" or songs[i].display_name().to_lower().contains(q)
		_cards[i].visible = show
		if show and first < 0:
			first = i
	if (_selected < 0 or not _cards[_selected].visible) and first >= 0:
		select_song(first)


func select_song(i: int) -> void:
	if i < 0 or i >= songs.size():
		return
	var changed := i != _selected
	_selected = i
	for k in _cards.size():
		_cards[k].theme_type_variation = "SongCardOn" if k == i else "SongCard"
	if changed:
		_show_ready(songs[i])
	_update_buttons()


func _show_ready(s: SongMap) -> void:
	_ready_cover.texture = cover_texture(s)
	_ready_cover.visible = _ready_cover.texture != null
	_ready_title.text = s.title
	_ready_artist.text = s.artist
	_ready_artist.visible = s.artist != ""
	for c in _ready_chips.get_children():
		c.queue_free()
	_add_chips(_ready_chips, s, false)
	_ready_error.text = "This song can't be played: %s" % s.error if not s.is_valid() else ""
	_ready_error.visible = not s.is_valid()


func _focus_library() -> void:
	if _import_page.visible:
		_link.grab_focus()
	elif _selected >= 0 and _selected < _cards.size() and _cards[_selected].visible:
		_cards[_selected].grab_focus()
	elif songs.is_empty():
		_add_btn.grab_focus()


func _selected_song() -> SongMap:
	return songs[_selected] if _selected >= 0 and _selected < songs.size() else null


func _update_buttons() -> void:
	var s := _selected_song()
	_sing_btn.disabled = s == null or not s.is_valid()
	_ready_mode.text = mode_text(s, Settings.player_count)
	_ready_mode.visible = _ready_mode.text != ""


static func mode_text(s: SongMap, players: int) -> String:
	## How the chosen song is sung with this many singers.
	if s == null or not s.is_valid():
		return ""
	if s.is_duet():
		if players == 1:
			return "Duet: press Sing! to choose which part you sing."
		return "Duet: press Sing! to see who sings which part, and swap if you like."
	if players == 2:
		return "Solo song: you both sing all of it at once, each with your own score."
	return ""


func _sing() -> void:
	var s := _selected_song()
	if s == null or not s.is_valid():
		return
	if s.is_duet():
		open_duet(s)
	else:
		app.show_sing(s, [])


# --- Duet screen: who sings what ----------------------------------------------


static func preview_lines(song: SongMap, part: int, count := 4) -> String:
	## The first lines of a part, so singers can see which lines are theirs.
	var lines: Array = song.parts[part].lines
	var out := []
	for i in mini(count, lines.size()):
		out.append(SongMap.line_text(lines[i]))
	if lines.size() > count:
		out.append("…")
	return "\n".join(out)


func open_duet(s: SongMap) -> void:
	_duet_song = s
	if Settings.player_count == 1:
		duet_parts = [0]
	else:
		duet_parts = [0, 1 if s.parts.size() > 1 else 0]
	_refresh_duet()
	_duet.visible = true
	var focus: Control = _duet_start
	if Settings.player_count == 1 and _duet_columns.get_child_count() > 0:
		focus = _duet_columns.get_child(0).find_child("Pick", true, false)
	if focus:
		focus.grab_focus.call_deferred()


func close_duet() -> void:
	_duet.visible = false
	_focus_library.call_deferred()


func swap_duet_parts() -> void:
	if duet_parts.size() == 2:
		duet_parts = [duet_parts[1], duet_parts[0]]
		_refresh_duet()


func set_duet_parts(parts: Array) -> void:
	duet_parts = parts.duplicate()
	_refresh_duet()


func start_duet() -> void:
	if _duet_song == null:
		return
	var s := _duet_song
	_duet.visible = false
	s.select_part(duet_parts[0])
	app.show_sing(s, duet_parts.duplicate())


func _build_duet_screen() -> void:
	_duet = Control.new()
	_duet.set_anchors_preset(PRESET_FULL_RECT)
	_duet.mouse_filter = MOUSE_FILTER_STOP
	_duet.visible = false
	add_child(_duet)
	var shade := ColorRect.new()
	shade.color = Color(0, 0, 0, 0.85)
	shade.set_anchors_preset(PRESET_FULL_RECT)
	_duet.add_child(shade)
	var margin := MarginContainer.new()
	margin.set_anchors_preset(PRESET_FULL_RECT)
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, 120)
	for side in ["top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 70)
	_duet.add_child(margin)
	var card := PanelContainer.new()
	card.theme_type_variation = "Card"
	card.add_theme_stylebox_override("panel", Main._box(Main.PANEL, 22, 36, 32, Main.BORDER))
	margin.add_child(card)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 28)
	card.add_child(col)
	_duet_title = Label.new()
	_duet_title.theme_type_variation = "Title"
	_duet_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_duet_title)
	var row := HBoxContainer.new()
	row.size_flags_vertical = SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 28)
	col.add_child(row)
	_duet_columns = HBoxContainer.new()
	_duet_columns.size_flags_horizontal = SIZE_EXPAND_FILL
	_duet_columns.add_theme_constant_override("separation", 28)
	row.add_child(_duet_columns)
	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 20)
	col.add_child(foot)
	foot.add_child(Main.button("Back", close_duet, "Ghost"))
	_duet_both = HBoxContainer.new()
	foot.add_child(_duet_both)
	foot.add_child(Main.spacer())
	_duet_swap = Main.button("⇄  Swap parts", swap_duet_parts)
	foot.add_child(_duet_swap)
	_duet_start = Main.button("Start singing", start_duet, "Primary")
	_duet_start.add_theme_font_size_override("font_size", 34)
	foot.add_child(_duet_start)


func _refresh_duet() -> void:
	var s := _duet_song
	for c in _duet_columns.get_children():
		_duet_columns.remove_child(c)
		c.queue_free()
	for c in _duet_both.get_children():
		_duet_both.remove_child(c)
		c.queue_free()
	var solo := Settings.player_count == 1
	_duet_title.text = "Which part do you sing?" if solo else "Who sings what?"
	_duet_swap.visible = not solo
	_duet_start.visible = not solo
	if solo:
		# One singer: every part is a column with its own button.
		for i in s.parts.size():
			var pick := Main.button("Sing this part", func(): set_duet_parts([i]); start_duet(), "Primary")
			pick.name = "Pick"
			_duet_columns.add_child(_duet_column(s, i, s.parts[i].name, Main.ACCENT, pick))
		return
	for p in duet_parts.size():
		var who := "%s  ·  %s" % [Settings.player_name(p), _mic_name(p)]
		_duet_columns.add_child(_duet_column(s, duet_parts[p], who, Main.SingScreen.PLAYER_COLORS[p], null))
	for i in s.parts.size():
		_duet_both.add_child(Main.button("Both sing %s" % s.parts[i].name,
				set_duet_parts.bind([i, i]), "Ghost"))
	if duet_parts[0] == duet_parts[1]:
		_duet_both.add_child(Main.button("Separate parts", set_duet_parts.bind([0, 1]), "Ghost"))


func _duet_column(s: SongMap, part: int, heading: String, color: Color, action: Button) -> Control:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = SIZE_EXPAND_FILL
	panel.add_theme_stylebox_override("panel", Main._box(Color(color, 0.1), 18, 32, 28, Color(color, 0.8), 3))
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 16)
	panel.add_child(box)
	var who := Label.new()
	who.text = heading
	who.add_theme_color_override("font_color", color)
	who.add_theme_font_size_override("font_size", 30)
	box.add_child(who)
	var part_name := Label.new()
	part_name.theme_type_variation = "Title"
	part_name.text = s.parts[part].name
	box.add_child(part_name)
	var lyrics := Label.new()
	lyrics.text = preview_lines(s, part)
	lyrics.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lyrics.custom_minimum_size.x = 300
	lyrics.add_theme_color_override("font_color", Main.MUTED)
	lyrics.add_theme_font_size_override("font_size", 28)
	box.add_child(lyrics)
	if action:
		box.add_child(Main.spacer(true))
		box.add_child(action)
	return panel


func _mic_name(i: int) -> String:
	var dev := str(Settings.player_devices[i]) if i < Settings.player_devices.size() else ""
	if dev == "":
		return "default mic"
	# "Mic in at front panel (Pink) (Realtek(R) Audio)" -> "Mic in at front panel (Pink)"
	var cut := dev.rfind(" (")
	return dev.substr(0, cut) if cut > 0 and dev.ends_with(")") else dev


func quit_app() -> void:
	## Stops an import first, so no generator is left running in the background.
	if app.importer.running:
		app.importer.cancel()
	get_tree().quit()


func _open_settings() -> void:
	_settings.open()


# --- Import page ----------------------------------------------------------------


func open_import() -> void:
	_import_page.visible = true
	_link.grab_focus.call_deferred()


func close_import() -> void:
	_import_page.visible = false
	_focus_library.call_deferred()


func _browse() -> void:
	_file_dialog.popup_centered_ratio(0.6)


func _on_files_dropped(files: PackedStringArray) -> void:
	if not files.is_empty():
		_link.text = files[0]
		open_import()


func _start_import() -> void:
	var src := _link.text.strip_edges()
	if src == "":
		_status.text = "Type a song name, paste a YouTube link or choose a file first."
		return
	if not Importer.is_source(src):
		if Settings.lyrics_source in ["lrclib", "youtube"]:
			# No USDB chart wanted: the first YouTube result with those lyrics.
			_run_import("search:" + src)
			return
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
		if Settings.import_device == "light":
			# Low-spec: the song with timed lyrics from LRCLIB or YouTube, unscored.
			_run_import("search:" + query)
			if app.importer.running:
				_status.text = "No chart for \"%s\" on USDB: importing it with timed lyrics only (no notes or score)." % query
			return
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
		_done_btn.visible = false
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
	_import_pill.visible = on
	_update_pill()


func _update_pill() -> void:
	_import_pill.text = "Importing… %d %%" % int(_progress.value)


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
	_update_pill()


func _on_message(level: String, text: String) -> void:
	_append_log(("⚠ " if level == "warning" else "") + text)


func _on_finished(song_dir: String) -> void:
	_set_importing(false)
	_progress.value = 100
	_status.text = "Ready to sing!"
	_append_log("Done: " + song_dir)
	_link.text = ""
	_imported_dir = song_dir
	_done_btn.visible = true
	select_dir = song_dir
	refresh()
	if _import_page.visible:
		_done_btn.grab_focus()


func _show_imported() -> void:
	_done_btn.visible = false
	select_dir = _imported_dir
	refresh()
	close_import()


func _on_failed(text: String, log_path: String) -> void:
	_set_importing(false)
	_status.text = "Import failed: " + text.get_slice("\n", 0)
	_append_log("ERROR: " + text)
	if log_path != "":
		_append_log("Full log: " + log_path)
	_log_box.visible = true
