extends Control
## Plays a song: video (or cover) behind, the instrumental, an optional guide
## vocal, and for each part being sung a lane with the note highway of the
## current line and its lyrics. One or two players, each on their own mic and
## with their own score; in a duet each player can take a different part.
## Esc pauses, V toggles original vocals, Up/Down or -/+ change their volume.

const Main := preload("res://scripts/ui/main.gd")
const NoteHighway := preload("res://scripts/ui/note_highway.gd")
const LyricLine := preload("res://scripts/ui/lyric_line.gd")
const PLAYER_COLORS := [Color("#7df9c8"), Color("#ff9f43")]
const LEAD_IN_S := 1.0
const TRAIL_KEEP_MS := 15000.0
const GUIDE_REPEAT_MS := 120
## Left / Right skip this far; holding the key repeats every SEEK_REPEAT_MS.
const SKIP_S := 5.0
const SEEK_REPEAT_MS := 250
## Enter during a long intro jumps to this long before the first sung note.
const INTRO_LEAD_S := 5.0
const INTRO_HINT := "Press Enter to skip the intro"
## How long the pointer stays lit after the last detected pitch.
const POINTER_HOLD_MS := 250

var app  # main.gd
var song: SongMap
## Part sung by each player (index into song.parts); set before _ready.
## Empty: every player sings the song's selected part.
var parts: Array = []

## Per player: {name, color, voice: int, scorer, trail, lane, label}
var players: Array = []
## Per part on screen: {part, lines, line, hint, highway, now, next, players}
var lanes: Array = []
## Player 1's scorer and lane 1's line, for tests and single-player code.
var scorer: Scorer:
	get: return players[0].scorer if not players.is_empty() else null
var _line: int:
	get: return lanes[0].line if not lanes.is_empty() else -1
var _music: AudioStreamPlayer
var _guide: AudioStreamPlayer
var _video: VideoStreamPlayer
var _scores_box: HBoxContainer
var _hint: Label
var _pause_panel: Control
var _all_done := false
var _started := false
var _paused := false
var _ended := false
var _last_audio_ms := 0.0
var _video_check := 0.0
var _video_started := false
var _hint_left := 0.0
var _progress: ColorRect
var _progress_edge: ColorRect
## Chart time of the first sung note, for Enter to skip the intro.
var _first_note_ms := INF
var _intro_hint := false
var _tail_ms := -1.0  # scoring time left after the audio has ended
var _guide_repeat_at_ms := 0
var _seek_repeat_at_ms := 0
## True once the singer skipped: the run is practice and sets no best score.
var skipped := false


