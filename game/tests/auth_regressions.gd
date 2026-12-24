extends RefCounted
## Explicit YouTube authentication configuration, without reading any cookies.


static func run(check: Callable) -> void:
	var old_file: String = Settings.youtube_cookies_file
	var old_path: String = Settings.path
	var had_env := OS.has_environment("KARAOKE_YOUTUBE_COOKIES")
	var old_env := OS.get_environment("KARAOKE_YOUTUBE_COOKIES")
	# Use a synthetic path: no cookie file is opened or created by these tests.
	var private_file := "C:/Private sign in/cookies.txt"
	Settings.path = "user://test_youtube_settings.cfg"
	Settings.youtube_cookies_file = private_file
	Settings.save_settings()
	Settings.youtube_cookies_file = ""
	Settings.load_settings()
	check.call(Settings.youtube_cookies_file == private_file, "the optional sign-in file path is saved")
	Importer._set_youtube_env()
	check.call(OS.get_environment("KARAOKE_YOUTUBE_COOKIES") == private_file,
			"the explicitly selected sign-in file is passed through the environment")
	check.call(not str(Importer.command_for("https://www.youtube.com/watch?v=abcdefghijk")).contains(private_file),
			"the sign-in file stays out of import command arguments")
	check.call(not str(Importer.search_command("artist title")).contains(private_file),
			"the sign-in file stays out of search command arguments")
	Settings.youtube_cookies_file = ""
	Importer._set_youtube_env()
	check.call(OS.get_environment("KARAOKE_YOUTUBE_COOKIES") == "",
			"clearing the setting removes previously configured sign-in")
	var old_browser: String = Settings.youtube_browser
	Settings.youtube_browser = "firefox"
	Settings.save_settings()
	Settings.youtube_browser = ""
	Settings.load_settings()
	check.call(Settings.youtube_browser == "firefox", "the sign-in browser choice is saved")
	Importer._set_youtube_env()
	check.call(OS.get_environment("KARAOKE_YOUTUBE_BROWSER") == "firefox",
			"the chosen sign-in browser is passed to the generator")
	Settings.youtube_browser = old_browser
	Importer._set_youtube_env()
	var dialog = preload("res://scripts/ui/settings_dialog.gd").new()
	check.call(dialog._youtube_cookies.placeholder_text.contains("Private cookies.txt"),
			"settings identify the optional private sign-in file")
	dialog.free()
	Settings.youtube_cookies_file = old_file
	Settings.path = old_path
	if had_env:
		OS.set_environment("KARAOKE_YOUTUBE_COOKIES", old_env)
	else:
		OS.unset_environment("KARAOKE_YOUTUBE_COOKIES")
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_youtube_settings.cfg"))
