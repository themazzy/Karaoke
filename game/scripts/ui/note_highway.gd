extends Control
## Scrolling note highway: notes flow from right to left (pitch bottom to top)
## towards a fixed "now" point a third of the way in, where each singer's
## pointer shows the pitch being sung. Every note is its own rounded bar; hit
## parts fill in, and the trail of each voice drifts off to the left. With two
## singers on the same part, each one's hits fill half of the bar. The words
## are shown in the lyric line below the highway, not inside the bars.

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
const IDLE_POINTER := Color("#8a8a8a")
const MIN_NOTE_HEIGHT := 12.0
const MAX_NOTE_HEIGHT := 30.0
const NOTE_MARGIN := 24.0
## Gap kept between two notes that touch, so each one reads as its own bar.
const NOTE_GAP := 4.0

var _lo := 60.0
var _hi := 72.0
var _want_lo := 60.0
var _want_hi := 72.0
var _range_line := -2

## Singers drawn here: {scorer: Scorer, trail: Array, color: Color,
## now: float, last: float}. `now` is the pitch being sung (moved next to the
## target octave, NAN when silent) and `last` the last one heard: the pointer.
var singers: Array = []
## Every line of the part, so the coming notes can be shown.
var lines: Array = []:
	set(value):
		lines = value
		_fit_range()
## Kept for callers; the highway shows all lines around playback time_ms.
var line: Dictionary = {}
var line_index := -1
var _visible_hint := 0
## Playback/chart time at the "now" point. Note cues and lyrics share this
## clock, independent of microphone latency; otherwise calibration makes the
## cue to start singing late by the entire round trip.
var time_ms := 0.0
## Historical chart time represented by the arriving microphone analysis.
## Scoring, hit fills and voice trails retain this compensated timing.
var score_ms := 0.0


func set_line(new_line: Dictionary, index: int) -> void:
	line = new_line
	line_index = index


func x_of(t: float) -> float:
	return size.x * NOW_AT + (t - time_ms) * size.x / SPAN_MS


func y_of(pitch: float) -> float:
	var margin := minf(NOTE_MARGIN, size.y * 0.25)
	return size.y - margin - (pitch - _lo + 0.5) * row_height()


func row_height() -> float:
	return maxf(1.0, size.y - 2.0 * minf(NOTE_MARGIN, size.y * 0.25)) / (_hi - _lo + 1.0)


func note_height() -> float:
	## A bit taller than a semitone row so neighbouring pitches still read
	## as steps, never so tall that a whole tone looks like the same note.
	return clampf(row_height() * 1.6, MIN_NOTE_HEIGHT, MAX_NOTE_HEIGHT)


func _process(delta: float) -> void:
	_follow_range(delta)
	queue_redraw()


func _fit_range() -> void:
	## A new chart: jump straight to the range of its first lines.
	_visible_hint = 0
	_range_line = -2
	_follow_range(0.0)
	_lo = _want_lo
	_hi = _want_hi


func _follow_range(delta: float) -> void:
	## The pitch scale fits the line being sung and the next one, so each
	## phrase uses the full height. It changes only when the line changes,
	## and then glides, so notes do not wobble while they scroll.
	var cur := SongMap.find_line(lines, time_ms, maxi(0, _range_line))
	if cur != _range_line:
		_range_line = cur
		var r := range_for(lines, cur)
		_want_lo = r.x
		_want_hi = r.y
	var k := 1.0 - exp(-maxf(0.0, delta) / 0.2)
	_lo = lerpf(_lo, _want_lo, k)
	_hi = lerpf(_hi, _want_hi, k)


static func range_for(chart_lines: Array, cur: int) -> Vector2:
	## (lowest, highest) pitch shown for line `cur` and the one after it.
	## Rap and freestyle pitches mean nothing, so they only count when a line
	## has no sung notes at all.
	var lo := 999
	var hi := -999
	var any_lo := 999
	var any_hi := -999
	if cur < 0:
		cur = chart_lines.size() - 1
	for li in range(maxi(0, cur), mini(cur + 2, chart_lines.size())):
		for n in chart_lines[li].notes:
			any_lo = mini(any_lo, n.pitch)
			any_hi = maxi(any_hi, n.pitch)
			if n.type in ["normal", "golden"]:
				lo = mini(lo, n.pitch)
				hi = maxi(hi, n.pitch)
	if lo > hi:
		lo = any_lo
		hi = any_hi
	if lo > hi:
		return Vector2(60.0, 72.0)
	var pad := maxi(0, MIN_RANGE - (hi - lo))
	return Vector2(float(lo - 1 - pad / 2), float(hi + 1 + (pad - pad / 2)))


