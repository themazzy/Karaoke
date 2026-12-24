class_name Importer
extends Node
## Runs the Python generator (`karaoke-gen import --json`) as a child process
## and turns its JSON-lines output into signals. Reading happens on two threads
## (stdout and stderr) so a chatty library can never fill a pipe and stall it.

signal progress(index: int, total: int, step: String, message: String, cached: bool)
signal message(level: String, text: String)
signal finished(song_dir: String)
signal failed(text: String, log_path: String)
## USDB search results: hits are {song_id, artist, title, language, golden,
## rating, views}; error is "" on success.
signal search_done(query: String, hits: Array, error: String)

var running := false
## Last progress shown, so a screen opened mid-import can catch up.
var last_ratio := 0.0
var last_status := ""
var _pid := -1
var _out_thread: Thread
var _err_thread: Thread
var _stderr_tail: PackedStringArray = []
var _ended := false
var _mutex := Mutex.new()
var _search_thread: Thread
var searching := false


static func command_for(source: String) -> Array:
	## [program, args] for an import of `source` (URL or file path). The USDB
	## login goes through the environment (see start), never the command line.
	var args := [
		"run", "--project", Settings.generator_dir, "karaoke-gen", "import", source,
		"--out", Settings.songs_dir, "--json", "--device",
		"cuda" if Settings.import_device == "cuda" else "cpu",
	]
	if Settings.import_device == "light":
		# No separation, pitch model or speech recognition: runs on any PC.
		args.append("--light")
	if not Settings.use_usdb:
		args.append("--no-usdb")
	if Settings.lyrics_source != "auto":
		args.append_array(["--lyrics-source", Settings.lyrics_source])
	return [Settings.uv_command, args]


func start(source: String) -> Error:
	if running:
		return ERR_BUSY
	source = source.strip_edges()
	if source == "":
		return ERR_INVALID_PARAMETER
	if not DirAccess.dir_exists_absolute(Settings.generator_dir):
		failed.emit("Generator folder not found: %s (set it in Settings)" % Settings.generator_dir, "")
		return ERR_FILE_NOT_FOUND
	DirAccess.make_dir_recursive_absolute(Settings.songs_dir)
	var cmd := command_for(source)
	# The child inherits these: JSON lines arrive as UTF-8 even on a Windows
	# console code page (cp1250 would mangle Czech titles), and unbuffered.
	OS.set_environment("PYTHONIOENCODING", "utf-8")
	OS.set_environment("PYTHONUTF8", "1")
	OS.set_environment("PYTHONUNBUFFERED", "1")
	_set_usdb_env()
	_set_youtube_env()
	var info := OS.execute_with_pipe(cmd[0], cmd[1], true)
	if info.is_empty():
		failed.emit("Could not start '%s'. Is uv installed and on PATH? (Settings → Folders → uv command)" % cmd[0], "")
		return ERR_CANT_CREATE
	running = true
	last_ratio = 0.0
	last_status = "Starting…"
	_ended = false
	_stderr_tail = []
	_pid = info.pid
	_out_thread = Thread.new()
	_err_thread = Thread.new()
	_out_thread.start(_read_stdout.bind(info.stdio))
	_err_thread.start(_read_stderr.bind(info.stderr))
	return OK


func cancel() -> void:
	if running and _pid > 0 and OS.is_process_running(_pid):
		kill_tree(_pid)


static func kill_tree(pid: int) -> void:
	## Kills pid and everything it started. `uv run` hands the work to a Python
	## child (which starts ffmpeg and others); killing only uv would leave them
	## running and holding our pipes, so the reader threads would never end.
	if OS.get_name() == "Windows":
		OS.execute("taskkill", ["/PID", str(pid), "/T", "/F"])
		return
	# Children first, so none is re-parented to init before we find it.
	for child in _children(pid):
		kill_tree(child)
	OS.kill(pid)


static func _children(pid: int) -> PackedInt32Array:
	var out := []
	var found := PackedInt32Array()
	if OS.execute("pgrep", ["-P", str(pid)], out) == 0 and not out.is_empty():
		for line in str(out[0]).split("\n", false):
			if line.strip_edges().is_valid_int():
				found.append(int(line))
	return found


static func _set_usdb_env() -> void:
	var with_usdb: bool = Settings.use_usdb and Settings.usdb_user != ""
	OS.set_environment("USDB_USER", Settings.usdb_user if with_usdb else "")
	OS.set_environment("USDB_PASSWORD", Settings.usdb_password if with_usdb else "")


static func _set_youtube_env() -> void:
	# Use only the private file the player selected. Never inspect browser
	# profiles or put cookie material on a child process's command line.
	OS.set_environment("KARAOKE_YOUTUBE_COOKIES", Settings.youtube_cookies_file.strip_edges())
	OS.set_environment("KARAOKE_YOUTUBE_BROWSER", Settings.youtube_browser)


static func is_source(text: String) -> bool:
	## A link, a USDB chart ("usdb:123") or an existing file: imported as is.
	## Anything else is a song name to search on USDB.
	text = text.strip_edges()
	return text.begins_with("http://") or text.begins_with("https://") \
			or text.begins_with("usdb:") or text.begins_with("search:") \
			or FileAccess.file_exists(text)


