extends Control
## Scrolling note highway: notes flow from right to left (pitch bottom to top)
## towards a fixed "now" point a third of the way in, where each singer's
## pointer shows the pitch being sung. Hit parts light up, and the trail of
## each voice drifts off to the left. With two singers on the same part, each
## one's hits fill half of the note bar. Syllables sit inside the rounded
## bars; the complete karaoke lyric line remains below the highway.

const Main := preload("res://scripts/ui/main.gd")
const Ribbon := preload("res://scripts/ui/note_ribbon.gd")
const COLORS := {
	"normal": Color("#5ec8ff"), "golden": Color("#ffc94d"),
	"rap": Color("#c08bff"), "freestyle": Color("#8a86a3"),
}
const MIN_RANGE := 11  # semitones shown at least
## The "now" point, as a share of the width from the left.
const NOW_AT := 1.0 / 3.0
## Time across the whole width, ms.
const SPAN_MS := 4500.0
const IDLE_POINTER := Color("#8a8a8a")
const MIN_NOTE_HEIGHT := 52.0
const MAX_NOTE_HEIGHT := 68.0
const NOTE_MARGIN := 36.0

var _lo := 60.0
var _hi := 72.0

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
var _note_labels: Dictionary = {}
var _word_groups: Array[PackedInt32Array] = []
var _word_bodies: Array = []
var _word_view_size := Vector2(-1, -1)
## Playback/chart time at the "now" point. Note cues and lyrics share this
## clock, independent of microphone latency; otherwise calibration makes the
## cue to start singing late by the entire round trip.
var time_ms := 0.0
## Historical chart time represented by the arriving microphone analysis.
## Scoring, hit fills and voice trails retain this compensated timing.
var score_ms := 0.0


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED or what == NOTIFICATION_THEME_CHANGED:
		# Text is shaped only when its label/size changes, not on every frame.
		_note_labels.clear()
		_word_bodies.clear()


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
	return clampf(row_height() * 1.05, MIN_NOTE_HEIGHT, MAX_NOTE_HEIGHT)


func _process(_delta: float) -> void:
	queue_redraw()


func _fit_range() -> void:
	_visible_hint = 0
	_note_labels.clear()
	_word_bodies.clear()
	_word_groups.clear()
	for l in lines:
		_word_groups.append(word_groups_for(l.notes))
	# Use the entire part once: a note's height must not change as it scrolls.
	var lo := 999
	var hi := -999
	for l in lines:
		for n in l.notes:
			lo = mini(lo, n.pitch)
			hi = maxi(hi, n.pitch)
	if lo > hi:
		_lo = 60.0
		_hi = 72.0
		return
	var pad := maxi(0, MIN_RANGE - (hi - lo))
	_lo = float(lo - 2 - pad / 2)
	_hi = float(hi + 2 + (pad - pad / 2))


static func word_groups_for(notes: Array) -> PackedInt32Array:
	# Spaces end words, but a following melisma still holds that same word.
	# Keep the pending boundary until the next actual sung syllable arrives.
	var groups := PackedInt32Array()
	var word := -1
	var next_word := 0
	var word_ended := false
	for n in notes:
		var raw := str(n.get("text", ""))
		var text := raw.strip_edges()
		var space_after := raw != raw.strip_edges(false, true)
		if text == "":
			word = -1
			word_ended = false
		elif text == "~":
			word_ended = word_ended or space_after
		else:
			if word < 0 or word_ended or raw != raw.strip_edges(true, false):
				word = next_word
				next_word += 1
			word_ended = space_after
		groups.append(word)
	return groups


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.03, 0.08, 0.55))
	var h := row_height()
	for p in range(int(floor(_lo)), int(ceil(_hi)) + 1):
		if posmod(p, 12) == 0:
			draw_line(Vector2(0, y_of(p) + h * 0.5), Vector2(size.x, y_of(p) + h * 0.5),
					Color(1, 1, 1, 0.06), 1.0)
	var bar_h := note_height()
	_ensure_word_bodies(bar_h)
	var t_left := time_ms - SPAN_MS * NOW_AT - 200.0
	var t_right := time_ms + SPAN_MS * (1.0 - NOW_AT) + 200.0
	var first := SongMap.find_line(lines, t_left, _visible_hint)
	_visible_hint = first if first >= 0 else lines.size()
	for li in range(_visible_hint, lines.size()):
		var l: Dictionary = lines[li]
		if not l.notes.is_empty() and l.notes[0].t > t_right:
			break
		for word in _word_bodies[li]:
			_draw_word(word, li)
	for sg in singers:
		_trail(sg.trail, sg.color, sg.get("score_ms", score_ms))
	# Keep syllables above hit fills and voice trails, with the pointer last.
	for li in range(_visible_hint, lines.size()):
		var l: Dictionary = lines[li]
		if not l.notes.is_empty() and l.notes[0].t > t_right:
			break
		for n in l.notes:
			_note_text(n, _note_rect(n, bar_h))
	_pointers()


