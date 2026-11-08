extends Control
## Root of the app. Owns the importer and the microphone, which live as long
## as the app does, and switches between the library, sing and results screens.

const LibraryScreen := preload("res://scripts/ui/library_screen.gd")
const SingScreen := preload("res://scripts/ui/sing_screen.gd")
const ResultsScreen := preload("res://scripts/ui/results_screen.gd")

const BG := Color("#120f1d")
const PANEL := Color("#1e1a30")
const ACCENT := Color("#ff4f8b")
const GOLD := Color("#ffc94d")
const TEXT := Color("#f2eefc")
const MUTED := Color("#a59fc0")

var importer: Importer
var mic: MicInput
var screen: Control


func _ready() -> void:
	set_anchors_preset(PRESET_FULL_RECT)
	theme = make_theme()
	var bg := ColorRect.new()
	bg.color = BG
	bg.set_anchors_preset(PRESET_FULL_RECT)
	bg.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(bg)
	importer = Importer.new()
	importer.name = "Importer"
	add_child(importer)
	mic = MicInput.new()
	mic.name = "Mic"
	add_child(mic)
	show_library()


func _switch(next: Control) -> void:
	if screen:
		screen.queue_free()
	screen = next
	next.set_anchors_preset(PRESET_FULL_RECT)
	add_child(next)


func show_library(select_dir := "") -> void:
	var s: Control = LibraryScreen.new()
	s.app = self
	s.select_dir = select_dir
	_switch(s)


func show_sing(song: SongMap, parts: Array = []) -> void:
	## parts: the part each player sings; empty = the song's selected part.
	var s: Control = SingScreen.new()
	s.app = self
	s.song = song
	s.parts = parts.duplicate()
	_switch(s)


func show_results(song: SongMap, results: Array, parts: Array = []) -> void:
	## results: Scorer.summary() per player, with name and color added.
	var s: Control = ResultsScreen.new()
	s.app = self
	s.song = song
	s.results = results
	s.parts = parts
	_switch(s)


static func make_theme() -> Theme:
	## Big type and flat, rounded controls that read from a sofa.
	var t := Theme.new()
	t.default_font_size = 30
	for type in ["Label", "Button", "LineEdit", "ItemList", "OptionButton", "CheckBox",
			"SpinBox", "TextEdit", "RichTextLabel", "PopupMenu"]:
		t.set_color("font_color", type, TEXT)
	t.set_color("font_hover_color", "Button", Color.WHITE)
	t.set_color("font_pressed_color", "Button", Color.WHITE)
	t.set_color("font_disabled_color", "Button", MUTED.darkened(0.3))
	t.set_color("default_color", "RichTextLabel", TEXT)
	t.set_color("font_placeholder_color", "LineEdit", MUTED)
	t.set_color("font_selected_color", "ItemList", Color.WHITE)
	t.set_color("guide_color", "ItemList", Color(0, 0, 0, 0))
	t.set_constant("separation", "VBoxContainer", 18)
	t.set_constant("separation", "HBoxContainer", 16)
	t.set_constant("v_separation", "ItemList", 14)
	t.set_constant("h_separation", "GridContainer", 20)
	t.set_constant("v_separation", "GridContainer", 16)

	var btn := _box(PANEL.lightened(0.12), 12, 22, 12)
	t.set_stylebox("normal", "Button", btn)
	t.set_stylebox("hover", "Button", _box(PANEL.lightened(0.25), 12, 22, 12))
	t.set_stylebox("pressed", "Button", _box(ACCENT.darkened(0.2), 12, 22, 12))
	t.set_stylebox("disabled", "Button", _box(PANEL, 12, 22, 12))
	var focus := _box(Color(0, 0, 0, 0), 12, 22, 12)
	focus.border_color = ACCENT
	focus.set_border_width_all(3)
	focus.draw_center = false
	for type in ["Button", "LineEdit", "ItemList", "OptionButton", "CheckBox", "SpinBox"]:
		t.set_stylebox("focus", type, focus)
	for type in ["OptionButton"]:
		t.set_stylebox("normal", type, btn)
		t.set_stylebox("hover", type, _box(PANEL.lightened(0.25), 12, 22, 12))
		t.set_stylebox("pressed", type, _box(PANEL.lightened(0.25), 12, 22, 12))
	t.set_stylebox("normal", "LineEdit", _box(Color("#0b0914"), 10, 18, 12))
	t.set_stylebox("normal", "TextEdit", _box(Color("#0b0914"), 10, 14, 10))
	t.set_stylebox("read_only", "TextEdit", _box(Color("#0b0914"), 10, 14, 10))
	t.set_font_size("font_size", "TextEdit", 20)
	t.set_stylebox("panel", "ItemList", _box(PANEL, 14, 14, 14))
	t.set_stylebox("selected", "ItemList", _box(ACCENT.darkened(0.35), 10, 10, 8))
	t.set_stylebox("selected_focus", "ItemList", _box(ACCENT.darkened(0.2), 10, 10, 8))
	t.set_stylebox("hovered", "ItemList", _box(PANEL.lightened(0.1), 10, 10, 8))
	t.set_stylebox("cursor", "ItemList", StyleBoxEmpty.new())
	t.set_stylebox("cursor_unfocused", "ItemList", StyleBoxEmpty.new())
	t.set_stylebox("panel", "PanelContainer", _box(PANEL, 16, 28, 22))
	t.set_stylebox("panel", "AcceptDialog", _box(PANEL, 0, 24, 20))
	t.set_stylebox("background", "ProgressBar", _box(Color("#0b0914"), 10, 0, 0))
	t.set_stylebox("fill", "ProgressBar", _box(ACCENT, 10, 0, 0))
	t.set_font_size("font_size", "ProgressBar", 20)
	return t


static func _box(color: Color, radius: int, pad_x: int, pad_y: int) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = color
	s.set_corner_radius_all(radius)
	s.content_margin_left = pad_x
	s.content_margin_right = pad_x
	s.content_margin_top = pad_y
	s.content_margin_bottom = pad_y
	return s


static func big_label(text: String, size := 30, color := TEXT) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l
