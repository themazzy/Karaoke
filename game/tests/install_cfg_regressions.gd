extends RefCounted
## The Windows installer's install.cfg supplies defaults and the environment
## for the bundled tools; the player's own saved settings still win.


static func run(check: Callable) -> void:
	var dir := ProjectSettings.globalize_path("user://test_install")
	DirAccess.make_dir_recursive_absolute(dir)
	var file := dir.path_join("install.cfg")
	var cfg := ConfigFile.new()
	cfg.set_value("paths", "generator_dir", "{app}/generator")
	cfg.set_value("paths", "songs_dir", "{documents}/Karaoke Songs")
	cfg.set_value("paths", "uv_command", "{app}/tools/uv.exe")
	cfg.set_value("import", "processing", "light")
	cfg.set_value("env", "PATH_PREPEND", "{app}/tools")
	cfg.set_value("env", "KARAOKE_TEST_ENV", "{app}/python")
	cfg.save(file)

	var old := [Settings.path, Settings.generator_dir, Settings.songs_dir, Settings.uv_command,
			Settings.import_device, OS.get_environment("PATH")]
	Settings.path = "user://test_install_settings.cfg"
	if FileAccess.file_exists(Settings.path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(Settings.path))
	Settings.load_install_cfg(file)
	Settings.load_settings()
	check.call(Settings.generator_dir == dir.path_join("generator"), "install.cfg sets the generator folder")
	check.call(Settings.uv_command == dir.path_join("tools/uv.exe"), "install.cfg sets the bundled uv")
	check.call(Settings.songs_dir.ends_with("Karaoke Songs") and not Settings.songs_dir.contains("{"),
			"install.cfg puts songs in Documents")
	check.call(Settings.import_device == "light", "an installed low-spec build defaults to Low-spec")
	check.call(OS.get_environment("KARAOKE_TEST_ENV") == dir.path_join("python"),
			"install.cfg sets the environment for the generator")
	check.call(OS.get_environment("PATH").begins_with(dir.path_join("tools")),
			"bundled FFmpeg and Deno come first on PATH")
	Settings.import_device = "cpu"
	Settings.save_settings()
	Settings.load_settings()
	check.call(Settings.import_device == "cpu", "a saved choice wins over install.cfg")

	Settings.install_defaults = {}
	OS.set_environment("PATH", old[5])
	OS.unset_environment("KARAOKE_TEST_ENV")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Settings.path))
	DirAccess.remove_absolute(file)
	Settings.path = old[0]
	Settings.generator_dir = old[1]
	Settings.songs_dir = old[2]
	Settings.uv_command = old[3]
	Settings.import_device = old[4]
