extends RefCounted


static func run(check: Callable) -> void:
	var old_device: String = Settings.import_device
	var old_path: String = Settings.path
	Settings.import_device = "cpu"
	var args: Array = Importer.command_for("song.wav")[1]
	check.call(args[args.find("--device") + 1] == "cpu", "CPU imports are passed to the generator")
	Settings.import_device = "cuda"
	args = Importer.command_for("song.wav")[1]
	check.call(args[args.find("--device") + 1] == "cuda", "GPU imports are passed to the generator")
	check.call(not args.has("--light"), "only low-spec imports ask for low-spec mode")
	Settings.import_device = "light"
	args = Importer.command_for("song.wav")[1]
	check.call(args.has("--light") and args[args.find("--device") + 1] == "cpu",
		"low-spec imports run without AI on the CPU")
	Settings.import_device = "cuda"
	var old_lyrics: String = Settings.lyrics_source
	args = Importer.command_for("song.wav")[1]
	check.call(Settings.lyrics_source != "auto" or not args.has("--lyrics-source"),
			"automatic lyrics add no option")
	Settings.lyrics_source = "lrclib"
	args = Importer.command_for("song.wav")[1]
	check.call(args[args.find("--lyrics-source") + 1] == "lrclib", "the chosen lyrics provider is passed")
	Settings.lyrics_source = old_lyrics
	Settings.path = "user://test_device_settings.cfg"
	Settings.import_device = "light"
	Settings.save_settings()
	Settings.import_device = "cuda"
	Settings.load_settings()
	check.call(Settings.import_device == "light", "the low-spec choice is saved")
	Settings.import_device = "cuda"
	Settings.save_settings()
	Settings.import_device = "cpu"
	Settings.load_settings()
	check.call(Settings.import_device == "cuda", "the processing choice is saved")
	var cfg := ConfigFile.new()
	cfg.load(Settings.path)
	cfg.set_value("import", "processing", "unknown")
	cfg.save(Settings.path)
	Settings.load_settings()
	check.call(Settings.import_device == "cuda", "invalid processing choices fall back to the GPU default")
	Settings.path = old_path
	Settings.import_device = old_device
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_device_settings.cfg"))
