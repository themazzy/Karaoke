extends Control
## Root of the app. Owns the importer and the microphone, which live as long
## as the app does, and switches between the library, sing and results screens.
## Also defines the look shared by every screen (make_theme): dark surfaces,
## big type that reads from a sofa, and a bright focus ring for a controller.

const LibraryScreen := preload("res://scripts/ui/library_screen.gd")
const SingScreen := preload("res://scripts/ui/sing_screen.gd")
const ResultsScreen := preload("res://scripts/ui/results_screen.gd")

const BG := Color("#0d0b16")
const BG_2 := Color("#1a1530")
const PANEL := Color("#1c1830")
const SURFACE := Color("#241f3c")
const SURFACE_HI := Color("#30295a")
const BORDER := Color("#3a3360")
const ACCENT := Color("#ff4f8b")
const ACCENT_2 := Color("#5ec8ff")
const GOLD := Color("#ffc94d")
const GOOD := Color("#7df9c8")
const TEXT := Color("#f4f1ff")
const MUTED := Color("#a59fc0")
const FAINT := Color("#6f6890")
const FIELD := Color("#0f0c1c")

var importer: Importer
var mic: MicInput
var screen: Control


func _ready() -> void:
	set_anchors_preset(PRESET_FULL_RECT)
	theme = make_theme()
	add_child(_backdrop())
	importer = Importer.new()
	importer.name = "Importer"
	add_child(importer)
	mic = MicInput.new()
	mic.name = "Mic"
	add_child(mic)
	show_library()


static func _backdrop() -> Control:
	## A soft vertical gradient instead of a flat fill.
	var g := Gradient.new()
	g.set_color(0, BG_2)
	g.set_color(1, BG)
	var tex := GradientTexture2D.new()
	tex.gradient = g
	tex.fill_from = Vector2(0.2, 0.0)
	tex.fill_to = Vector2(0.6, 1.0)
	var bg := TextureRect.new()
	bg.texture = tex
	bg.stretch_mode = TextureRect.STRETCH_SCALE
	bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bg.set_anchors_preset(PRESET_FULL_RECT)
	bg.mouse_filter = MOUSE_FILTER_IGNORE
	return bg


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


static func ui_font(weight := 400) -> Font:
	var f := SystemFont.new()
	f.font_names = PackedStringArray(["Segoe UI Variable Display", "Segoe UI", "Inter",
			"Helvetica Neue", "Arial", "sans-serif"])
	f.font_weight = weight
	f.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	f.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	return f


