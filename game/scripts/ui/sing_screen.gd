extends Control
## Plays a song: video (or cover) behind, the instrumental, an optional guide
## vocal, the note highway of the current line and its lyrics, and the score.
## Esc pauses, V toggles the original vocals, - and + change their volume.

const Main := preload("res://scripts/ui/main.gd")
const NoteHighway := preload("res://scripts/ui/note_highway.gd")
const LEAD_IN_S := 1.0
const TRAIL_KEEP_MS := 15000.0

var app  # main.gd
var song: SongMap

var scorer := Scorer.new()
var _music: AudioStreamPlayer
var _guide: AudioStreamPlayer
var _video: VideoStreamPlayer
var _highway: Control
var _lyric_now: RichTextLabel
var _lyric_next: Label
var _score_label: Label
var _hint: Label
var _pause_panel: Control
var _line := -1
var _line_hint := 0
var _lyric_key := ""
var _started := false
var _paused := false
var _ended := false
var _last_audio_ms := 0.0
var _video_check := 0.0
var _video_started := false
var _hint_left := 0.0
var _tail_ms := -1.0  # scoring time left after the audio has ended


func _ready() -> void:
	_build_background()
	var col := VBoxContainer.new()
	col.set_anchors_preset(PRESET_FULL_RECT)
	col.add_theme_constant_override("separation", 10)
	add_child(col)
	var top := MarginContainer.new()
	for side in ["left", "right"]:
		top.add_theme_constant_override("margin_" + side, 60)
	top.add_theme_constant_override("margin_top", 30)
	col.add_child(top)
	var head := HBoxContainer.new()
	top.add_child(head)
	var name_label := Main.big_label(song.display_name(), 32, Main.TEXT)
	name_label.size_flags_horizontal = SIZE_EXPAND_FILL
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	head.add_child(name_label)
	_score_label = Main.big_label("0", 56, Main.GOLD)
	head.add_child(_score_label)

	_highway = NoteHighway.new()
	_highway.scorer = scorer
	_highway.custom_minimum_size.y = 520
	_highway.size_flags_vertical = SIZE_EXPAND_FILL
	col.add_child(_highway)

	var lyrics := VBoxContainer.new()
	lyrics.add_theme_constant_override("separation", 6)
	col.add_child(lyrics)
	_lyric_now = RichTextLabel.new()
	_lyric_now.bbcode_enabled = true
	_lyric_now.fit_content = true
	_lyric_now.scroll_active = false
	_lyric_now.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lyric_now.add_theme_font_size_override("normal_font_size", 58)
	_lyric_now.add_theme_constant_override("outline_size", 10)
	_lyric_now.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	lyrics.add_child(_lyric_now)
	_lyric_next = Main.big_label("", 40, Main.MUTED)
	_lyric_next.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lyric_next.add_theme_constant_override("outline_size", 8)
	_lyric_next.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	lyrics.add_child(_lyric_next)
	_hint = Main.big_label("", 24, Main.MUTED)
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lyrics.add_child(_hint)
	var bottom := Control.new()
	bottom.custom_minimum_size.y = 24
	col.add_child(bottom)

	_build_pause_panel()
	scorer.setup(song.lines, Settings.difficulty)

	var music_path := song.file("instrumental")
	if music_path == "":
		music_path = song.file("original")
		_show_hint("No instrumental track found, playing the original mix.", 6.0)
	if music_path == "":
		_fail("This song has no audio files. Import it again.")
		return
	_music = _player(music_path)
	if _music == null:
		_fail("Could not load %s" % music_path.get_file())
		return
	var vocals := song.file("vocals")
	if vocals != "":
		_guide = _player(vocals)
		_set_guide(Settings.guide_vocal)
	if _hint_left <= 0.0:
		_show_hint("Esc pause   ·   V original vocals   ·   - / + their volume", 5.0)
	get_tree().create_timer(LEAD_IN_S).timeout.connect(_start)


func _build_background() -> void:
	var video := song.video_path()
	if video != "":
		var stream := VideoStreamTheora.new()
		stream.file = video
		_video = VideoStreamPlayer.new()
		_video.stream = stream
		_video.expand = true
		_video.volume_db = -80.0
		_video.set_anchors_preset(PRESET_FULL_RECT)
		_video.mouse_filter = MOUSE_FILTER_IGNORE
		add_child(_video)
	else:
		var cover := song.cover_path()
		var img := Image.load_from_file(cover) if cover != "" else null
		if img:
			var tex := TextureRect.new()
			tex.texture = ImageTexture.create_from_image(img)
			tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
			tex.set_anchors_preset(PRESET_FULL_RECT)
			tex.mouse_filter = MOUSE_FILTER_IGNORE
			add_child(tex)
	var shade := ColorRect.new()
	shade.color = Color(0.03, 0.02, 0.07, 0.45)
	shade.set_anchors_preset(PRESET_FULL_RECT)
	shade.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(shade)


