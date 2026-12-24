class_name SongMap
extends RefCounted
## A song folder: song.json (format "karaoke-map" v1, see docs/map-format.md)
## plus the audio, video and cover files it names.

const SUPPORTED_VERSION := 1
const SCORED_TYPES := ["normal", "golden", "rap"]

var dir := ""
var title := ""
var artist := ""
var language := ""
var duration_ms := 0
var audio := {}  # original / instrumental / vocals -> file name
var offset_ms := 0  # added to every note time
var video_file := ""
var video_offset_ms := 0
var cover_file := ""
## Lines of the selected part: [{start_ms, end_ms, notes: [{t, d, pitch, text, type}]}].
var lines: Array = []
## Every part (one per singer; two or more make a duet): [{name, lines}].
var parts: Array = []
var part := 0
## Where the chart came from, e.g. "usdb:1234", "lrclib:...", "whisper".
var lyrics_source := ""
var processing := ""  # "low-spec": imported without AI (original mix only)
## Timed lyrics without a note chart (low-spec import with no USDB chart):
## shown and wiped in time, never scored.
var lyrics_only := false
var error := ""


static func load_dir(path: String) -> SongMap:
	var song := SongMap.new()
	song.dir = path
	var json_path := path.path_join("song.json")
	if not FileAccess.file_exists(json_path):
		song.error = "no song.json"
		return song
	var data = JSON.parse_string(FileAccess.get_file_as_string(json_path))
	if typeof(data) != TYPE_DICTIONARY:
		song.error = "song.json is not valid JSON"
		return song
	song._read(data)
	return song


static func from_dict(data: Dictionary, path := "") -> SongMap:
	var song := SongMap.new()
	song.dir = path
	song._read(data)
	return song


func _read(data: Dictionary) -> void:
	error = _structure_error(data)
	if error != "":
		return
	if data.get("format") != "karaoke-map":
		error = "not a karaoke map"
		return
	if int(data.get("version", 0)) > SUPPORTED_VERSION:
		error = "made by a newer generator (version %d); update the game" % int(data.version)
		return
	var meta: Dictionary = data.get("meta", {})
	title = str(meta.get("title", dir.get_file()))
	artist = str(meta.get("artist", ""))
	language = str(meta.get("language", ""))
	duration_ms = int(meta.get("duration_ms", 0))
	cover_file = str(meta.get("cover", ""))
	lyrics_source = str(meta.get("lyrics_source", ""))
	processing = str(meta.get("processing", ""))
	lyrics_only = bool(meta.get("lyrics_only", false))
	audio = data.get("audio", {})
	offset_ms = int(audio.get("offset_ms", 0))
	var video = data.get("video")
	if typeof(video) == TYPE_DICTIONARY:
		video_file = str(video.get("file", ""))
		video_offset_ms = int(video.get("offset_ms", 0))
	var tracks: Array = data.get("tracks", [])
	if tracks.is_empty():
		error = "no tracks"
		return
	for ti in tracks.size():
		var track: Dictionary = tracks[ti] if typeof(tracks[ti]) == TYPE_DICTIONARY else {}
		var part_lines := []
		for line in track.get("lines", []):
			var notes := []
			for n in line.get("notes", []):
				notes.append({
					"t": int(n.get("t", 0)), "d": maxi(1, int(n.get("d", 1))),
					"pitch": int(n.get("pitch", 60)), "text": str(n.get("text", "")),
					"type": str(n.get("type", "normal")),
				})
			if notes.is_empty():
				continue
			part_lines.append({
				"start_ms": int(line.get("start_ms", notes[0].t)),
				"end_ms": int(line.get("end_ms", notes[-1].t + notes[-1].d)),
				"notes": notes,
			})
		if not part_lines.is_empty():
			parts.append({"name": str(track.get("singer", "P%d" % (ti + 1))), "lines": part_lines})
	if parts.is_empty():
		error = "the chart has no notes"
		return
	select_part(0)