static func make_theme() -> Theme:
	## Big type and flat, rounded controls that read from a sofa. Variations:
	## Card (PanelContainer), Primary / Nav / Ghost (Button), Chip (Label),
	## Title / Subtle (Label).
	var t := Theme.new()
	t.default_font = ui_font(400)
	t.default_font_size = 28
	var bold := ui_font(650)
	for type in ["Label", "Button", "LineEdit", "ItemList", "OptionButton", "CheckBox",
			"CheckButton", "SpinBox", "TextEdit", "RichTextLabel", "PopupMenu", "LinkButton"]:
		t.set_color("font_color", type, TEXT)
	t.set_color("font_hover_color", "Button", Color.WHITE)
	t.set_color("font_pressed_color", "Button", Color.WHITE)
	t.set_color("font_focus_color", "Button", Color.WHITE)
	t.set_color("font_hover_pressed_color", "Button", Color.WHITE)
	t.set_color("font_disabled_color", "Button", FAINT)
	t.set_color("font_color", "LinkButton", ACCENT_2)
	t.set_color("font_hover_color", "LinkButton", ACCENT_2.lightened(0.3))
	t.set_color("default_color", "RichTextLabel", TEXT)
	t.set_color("font_placeholder_color", "LineEdit", FAINT)
	t.set_color("caret_color", "LineEdit", ACCENT)
	t.set_color("selection_color", "LineEdit", Color(ACCENT, 0.35))
	t.set_color("font_selected_color", "ItemList", Color.WHITE)
	t.set_color("guide_color", "ItemList", Color(0, 0, 0, 0))
	t.set_color("font_hover_color", "PopupMenu", Color.WHITE)
	t.set_color("font_outline_color", "Label", Color(0, 0, 0, 0))
	t.set_constant("separation", "VBoxContainer", 18)
	t.set_constant("separation", "HBoxContainer", 16)
	t.set_constant("v_separation", "ItemList", 14)
	t.set_constant("h_separation", "GridContainer", 20)
	t.set_constant("v_separation", "GridContainer", 16)
	t.set_constant("h_separation", "HFlowContainer", 24)
	t.set_constant("v_separation", "HFlowContainer", 24)
	t.set_constant("h_separation", "Button", 14)
	t.set_constant("h_separation", "CheckBox", 14)
	t.set_constant("h_separation", "CheckButton", 14)

	# Buttons
	var radius := 14
	t.set_stylebox("normal", "Button", _box(SURFACE, radius, 26, 14, BORDER))
	t.set_stylebox("hover", "Button", _box(SURFACE_HI, radius, 26, 14, BORDER.lightened(0.2)))
	t.set_stylebox("pressed", "Button", _box(ACCENT.darkened(0.25), radius, 26, 14))
	t.set_stylebox("hover_pressed", "Button", _box(ACCENT.darkened(0.15), radius, 26, 14))
	t.set_stylebox("disabled", "Button", _box(Color(SURFACE, 0.5), radius, 26, 14))
	var focus := _box(Color(0, 0, 0, 0), radius + 2, 26, 14, ACCENT, 3)
	focus.draw_center = false
	focus.expand_margin_left = 3
	focus.expand_margin_right = 3
	focus.expand_margin_top = 3
	focus.expand_margin_bottom = 3
	for type in ["Button", "LineEdit", "ItemList", "OptionButton", "CheckBox", "CheckButton",
			"SpinBox", "HSlider", "LinkButton", "TextEdit"]:
		t.set_stylebox("focus", type, focus)

	t.set_type_variation("Primary", "Button")
	t.set_stylebox("normal", "Primary", _box(ACCENT, radius, 34, 16))
	t.set_stylebox("hover", "Primary", _box(ACCENT.lightened(0.12), radius, 34, 16))
	t.set_stylebox("pressed", "Primary", _box(ACCENT.darkened(0.2), radius, 34, 16))
	t.set_stylebox("disabled", "Primary", _box(Color(ACCENT, 0.25), radius, 34, 16))
	t.set_color("font_color", "Primary", Color.WHITE)
	t.set_color("font_disabled_color", "Primary", Color(1, 1, 1, 0.45))
	t.set_font("font", "Primary", bold)

	t.set_type_variation("Ghost", "Button")
	t.set_stylebox("normal", "Ghost", _box(Color(0, 0, 0, 0), radius, 22, 12))
	t.set_stylebox("hover", "Ghost", _box(Color(1, 1, 1, 0.06), radius, 22, 12))
	t.set_stylebox("pressed", "Ghost", _box(Color(1, 1, 1, 0.1), radius, 22, 12))
	t.set_stylebox("disabled", "Ghost", _box(Color(0, 0, 0, 0), radius, 22, 12))
	t.set_color("font_color", "Ghost", MUTED)

	# Left-hand navigation in Settings: a toggle that stays lit when chosen.
	t.set_type_variation("Nav", "Button")
	t.set_stylebox("normal", "Nav", _box(Color(0, 0, 0, 0), 12, 24, 16))
	t.set_stylebox("hover", "Nav", _box(Color(1, 1, 1, 0.06), 12, 24, 16))
	t.set_stylebox("pressed", "Nav", _nav_selected())
	t.set_stylebox("hover_pressed", "Nav", _nav_selected())
	t.set_color("font_color", "Nav", MUTED)
	t.set_color("font_pressed_color", "Nav", Color.WHITE)
	t.set_color("font_hover_pressed_color", "Nav", Color.WHITE)
	t.set_font("font", "Nav", bold)
	t.set_constant("align_to_largest_stylebox", "Nav", 1)

	# Song card in the library grid.
	t.set_type_variation("SongCard", "Button")
	t.set_stylebox("normal", "SongCard", _box(PANEL, 18, 12, 12))
	t.set_stylebox("hover", "SongCard", _box(SURFACE, 18, 12, 12))
	t.set_stylebox("pressed", "SongCard", _box(SURFACE_HI, 18, 12, 12, ACCENT, 3))
	t.set_stylebox("hover_pressed", "SongCard", _box(SURFACE_HI, 18, 12, 12, ACCENT, 3))
	var card_focus := _box(Color(0, 0, 0, 0), 20, 12, 12, Color.WHITE, 4)
	card_focus.draw_center = false
	card_focus.expand_margin_left = 4
	card_focus.expand_margin_right = 4
	card_focus.expand_margin_top = 4
	card_focus.expand_margin_bottom = 4
	t.set_stylebox("focus", "SongCard", card_focus)
	t.set_type_variation("SongCardOn", "SongCard")
	for state in ["normal", "hover", "pressed", "hover_pressed"]:
		t.set_stylebox(state, "SongCardOn", _box(SURFACE_HI, 18, 12, 12, ACCENT, 3))
	t.set_stylebox("focus", "SongCardOn", card_focus)

	# On/off switches: just the switch, no button background.
	for state in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		t.set_stylebox(state, "CheckButton", _box(Color(0, 0, 0, 0), 20, 6, 6))
	t.set_icon("checked", "CheckButton", _switch_icon(true))
	t.set_icon("unchecked", "CheckButton", _switch_icon(false))
	t.set_icon("checked_disabled", "CheckButton", _switch_icon(true))
	t.set_icon("unchecked_disabled", "CheckButton", _switch_icon(false))

	# Option buttons look like fields with a chevron.
	t.set_stylebox("normal", "OptionButton", _box(FIELD, 12, 20, 12, BORDER))
	t.set_stylebox("hover", "OptionButton", _box(FIELD.lightened(0.06), 12, 20, 12, BORDER.lightened(0.25)))
	t.set_stylebox("pressed", "OptionButton", _box(FIELD.lightened(0.06), 12, 20, 12, ACCENT))
	t.set_stylebox("disabled", "OptionButton", _box(Color(FIELD, 0.5), 12, 20, 12))
	t.set_color("font_color", "OptionButton", TEXT)
	t.set_color("font_hover_color", "OptionButton", Color.WHITE)
	t.set_color("font_pressed_color", "OptionButton", Color.WHITE)
	t.set_color("font_focus_color", "OptionButton", Color.WHITE)

	t.set_stylebox("panel", "PopupMenu", _box(SURFACE, 14, 10, 10, BORDER))
	t.set_stylebox("hover", "PopupMenu", _box(ACCENT.darkened(0.3), 10, 10, 6))
	t.set_constant("v_separation", "PopupMenu", 14)
	t.set_font_size("font_size", "PopupMenu", 26)

	t.set_stylebox("normal", "LineEdit", _box(FIELD, 12, 20, 13, BORDER))
	t.set_stylebox("read_only", "LineEdit", _box(Color(FIELD, 0.6), 12, 20, 13, BORDER))
	t.set_stylebox("normal", "SpinBox", _box(FIELD, 12, 12, 8, BORDER))
	t.set_stylebox("normal", "TextEdit", _box(FIELD, 12, 16, 12, BORDER))
	t.set_stylebox("read_only", "TextEdit", _box(FIELD, 12, 16, 12, BORDER))
	t.set_font_size("font_size", "TextEdit", 20)
	t.set_color("font_readonly_color", "TextEdit", MUTED)

	# Sliders: a thin track, a filled part and a round grabber.
	var track := _box(FIELD, 6, 0, 5, BORDER)
	t.set_stylebox("slider", "HSlider", track)
	t.set_stylebox("grabber_area", "HSlider", _box(ACCENT, 6, 0, 5))
	t.set_stylebox("grabber_area_highlight", "HSlider", _box(ACCENT.lightened(0.15), 6, 0, 5))
	t.set_icon("grabber", "HSlider", _dot(26, Color.WHITE))
	t.set_icon("grabber_highlight", "HSlider", _dot(30, Color.WHITE))
	t.set_icon("grabber_disabled", "HSlider", _dot(26, FAINT))

	t.set_stylebox("panel", "ItemList", _box(PANEL, 16, 14, 14))
	t.set_stylebox("selected", "ItemList", _box(ACCENT.darkened(0.35), 10, 10, 8))
	t.set_stylebox("selected_focus", "ItemList", _box(ACCENT.darkened(0.2), 10, 10, 8))
	t.set_stylebox("hovered", "ItemList", _box(SURFACE, 10, 10, 8))
	t.set_stylebox("cursor", "ItemList", StyleBoxEmpty.new())
	t.set_stylebox("cursor_unfocused", "ItemList", StyleBoxEmpty.new())

	t.set_stylebox("panel", "PanelContainer", _box(PANEL, 20, 32, 26, BORDER))
	t.set_type_variation("Card", "PanelContainer")
	t.set_stylebox("panel", "Card", _box(Color(PANEL, 0.92), 20, 32, 28, BORDER))
	t.set_type_variation("Inset", "PanelContainer")
	t.set_stylebox("panel", "Inset", _box(Color(0, 0, 0, 0.22), 14, 22, 18))
	t.set_type_variation("Bar", "PanelContainer")
	t.set_stylebox("panel", "Bar", _box(Color(PANEL, 0.85), 0, 64, 20))

	t.set_stylebox("panel", "AcceptDialog", _box(PANEL, 18, 28, 24, BORDER))
	t.set_stylebox("embedded_border", "Window", _box(PANEL, 18, 0, 0, BORDER))
	t.set_stylebox("background", "ProgressBar", _box(FIELD, 10, 0, 0))
	t.set_stylebox("fill", "ProgressBar", _box(ACCENT, 10, 0, 0))
	t.set_font_size("font_size", "ProgressBar", 20)
	t.set_color("font_color", "ProgressBar", TEXT)

	t.set_type_variation("Title", "Label")
	t.set_font("font", "Title", bold)
	t.set_font_size("font_size", "Title", 44)
	t.set_type_variation("Heading", "Label")
	t.set_font("font", "Heading", bold)
	t.set_font_size("font_size", "Heading", 32)
	t.set_type_variation("Subtle", "Label")
	t.set_color("font_color", "Subtle", MUTED)
	t.set_font_size("font_size", "Subtle", 22)
	t.set_type_variation("Chip", "Label")
	t.set_font("font", "Chip", bold)
	t.set_font_size("font_size", "Chip", 18)
	t.set_stylebox("normal", "Chip", _box(Color(1, 1, 1, 0.1), 999, 12, 3))
	return t


