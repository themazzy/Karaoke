extends RefCounted
## Lyric layout must respect musical duration and reuse shaped text while scrolling.

const Highway := preload("res://scripts/ui/note_highway.gd")


static func run(check: Callable) -> void:
	var hw := Highway.new()
	hw.size = Vector2(1920, 440)
	check.call(hw.note_height() >= 52.0, "solo notes are large enough for TV syllable labels")
	var n := {"t": 1000, "d": 600, "pitch": 69, "type": "normal", "text": " together "}
	var before := n.duplicate(true)
	var r := hw._note_rect(n, 30.0)
	var label := hw._label_for(n, r.size)
	check.call(label != null and label.get_line_width() > 0.0, "syllables are shaped for note bars")
	check.call(label.get_size().x <= r.size.x - 12.0, "label fits inside the note's padded width")
	hw.time_ms = 2500.25
	var later := hw._note_rect(n, 30.0)
	check.call(later.size == r.size and later.position.x < r.position.x,
			"scrolling moves a note without changing its musical width")
	check.call(hw._label_for(n, later.size) == label, "scrolling reuses the same shaped label")
	check.call(hw._label_for({"text": "~"}, r.size) == null,
			"a held syllable does not display the chart's continuation marker")
	check.call(hw._label_for({"text": " "}, r.size) == null, "empty lyrics have no label")
	check.call(hw._label_for(n, Vector2(16, 20)) == null,
			"very short notes keep their correct width without overflowing text")
	var narrow := hw._label_for(n, Vector2(40, 20))
	check.call(narrow != null and narrow.get_size().x <= 28.0,
			"long syllables are bounded inside narrow bars")
	var rtl := hw._label_for({"text": "مرحبا"}, Vector2(150, 30))
	check.call(rtl != null and rtl.get_line_width() > 0.0 and rtl.get_size().x <= 138.0,
			"right-to-left lyrics use shaped text inside the same bounds")
	check.call(n == before, "note labels leave the lyric text and scoring chart unchanged")
	hw.size = Vector2(1280, 240)
	check.call(hw.note_height() >= 52.0, "duet notes retain the larger syllable height")
	check.call(hw._label_for(n, hw._note_rect(n, 20.0).size) != label,
			"resizing rebuilds the label for its new bar size")
	hw.free()
	_test_words(check)
	_test_connected_bodies(check)


static func _test_words(check: Callable) -> void:
	for sample in [
		[["to", "geth", "er ", "now"], [0, 0, 0, 1]],
		[["word ", "~", "~", "next"], [0, 0, 0, 1]],
		[["word", "~ ", "next"], [0, 0, 1]],
		[["first", " second"], [0, 1]],
		[["rock-", "n", "-roll ", "can't "], [0, 0, 0, 1]],
		[["~ ", "", "to", "day "], [-1, -1, 0, 0]],
	]:
		var notes: Array = []
		for text in sample[0]:
			notes.append({"text": text})
		var original := notes.duplicate(true)
		check.call(Highway.word_groups_for(notes) == PackedInt32Array(sample[1]),
				"syllable links respect word boundaries: %s" % str(sample[0]))
		check.call(notes == original, "word grouping leaves imported chart text untouched")


static func _test_connected_bodies(check: Callable) -> void:
	var hw := Highway.new()
	hw.size = Vector2(1920, 440)
	var notes := [
		{"t": 0, "d": 300, "pitch": 69, "text": "to", "type": "normal"},
		{"t": 300, "d": 300, "pitch": 76, "text": "ge", "type": "golden"},
		{"t": 600, "d": 300, "pitch": 69, "text": "ther ", "type": "freestyle"},
		{"t": 900, "d": 300, "pitch": 69, "text": "now", "type": "normal"}]
	var original := notes.duplicate(true)
	hw.lines = [{"start_ms": 0, "end_ms": 1200, "notes": notes}]
	hw._ensure_word_bodies(hw.note_height())
	var words: Array = hw._word_bodies[0]
	check.call(words.size() == 2 and words[0].regions.size() == 3,
			"syllables share one filled body while adjacent words remain separate")
	check.call(words[0].mesh != null and words[0].outline[0] == words[0].outline[-1],
			"a connected word has a reusable fill mesh and one closed outer outline")
	check.call(not words[0].regions[1].color_meshes.is_empty()
			and not words[0].regions[2].color_meshes.is_empty(),
			"golden and freestyle syllables retain clipped color regions inside a word")
	var end_x: float = hw.x_of(words[0].start_ms) + words[0].bounds.end.x
	var next_x: float = hw.x_of(words[1].start_ms) + words[1].bounds.position.x
	check.call(next_x > end_x, "touching words have a visible break between their filled bodies")
	var cached_mesh: ArrayMesh = words[0].mesh
	hw.time_ms = 3000.0
	hw._ensure_word_bodies(hw.note_height())
	check.call(hw._word_bodies[0][0].mesh == cached_mesh,
			"scrolling translates the existing word mesh without rebuilding geometry")
	check.call(notes == original and is_equal_approx(hw._note_rect(notes[1], hw.note_height()).size.x,
			float(notes[1].d) * hw.size.x / Highway.SPAN_MS),
			"connected bodies leave musical durations and source chart data unchanged")
	hw.size = Vector2(1280, 240)
	hw._ensure_word_bodies(hw.note_height())
	check.call(hw._word_bodies[0][0].mesh != cached_mesh,
			"a viewport resize rebuilds filled bodies at their new scale")
	var tiny_notes := [
		{"t": 0, "d": 1, "pitch": 69, "text": "a ", "type": "normal"},
		{"t": 1, "d": 1, "pitch": 69, "text": "b", "type": "normal"}]
	hw.lines = [{"start_ms": 0, "end_ms": 2, "notes": tiny_notes}]
	hw._ensure_word_bodies(hw.note_height())
	var tiny: Array = hw._word_bodies[0]
	check.call(hw.x_of(tiny[0].start_ms) + tiny[0].bounds.end.x
			< hw.x_of(tiny[1].start_ms) + tiny[1].bounds.position.x,
			"one-millisecond word bodies do not overlap at their boundary")
	check.call(tiny[0].mesh != null and tiny[1].mesh != null,
			"subpixel note bodies still produce valid fill meshes")
	hw.free()