static func search_command(query: String) -> Array:
	return [Settings.uv_command, ["run", "--project", Settings.generator_dir, "karaoke-gen",
			"usdb-search", query]]


static func parse_search(output: String) -> Dictionary:
	## The generator's usdb-search output -> {hits: Array, error: String}.
	for line in output.split("\n"):
		var ev := parse_event(line)
		if ev.is_empty():
			continue
		if ev.event == "usdb_results":
			return {"hits": ev.get("hits", []), "error": ""}
		if ev.event == "error":
			return {"hits": [], "error": str(ev.get("message", "USDB search failed"))}
	return {"hits": [], "error": "USDB search gave no answer (check Settings → Folders)"}


static func hit_label(h: Dictionary) -> String:
	var stars := "★".repeat(int(round(float(h.get("rating", 0)))))
	var bits := ["%s - %s" % [h.get("artist", "?"), h.get("title", "?")]]
	if str(h.get("language", "")) != "":
		bits.append(str(h.language))
	if stars != "":
		bits.append(stars)
	return "   ".join(bits)


func search(query: String) -> Error:
	## Runs `karaoke-gen usdb-search` off the main thread; ends in search_done.
	if searching:
		return ERR_BUSY
	if not Settings.use_usdb or Settings.usdb_user == "":
		search_done.emit(query, [], "Enter your USDB login in Settings to search songs by name")
		return OK
	_join_search()
	_set_usdb_env()
	_set_youtube_env()
	OS.set_environment("PYTHONIOENCODING", "utf-8")
	OS.set_environment("PYTHONUTF8", "1")
	searching = true
	_search_thread = Thread.new()
	_search_thread.start(_run_search.bind(query, search_command(query)))
	return OK


func _run_search(query: String, cmd: Array) -> void:
	var out := []
	var code := OS.execute(cmd[0], cmd[1], out, true)
	var res := parse_search("\n".join(out))
	if code == -1:
		res = {"hits": [], "error": "Could not start '%s' (Settings → Folders → uv command)" % cmd[0]}
	call_deferred("_search_finished", query, res)


func _search_finished(query: String, res: Dictionary) -> void:
	_join_search()
	searching = false
	search_done.emit(query, res.hits, res.error)


func _join_search() -> void:
	if _search_thread and _search_thread.is_started() and not _search_thread.is_alive():
		_search_thread.wait_to_finish()
		_search_thread = null


func _exit_tree() -> void:
	cancel()
	_join()
	if _search_thread and _search_thread.is_started():
		_search_thread.wait_to_finish()


func _join() -> void:
	for t in [_out_thread, _err_thread]:
		if t and t.is_started():
			t.wait_to_finish()


static func parse_event(line: String) -> Dictionary:
	## One generator stdout line -> event dictionary, or {} for non-JSON output.
	line = line.strip_edges()
	if not line.begins_with("{"):
		return {}
	var json := JSON.new()  # unlike JSON.parse_string, no error spam for odd lines
	if json.parse(line) != OK:
		return {}
	var data = json.data
	return data if typeof(data) == TYPE_DICTIONARY and data.has("event") else {}


func _read_stdout(pipe: FileAccess) -> void:
	while true:
		var line := pipe.get_line()
		if line != "":
			var ev := parse_event(line)
			if ev.is_empty():
				call_deferred("_emit_message", "output", line)
			else:
				call_deferred("_handle", ev)
		elif pipe.get_error() != OK or not OS.is_process_running(_pid):
			break
	call_deferred("_on_exit")


func _read_stderr(pipe: FileAccess) -> void:
	while true:
		var line := pipe.get_line()
		if line != "":
			_mutex.lock()
			_stderr_tail.append(line)
			if _stderr_tail.size() > 40:
				_stderr_tail = _stderr_tail.slice(-40)
			_mutex.unlock()
		elif pipe.get_error() != OK or not OS.is_process_running(_pid):
			break


func _emit_message(level: String, text: String) -> void:
	message.emit(level, text)


func _handle(ev: Dictionary) -> void:
	match str(ev.event):
		"step":
			last_ratio = clampf(float(ev.get("index", 0)) / maxf(1.0, float(ev.get("total", 9))), 0.0, 1.0)
			last_status = str(ev.get("message", ev.get("step", "")))
			progress.emit(int(ev.get("index", -1)), int(ev.get("total", 9)), str(ev.get("step", "")),
					str(ev.get("message", "")), bool(ev.get("cached", false)))
		"info", "warning":
			message.emit(str(ev.event), str(ev.get("message", "")))
		"done":
			_ended = true
			finished.emit(str(ev.get("song_dir", "")))
		"error":
			_ended = true
			failed.emit(str(ev.get("message", "import failed")), str(ev.get("log", "")))


func _on_exit() -> void:
	_join()
	running = false
	if not _ended:
		_mutex.lock()
		var tail := "\n".join(_stderr_tail.slice(-8))
		_mutex.unlock()
		failed.emit("The generator stopped without finishing." + ("\n" + tail if tail != "" else ""), "")