func _ensure_word_bodies(bar_h: float) -> void:
	if _word_bodies.size() == lines.size() and _word_view_size == size:
		return
	_word_bodies.clear()
	_word_view_size = size
	for li in lines.size():
		var notes: Array = lines[li].notes
		var groups := _word_groups[li]
		var words: Array = []
		var first := 0
		while first < notes.size():
			var last := first
			while groups[first] >= 0 and last + 1 < notes.size() and groups[last + 1] == groups[first]:
				last += 1
			words.append(_build_word(notes, first, last, bar_h))
			first = last + 1
		_word_bodies.append(words)


func _build_word(notes: Array, first: int, last: int, bar_h: float) -> Dictionary:
	# Word-local coordinates stay fixed while scrolling. Geometry and clipped
	# note colors are rebuilt only when the chart or viewport changes.
	var start_ms: float = notes[first].t
	var rects: Array[Rect2] = []
	var regions: Array = []
	for j in range(first, last + 1):
		var r := _note_rect(notes[j], bar_h)
		r.position.x = (float(notes[j].t) - start_ms) * size.x / SPAN_MS
		regions.append({"note": notes[j], "index": j, "rect": r})
		var visual := r
		# Do not let the visibility minimum of a tiny note overlap the next
		# word. Its body stays within the actual musical interval.
		visual.size.x = minf(visual.size.x, float(notes[j].d) * size.x / SPAN_MS)
		# A small visual break keeps touching words separate. Original note
		# coordinates still drive cue timing, labels, scoring and hit regions.
		if j == first:
			var inset := minf(3.0, visual.size.x * 0.2)
			visual.position.x += inset
			visual.size.x -= inset
		if j == last:
			visual.size.x -= minf(3.0, visual.size.x * 0.2)
		rects.append(visual)
	var polygon := Ribbon.build(rects)
	var outline := polygon.duplicate()
	if not outline.is_empty():
		outline.append(outline[0])
	var bounds := rects[0]
	for r in rects:
		bounds = bounds.merge(r)
	var base_type: String = notes[first].type
	for region in regions:
		region["color_meshes"] = _meshes_for(Geometry2D.intersect_polygons(polygon, Ribbon.rect_polygon(region.rect))) \
				if region.note.type != base_type else []
	return {"start_ms": start_ms, "polygon": polygon, "outline": outline, "mesh": _mesh_for_polygon(polygon),
			"bounds": bounds, "type": base_type, "regions": regions, "hit_clips": {}}