func _ready() -> void:
	_build_background()
	var col := VBoxContainer.new()
	col.set_anchors_preset(PRESET_FULL_RECT)
	col.add_theme_constant_override("separation", 10)
	add_child(col)
	# The top bar fills from left to right as the song plays.
	var header := Control.new()
	header.custom_minimum_size.y = 96
	col.add_child(header)
	var track := ColorRect.new()
	track.color = Color(0, 0, 0, 0.35)
	track.set_anchors_preset(PRESET_FULL_RECT)
	track.mouse_filter = MOUSE_FILTER_IGNORE
	header.add_child(track)
	_progress = ColorRect.new()
	_progress.color = Color(Main.ACCENT, 0.3)
	_progress.anchor_bottom = 1.0
	_progress.mouse_filter = MOUSE_FILTER_IGNORE
	header.add_child(_progress)
	_progress_edge = ColorRect.new()
	_progress_edge.color = Main.ACCENT
	_progress_edge.anchor_top = 1.0
	_progress_edge.anchor_bottom = 1.0
	_progress_edge.offset_top = -4.0
	_progress_edge.mouse_filter = MOUSE_FILTER_IGNORE
	header.add_child(_progress_edge)
	var top := MarginContainer.new()
	top.set_anchors_preset(PRESET_FULL_RECT)
	for side in ["left", "right"]:
		top.add_theme_constant_override("margin_" + side, 60)
	top.add_theme_constant_override("margin_top", 26)
	header.add_child(top)
	var head := HBoxContainer.new()
	top.add_child(head)
	var name_label := Main.big_label(song.display_name(), 32, Main.TEXT)
	name_label.size_flags_horizontal = SIZE_EXPAND_FILL
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	head.add_child(name_label)
	_scores_box = HBoxContainer.new()
	_scores_box.add_theme_constant_override("separation", 40)
	head.add_child(_scores_box)

	_setup_players()
	var two_lanes := lanes.size() > 1
	for lane in lanes:
		var box := VBoxContainer.new()
		box.size_flags_vertical = SIZE_EXPAND_FILL
		box.add_theme_constant_override("separation", 4)
		col.add_child(box)
		var hw: Control = NoteHighway.new()
		hw.lines = lane.lines
		for p in lane.players:
			var sg := {"scorer": p.scorer, "trail": p.trail, "color": p.color, "now": NAN, "last": NAN}
			p["pointer"] = sg
			hw.singers.append(sg)
		hw.custom_minimum_size.y = 240 if two_lanes else 440
		hw.size_flags_vertical = SIZE_EXPAND_FILL
		box.add_child(hw)
		if song.lyrics_only:
			# No notes to sing to: the lyrics sit lower on an empty stage.
			hw.modulate.a = 0.0
		if two_lanes:
			# Who sings this lane, and which part of the duet it is.
			var who := " & ".join(lane.players.map(func(p): return p.name))
			var part_name: String = lane.players[0].get("part_name", "")
			var tag := Main.big_label(who + ("  ·  " + part_name if part_name != "" else ""), 30,
					lane.players[0].color)
			tag.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
			tag.add_theme_constant_override("outline_size", 8)
			tag.position = Vector2(16, 8)
			hw.add_child(tag)
		lane.highway = hw
		var fs := 60 if two_lanes else 84
		if song.lyrics_only:
			fs = 72 if two_lanes else 96
		lane.now = _lyric_line(fs, true)
		box.add_child(lane.now)
		lane.next = _lyric_line(fs, false)
		lane.next.base_color = Main.MUTED
		lane.next.visible = not two_lanes
		box.add_child(lane.next)
	for lane in lanes:
		for l in lane.lines:
			if not l.notes.is_empty():
				_first_note_ms = minf(_first_note_ms, float(l.notes[0].t))
				break
	_hint = Main.big_label("", 24, Main.MUTED)
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(_hint)
	var bottom := Control.new()
	bottom.custom_minimum_size.y = 16
	col.add_child(bottom)

	_build_pause_panel()

	var music_path := song.file("instrumental")
	if music_path == "":
		music_path = song.file("original")
		if song.lyrics_only:
			_show_hint("Lyrics only: no USDB chart for this song, so there are no notes or score.", 5.0)
		elif song.processing == "low-spec":
			_show_hint("Low-spec import: playing the original mix.", 4.0)
		else:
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
		_show_hint("Esc pause   ·   ← / → skip 5 s   ·   V original vocals   ·   ↑ / ↓ their volume", 4.0)
	get_tree().create_timer(LEAD_IN_S).timeout.connect(_start)


func _setup_players() -> void:
	var n: int = Settings.player_count
	if parts.is_empty():
		for i in n:
			parts.append(song.part)
	for i in n:
		var part_i: int = clampi(int(parts[i] if i < parts.size() else song.part), 0, song.parts.size() - 1)
		var lane: Dictionary = {}
		for l in lanes:
			if l.part == part_i:
				lane = l
		if lane.is_empty():
			lane = {"part": part_i, "lines": song.parts[part_i].lines, "line": -1, "hint": 0,
					"players": []}
			lanes.append(lane)
		var sc := Scorer.new()
		sc.setup(lane.lines, Settings.difficulty)
		var p := {"name": Settings.player_name(i), "voice": i, "scorer": sc, "trail": [],
				"color": Color.WHITE if n == 1 else PLAYER_COLORS[i], "lane": lane}
		if song.is_duet():
			p["part_name"] = song.parts[part_i].name
		lane.players.append(p)
		players.append(p)
		var label := Main.big_label("0", 56 if n == 1 else 44, Main.GOLD if n == 1 else p.color)
		if n > 1:
			label.text = "%s  0" % p.name
		_scores_box.add_child(label)
		label.visible = not song.lyrics_only
		p["label"] = label


func _lyric_line(font_size: int, wipe: bool) -> Control:
	var l: Control = LyricLine.new()
	l.font_size = font_size
	l.wipe = wipe
	l.dim_freestyle = not song.lyrics_only
	return l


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
			["Restart", func(): app.show_sing(SongMap.load_dir(song.dir), parts)],
			["Original vocals on/off (V)", func(): _set_guide(not Settings.guide_vocal, true)],
			["Back to songs", func(): app.show_library(song.dir)]]:
		var b := Button.new()
		b.text = item[0]
		b.pressed.connect(item[1])
		box.add_child(b)
	_pause_panel = center


