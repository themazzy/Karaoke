extends Node
## Player settings, saved to user://settings.cfg. Autoloaded as `Settings`.

## Where settings are kept. The tests point this elsewhere so they never
## overwrite the player's own settings.
var path := "user://settings.cfg"
const DIFFICULTIES := ["Easy", "Normal", "Hard"]

## Folder of the Python generator (contains pyproject.toml).
var generator_dir := ""
## Song library; imports are written here.
var songs_dir := ""
## Command that runs uv; a full path if uv is not on PATH.
var uv_command := "uv"
## Optional Netscape cookies.txt selected explicitly for YouTube sign-in.
## Only this path is stored; cookie contents stay in the private file.
var youtube_cookies_file := ""
## Browser whose YouTube sign-in yt-dlp reads ("" = none, "firefox", "edge",
## "chrome", "brave"); only when the player picks one. The file wins if set.
var youtube_browser := ""
## "cuda" (graphics card, default), "cpu" (slower, for GPU or driver trouble)
## or "light" (low-spec PC: no AI processing, USDB charts only, original mix).
var import_device := "cuda"
## Where imports take lyrics from: "auto" (USDB chart, then LRCLIB, then
## YouTube subtitles) or only "usdb", "lrclib" or "youtube".
const LYRICS_SOURCES := ["auto", "usdb", "lrclib", "youtube"]
var lyrics_source := "auto"
var difficulty := 1
## Player 1's input device (see player_devices); kept for older code.
var mic_device: String:
	get: return str(player_devices[0])
## Player 1's mic delay (see player_delays).
var mic_latency_ms: int:
	get: return int(player_delays[0])
## Play the separated original vocal along with the backing track.
var guide_vocal := false
## Its volume when on, 0..100 %.
var guide_volume := 40
## Singers at once (1 or 2), each on their own mic.
const MAX_PLAYERS := 2
var player_count := 1
var player_names: Array = ["Player 1", "Player 2"]
## Input channel per player (MicVoice.Channel) when there are two players;
## a single player always hears both channels.
var player_channels: Array = [MicVoice.Channel.LEFT, MicVoice.Channel.RIGHT]
## Noise gate per player: quieter than this (dBFS RMS) is silence.
var player_gates: Array = [-40, -40]
## Analysis sensitivity, independent of the speaker-monitor volume (percent).
var player_gains: Array = [100, 100]
## Input device per player, a name from AudioServer.get_input_device_list();
## "" = system default. A player on another device than player 1 is recorded
## by the mic-stream helper.
var player_devices: Array = ["", ""]
## How late each mic's signal arrives, in ms (speakers, TV and mic included).
## Shifts that player's scoring earlier.
var player_delays: Array = [60, 60]
## Subtract what the speakers play from the mic before detecting pitch.
var remove_bleed := true
## Hear yourself through the speakers while singing, with reverb (0..100 %).
var monitor := false
## 0..800 %: above 100 % boosts a quiet mic.
var monitor_volume := 60
var monitor_reverb := 35
## USDB (usdb.animux.de) login for hand-made charts; stored only on this PC.
var use_usdb := true
var usdb_user := ""
var usdb_password := ""


func _ready() -> void:
	load_settings()
	apply_mic_device()


func default_repo_dir() -> String:
	# Run from the project, res:// is game/ and the repo is its parent. An
	# exported build looks next to its .exe; the paths can be changed in Settings.
	var from_project := ProjectSettings.globalize_path("res://").path_join("..").simplify_path()
	if DirAccess.dir_exists_absolute(from_project.path_join("generator")):
		return from_project
	return OS.get_executable_path().get_base_dir()


## Defaults from install.cfg, which the Windows installer puts next to the
## .exe (see installer/). Empty when the game runs from the project.
var install_defaults := {}


func load_install_cfg(file: String) -> void:
	## Reads an installer's defaults and applies its [env] section to this
	## process, so the generator, FFmpeg and Deno it bundles are found by every
	## child (imports, USDB search, the second-mic helper). In values, {app} is
	## the folder of the .exe and {documents} the user's Documents folder.
	install_defaults = {}
	var cfg := ConfigFile.new()
	if cfg.load(file) != OK:
		return
	var app := file.get_base_dir()
	var docs := OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS)
	if docs == "":
		docs = app
	for section in cfg.get_sections():
		for key in cfg.get_section_keys(section):
			var value = cfg.get_value(section, key)
			if value is String:
				value = value.replace("{app}", app).replace("{documents}", docs)
			install_defaults["%s/%s" % [section, key]] = value
	for key in cfg.get_section_keys("env") if cfg.has_section("env") else []:
		var value: String = install_defaults["env/" + key]
		if key == "PATH_PREPEND":
			var sep := ";" if OS.get_name() == "Windows" else ":"
			OS.set_environment("PATH", value + sep + OS.get_environment("PATH"))
		else:
			OS.set_environment(key, value)


func _default(section: String, key: String, fallback: Variant) -> Variant:
	return install_defaults.get("%s/%s" % [section, key], fallback)