func _draw_word(word: Dictionary, li: int) -> void:
	var offset := x_of(word.start_ms)
	if offset + word.bounds.position.x > size.x or offset + word.bounds.end.x < 0.0:
		return
	var base: Color = COLORS.get(word.type, COLORS.normal)
	draw_set_transform(Vector2(offset, 0))
	if word.mesh:
		draw_mesh(word.mesh, null, Transform2D.IDENTITY, _body_color(base, word.type))
	var golden := false
	for region in word.regions:
		var n: Dictionary = region.note
		var c: Color = COLORS.get(n.type, COLORS.normal)
		for mesh in region.color_meshes:
			var color := Color(c.darkened(0.5), 1.0) if n.type == "freestyle" else _body_color(c, n.type)
			draw_mesh(mesh, null, Transform2D.IDENTITY, color)
		golden = golden or (n.type == "golden" and time_ms >= n.t and time_ms < n.t + n.d)
		for si in singers.size():
			var hit_color: Color = c.lightened(0.15) if singers.size() == 1 else c.lerp(singers[si].color, 0.45)
			var hh: float = region.rect.size.y / singers.size()
			var runs: Array = singers[si].scorer.note_state(li, region.index).runs
			for ri in runs.size():
				var run = runs[ri]
				var key := [si, region.index, ri]
				if not word.hit_clips.has(key) or word.hit_clips[key].a != run[0] or word.hit_clips[key].b != run[1]:
					var a: float = (run[0] - word.start_ms) * size.x / SPAN_MS
					var width: float = maxf(0.1, (run[1] - run[0]) * size.x / SPAN_MS)
					var hit := Rect2(a, region.rect.position.y + hh * si, width, hh)
					word.hit_clips[key] = {"a": run[0], "b": run[1], "meshes":
							_meshes_for(Geometry2D.intersect_polygons(word.polygon, Ribbon.rect_polygon(hit)))}
				for mesh in word.hit_clips[key].meshes:
					draw_mesh(mesh, null, Transform2D.IDENTITY, hit_color)
	var border_width := minf(3.0 if golden else 2.0, word.bounds.size.x * 0.25)
	draw_polyline(word.outline, Color(Main.GOLD, 0.95) if golden else Color(base, 0.9), border_width, true)
	draw_set_transform(Vector2.ZERO)


static func _body_color(color: Color, type: String) -> Color:
	return Color(color.darkened(0.7), 0.2 if type == "freestyle" else 1.0)


static func _meshes_for(polygons: Array) -> Array[ArrayMesh]:
	var meshes: Array[ArrayMesh] = []
	for polygon in polygons:
		var mesh := _mesh_for_polygon(polygon)
		if mesh:
			meshes.append(mesh)
	return meshes


static func _mesh_for_polygon(polygon: PackedVector2Array) -> ArrayMesh:
	# Triangulate once, then translate the cached mesh while scrolling.
	var indices := Geometry2D.triangulate_polygon(polygon)
	if indices.is_empty():
		return null
	var vertices := PackedVector3Array()
	for p in polygon:
		vertices.append(Vector3(p.x, p.y, 0))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _note_rect(n: Dictionary, bar_h: float) -> Rect2:
	return Rect2(x_of(n.t), y_of(n.pitch) - bar_h * 0.5,
			maxf(4.0, float(n.d) * size.x / SPAN_MS), bar_h)


func _label_for(n: Dictionary, bar_size: Vector2) -> TextLine:
	var text := str(n.get("text", "")).strip_edges()
	# '~' means hold the preceding syllable through a pitch change.
	if text == "" or text == "~" or bar_size.x < 24.0:
		return null
	var available := floorf(bar_size.x) - 12.0
	var font_size := clampi(int(bar_size.y * 0.68), 18, 44)
	var key := [text, available, font_size]
	if not _note_labels.has(key):
		var font := get_theme_default_font()
		while font_size > 18 and font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x > available:
			font_size -= 1
		var label := TextLine.new()
		label.alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.width = available
		label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		label.add_string(text, font, font_size)
		_note_labels[key] = label
	return _note_labels[key]


func _note_text(n: Dictionary, r: Rect2) -> void:
	if r.position.x > size.x or r.end.x < 0.0:
		return
	var label := _label_for(n, r.size)
	if label == null:
		return
	var pos := r.position + Vector2(6.0, (r.size.y - label.get_size().y) * 0.5)
	label.draw_outline(get_canvas_item(), pos, 3, Color(0.02, 0.01, 0.04, 0.95))
	label.draw(get_canvas_item(), pos, Main.TEXT)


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
	# Grey from the start and at the last pitch while quiet; white with voice.
	for si in singers.size():
		var sg: Dictionary = singers[si]
		var col := _pointer_color(sg)
		var tip := _pointer_position(sg)
		var w := 36.0
		var hh := 19.0
		if not is_nan(sg.get("now", NAN)):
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