func _exit_tree() -> void:
	# Players and lanes point at each other: break the cycle so they are freed.
	for lane in lanes:
		lane.players.clear()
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
			_tail_ms = Settings.max_delay() + mic.window_ms * 0.5 + 50.0
		_tail_ms -= delta * 1000.0
		_last_audio_ms += delta * 1000.0
		if _tail_ms <= 0.0:
			_finish()
			return
	var chart_t := audio_ms() - song.offset_ms
	for p in players:
		var voice := mic.voice(p.voice)
		var sung: float = voice.midi
		var display_sung: float = voice.display_midi
		# Each mic has its own delay (another device, another path).
		var t: float = chart_t - Settings.player_delay(p.voice) - mic.window_ms * 0.5
		# Short gaps in detection (consonants, breaths, a missed reading) keep
		# the last sung pitch, so a short syllable is not lost to one reading.
		var wall := Time.get_ticks_msec()
		if is_finite(sung):
			p["held_midi"] = sung
			p["held_at"] = wall
		elif wall - int(p.get("held_at", -100000)) <= Scorer.HOLD_MS[clampi(Settings.difficulty, 0, 2)]:
			sung = p.get("held_midi", NAN)
		p.scorer.feed(t, sung)
		p.pointer["score_ms"] = t
		var lane: Dictionary = p.lane
		# Captured singing belongs to historical t, even if playback has moved
		# into a new phrase/register. Fold its octave against that same phrase.
		var sung_line := SongMap.find_line(lane.lines, t, lane.hint)
		var near: int = sung_line if sung_line >= 0 else lane.lines.size() - 1
		var now_ms := Time.get_ticks_msec()
		if is_nan(display_sung):
			# Consonants and breaths drop single detections. Keep the pointer
			# lit through such short gaps so it does not flicker; scoring above
			# still uses every raw detection.
			if now_ms - int(p.pointer.get("heard_ms", -100000)) > POINTER_HOLD_MS:
				p.pointer.now = NAN
		elif near >= 0:
			p.pointer["heard_ms"] = now_ms
			var shown := Scorer.display_pitch(display_sung, _target_pitch(lane.lines[near], t))
			if is_finite(p.pointer.now):
				shown = lerpf(p.pointer.now, shown, 1.0 - exp(-maxf(0.0, delta) / 0.05))
			p.pointer.now = shown
			p.pointer.last = shown
		if sung_line >= 0 and not is_nan(display_sung) and not is_nan(p.pointer.now):
			p.trail.append(Vector2(t, p.pointer.now))
			while p.trail.size() > 0 and p.trail[0].x < t - TRAIL_KEEP_MS:
				p.trail.pop_front()
		var pts := str(p.scorer.score(t))
		var acc := "  ·  %d %%" % roundi(p.scorer.accuracy() * 100.0)
		p.label.text = (pts + acc) if players.size() == 1 else "%s  %s%s" % [p.name, pts, acc]
	var done := true
	for lane in lanes:
		_update_line(lane, chart_t)
		lane.highway.time_ms = chart_t
		# Only historical voice feedback uses microphone compensation. Note
		# arrivals and lyric cues follow playback, including over Moonlight.
		lane.highway.score_ms = chart_t - Settings.player_delay(lane.players[0].voice) - mic.window_ms * 0.5
		lane.now.set_time(chart_t)
		done = done and lane.line < 0 and chart_t > 0.0
	if done and not _all_done:
		_all_done = true
		_show_hint("That was the last line. Press Enter for your score.", 600.0)
	if _video:
		_video_check -= delta
		if _video_check <= 0.0 or not _video_started:
			_video_check = 2.0
			_sync_video(false)
	_update_progress()
	# Offer to skip a long intro until it is nearly over.
	# (Waits for the controls hint at the start to go first.)
	var intro := can_skip_intro()
	if intro and not _intro_hint and _hint_left <= 0.0:
		_intro_hint = true
		_show_hint(INTRO_HINT, 600.0)
	elif not intro and _intro_hint:
		_intro_hint = false
		if _hint.text == INTRO_HINT:
			_show_hint("", 0.0)


func _update_line(lane: Dictionary, chart_t: float) -> void:
	var i := SongMap.find_line(lane.lines, chart_t, lane.hint)
	if i < 0:
		if lane.line != -1:
			lane.line = -1
			lane.hint = lane.lines.size()
			lane.highway.set_line({}, -1)
			lane.now.set_notes([])
			lane.next.set_notes([])
		return
	lane.hint = i
	if i != lane.line:
		lane.line = i
		lane.highway.set_line(lane.lines[i], i)
		lane.now.set_notes(lane.lines[i].notes)
		lane.next.set_notes(lane.lines[i + 1].notes if i + 1 < lane.lines.size() else [])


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


