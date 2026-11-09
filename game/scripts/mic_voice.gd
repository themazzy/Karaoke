class_name MicVoice
extends RefCounted
## One singer's microphone: a channel of the input device, its noise gate,
## the speaker-sound removal and the pitch found in it. MicInput owns one per
## player and feeds them all from the same capture.

enum Channel { MIX, LEFT, RIGHT }

const CHANNEL_NAMES := ["Both channels", "Left channel", "Right channel"]

## Which input channel this singer's mic is on (wireless sets with one
## receiver usually put mic 1 left and mic 2 right).
var channel := Channel.MIX
## Last detected MIDI pitch, NAN while silent or unclear.
var midi := NAN
## Median-filtered pitch for drawing; scoring always uses the raw `midi`.
var display_midi := NAN
var confidence := 0.0
## RMS of the last window, 0..1, for a level meter (before bleed removal).
var level := 0.0
## Share of the last window that was speaker sound (0..1), for diagnostics.
var bleed := 0.0
## Quieter than this RMS counts as silence (noise gate).
var gate_rms := 0.01
## Software microphone boost, applied equally to local and helper samples.
var input_gain := 1.0
## Subtract the game's music from the mic before detecting.
var remove_bleed := true
## Input device name ("" = system default).
var device := ""
## True when this mic is on another device than Godot's input: its samples
## come from the mic-stream helper over UDP instead of the capture.
var external := false
## Helper packets received, for the settings screen.
var packets := 0
## Wall-clock time of the last detection; -1 before capture or after a timeout.
var last_pitch_ms := -1
## While true, every analysed sample (after mic sensitivity) is kept in
## `recording`, for the voice test in Settings.
var recording_on := false
var recording := PackedFloat32Array()

var _buf := PackedFloat32Array()
var _since := 0
var _acc := 0.0
var _acc_n := 0
# 10 ms energy envelope of this mic, matched against the speakers' one.
var env := PackedFloat32Array()
var _blk := 0.0
var _blk_n := 0
## Speaker-to-mic delay in samples at 16 kHz, -1 = unknown.
var lag := -1
var _lag_check := 0
var _display_history := PackedFloat32Array()


func sample(f: Vector2) -> float:
	match channel:
		Channel.LEFT:
			return f.x
		Channel.RIGHT:
			return f.y
	return (f.x + f.y) * 0.5


func feed(frames: PackedVector2Array, hub: MicInput) -> bool:
	## Mixes down, decimates (box filter) and detects once a hop has filled.
	## True when a new pitch value is ready.
	var decim := hub._decim
	for f in frames:
		_acc += sample(f)
		_acc_n += 1
		if _acc_n == decim:
			_push(_acc / decim, hub)
			_acc = 0.0
			_acc_n = 0
	return _detect(hub)


func feed_samples(xs: PackedFloat32Array, hub: MicInput) -> bool:
	## Samples already at the analysis rate (from the mic-stream helper).
	packets += 1
	for x in xs:
		_push(x, hub)
	return _detect(hub)


func _push(x: float, hub: MicInput) -> void:
	x *= input_gain
	if recording_on:
		recording.append(x)
	_buf.append(x)
	_since += 1
	_envelope(x, hub)


func _detect(hub: MicInput) -> bool:
	if _buf.size() > MicInput.WINDOW * 2:
		_buf = _buf.slice(_buf.size() - MicInput.WINDOW)
	if _since < MicInput.HOP or _buf.size() < MicInput.WINDOW:
		return false
	_since = 0
	var win := _buf.slice(_buf.size() - MicInput.WINDOW)
	level = PitchDetector.rms(win)
	bleed = 0.0
	if remove_bleed:
		win = _subtract_bleed(win, hub)
	# Opening needs the full gate; an already voiced note can fade a little
	# without repeatedly dropping in and out at the threshold.
	var active_gate := gate_rms * (0.7 if is_finite(midi) else 1.0)
	var r := PitchDetector.detect(win, hub.analysis_rate(), 0.15, 70.0, 1100.0, active_gate)
	confidence = r.y
	midi = PitchDetector.hz_to_midi(r.x) if r.x > 0.0 and r.y >= MicInput.MIN_CONFIDENCE \
			and bleed < MicInput.BLEED_SILENCE else NAN
	_update_display_pitch()
	return true


func reset_display_pitch() -> void:
	display_midi = NAN
	_display_history.clear()


func _update_display_pitch() -> void:
	if not is_finite(midi):
		reset_display_pitch()
		return
	if _display_history.is_empty():
		# Seed the median with the first confident note for an immediate attack.
		_display_history = PackedFloat32Array([midi, midi, midi])
	else:
		_display_history.remove_at(0)
		_display_history.append(midi)
	var ordered := _display_history.duplicate()
	ordered.sort()
	display_midi = ordered[1]


func _envelope(x: float, hub: MicInput) -> void:
	# 10 ms energy blocks. The speakers have their own (MicInput.feed_reference);
	# both end "now", so their tails line up.
	_blk += x * x
	_blk_n += 1
	if _blk_n < MicInput.BLOCK:
		return
	env.append(sqrt(_blk / MicInput.BLOCK))
	_blk = 0.0
	_blk_n = 0
	if env.size() > hub.env_blocks:
		env = env.slice(env.size() - hub.env_blocks)
	_lag_check += 1
	if _lag_check >= 50 and not hub.measuring_delay:  # re-estimate twice a second
		_lag_check = 0
		var est := hub.lag_blocks(env, int(MicInput.MAX_LAG_MS * hub.analysis_rate() / (1000.0 * MicInput.BLOCK)))
		if est >= 0:
			lag = est * MicInput.BLOCK


func _subtract_bleed(win: PackedFloat32Array, hub: MicInput) -> PackedFloat32Array:
	## Removes the delayed, scaled speaker signal from the mic window.
	var ref := hub._ref
	if lag < 0 or ref.size() < MicInput.WINDOW + lag + 400:
		return win
	var res := MicInput.subtract_reference(win, ref, ref.size() - lag, 96)
	bleed = res[1]
	return res[0]
