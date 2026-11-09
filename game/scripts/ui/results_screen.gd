extends Control
## Scores after a song, one column per player, with the best score kept per song.

const Main := preload("res://scripts/ui/main.gd")

var app  # main.gd
var song: SongMap
## Scorer.summary() per player, plus name, color and part_name.
var results: Array = []
var parts: Array = []
## Player 1's summary, for single-player code and tests.
var summary: Dictionary:
	get: return results[0] if not results.is_empty() else {}


func _ready() -> void:
	var top := 0
	for r in results:
		top = maxi(top, int(r.get("score", 0)))
	# A run with skips is practice: it does not set a best score.
	var practice := results.any(func(r): return r.get("skipped", false))
	var new_best := false if practice else Scores.record(song.dir, top)
	var center := CenterContainer.new()
	center.set_anchors_preset(PRESET_FULL_RECT)
	add_child(center)
	var panel := PanelContainer.new()
	center.add_child(panel)
	var box := VBoxContainer.new()
	box.custom_minimum_size.x = 900
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	panel.add_child(box)
	_centered(box, Main.big_label(song.display_name(), 34, Main.MUTED))
	var cols := HBoxContainer.new()
	cols.alignment = BoxContainer.ALIGNMENT_CENTER
	cols.add_theme_constant_override("separation", 90)
	box.add_child(cols)
	var solo := results.size() == 1
	for r in results:
		var c := VBoxContainer.new()
		c.add_theme_constant_override("separation", 8)
		cols.add_child(c)
		var color: Color = Main.GOLD if solo else r.get("color", Main.GOLD)
		if not solo:
			var name := str(r.get("name", ""))
			if r.get("part_name", "") != "":
				name += "  (%s)" % r.part_name
			_centered(c, Main.big_label(name, 34, color))
		_centered(c, Main.big_label(str(r.get("score", 0)), 120 if solo else 96, color))
		var rating := str(r.get("rating", ""))
		if not solo and int(r.get("score", 0)) == top and _winners(top) == 1:
			rating = "★ " + rating
		_centered(c, Main.big_label(rating, 52 if solo else 40, Main.ACCENT))
		var notes := int(r.get("notes", 0))
		var hit := int(r.get("notes_hit", 0))
		_centered(c, Main.big_label("Notes hit: %d of %d  (%d %%)" % [hit, notes,
				roundi(100.0 * hit / notes) if notes > 0 else 0], 30))
		var up := Scorer.next_rank(int(r.get("score", 0)), notes, hit)
		if not up.is_empty():
			_centered(c, Main.big_label("Next: %s at %d  ·  %d points, about %d more notes" % [
					up.name, up.at, up.points, up.notes], 26, Main.MUTED))
		_centered(c, Main.big_label("Golden notes: %d of %d" % [r.get("golden_hit", 0), r.get("golden", 0)], 30))
	var best_text := "New best!" if new_best else "Best: %d" % Scores.best(song.dir)
	if practice:
		best_text = "Practice run (you skipped): best score unchanged"
	_centered(box, Main.big_label(best_text, 30, Main.GOLD if new_best else Main.MUTED))
	_centered(box, Main.big_label("Difficulty: %s" % Settings.DIFFICULTIES[Settings.difficulty], 26, Main.MUTED))
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(row)
	var again := Button.new()
	again.text = "Sing again"
	again.theme_type_variation = "Primary"
	again.pressed.connect(func(): app.show_sing(SongMap.load_dir(song.dir), parts))
	row.add_child(again)
	var back := Button.new()
	back.text = "Back to songs"
	back.pressed.connect(func(): app.show_library(song.dir))
	row.add_child(back)
	back.grab_focus.call_deferred()


func _winners(top: int) -> int:
	return results.filter(func(r): return int(r.get("score", 0)) == top).size()


func _centered(parent: Control, l: Label) -> void:
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	parent.add_child(l)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		app.show_library(song.dir)
		get_viewport().set_input_as_handled()
