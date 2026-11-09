class_name Scorer
extends RefCounted
## Scores a performance against one chart track. Feed it the sung pitch once
## per frame with an increasing chart time.
##
## Rules (docs/map-format.md): pitch is compared as pitch class, so any octave
## counts; notes are worth 9,000 points split by duration (golden notes count
## double), lines add a 1,000-point bonus split evenly; freestyle notes are not
## scored and rap notes only need a voice.

const NOTE_POINTS := 9000.0
const LINE_POINTS := 1000.0
## Per difficulty (Easy, Normal, Hard):
## pitch tolerance in semitones (any octave counts),
const TOLERANCE := [2.5, 1.5, 0.75]
## how late or early (ms) a singer may still be on a neighbouring note's pitch,
const TIME_SLACK_MS := [200.0, 100.0, 0.0]
## and how long (ms) a gap in detection keeps the last pitch (see SingScreen).
const HOLD_MS := [300.0, 200.0, 120.0]

var tolerance := 1.5
var slack_ms := 100.0
var lines: Array = []
## Per note (same order as `flat`): {hit_ms, total_ms, runs: [[t0, t1], ...]}
var state: Array = []
var flat: Array = []  # notes in time order: {line, note, weight}
var _total_weight := 0.0
var _scored_lines := 0
var _cursor := 0
var _last_t := NAN
var _points := 0.0
var _line_offsets := PackedInt32Array()
var _line_hit_ms := PackedFloat64Array()
var _line_full_ms := PackedFloat64Array()


func setup(chart_lines: Array, difficulty := 1) -> void:
	lines = chart_lines
	tolerance = TOLERANCE[clampi(difficulty, 0, 2)]
	slack_ms = TIME_SLACK_MS[clampi(difficulty, 0, 2)]
	flat.clear()
	state.clear()
	_total_weight = 0.0
	_scored_lines = 0
	_line_offsets.clear()
	_line_hit_ms.clear()
	_line_full_ms.clear()
	for li in lines.size():
		_line_offsets.append(flat.size())
		_line_hit_ms.append(0.0)
		_line_full_ms.append(0.0)
		var any_scored := false
		for n in lines[li].notes:
			var w := 0.0
			if n.type in SongMap.SCORED_TYPES:
				w = n.d * (2.0 if n.type == "golden" else 1.0)
				any_scored = true
				_line_full_ms[li] += n.d
			flat.append({"line": li, "note": n, "weight": w})
			state.append({"hit_ms": 0.0, "total_ms": 0.0, "runs": []})
			_total_weight += w
		if any_scored:
			_scored_lines += 1
	_cursor = 0
	_last_t = NAN
	_points = 0.0


static func pitch_distance(sung: float, target: float) -> float:
	## Distance in semitones ignoring octaves, 0..6.
	var d := fposmod(sung - target, 12.0)
	return minf(d, 12.0 - d)


static func display_pitch(sung: float, target: float) -> float:
	## The sung pitch moved to the octave nearest the target, for drawing.
	var d := fposmod(sung - target + 6.0, 12.0) - 6.0
	return target + d


func feed(t_ms: float, sung_midi: float) -> void:
	## sung_midi is NAN when the singer is silent or unclear.
	if is_nan(_last_t):
		_last_t = t_ms
		return
	var dt := t_ms - _last_t
	if dt <= 0.0:
		return
	var t0 := _last_t
	_last_t = t_ms
	while _cursor < flat.size() and flat[_cursor].note.t + flat[_cursor].note.d <= t0:
		_cursor += 1
	var i := _cursor
	# Credit every note overlapping (t0, t_ms]; usually just one.
	while i < flat.size() and flat[i].note.t < t_ms:
		var n: Dictionary = flat[i].note
		var a := maxf(t0, n.t)
		var b := minf(t_ms, n.t + n.d)
		if b > a and flat[i].weight > 0.0:
			var st: Dictionary = state[i]
			st.total_ms += b - a
			if _is_hit(n, sung_midi) or _near_hit(i, a, b, sung_midi):
				st.hit_ms += b - a
				_line_hit_ms[flat[i].line] += b - a
				_points += NOTE_POINTS * flat[i].weight / _total_weight * (b - a) / n.d
				var runs: Array = st.runs
				if not runs.is_empty() and absf(runs[-1][1] - a) < 1.0:
					runs[-1][1] = b
				else:
					runs.append([a, b])
		i += 1