func _build_pause_panel() -> void:
	var center := CenterContainer.new()
	center.set_anchors_preset(PRESET_FULL_RECT)
	center.visible = false
	add_child(center)
	var panel := PanelContainer.new()
	center.add_child(panel)
	var box := VBoxContainer.new()
	box.custom_minimum_size.x = 520
	panel.add_child(box)
	box.add_child(Main.big_label("Paused", 48, Main.ACCENT))
	for item in [["Resume", func(): set_paused(false)],
			["Restart", func(): app.show_sing(SongMap.load_dir(song.dir))],
			["Original vocals on/off (V)", func(): _set_guide(not Settings.guide_vocal, true)],
			["Back to songs", func(): app.show_library(song.dir)]]:
		var b := Button.new()
		b.text = item[0]
		b.pressed.connect(item[1])
		box.add_child(b)
	_pause_panel = center


func _exit_tree() -> void:
	if app and app.mic:
		app.mic.set_monitoring(false)


func _player(path: String) -> AudioStreamPlayer:
	var stream := AudioStreamOggVorbis.load_from_file(path)
	if stream == null:
		return null
	var p := AudioStreamPlayer.new()
	p.stream = stream
	# Through the Music bus, whose capture lets the mic ignore the speakers.
	p.bus = MicInput.MUSIC_BUS
	add_child(p)
	return p


func _start() -> void:
	if _ended or not is_inside_tree():
		return
	_started = true
	app.mic.set_monitoring(true)
	_music.play()
	if _guide:
		_guide.play()
	if _video:
		_sync_video(false)  # starts it now, or once a positive offset is reached


func audio_ms() -> float:
	## Position of what is being heard right now, never going backwards.
	if _music == null or not _music.playing:
		return _last_audio_ms
	var t := (_music.get_playback_position() + AudioServer.get_time_since_last_mix()
			- AudioServer.get_output_latency()) * 1000.0
	_last_audio_ms = maxf(_last_audio_ms, t)
	return _last_audio_ms


func _process(delta: float) -> void:
	if _hint_left > 0.0:
		_hint_left -= delta
		if _hint_left <= 0.0:
			_hint.text = ""
	if not _started or _paused or _ended:
		return
	var mic: MicInput = app.mic
	if not _music.playing:
		# The scoring clock trails the music by the mic delay; keep it running
		# past the end of the audio so a final note sung to the end still counts.
		if _tail_ms < 0.0:
			_tail_ms = Settings.mic_latency_ms + mic.window_ms * 0.5 + 50.0
		_tail_ms -= delta * 1000.0
		_last_audio_ms += delta * 1000.0
		if _tail_ms <= 0.0:
			_finish()
			return
	var chart_t := audio_ms() - song.offset_ms
	var score_t: float = chart_t - Settings.mic_latency_ms - mic.window_ms * 0.5
	scorer.feed(score_t, mic.midi)
	_update_line(chart_t)
	if _line >= 0:
		var line: Dictionary = song.lines[_line]
		_highway.time_ms = chart_t
		_highway.score_ms = score_t
		if not is_nan(mic.midi):
			var target := _target_pitch(line, score_t)
			_highway.trail.append(Vector2(score_t, Scorer.display_pitch(mic.midi, target)))
			while _highway.trail.size() > 0 and _highway.trail[0].x < score_t - TRAIL_KEEP_MS:
				_highway.trail.pop_front()
		_update_lyrics(line, chart_t)
	_score_label.text = str(scorer.score(score_t))
	if _video:
		_video_check -= delta
		if _video_check <= 0.0 or not _video_started:
			_video_check = 2.0
			_sync_video(false)


func _update_line(chart_t: float) -> void:
	var i := song.line_at(chart_t, _line_hint)
	if i < 0:
		if _line != -1:
			_line = -1
			_highway.set_line({}, -1)
			_lyric_now.text = ""
			_lyric_next.text = ""
			_show_hint("That was the last line. Press Enter for your score.", 600.0)
		return
	_line_hint = i
	if i != _line:
		_line = i
		_highway.set_line(song.lines[i], i)
		_lyric_next.text = SongMap.line_text(song.lines[i + 1]) if i + 1 < song.lines.size() else ""