static func _nav_selected() -> StyleBoxFlat:
	var s := _box(SURFACE_HI, 12, 24, 16)
	s.border_color = ACCENT
	s.border_width_left = 5
	return s


static func _box(color: Color, radius: int, pad_x: int, pad_y: int,
		border := Color(0, 0, 0, 0), border_w := 1) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = color
	s.set_corner_radius_all(radius)
	s.content_margin_left = pad_x
	s.content_margin_right = pad_x
	s.content_margin_top = pad_y
	s.content_margin_bottom = pad_y
	s.anti_aliasing = true
	if border.a > 0.0:
		s.border_color = border
		s.set_border_width_all(border_w)
	return s


static func _dot(diameter: int, color: Color) -> Texture2D:
	var img := Image.create(diameter, diameter, false, Image.FORMAT_RGBA8)
	var r := diameter * 0.5
	for y in diameter:
		for x in diameter:
			var d := Vector2(x + 0.5 - r, y + 0.5 - r).length()
			img.set_pixel(x, y, Color(color, clampf(r - d, 0.0, 1.0)))
	return ImageTexture.create_from_image(img)


static func _switch_icon(on: bool) -> Texture2D:
	## A 76x40 pill switch: pink with the knob right when on, grey when off.
	var w := 76
	var h := 40
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var track: Color = ACCENT if on else SURFACE_HI
	var knob_x := w - h * 0.5 if on else h * 0.5
	var r := h * 0.5
	for y in h:
		for x in w:
			var p := Vector2(x + 0.5, y + 0.5)
			# Distance to the pill's centre line gives an anti-aliased edge.
			var cx := clampf(p.x, r, w - r)
			var a := clampf(r - p.distance_to(Vector2(cx, r)), 0.0, 1.0)
			var c := Color(track, a)
			var k := clampf(r - 5.0 - p.distance_to(Vector2(knob_x, r)), 0.0, 1.0)
			if k > 0.0:
				c = c.lerp(Color.WHITE if on else MUTED, k)
			img.set_pixel(x, y, c)
	return ImageTexture.create_from_image(img)


static func big_label(text: String, size := 30, color := TEXT) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l


static func chip(text: String, color: Color) -> Label:
	## A small rounded tag, such as DUET or USDB.
	var l := Label.new()
	l.theme_type_variation = "Chip"
	l.text = text
	l.add_theme_color_override("font_color", color)
	var s := _box(Color(color, 0.16), 999, 12, 3)
	l.add_theme_stylebox_override("normal", s)
	l.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return l


static func spacer(vertical := false) -> Control:
	var c := Control.new()
	if vertical:
		c.size_flags_vertical = Control.SIZE_EXPAND_FILL
	else:
		c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


static func button(text: String, cb: Callable, variation := "") -> Button:
	var b := Button.new()
	b.text = text
	b.theme_type_variation = variation
	b.pressed.connect(cb)
	return b