func rewind(t_ms: float) -> void:
	## The song jumped (skipping back or forward) to t_ms. Notes that end
	## after t_ms are cleared and can be sung again, so nothing counts twice;
	## the next feed() starts fresh from the new position.
	for i in flat.size():
		var n: Dictionary = flat[i].note
		if n.t + n.d <= t_ms:
			continue
		var st: Dictionary = state[i]
		if st.hit_ms > 0.0 and flat[i].weight > 0.0:
			_points -= NOTE_POINTS * flat[i].weight / _total_weight * st.hit_ms / n.d
			_line_hit_ms[flat[i].line] -= st.hit_ms
		st.hit_ms = 0.0
		st.total_ms = 0.0
		st.runs = []
	_points = maxf(0.0, _points)
	_cursor = 0
	_last_t = NAN


func _near_hit(i: int, a: float, b: float, sung_midi: float) -> bool:
	## A singer slightly late still holds the previous note's pitch at the start
	## of this one, and one slightly early is already on the next note's pitch.
	## Within slack_ms of that neighbour, its pitch counts too.
	if slack_ms <= 0.0 or not is_finite(sung_midi):
		return false
	if i > 0 and flat[i - 1].weight > 0.0:
		var prev: Dictionary = flat[i - 1].note
		if a - (prev.t + prev.d) <= slack_ms and _is_hit(prev, sung_midi):
			return true
	if i + 1 < flat.size() and flat[i + 1].weight > 0.0:
		var nxt: Dictionary = flat[i + 1].note
		if nxt.t - b <= slack_ms and _is_hit(nxt, sung_midi):
			return true
	return false


func _is_hit(n: Dictionary, sung_midi: float) -> bool:
	if not is_finite(sung_midi):
		return false
	if n.type == "rap":
		return true
	return pitch_distance(sung_midi, n.pitch) <= tolerance


func note_state(line_index: int, note_index: int) -> Dictionary:
	return state[_line_offsets[line_index] + note_index]


func line_ratio(line_index: int) -> float:
	## Hit share of the line's scored note time, 0..1.
	var full := _line_full_ms[line_index]
	return _line_hit_ms[line_index] / full if full > 0.0 else 0.0


func line_bonus(line_index: int) -> float:
	return LINE_POINTS / _scored_lines * line_ratio(line_index) if _scored_lines > 0 else 0.0


func score(until_ms := INF) -> int:
	## Note points so far plus the bonus of every line that has ended.
	var total := _points
	for li in lines.size():
		if lines[li].end_ms <= until_ms:
			total += line_bonus(li)
	return int(round(total))


func summary() -> Dictionary:
	var hit := 0
	var golden_hit := 0
	var scored := 0
	var golden := 0
	for i in flat.size():
		if flat[i].weight <= 0.0:
			continue
		scored += 1
		var good: bool = state[i].hit_ms >= 0.5 * flat[i].note.d
		hit += int(good)
		if flat[i].note.type == "golden":
			golden += 1
			golden_hit += int(good)
	var s := score()
	return {
		"score": s, "notes": scored, "notes_hit": hit,
		"golden": golden, "golden_hit": golden_hit, "rating": rating(s),
	}


const RANKS := [[9000, "Superstar"], [7500, "Lead singer"], [6000, "Rising star"],
		[4000, "Amateur"], [2000, "Shower singer"]]


static func rating(s: int) -> String:
	for r in RANKS:
		if s >= r[0]:
			return r[1]
	return "Warming up"


static func next_rank(s: int, notes: int, notes_hit: int) -> Dictionary:
	## The next rank above score s: {name, at, points, notes} where points and
	## notes say roughly how much more it takes. Empty at the top rank.
	var up := {}
	for r in RANKS:
		if s < r[0]:
			up = {"name": r[1], "at": r[0]}
	if up.is_empty():
		return up
	up["points"] = up.at - s
	# Scores follow the share of note time hit, so the needed share of notes
	# gives a good estimate of how many more to hit.
	up["notes"] = maxi(1, ceili(float(up.at) / 10000.0 * notes) - notes_hit) if notes > 0 else 0
	return up


func accuracy() -> float:
	## Share of the scored note time sung so far that was hit, 0..1.
	var hit := 0.0
	var total := 0.0
	for i in flat.size():
		if flat[i].weight > 0.0:
			hit += state[i].hit_ms
			total += state[i].total_ms
	return hit / total if total > 0.0 else 0.0