static func _structure_error(data: Dictionary) -> String:
	# A malformed import belongs in the library as an unplayable song; it must
	# not abort the entire library scan with a typed assignment or loop error.
	if not _numeric_fields(data, ["version"]):
		return "invalid map version"
	for key in ["meta", "audio"]:
		if typeof(data.get(key, {})) != TYPE_DICTIONARY:
			return "%s must be an object" % key
	if not _numeric_fields(data.get("meta", {}), ["duration_ms"]) \
			or not _numeric_fields(data.get("audio", {}), ["offset_ms"]):
		return "invalid song timing"
	var video = data.get("video")
	if video != null and (typeof(video) != TYPE_DICTIONARY \
			or not _numeric_fields(video, ["offset_ms"])):
		return "invalid video settings"
	if typeof(data.get("tracks", [])) != TYPE_ARRAY:
		return "tracks must be an array"
	for track in data.get("tracks", []):
		if typeof(track) != TYPE_DICTIONARY or typeof(track.get("lines", [])) != TYPE_ARRAY:
			return "invalid track"
		var last_end := -INF
		for chart_line in track.get("lines", []):
			if typeof(chart_line) != TYPE_DICTIONARY \
					or typeof(chart_line.get("notes", [])) != TYPE_ARRAY \
					or not _numeric_fields(chart_line, ["start_ms", "end_ms"]):
				return "invalid lyric line"
			for note in chart_line.get("notes", []):
				if typeof(note) != TYPE_DICTIONARY or not _numeric_fields(note, ["t", "d", "pitch"]):
					return "invalid note"
				var start := int(note.get("t", 0))
				if start < last_end:
					return "notes overlap or are out of order"
				last_end = start + maxi(1, int(note.get("d", 1)))
				if str(note.get("type", "normal")) not in SCORED_TYPES + ["freestyle"]:
					return "unknown note type"
	return ""


static func _numeric_fields(data: Dictionary, keys: Array) -> bool:
	for key in keys:
		if data.has(key):
			var value = data[key]
			if typeof(value) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(value)):
				return false
	return true


func select_part(i: int) -> void:
	part = clampi(i, 0, parts.size() - 1)
	lines = parts[part].lines


func is_duet() -> bool:
	return parts.size() > 1


func is_valid() -> bool:
	return error == ""


func display_name() -> String:
	return "%s - %s" % [artist, title] if artist != "" else title


func file(key: String) -> String:
	## Absolute path of audio[key] ("original", "instrumental", "vocals"), or "".
	var name := str(audio.get(key, ""))
	return dir.path_join(name) if name != "" and FileAccess.file_exists(dir.path_join(name)) else ""


func video_path() -> String:
	return dir.path_join(video_file) if video_file != "" and FileAccess.file_exists(dir.path_join(video_file)) else ""


func cover_path() -> String:
	for name in [cover_file, "cover.jpg", "cover.png"]:
		if name != "" and FileAccess.file_exists(dir.path_join(name)):
			return dir.path_join(name)
	return ""


func end_ms() -> int:
	## End of the last line of any part.
	var e := 0
	for p in parts:
		if not p.lines.is_empty():
			e = maxi(e, int(p.lines[-1].end_ms))
	return e


func line_at(time_ms: float, hint := 0) -> int:
	return find_line(lines, time_ms, hint)


static func find_line(in_lines: Array, time_ms: float, hint := 0) -> int:
	## Index of the line to show at time_ms: the current one, or the next one
	## during a pause. -1 after the last line. `hint` speeds up forward scans.
	var i := clampi(hint, 0, in_lines.size())
	while i > 0 and time_ms < in_lines[i - 1].end_ms:
		i -= 1
	while i < in_lines.size() and time_ms >= in_lines[i].end_ms:
		i += 1
	return i if i < in_lines.size() else -1


static func line_text(line: Dictionary) -> String:
	var s := ""
	for n in line.notes:
		var text: String = n.text
		if text.strip_edges() == "~":
			# A held syllable can end its word on the continuation note.
			if text != text.rstrip(" \t\r\n") and not s.is_empty() and s == s.rstrip(" \t\r\n"):
				s += " "
		else:
			s += text
	return s.strip_edges()
