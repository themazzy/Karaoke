extends Node
## Silent visual fixture. Run this scene with `-- <absolute output.png>`.
## Renders only the game's own SubViewport, never the desktop or a microphone.

const Main := preload("res://scripts/ui/main.gd")
const Highway := preload("res://scripts/ui/note_highway.gd")
const Lyrics := preload("res://scripts/ui/lyric_line.gd")


func _ready() -> void:
	_render.call_deferred()


func _render() -> void:
	var args := OS.get_cmdline_user_args()
	var viewport := SubViewport.new()
	viewport.size = Vector2i(1920, 1080)
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(viewport)
	var canvas := Control.new()
	canvas.size = Vector2(1920, 1080)
	canvas.theme = Main.make_theme()
	viewport.add_child(canvas)
	var bg := ColorRect.new()
	bg.size = canvas.size
	bg.color = Main.BG
	canvas.add_child(bg)
	var title := Main.big_label("KARAOKE  /  Connected words", 36, Main.TEXT)
	title.position = Vector2(60, 55)
	canvas.add_child(title)
	var notes := [
		{"t": 1000, "d": 600, "pitch": 69, "text": "Sing ", "type": "normal"},
		{"t": 1800, "d": 320, "pitch": 67, "text": "to", "type": "normal"},
		{"t": 2120, "d": 320, "pitch": 69, "text": "ge", "type": "normal"},
		{"t": 2440, "d": 600, "pitch": 71, "text": "ther ", "type": "normal"},
		{"t": 3200, "d": 500, "pitch": 69, "text": "with ", "type": "normal"},
		{"t": 3800, "d": 450, "pitch": 69, "text": "your ", "type": "normal"},
		{"t": 4400, "d": 900, "pitch": 67, "text": "friends", "type": "golden"}]
	if "--mixed" in args:
		notes[2].type = "golden"
		notes[3].type = "freestyle"
	var lines := [{"start_ms": 1000, "end_ms": 5300, "notes": notes}]
	var scorer := Scorer.new()
	scorer.setup(lines)
	scorer.feed(1000.0, 69.0)
	scorer.feed(1400.0, 69.0)
	var hw := Highway.new()
	hw.size = Vector2(1920, 580)
	hw.position = Vector2(0, 150)
	hw.lines = lines
	hw.time_ms = 1800.0
	hw.score_ms = 1700.0
	hw.singers = [{"scorer": scorer, "trail": [], "color": Color.WHITE,
		"now": 67.0, "last": 67.0, "score_ms": 1700.0}]
	canvas.add_child(hw)
	var lyric := Lyrics.new()
	lyric.font_size = 84
	lyric.size = Vector2(1920, 130)
	lyric.position = Vector2(0, 775)
	canvas.add_child(lyric)
	lyric.set_notes(notes)
	lyric.set_time(1800.0)
	var next := Main.big_label("Take the next line together", 55, Main.MUTED)
	next.position = Vector2(0, 940)
	next.size.x = 1920
	next.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	canvas.add_child(next)
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var output := args[0] if not args.is_empty() else ProjectSettings.globalize_path("user://note-ribbon-preview.png")
	var result := viewport.get_texture().get_image().save_png(output)
	print("Preview saved: ", result)
	viewport.queue_free()
	await get_tree().process_frame
	get_tree().quit(0 if result == OK else 1)
