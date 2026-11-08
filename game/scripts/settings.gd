extends Node
## Player settings, saved to user://settings.cfg. Autoloaded as `Settings`.

const PATH := "user://settings.cfg"
const DIFFICULTIES := ["Easy", "Normal", "Hard"]

## Folder of the Python generator (contains pyproject.toml).
var generator_dir := ""
## Song library; imports are written here.
var songs_dir := ""
## Command that runs uv; a full path if uv is not on PATH.
var uv_command := "uv"
var difficulty := 1
## Input device name from AudioServer.get_input_device_list(); "" = system default.
var mic_device := ""
## How late the microphone signal arrives, in ms. Shifts scoring earlier.
var mic_latency_ms := 60
## Play the separated original vocal along with the backing track.
var guide_vocal := false
## Its volume when on, 0..100 %.
var guide_volume := 40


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


func load_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.load(PATH)  # missing file: defaults below
	var repo := default_repo_dir()
	generator_dir = cfg.get_value("paths", "generator_dir", repo.path_join("generator"))
	songs_dir = cfg.get_value("paths", "songs_dir", repo.path_join("Songs"))
	uv_command = cfg.get_value("paths", "uv_command", "uv")
	difficulty = clampi(cfg.get_value("game", "difficulty", 1), 0, 2)
	mic_device = cfg.get_value("audio", "mic_device", "")
	mic_latency_ms = cfg.get_value("audio", "mic_latency_ms", 60)
	guide_vocal = cfg.get_value("audio", "guide_vocal", false)
	guide_volume = clampi(cfg.get_value("audio", "guide_volume", 40), 0, 100)


func save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("paths", "generator_dir", generator_dir)
	cfg.set_value("paths", "songs_dir", songs_dir)
	cfg.set_value("paths", "uv_command", uv_command)
	cfg.set_value("game", "difficulty", difficulty)
	cfg.set_value("audio", "mic_device", mic_device)
	cfg.set_value("audio", "mic_latency_ms", mic_latency_ms)
	cfg.set_value("audio", "guide_vocal", guide_vocal)
	cfg.set_value("audio", "guide_volume", guide_volume)
	cfg.save(PATH)


func apply_mic_device() -> void:
	if mic_device != "" and mic_device in AudioServer.get_input_device_list():
		AudioServer.input_device = mic_device
	else:
		AudioServer.input_device = "Default"
