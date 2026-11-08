extends Control
## Scrolling note highway: notes flow from right to left (pitch bottom to top)
## towards a fixed "now" point a third of the way in, where each singer's
## pointer shows the pitch being sung. Hit parts light up, and the trail of
## each voice drifts off to the left. With two singers on the same part, each
## one's hits fill half of the note bar.

const Main := preload("res://scripts/ui/main.gd")
const COLORS := {
	"normal": Color("#5ec8ff"), "golden": Color("#ffc94d"),
	"rap": Color("#c08bff"), "freestyle": Color("#8a86a3"),
}
const MIN_RANGE := 11  # semitones shown at least
## The "now" point, as a share of the width from the left.
const NOW_AT := 1.0 / 3.0
## Time across the whole width, ms.
const SPAN_MS := 6000.0

## Singers drawn here: {scorer: Scorer, trail: Array, color: Color,
## now: float, last: float}. `now` is the pitch being sung (moved next to the
## target octave, NAN when silent) and `last` the last one heard: the pointer.
var singers: Array = []
## Every line of the part, so the coming notes can be shown.
var lines: Array = []
## Kept for callers; the highway shows all lines around score_ms.
var line: Dictionary = {}
var line_index := -1
var time_ms := 0.0  # chart time of the music
## Chart time at the "now" point: the time the mic is being scored at, so a
## voice on time sits on the note under its pointer.
var score_ms := 0.0

var _lo := 60.0
var _hi := 72.0
var _range_ready := false


func set_line(new_line: Dictionary, index: int) -> void:
	line = new_line
	line_index = index


func x_of(t: float) -> float:
	return size.x * NOW_AT + (t - score_ms) * size.x / SPAN_MS


func y_of(pitch: float) -> float:
	var row := size.y / (_hi - _lo + 1.0)
	return size.y - (pitch - _lo + 0.5) * row


func row_height() -> float:
	return size.y / (_hi - _lo + 1.0)


func _process(delta: float) -> void:
	_follow_range(delta)
	queue_redraw()


func _follow_range(delta: float) -> void:
	# Pitch range of the notes around now (a little behind, more ahead),
	# eased so the view glides instead of jumping between lines.
	var t0 := score_ms - 1000.0
	var t1 := score_ms + SPAN_MS * (1.0 - NOW_AT)
	var lo := 999
	var hi := -999
	for l in lines:
		if l.end_ms < t0 or (not l.notes.is_empty() and l.notes[0].t > t1):
			continue
		for n in l.notes:
			if n.type != "freestyle" and n.t + n.d >= t0 and n.t <= t1:
				lo = mini(lo, n.pitch)
				hi = maxi(hi, n.pitch)
	if lo > hi:
		return
	var pad := maxi(0, MIN_RANGE - (hi - lo))
	var want_lo := float(lo - 2 - pad / 2)
	var want_hi := float(hi + 2 + (pad - pad / 2))
	if not _range_ready:
		_lo = want_lo
		_hi = want_hi
		_range_ready = true
		return
	var k := clampf(delta * 3.0, 0.0, 1.0)
	_lo = lerpf(_lo, want_lo, k)
	_hi = lerpf(_hi, want_hi, k)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.03, 0.08, 0.55))
	var h := row_height()
	for p in range(int(floor(_lo)), int(ceil(_hi)) + 1):
		if posmod(p, 12) == 0:
			draw_line(Vector2(0, y_of(p) + h * 0.5), Vector2(size.x, y_of(p) + h * 0.5),
					Color(1, 1, 1, 0.06), 1.0)
	var bar_h := clampf(h * 0.8, 14.0, 34.0)
	var t_left := score_ms - SPAN_MS * NOW_AT - 200.0
	var t_right := score_ms + SPAN_MS * (1.0 - NOW_AT) + 200.0
	for li in lines.size():
		var l: Dictionary = lines[li]
		if l.end_ms < t_left or (not l.notes.is_empty() and l.notes[0].t > t_right):
			continue
		for j in l.notes.size():
			_note(l.notes[j], li, j, bar_h)
	for sg in singers:
		_trail(sg.trail, sg.color)
	_pointers()


func _note(n: Dictionary, li: int, j: int, bar_h: float) -> void:
	var c: Color = COLORS.get(n.type, COLORS.normal)
	var r := Rect2(x_of(n.t), y_of(n.pitch) - bar_h * 0.5, maxf(4.0, x_of(n.t + n.d) - x_of(n.t)), bar_h)
	if r.position.x > size.x or r.end.x < 0.0:
		return
	if n.type == "freestyle":
		_bar(r, Color(c, 0.0), c, 2)
		return
	_bar(r, Color(c, 0.28), Color(c, 0.7), 2)
	var k := singers.size()
	for si in k:
		var hit_c: Color = c.lightened(0.15) if k == 1 else c.lerp(singers[si].color, 0.45)
		var hh := bar_h / k
		for run in singers[si].scorer.note_state(li, j).runs:
			var a := x_of(run[0])
			var b := x_of(run[1])
			_bar(Rect2(a, r.position.y + hh * si, maxf(2.0, b - a), hh), hit_c, Color(0, 0, 0, 0), 0)
	if n.type == "golden" and score_ms >= n.t and score_ms < n.t + n.d:
		_bar(r.grow(4), Color(0, 0, 0, 0), Color(Main.GOLD, 0.9), 3)


func _pointers() -> void:
	# Always-visible arrow per singer at the current pitch: bright while
	# singing, dimmed at the last note heard while silent.
	var x := size.x * NOW_AT + 14.0  # the arrow's tip touches the "now" point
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
		if p.x < score_ms - SPAN_MS * NOW_AT - 200.0:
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