func _draw() -> void:
	# Faint guide line at every C.
	var h := row_height()
	for p in range(int(_lo), int(_hi) + 1):
		if posmod(p, 12) == 0:
			draw_line(Vector2(0, y_of(p) + h * 0.5), Vector2(size.x, y_of(p) + h * 0.5),
					Color(1, 1, 1, 0.06), 1.0)
	var bar_h := note_height()
	var t_left := time_ms - SPAN_MS * NOW_AT - 200.0
	var t_right := time_ms + SPAN_MS * (1.0 - NOW_AT) + 200.0
	var first := SongMap.find_line(lines, t_left, _visible_hint)
	_visible_hint = first if first >= 0 else lines.size()
	for li in range(_visible_hint, lines.size()):
		var l: Dictionary = lines[li]
		if not l.notes.is_empty() and l.notes[0].t > t_right:
			break
		for j in l.notes.size():
			_note(l.notes[j], li, j, bar_h)
	for sg in singers:
		_trail(sg.trail, sg.color, sg.get("score_ms", score_ms))
	_pointers()


func note_rect(n: Dictionary, bar_h: float) -> Rect2:
	## The note's bar: its exact start and length, less a small gap at the end
	## so touching notes stay apart (never shorter than a dot).
	var w := float(n.d) * size.x / SPAN_MS
	w = maxf(minf(w, bar_h), w - NOTE_GAP)
	return Rect2(x_of(n.t), y_of(n.pitch) - bar_h * 0.5, maxf(w, 6.0), bar_h)


func _note(n: Dictionary, li: int, j: int, bar_h: float) -> void:
	var r := note_rect(n, bar_h)
	if r.position.x > size.x or r.end.x < 0.0:
		return
	var c: Color = COLORS.get(n.type, COLORS.normal)
	if n.type == "freestyle":
		_bar(r, Color(c, 0.12), Color(c, 0.6), 2)
		return
	_bar(r, Color(c.darkened(0.55), 0.95), Color(c, 0.9), 2)
	var k := singers.size()
	for si in k:
		var hit_c: Color = c.lightened(0.15) if k == 1 else c.lerp(singers[si].color, 0.45)
		var hh := r.size.y / k
		for run in singers[si].scorer.note_state(li, j).runs:
			var a := maxf(x_of(run[0]), r.position.x)
			var b := minf(x_of(run[1]), r.end.x)
			if b - a >= 1.0:
				_bar(Rect2(a, r.position.y + hh * si, maxf(b - a, minf(hh, r.size.x)), hh), hit_c,
						Color(0, 0, 0, 0), 0)
	if n.type == "golden" and time_ms >= n.t and time_ms < n.t + n.d:
		_bar(r.grow(4), Color(0, 0, 0, 0), Color(Main.GOLD, 0.95), 3)


func _bar(r: Rect2, fill: Color, border: Color, width: int) -> void:
	var s := StyleBoxFlat.new()
	s.bg_color = fill
	s.border_color = border
	s.set_border_width_all(width)
	s.set_corner_radius_all(int(minf(r.size.y, r.size.x) * 0.5))
	s.anti_aliasing = true
	draw_style_box(s, r)


func _pointer_position(singer: Dictionary) -> Vector2:
	var now: float = singer.get("now", NAN)
	var pitch: float = now if not is_nan(now) else singer.get("last", NAN)
	if is_nan(pitch):
		pitch = (_lo + _hi) * 0.5
	# Keep the whole arrow visible, even for pitches outside the chart range.
	var margin := minf(20.0, size.y * 0.5)
	return Vector2(size.x * NOW_AT, clampf(y_of(pitch), margin, size.y - margin))


func _pointer_color(singer: Dictionary) -> Color:
	## The singer's own colour while a voice is heard, grey while quiet.
	if is_nan(singer.get("now", NAN)):
		return IDLE_POINTER
	return singer.get("color", Color.WHITE)


func _pointers() -> void:
	for si in singers.size():
		var sg: Dictionary = singers[si]
		var col := _pointer_color(sg)
		var tip := _pointer_position(sg)
		var w := 36.0
		var hh := 19.0
		var lit := not is_nan(sg.get("now", NAN))
		if lit:
			# A soft glow makes "I hear you" obvious from across the room.
			draw_circle(tip + Vector2(-w * 0.4, 0), 30.0, Color(col, 0.18))
		draw_colored_polygon(PackedVector2Array([tip, tip + Vector2(-w, -hh), tip + Vector2(-w, hh)]), col)
		draw_polyline(PackedVector2Array([tip, tip + Vector2(-w, -hh), tip + Vector2(-w, hh), tip]),
				Color(0, 0, 0, 0.6 * col.a), 2.0, true)


func _trail(trail: Array, color: Color, sung_time: float) -> void:
	# Sung pitch: dots joined while continuous, a bigger dot at the newest one.
	var prev := Vector2.INF
	var prev_t := -INF
	for p in trail:
		if p.x < time_ms - SPAN_MS * NOW_AT - 200.0:
			continue
		var pt := Vector2(x_of(p.x), y_of(clampf(p.y, _lo - 0.5, _hi + 0.5)))
		if prev != Vector2.INF and p.x - prev_t < 120.0:
			draw_line(prev, pt, Color(color, 0.85), 4.0, true)
		prev = pt
		prev_t = p.x
	if prev != Vector2.INF and sung_time - prev_t < 120.0:
		draw_circle(prev, 9.0, color)
