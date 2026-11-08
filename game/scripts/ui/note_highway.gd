extends Control
## One lyric line as note bars (time left to right, pitch bottom to top), a
## cursor, the parts already hit, and the trail of each singer's pitch. With
## two singers on the same part, each one's hits fill half of the note bar.

const Main := preload("res://scripts/ui/main.gd")
const COLORS := {
	"normal": Color("#5ec8ff"), "golden": Color("#ffc94d"),
	"rap": Color("#c08bff"), "freestyle": Color("#8a86a3"),
}
const MIN_RANGE := 11  # semitones shown at least

## Singers drawn here: {scorer: Scorer, trail: Array, color: Color,
## now: float, last: float}. `now` is the pitch being sung (moved next to the
## target octave, NAN when silent) and `last` the last one heard: the pointer.
var singers: Array = []
var line: Dictionary = {}
var line_index := -1
var time_ms := 0.0  # chart time of the music
var score_ms := 0.0  # chart time the mic is being scored at

var _lo := 60
var _hi := 72
var _t0 := 0.0
var _t1 := 1.0


func set_line(new_line: Dictionary, index: int) -> void:
	line = new_line
	line_index = index
	for sg in singers:
		sg.trail.clear()
	if line.is_empty():
		return
	var lo := 999
	var hi := -999
	for n in line.notes:
		if n.type != "freestyle":
			lo = mini(lo, n.pitch)
			hi = maxi(hi, n.pitch)
	if lo > hi:
		lo = 60
		hi = 60
	var pad := maxi(0, MIN_RANGE - (hi - lo))
	_lo = lo - 2 - pad / 2
	_hi = hi + 2 + (pad - pad / 2)
	_t0 = float(line.notes[0].t)
	var last: Dictionary = line.notes[-1]
	_t1 = maxf(_t0 + 1.0, float(last.t + last.d))


func x_of(t: float) -> float:
	var margin := size.x * 0.06
	return margin + (t - _t0) / (_t1 - _t0) * (size.x - 2.0 * margin)


func y_of(pitch: float) -> float:
	var row := size.y / float(_hi - _lo + 1)
	return size.y - (pitch - _lo + 0.5) * row


func row_height() -> float:
	return size.y / float(_hi - _lo + 1)


func _process(_delta: float) -> void:
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.03, 0.08, 0.55))
	if line.is_empty():
		_pointers()
		return
	var h := row_height()
	for p in range(_lo, _hi + 1):
		if posmod(p, 12) == 0:
			draw_line(Vector2(0, y_of(p) + h * 0.5), Vector2(size.x, y_of(p) + h * 0.5),
					Color(1, 1, 1, 0.06), 1.0)
	var bar_h := clampf(h * 0.8, 14.0, 34.0)
	for j in line.notes.size():
		var n: Dictionary = line.notes[j]
		var c: Color = COLORS.get(n.type, COLORS.normal)
		var r := Rect2(x_of(n.t), y_of(n.pitch) - bar_h * 0.5, maxf(4.0, x_of(n.t + n.d) - x_of(n.t)), bar_h)
		if n.type == "freestyle":
			_bar(r, Color(c, 0.0), c, 2)
			continue
		_bar(r, Color(c, 0.28), Color(c, 0.7), 2)
		var k := singers.size()
		for si in k:
			var hit_c: Color = c.lightened(0.15) if k == 1 else c.lerp(singers[si].color, 0.45)
			var hh := bar_h / k
			for run in singers[si].scorer.note_state(line_index, j).runs:
				var a := x_of(run[0])
				var b := x_of(run[1])
				_bar(Rect2(a, r.position.y + hh * si, maxf(2.0, b - a), hh), hit_c, Color(0, 0, 0, 0), 0)
		if n.type == "golden" and time_ms >= n.t and time_ms < n.t + n.d:
			_bar(r.grow(4), Color(0, 0, 0, 0), Color(Main.GOLD, 0.9), 3)
	for sg in singers:
		_trail(sg.trail, sg.color)
	_pointers()
	# Cursor at the music time.
	var cx := clampf(x_of(time_ms), 0.0, size.x)
	draw_line(Vector2(cx, 0), Vector2(cx, size.y), Color(Main.ACCENT, 0.9), 3.0)


func _pointers() -> void:
	# Always-visible arrow per singer at the current pitch: bright while
	# singing, dimmed at the last note heard while silent.
	var x := clampf(x_of(score_ms), size.x * 0.06, size.x - 10.0) if not line.is_empty() else size.x * 0.06
	for si in singers.size():
		var sg: Dictionary = singers[si]
		var now: float = sg.get("now", NAN)
		var pitch: float = now if not is_nan(now) else sg.get("last", NAN)
		if is_nan(pitch):
			continue
		var y := y_of(clampf(pitch, _lo - 0.5, _hi + 0.5))
		var col: Color = sg.color if not is_nan(now) else Color(sg.color, 0.5)
		var tip := Vector2(x - 12.0, y)
		var w := 36.0
		var hh := 19.0
		draw_colored_polygon(PackedVector2Array([tip, tip + Vector2(-w, -hh), tip + Vector2(-w, hh)]), col)
		draw_polyline(PackedVector2Array([tip, tip + Vector2(-w, -hh), tip + Vector2(-w, hh), tip]),
				Color(0, 0, 0, 0.6 * col.a), 2.0, true)


func _trail(trail: Array, color: Color) -> void:
	# Sung pitch: dots joined while continuous, a bigger dot at the newest one.
	var prev := Vector2.INF
	var prev_t := -INF
	for p in trail:
		if p.x < _t0 - 250.0:
			continue
		var pt := Vector2(x_of(p.x), y_of(clampf(p.y, _lo - 0.5, _hi + 0.5)))
		if prev != Vector2.INF and p.x - prev_t < 120.0:
			draw_line(prev, pt, Color(color, 0.85), 4.0, true)
		prev = pt
		prev_t = p.x
	if prev != Vector2.INF and score_ms - prev_t < 120.0:
		draw_circle(prev, 9.0, color)


func _bar(r: Rect2, fill: Color, border: Color, width: int) -> void:
	var s := StyleBoxFlat.new()
	s.bg_color = fill
	s.border_color = border
	s.set_border_width_all(width)
	s.set_corner_radius_all(int(r.size.y * 0.5))
	s.anti_aliasing = true
	draw_style_box(s, r)
