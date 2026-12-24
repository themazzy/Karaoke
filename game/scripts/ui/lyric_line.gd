extends Control
## One lyric line with a karaoke wipe: the text fills with colour from left to
## right, moving smoothly through each syllable over its sung duration.
## Fixed height, so the layout never jumps; long lines shrink to fit.

var font_size := 76
var min_font_size := 40
var base_color := Color("#f2eefc")
var fill_color := Color("#ffc94d")
var outline_color := Color(0, 0, 0, 0.85)
var outline_size := 12
## Draw the fill (current line) or just the text (next line).
var wipe := true
## Draw freestyle syllables at full brightness (lyrics-only songs, where
## every syllable is freestyle).
var dim_freestyle := true

var _notes: Array = []  # the line's notes: {t, d, text, type}
var _time := -INF
var _font: Font
var _size := 76
var _widths := PackedFloat32Array()  # width of each syllable at _size
var _total := 0.0


var _fill: Control  # clipped at the wipe; draws the text again in fill_color


func _ready() -> void:
	_font = get_theme_default_font()
	custom_minimum_size.y = font_size * 1.35
	resized.connect(func():
		_layout()
		queue_redraw()
		_fill.queue_redraw()
		_update_fill())
	_fill = Control.new()
	_fill.clip_contents = true
	_fill.mouse_filter = MOUSE_FILTER_IGNORE
	_fill.draw.connect(func(): _draw_text(fill_color, false, _fill))
	add_child(_fill)
	_layout()
	_update_fill()


func set_notes(notes: Array) -> void:
	_notes = []
	for n in notes:
		var text: String = n.text
		if text.strip_edges() == "~":
			# A melisma changes pitch while holding the same syllable. Keep its
			# entire sung duration in the wipe without changing the chart itself.
			if not _notes.is_empty():
				_notes[-1].d = maxf(_notes[-1].d, n.t + n.d - _notes[-1].t)
				# USDB often places the word-ending space on its last held note.
				# Generated charts may already put that space on the syllable.
				var prior: String = _notes[-1].text
				if text != text.rstrip(" \t\r\n") and not prior.is_empty() \
						and prior == prior.rstrip(" \t\r\n"):
					_notes[-1].text += " "
		else:
			_notes.append(n.duplicate())
	_layout()
	queue_redraw()
	if _fill:
		_fill.queue_redraw()
	_update_fill()


func set_time(t_ms: float) -> void:
	if t_ms != _time:
		_time = t_ms
		if wipe:
			_update_fill()


func _layout() -> void:
	if _font == null:
		return
	_size = font_size
	var avail := maxf(100.0, size.x - 40.0)
	while true:
		_measure()
		if _total <= avail or _size <= min_font_size:
			break
		_size = maxi(min_font_size, int(_size * avail / _total) if _total > 0 else _size - 2)
		_measure()
		if _total <= avail:
			break
		_size = maxi(min_font_size, _size - 2)


func _measure() -> void:
	_widths.resize(_notes.size())
	_total = 0.0
	for i in _notes.size():
		var w := _font.get_string_size(_text(i), HORIZONTAL_ALIGNMENT_LEFT, -1, _size).x
		_widths[i] = w
		_total += w


func _text(i: int) -> String:
	var s: String = _notes[i].text
	if i == 0:
		s = s.lstrip(" ")
	if i == _notes.size() - 1:
		s = s.rstrip(" ")
	return s


func fill_x() -> float:
	## How far the fill has got, in pixels from the start of the text.
	var x := 0.0
	for i in _notes.size():
		var n: Dictionary = _notes[i]
		if _time >= n.t + n.d:
			x += _widths[i]
		elif _time > n.t:
			return x + _widths[i] * (_time - n.t) / maxf(1.0, n.d)
		else:
			return x
	return x


func _draw() -> void:
	_draw_text(base_color, true)


func _update_fill() -> void:
	if _fill:
		_fill.size = Vector2(clampf(_x0() + fill_x(), 0.0, size.x) if wipe else 0.0, size.y)


func _x0() -> float:
	return (size.x - _total) * 0.5


func _draw_text(color: Color, outline: bool, on: CanvasItem = self) -> void:
	if _notes.is_empty() or _font == null:
		return
	var y := (size.y - _font.get_height(_size)) * 0.5 + _font.get_ascent(_size)
	var x := _x0()
	for i in _notes.size():
		var s := _text(i)
		var pos := Vector2(x, y)
		if outline and outline_size > 0:
			on.draw_string_outline(_font, pos, s, HORIZONTAL_ALIGNMENT_LEFT, -1, _size, outline_size, outline_color)
		var col := color
		if dim_freestyle and _notes[i].type == "freestyle":
			col = Color(color, color.a * 0.6)
		on.draw_string(_font, pos, s, HORIZONTAL_ALIGNMENT_LEFT, -1, _size, col)
		x += _widths[i]