func _update_lyrics(line: Dictionary, chart_t: float) -> void:
	# Rebuild only when a syllable starts: sung text gold, the current one pink.
	var sung := 0
	for n in line.notes:
		if n.t <= chart_t:
			sung += 1
	var key := "%d:%d" % [_line, sung]
	if key == _lyric_key:
		return
	_lyric_key = key
	var s := ""
	for j in line.notes.size():
		var n: Dictionary = line.notes[j]
		if n.text == "~":
			continue
		var txt: String = n.text.replace("[", "[lb]")
		if j < sung - 1:
			s += "[color=#ffc94d]%s[/color]" % txt
		elif j == sung - 1 and chart_t < n.t + n.d:
			s += "[color=#ff4f8b]%s[/color]" % txt
		elif j < sung:
			s += "[color=#ffc94d]%s[/color]" % txt
		elif n.type == "freestyle":
			s += "[i]%s[/i]" % txt
		else:
			s += txt
	_lyric_now.text = s.strip_edges()


static func _target_pitch(line: Dictionary, t: float) -> float:
	## Pitch of the note at t, or of the nearest one in time.
	var best := 60.0
	var best_d := INF
	for n in line.notes:
		if n.type == "freestyle":
			continue
		var d := 0.0 if t >= n.t and t < n.t + n.d else minf(absf(t - n.t), absf(t - n.t - n.d))
		if d < best_d:
			best_d = d
			best = n.pitch
	return best


func _sync_video(force: bool) -> void:
	# The video starts when the music reaches video.offset_ms (a negative offset
	# skips into it). Theora runs on its own clock, so pull it back if it drifts.
	var want := (audio_ms() - song.video_offset_ms) / 1000.0
	if want < 0.0:
		return
	if not _video_started:
		_video_started = true
		_video.play()
		if want > 0.05:
			_video.stream_position = want
		return
	if force or absf(_video.stream_position - want) > 0.3:
		_video.stream_position = want


func _set_guide(on: bool, save := false) -> void:
	Settings.guide_vocal = on
	if save:
		Settings.save_settings()
	if _guide:
		_apply_guide_volume()
		_show_hint("Original vocals " + ("%d %%" % Settings.guide_volume if on else "off"), 2.0)
	elif on:
		_show_hint("This song has no separated vocal track.", 3.0)


func change_guide_volume(step: int) -> void:
	## Turns the original vocals on if needed and nudges their volume.
	Settings.guide_volume = clampi(Settings.guide_volume + step, 5, 100)
	_set_guide(true, true)


func _apply_guide_volume() -> void:
	if _guide:
		_guide.volume_db = linear_to_db(Settings.guide_volume / 100.0) if Settings.guide_vocal else -80.0


func set_paused(on: bool) -> void:
	if not _started or _ended:
		return
	_paused = on
	_pause_panel.visible = on
	app.mic.set_monitoring(not on)
	if _music:
		_music.stream_paused = on
	if _guide:
		_guide.stream_paused = on
	if _video:
		_video.paused = on
		if not on:
			_sync_video(true)
	if on:
		(_pause_panel.get_child(0).get_child(0).get_child(1) as Button).grab_focus()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		if not _started or _music == null:
			app.show_library(song.dir)
		else:
			set_paused(not _paused)
		get_viewport().set_input_as_handled()
	elif event is InputEventKey and event.pressed and not _paused \
			and event.keycode in [KEY_MINUS, KEY_EQUAL, KEY_PLUS, KEY_KP_SUBTRACT, KEY_KP_ADD]:
		var up: bool = event.keycode in [KEY_EQUAL, KEY_PLUS, KEY_KP_ADD]
		change_guide_volume(10 if up else -10)
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_toggle_guide") and not _paused:
		_set_guide(not Settings.guide_vocal, true)
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_accept") and _started and not _paused and _line == -1 \
			and audio_ms() - song.offset_ms > song.end_ms():
		_finish()
		get_viewport().set_input_as_handled()


func _show_hint(text: String, seconds: float) -> void:
	_hint.text = text
	_hint_left = seconds


func _fail(text: String) -> void:
	_ended = true
	_lyric_now.text = "[color=#ff4f8b]%s[/color]" % text
	_show_hint("Press Esc to go back.", 600.0)
	var b := Button.new()
	b.text = "Back to songs"
	b.pressed.connect(func(): app.show_library(song.dir))
	b.set_anchors_preset(PRESET_CENTER_BOTTOM)
	b.position.y -= 120
	add_child(b)
	b.grab_focus()


func _finish() -> void:
	if _ended:
		return
	_ended = true
	app.mic.set_monitoring(false)
	if _music:
		_music.stop()
	if _guide:
		_guide.stop()
	app.show_results(song, scorer.summary())
