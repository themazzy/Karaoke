class_name PitchDetector
extends RefCounted
## YIN fundamental-frequency estimation (de Cheveigné & Kawahara, 2002) on a
## short mono window. Pure GDScript; at 16 kHz with a 1024-sample window one
## call costs a few milliseconds, fine for one singer at ~25 detections/s.
## The planned C++ core (karaoke_core) will replace it for multiple singers.

const MIN_RMS := 0.01
## Cut-off of the low-pass applied before detection.
const LOWPASS_HZ := 2000.0
static func detect(samples: PackedFloat32Array, sample_rate: float, threshold := 0.15,
		fmin := 70.0, fmax := 1100.0, min_rms := MIN_RMS) -> Vector2:
	## Returns Vector2(hz, confidence). hz = 0 when unvoiced or too quiet.
	# Breath and mic hiss spread over all frequencies, a voice's period is
	# carried by its lower harmonics. Filtering the hiss out first keeps soft
	# and low notes detectable.
	if rms(samples) < min_rms:
		return Vector2.ZERO
	samples = lowpass(samples, sample_rate, LOWPASS_HZ)
	var n := samples.size()
	var w := n / 2
	var tau_min := maxi(2, int(sample_rate / fmax))
	var tau_max := mini(int(sample_rate / fmin), w - 2)
	if tau_max <= tau_min:
		return Vector2.ZERO
	# Difference function d(tau) and its cumulative mean normalised form.
	var cmnd := PackedFloat32Array()
	cmnd.resize(tau_max + 2)
	cmnd[0] = 1.0
	var running := 0.0
	for tau in range(1, tau_max + 2):
		var s := 0.0
		for i in w:
			var x := samples[i] - samples[i + tau]
			s += x * x
		running += s
		cmnd[tau] = s * tau / running if running > 0.0 else 1.0
	# First dip under the threshold, then down to its local minimum.
	var best := -1
	var tau := tau_min
	while tau <= tau_max:
		if cmnd[tau] < threshold:
			while tau + 1 <= tau_max and cmnd[tau + 1] < cmnd[tau]:
				tau += 1
			best = tau
			break
		tau += 1
	if best < 0:
		# No clear period: take the global minimum but report low confidence.
		best = tau_min
		for t in range(tau_min, tau_max + 1):
			if cmnd[t] < cmnd[best]:
				best = t
		if cmnd[best] > 0.5:
			return Vector2(0.0, 1.0 - cmnd[best])
	# Parabolic interpolation around the minimum for sub-sample precision.
	var period := float(best)
	if best > 1 and best < tau_max + 1:
		var a := cmnd[best - 1]
		var b := cmnd[best]
		var c := cmnd[best + 1]
		var denom := a - 2.0 * b + c
		if absf(denom) > 1e-9:
			period += 0.5 * (a - c) / denom
	return Vector2(sample_rate / period, clampf(1.0 - cmnd[best], 0.0, 1.0))


static func rms(samples: PackedFloat32Array) -> float:
	if samples.is_empty():
		return 0.0
	var s := 0.0
	for x in samples:
		s += x * x
	return sqrt(s / samples.size())


static func hz_to_midi(hz: float) -> float:
	return 69.0 + 12.0 * log(hz / 440.0) / log(2.0) if hz > 0.0 else NAN


static func lowpass(samples: PackedFloat32Array, sample_rate: float, cutoff: float) -> PackedFloat32Array:
	## Two passes of a one-pole low-pass, forwards then backwards (no delay).
	var a := exp(-2.0 * PI * cutoff / sample_rate)
	var out := samples.duplicate()
	for rep in 2:
		var y := out[0]
		for i in out.size():
			y = a * y + (1.0 - a) * out[i]
			out[i] = y
		y = out[out.size() - 1]
		for i in range(out.size() - 1, -1, -1):
			y = a * y + (1.0 - a) * out[i]
			out[i] = y
	return out