func load_settings() -> void:
	if install_defaults.is_empty() and OS.has_feature("template"):
		load_install_cfg(OS.get_executable_path().get_base_dir().path_join("install.cfg"))
	var cfg := ConfigFile.new()
	cfg.load(path)  # missing file: defaults below
	var repo := default_repo_dir()
	generator_dir = cfg.get_value("paths", "generator_dir",
			_default("paths", "generator_dir", repo.path_join("generator")))
	songs_dir = cfg.get_value("paths", "songs_dir",
			_default("paths", "songs_dir", repo.path_join("Songs")))
	uv_command = cfg.get_value("paths", "uv_command", _default("paths", "uv_command", "uv"))
	youtube_cookies_file = str(cfg.get_value("youtube", "cookies_file", ""))
	youtube_browser = str(cfg.get_value("youtube", "browser", ""))
	# "processing" replaces the earlier "device" key, whose CPU default is not kept.
	import_device = str(cfg.get_value("import", "processing",
			_default("import", "processing", "cuda")))
	if import_device not in ["cpu", "cuda", "light"]:
		import_device = "cuda"
	lyrics_source = str(cfg.get_value("import", "lyrics_source", "auto"))
	if lyrics_source not in LYRICS_SOURCES:
		lyrics_source = "auto"
	difficulty = clampi(cfg.get_value("game", "difficulty", 1), 0, 2)
	var old_device: String = cfg.get_value("audio", "mic_device", "")
	var old_delay := clampi(cfg.get_value("audio", "mic_latency_ms", 60), 0, 1000)
	guide_vocal = cfg.get_value("audio", "guide_vocal", false)
	guide_volume = clampi(cfg.get_value("audio", "guide_volume", 40), 0, 100)
	var old_gate := clampi(cfg.get_value("mic", "gate_db", -40), -70, -10)
	player_count = clampi(cfg.get_value("players", "count", 1), 1, MAX_PLAYERS)
	for i in MAX_PLAYERS:
		player_names[i] = str(cfg.get_value("players", "name_%d" % (i + 1), "Player %d" % (i + 1)))
		player_channels[i] = clampi(cfg.get_value("players", "channel_%d" % (i + 1),
				MicVoice.Channel.LEFT + i), 0, 2)
		player_gates[i] = clampi(cfg.get_value("players", "gate_%d" % (i + 1), old_gate), -70, -10)
		player_gains[i] = clampi(cfg.get_value("players", "gain_%d" % (i + 1), 100), 25, 800)
		player_devices[i] = str(cfg.get_value("players", "device_%d" % (i + 1), old_device))
		player_delays[i] = clampi(cfg.get_value("players", "delay_%d" % (i + 1), old_delay), 0, 1000)
	remove_bleed = cfg.get_value("mic", "remove_bleed", true)
	monitor = cfg.get_value("mic", "monitor", false)
	monitor_volume = clampi(cfg.get_value("mic", "monitor_volume", 60), 0, 800)
	monitor_reverb = clampi(cfg.get_value("mic", "monitor_reverb", 35), 0, 100)
	use_usdb = cfg.get_value("usdb", "enabled", true)
	usdb_user = cfg.get_value("usdb", "user", "")
	usdb_password = cfg.get_value("usdb", "password", "")


func save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("paths", "generator_dir", generator_dir)
	cfg.set_value("paths", "songs_dir", songs_dir)
	cfg.set_value("paths", "uv_command", uv_command)
	cfg.set_value("youtube", "cookies_file", youtube_cookies_file)
	cfg.set_value("youtube", "browser", youtube_browser)
	cfg.set_value("import", "processing", import_device)
	cfg.set_value("import", "lyrics_source", lyrics_source)
	cfg.set_value("game", "difficulty", difficulty)
	cfg.set_value("audio", "guide_vocal", guide_vocal)
	cfg.set_value("audio", "guide_volume", guide_volume)
	cfg.set_value("players", "count", player_count)
	for i in MAX_PLAYERS:
		cfg.set_value("players", "name_%d" % (i + 1), player_names[i])
		cfg.set_value("players", "channel_%d" % (i + 1), player_channels[i])
		cfg.set_value("players", "gate_%d" % (i + 1), player_gates[i])
		cfg.set_value("players", "gain_%d" % (i + 1), player_gains[i])
		cfg.set_value("players", "device_%d" % (i + 1), player_devices[i])
		cfg.set_value("players", "delay_%d" % (i + 1), player_delays[i])
	cfg.set_value("mic", "remove_bleed", remove_bleed)
	cfg.set_value("mic", "monitor", monitor)
	cfg.set_value("mic", "monitor_volume", monitor_volume)
	cfg.set_value("mic", "monitor_reverb", monitor_reverb)
	cfg.set_value("usdb", "enabled", use_usdb)
	cfg.set_value("usdb", "user", usdb_user)
	cfg.set_value("usdb", "password", usdb_password)
	cfg.save(path)


func player_channel(i: int) -> int:
	## The channel player i listens to: both for a single singer.
	return MicVoice.Channel.MIX if player_count == 1 else int(player_channels[i])


func player_delay(i: int) -> int:
	return int(player_delays[i])


func max_delay() -> int:
	var d := 0
	for i in player_count:
		d = maxi(d, int(player_delays[i]))
	return d


func player_name(i: int) -> String:
	var n := str(player_names[i]).strip_edges()
	return n if n != "" else "Player %d" % (i + 1)


func apply_mic_device() -> void:
	if mic_device != "" and mic_device in AudioServer.get_input_device_list():
		AudioServer.input_device = mic_device
	else:
		AudioServer.input_device = "Default"
