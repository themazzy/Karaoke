extends RefCounted
## Low-spec songs without a USDB chart: timed lyrics, no notes, no score.

const SingScreen := preload("res://scripts/ui/sing_screen.gd")

class TestApp:
	extends RefCounted
	var mic: MicInput
	var shown_library := ""
	var shown_results := false

	func show_library(dir := "") -> void:
		shown_library = dir

	func show_results(_song, _results, _parts = []) -> void:
		shown_results = true


static func run(root: Node, check: Callable) -> void:
	check.call(Importer.is_source("search:Kabát - Pohoda"), "a lyrics-only search import is a source")
	var song := SongMap.load_dir(ProjectSettings.globalize_path("res://tests/fixtures/Test Artist - Sine Song"))
	check.call(not song.lyrics_only, "charted songs are not lyrics-only")
	song.lyrics_only = true
	var settings = root.get_tree().root.get_node("Settings")
	var old_players: int = settings.player_count
	settings.player_count = 1
	var app := TestApp.new()
	app.mic = MicInput.new()  # Outside the tree: no audio input is opened.
	var sing: Control = SingScreen.new()
	sing.app = app
	sing.song = song
	sing._ended = true  # no delayed start or playback
	root.add_child(sing)
	sing.set_process(false)
	await root.get_tree().process_frame
	var lane: Dictionary = sing.lanes[0]
	check.call(lane.highway.modulate.a == 0.0, "lyrics-only songs show no note highway")
	check.call(not lane.now.dim_freestyle, "lyrics-only syllables are drawn at full brightness")
	check.call(not sing.players[0].label.visible, "lyrics-only songs show no score")
	sing._ended = false
	sing._finish()
	check.call(app.shown_library == song.dir and not app.shown_results,
			"a lyrics-only song ends back in the library, without results")
	sing.queue_free()
	await root.get_tree().process_frame
	app.mic.free()
	settings.player_count = old_players
