extends Control
## Score after a song, with the best score kept per song.

const Main := preload("res://scripts/ui/main.gd")

var app  # main.gd
var song: SongMap
var summary: Dictionary = {}


func _ready() -> void:
	var new_best := Scores.record(song.dir, int(summary.get("score", 0)))
	var center := CenterContainer.new()
	center.set_anchors_preset(PRESET_FULL_RECT)
	add_child(center)
	var panel := PanelContainer.new()
	center.add_child(panel)
	var box := VBoxContainer.new()
	box.custom_minimum_size.x = 900
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	panel.add_child(box)
	for l in [
		Main.big_label(song.display_name(), 34, Main.MUTED),
		Main.big_label(str(summary.get("score", 0)), 120, Main.GOLD),
		Main.big_label(str(summary.get("rating", "")), 52, Main.ACCENT),
		Main.big_label("New best!" if new_best else "Best: %d" % Scores.best(song.dir), 30,
				Main.GOLD if new_best else Main.MUTED),
		Main.big_label("Notes hit: %d of %d" % [summary.get("notes_hit", 0), summary.get("notes", 0)], 32),
		Main.big_label("Golden notes: %d of %d" % [summary.get("golden_hit", 0), summary.get("golden", 0)], 32),
		Main.big_label("Difficulty: %s" % Settings.DIFFICULTIES[Settings.difficulty], 26, Main.MUTED),
	]:
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		box.add_child(l)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(row)
	var again := Button.new()
	again.text = "Sing again"
	again.pressed.connect(func(): app.show_sing(SongMap.load_dir(song.dir)))
	row.add_child(again)
	var back := Button.new()
	back.text = "Back to songs"
	back.pressed.connect(func(): app.show_library(song.dir))
	row.add_child(back)
	back.grab_focus.call_deferred()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		app.show_library(song.dir)
		get_viewport().set_input_as_handled()
