extends RefCounted

const LyricLine := preload("res://scripts/ui/lyric_line.gd")


static func run(root: Node, check: Callable) -> void:
	var notes := [
		{"t": 100, "d": 100, "pitch": 60, "text": "to", "type": "normal"},
		{"t": 200, "d": 300, "pitch": 62, "text": "~ ", "type": "normal"},
		{"t": 500, "d": 200, "pitch": 64, "text": "day ", "type": "normal"},
	]
	var original: Array = notes.duplicate(true)
	check.call(SongMap.line_text({"notes": notes}) == "to day",
			"a continuation's trailing space separates words without printing a tilde")
	var lyric: Control = LyricLine.new()
	lyric.size = Vector2(1200, 120)
	root.add_child(lyric)
	await root.get_tree().process_frame
	lyric.set_notes(notes)
	check.call(lyric._notes.size() == 2 and lyric._notes[0].text == "to "
			and lyric._notes[1].text == "day ",
			"displayed syllables absorb a spaced continuation and retain the word boundary")
	check.call(lyric._notes[0].t == 100 and lyric._notes[0].d == 400,
			"the held syllable includes the full continuation duration")
	var first_width: float = lyric._widths[0]
	lyric.set_time(100.0)
	check.call(lyric.fill_x() == 0.0, "the held wipe begins at the original syllable onset")
	lyric.set_time(200.0)
	check.call(absf(lyric.fill_x() - first_width * 0.25) < 0.1,
			"the syllable remains partly unfilled when its continuation begins")
	lyric.set_time(300.0)
	check.call(absf(lyric.fill_x() - first_width * 0.5) < 0.1,
			"the lyric wipe progresses smoothly through the held note")
	lyric.set_time(500.0)
	check.call(absf(lyric.fill_x() - first_width) < 0.1,
			"the first word finishes exactly when the next word starts")
	lyric.set_time(600.0)
	check.call(absf(lyric.fill_x() - first_width - lyric._widths[1] * 0.5) < 0.1,
			"the next word retains its own timing after the continuation")
	lyric.set_time(700.0)
	check.call(absf(lyric.fill_x() - lyric._total) < 0.1, "the full lyric line completes at its last note")
	check.call(notes == original, "lyric text and duration changes never mutate raw scoring notes")
	for held_text in ["~", "~ "]:
		var generated: Array = original.duplicate(true)
		generated[0].text = "to "
		generated[1].text = held_text
		lyric.set_notes(generated)
		check.call(lyric._notes[0].text == "to " and SongMap.line_text({"notes": generated}) == "to day",
				"an existing word separator is never duplicated by '%s'" % held_text)
	var multiple := [
		{"t": 0, "d": 100, "text": "so", "type": "normal"},
		{"t": 100, "d": 100, "text": "~", "type": "normal"},
		{"t": 200, "d": 100, "text": " ~ \t", "type": "normal"},
		{"t": 300, "d": 100, "text": "nice", "type": "normal"},
	]
	lyric.set_notes(multiple)
	check.call(lyric._notes.size() == 2 and lyric._notes[0].d == 300
			and lyric._notes[0].text == "so " and SongMap.line_text({"notes": multiple}) == "so nice",
			"successive whitespace-padded continuations extend one syllable and end its word")
	lyric.queue_free()
	await root.get_tree().process_frame