func _scoring_complete() -> bool:
	# The final syllable can still be arriving from the mic after the lyrics
	# disappear. Enter must wait for every singer's compensated scoring clock.
	var chart_t := audio_ms() - song.offset_ms
	for p in players:
		if chart_t - Settings.player_delay(p.voice) - app.mic.window_ms * 0.5 < song.end_ms():
			return false
	return true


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
	elif event is InputEventKey and event.pressed and not _paused and not _ended \
			and event.keycode in [KEY_UP, KEY_DOWN, KEY_MINUS, KEY_EQUAL, KEY_PLUS, KEY_KP_SUBTRACT, KEY_KP_ADD]:
		var focused := get_viewport().gui_get_focus_owner()
		if focused is LineEdit or focused is TextEdit:
			return
		var now := Time.get_ticks_msec()
		if not event.echo or now >= _guide_repeat_at_ms:
			var up: bool = event.keycode in [KEY_UP, KEY_EQUAL, KEY_PLUS, KEY_KP_ADD]
			change_guide_volume(5 if up else -5)
			_guide_repeat_at_ms = now + GUIDE_REPEAT_MS
		get_viewport().set_input_as_handled()
	elif (event.is_action_pressed("ui_left", true) or event.is_action_pressed("ui_right", true)) \
			and _started and not _paused and not _ended:
		var focused := get_viewport().gui_get_focus_owner()
		if focused is LineEdit or focused is TextEdit:
			return
		var now := Time.get_ticks_msec()
		if not event.is_echo() or now >= _seek_repeat_at_ms:
			skip(SKIP_S if event.is_action("ui_right") else -SKIP_S)
			_seek_repeat_at_ms = now + SEEK_REPEAT_MS
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_toggle_guide") and not _paused:
		_set_guide(not Settings.guide_vocal, true)
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_accept") and _started and not _paused and _all_done \
			and _scoring_complete():
		_finish()
		get_viewport().set_input_as_handled()


func skip(seconds: float) -> void:
	## Left / Right: jump back or forward. A run with skips is practice.
	if _music == null or not _music.playing:
		return
	seek_to(audio_ms() / 1000.0 + seconds)
	skipped = true
	var pos := _last_audio_ms / 1000.0
	_show_hint("%s  %d:%02d" % ["⏩" if seconds > 0.0 else "⏪", int(pos) / 60, int(pos) % 60], 1.5)


func can_skip_intro() -> bool:
	## True while more than INTRO_LEAD_S + 2 s remain before the first sung note.
	if not _started or _music == null or not _music.playing or is_inf(_first_note_ms):
		return false
	return audio_ms() - song.offset_ms < _first_note_ms - (INTRO_LEAD_S + 2.0) * 1000.0


func skip_intro() -> void:
	## Enter during a long intro: jump to INTRO_LEAD_S before the singing starts.
	## Nothing has been sung yet, so this is not practice.
	seek_to((_first_note_ms + song.offset_ms) / 1000.0 - INTRO_LEAD_S)
	_intro_hint = false
	_show_hint("", 0.0)


func seek_to(seconds: float) -> void:
	## Jumps the music, original vocals, video, lyrics and notes together.
	## Notes from the new position on can be sung (and scored) again.
	if _music == null or not _music.playing:
		return
	var length := _music.stream.get_length()
	var pos := clampf(seconds, 0.0, maxf(0.0, length - 1.0))
	_music.seek(pos)
	if _guide and _guide.playing:
		_guide.seek(pos)
	_last_audio_ms = pos * 1000.0
	_all_done = false
	var chart_t := _last_audio_ms - song.offset_ms
	for p in players:
		var t: float = chart_t - Settings.player_delay(p.voice) - app.mic.window_ms * 0.5
		p.scorer.rewind(t)
		p.trail.clear()
		p.erase("held_midi")
		p.pointer.now = NAN
	for lane in lanes:
		lane.hint = 0
		_update_line(lane, chart_t)
	if _video:
		_sync_video(true)
	_update_progress()


func _update_progress() -> void:
	## The top bar's fill: how much of the song has played.
	if _progress == null or _music == null or _music.stream == null:
		return
	var length := _music.stream.get_length()
	var k := clampf(_last_audio_ms / 1000.0 / length, 0.0, 1.0) if length > 0.0 else 0.0
	var w: float = _progress.get_parent().size.x * k
	_progress.size = Vector2(w, _progress.get_parent().size.y)
	_progress_edge.size = Vector2(w, 4.0)


func _show_hint(text: String, seconds: float) -> void:
	_hint.text = text
	_hint_left = seconds


func _fail(text: String) -> void:
	_ended = true
	_show_hint(text + "  Press Esc to go back.", 600.0)
	_hint.add_theme_color_override("font_color", Main.ACCENT)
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
	if song.lyrics_only:
		app.show_library(song.dir)  # nothing was scored
		return
	var results := []
	for p in players:
		var sum: Dictionary = p.scorer.summary()
		sum["name"] = p.name
		sum["color"] = p.color
		sum["part_name"] = p.get("part_name", "")
		sum["skipped"] = skipped
		results.append(sum)
	app.show_results(song, results, parts)
