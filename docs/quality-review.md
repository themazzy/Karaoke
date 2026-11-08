# Karaoke quality review — 8 November 2026

Reviewed the implemented Godot game and Python generator: imports, lyric sources,
word alignment, pitch-to-chart conversion, duets, microphone processing, scoring,
lyric rendering and library loading. `core/` and `android/` are placeholders.
Existing uncommitted note-highway changes were preserved.

## Fixes

- **Lyric text:** preserve sung subtitles wrapped in musical-note symbols and
  parenthesized backing vocals; match curly-apostrophe contractions; preserve
  non-Latin titles in chart lookup; try plain lyrics when downloaded timed
  lyrics contain no usable lines.
- **Word timing:** match the aligner's output by normalized text so punctuation
  and missing words cannot shift every later word. Fill missing words within
  available time and bound alignment windows to the recording.
- **Notes:** leave substantial breaths/rests unscored, including rests before
  very short continuation notes. Preserve short syllable durations and clip
  notes to their syllable boundaries.
- **Duets:** export both parts to UltraStar, preserve simultaneous parts during
  chart-to-recording matching, and give separate game lanes their own microphone
  delay. Exclude rap/freestyle notes from pitch-based chart synchronization.
- **Gameplay:** keep a held syllable's highlight moving throughout its pitch
  changes and wait for all microphone delays before accepting early results.
- **Microphones:** release the frame's queue lock before expensive processing;
  expire disconnected microphones on the audio worker; reject malformed packets
  and unknown streams; cap pending audio at 200 ms per source to avoid an
  ever-growing backlog; compensate for the actual analysis sample rate.
- **Reliability:** show malformed or overlapping song maps as unplayable in the
  library rather than interrupting the scan. Reject invalid UltraStar BPM/GAP.
- **Drawing/scoring:** cache note styles and scoring lookups, scan only nearby
  lyric lines, and avoid explicitly redrawing unchanged lyric glyphs every frame.

## Measured performance

These are focused synthetic benchmarks on this PC, not whole-game frame-rate
measurements or measurements of recognition accuracy.

| Workload | Before | After |
| --- | ---: | ---: |
| Scoring lookups and totals, 300 lines / 1,500 notes, 100 iterations | 1,510 ms | 27 ms |
| Match a four-minute chart to a pitch curve | 142 ms | 12 ms |
| Segment a ten-second sustained pitch | 38.7 ms | 0.82 ms |

The scoring benchmark retained its 10,000-point result. The chart-matching
benchmark retained the same 840 ms offset and match score.

## Verification

- Generator: **121 tests passed**; Ruff passed.
- Game: **199 checks passed**, with no error or resource-leak warnings in the
  final headless run (Godot 4.7.2).
- Localhost microphone transport was tested with local network access enabled;
  the restricted runner blocks these packets.
- Regression checks cover missing/punctuated words, backing vocals, rests,
  syllable bounds, duet export/timing, stale microphones, audio queue limits,
  long-chart scoring, malformed maps and final-note scoring delays.
- Tests used isolated settings and score files; player settings were preserved.

## Applying the timing changes

Game fixes apply on the next launch. Reimport an existing song from the same
source to regenerate its alignment/chart: the timing cache version was updated
while separated audio and extracted pitch remain reusable. Existing generated
`song.json` files are not rewritten automatically.

## Remaining accuracy work

- Validate real recordings with the intended microphones, TV and Moonlight path.
  Synthetic fixtures and stubbed ML tests cannot establish real singing accuracy
  or echo-cancellation quality.
- Add a voice-activity detector for unpitched rap; current voice scoring still
  depends on obtaining a confident pitch.
- Build a small, manually annotated evaluation set spanning sustained syllables,
  breaths, backing vocals, duets, repeated choruses and mixed languages. Measure
  word-onset error and pitch agreement before changing model thresholds.
- A constant chart offset cannot repair edits or tempo differences between
  recordings. Prefer the recording a hand-authored chart was timed to; a future
  chart editor would make remaining local corrections practical.

## Follow-up: recording mismatches and YouTube sign-in

The E.T. import log showed a 206.5-second solo recording receiving USDB chart
#11760 (Katy Perry featuring Kanye West), with only 27% pitch agreement. Automatic
USDB imports now reject charts with substantial lyrics outside the recording or
weak pitch agreement and generate lyrics/notes for the recording instead. An
exact original video match is trusted; explicitly chosen charts remain selected
with a warning if the recording appears incompatible.

The reported YouTube failure on video `t5Sd5c4o9UM` was reproduced with the latest
stable yt-dlp already installed. YouTube requires sign-in on this connection.
The missing curl-cffi dependency was installed in the app's existing environment,
but this did not remove the service's authentication requirement.

The game now accepts an explicitly supplied private Netscape `cookies.txt` file
in Settings → General → YouTube sign-in, with an export-help link. Search and
download share the setting. Authentication errors stop futile alternate-video
searches and remain visible instead of becoming “nothing found on YouTube.”
Node-only installations also explicitly enable their detected JavaScript runtime.
JSON progress survives legacy Windows console encodings without losing lyric text.

A live retry first returned the actionable sign-in error correctly. After the
player authorized and saved a YouTube-only export, the exact failing video
`t5Sd5c4o9UM` downloaded successfully with both audio and video (301.581 seconds).
The private file contains only YouTube cookies and the game's saved setting
points to that file. No cookie values were displayed; no existing songs were changed.

Final follow-up verification: **139 generator tests**, **205 game checks**, Ruff
and diff whitespace checks all passed.

## Follow-up: GPU reset during import

The 22:24 import failed during BS-RoFormer vocal separation with a CUDA illegal
memory access. Godot's log also records Vulkan device loss followed by an engine
crash. This identifies the failing workload and graphics-device loss, but does
not establish the underlying driver, hardware or CUDA-library cause.

Imports now default to CPU in both the game and CLI. Settings → General → Import
processing explicitly opts into GPU use. CPU mode uses the existing lighter MDX
separator by default, and the resolved device is passed through pitch extraction
and alignment. GPU mode bounds RoFormer windows to 256 frames and pitch batches
to 128; the separator implementation ignores batch size for RoFormer, so window
size is bounded explicitly. The 2D game now uses the Compatibility renderer.
CUDA failures give a clear CPU-retry message rather than retrying inference in a
failed CUDA context. Completed cached steps remain available on retry.

Verification: **143 generator tests**, **209 headless game checks**, Ruff and diff
checks passed. No GPU-heavy workload was rerun; real GPU stability is unverified.

## Follow-up: quiet singing, pointer stability and voice playback

The saved setup had microphone playback enabled at 350%, which amplified the
delayed audible voice without increasing the signal used for pitch detection.
The control is now named Playback volume; a separate per-player Mic sensitivity
control (25–800%, default 100%) adjusts analysis input, including the helper mic.
Changing input sensitivity clears old analysis buffers. Gate hysteresis keeps
fading voiced notes from repeatedly cutting out near the threshold.

The pointer uses a three-estimate median and 50 ms visual smoothing. A first
voiced estimate appears immediately; sustained pitch changes pass through while
isolated outliers are rejected. Raw pitch still feeds scoring. Silence and stale
input clear display history and return the pointer to grey at its last position.
Synthetic tones exercise the actual worker-to-highway path without opening a
real audio input. Real quiet-singing and headset latency still need user testing.

Hear yourself explains that software playback adds delay and is normally left
off. Headset sidetone or hardware direct monitoring is the appropriate path for
immediate feedback. Scoring-delay calibration cannot remove audible round-trip
delay, and the analysis window is not in the microphone playback path.

## Follow-up: Let’s Sing presentation

Official Let’s Sing 2026 and 2027 screenshots show syllables inside rounded note bars,
the current karaoke lyric below, and a next-line preview. The highway now uses
the same two levels of lyric information while retaining our own visual style.
Dark note interiors, bright rims and outlined syllables preserve contrast over
videos and hit fills. Text draws above voice trails; pointers stay on top.
Text layouts are cached across scrolling, invalidated on resize/theme/chart
changes, bounded to each note's musical width, and omit melisma markers.

Official sources reviewed:

- [Let’s Sing 2026 screenshots and Tube description](https://letssing2026.thqnordic.com/)
- [Let’s Sing 2027 screenshots](https://letssing2027.thqnordic.com/)
- [Let’s Sing 2027 launch: artist vocals, audio guide or instrumental](https://thqnordic.com/news/your-shower-concert-just-got-an-upgrade-let-s-sing-2027-and-let-s-sing-abba-are-out-now)
- [Official series microphone guide](https://plaion.freshdesk.com/it/support/solutions/articles/10000010370-guida-al-microfono-aiuto)
- [Official latency guidance](https://plaion.freshdesk.com/en/support/solutions/articles/10000010371-how-to-reduce-latency-)

Artist-guide selection, player microphone playback and pitch analysis are
separate features. Public material does not disclose Let’s Sing's pitch DSP;
our smoothing and gate choices are not attributed to it.

Verification: **248 headless game checks** and diff whitespace checks passed,
including 24 microphone/pointer checks and 11 note-label layout checks. No real
microphone audio was recorded, no desktop capture was used, and no GPU-heavy
workload was launched. The game changes require a restart, not a song reimport.

## Follow-up: TV and friends over Moonlight

The intended shared-room setup streams the backing track and picture to the TV.
Headset sidetone is an optional personal setup, not the solution for the room.
Microphone help now explains natural unamplified singing with software playback
off, or direct local microphone amplification alongside the streamed backing
track. Analysis and scoring continue with software playback off. Calibration
must play its clicks through the final TV audio path with the mics nearby; it
compensates scoring timing, not audible microphone round-trip delay.

The present game accepts two host-PC microphone inputs/channels. Its UDP helper
binds to localhost; the Android phone microphone app is still a placeholder.
Remote microphones need their own input path to the PC. Calibration searches
up to 1000 ms, while speaker-sound subtraction currently searches up to 500 ms;
very long streaming paths can therefore calibrate scoring without correcting
the full music bleed delay.

The TV check found that note scrolling reused the compensated scoring clock,
while lyric highlighting used playback time. A 200 ms calibrated mic delay plus
a 32 ms analysis half-window made note arrival 232 ms late relative to lyrics.
Note scrolling, visibility and golden-note cues now follow playback time. Scoring
retains each mic's compensated clock, and historical trail/hit positions remain
at their scored chart times. Each singer's latest trail dot uses their own
compensated timestamp, including when two microphones share one lane.
Octave mapping also uses the phrase at the captured singing's historical time,
so entering a new register during the microphone delay does not move an older
correct note's trail up an octave.

Calibration also validated singing with the previous noise gate rather than its
newly measured threshold. It now temporarily uses the measured gate and restores
the exact original live gates before completion, cancellation or closing the
wizard; Save still controls persistence. Synthetic tests cover quiet-tone
recognition and restoration without recording real microphones.

The player confirmed microphones will connect directly to the gaming PC and
software microphone playback should stay off. The saved monitor setting was
changed to false, preserving all other settings; this applies on the next start.

Final TV follow-up verification: **266 headless game checks** and diff whitespace
checks passed. This includes measured-gate validation/restoration, a delayed
register-change regression, and note/lyric clock agreement for two differently
calibrated microphones. The physical TV/Moonlight audio path remains to be
calibrated and tested by the player.

## Follow-up: larger syllable notes and word grouping

Highway bars now have a 52 px minimum height (up from 20 px), with substantially
larger labels, a higher minimum text size, and vertical padding for the enlarged
bars. Adjacent syllables and held notes in one word share a solid filled body
with full-height bridges through pitch changes and one continuous outer outline.
Rounded word ends leave a visible break, including between touching notes;
source note onset, duration, scrolling clock and scoring data are unchanged.
Word membership is cached once per chart. Leading/trailing separators and both
exact and whitespace-padded melisma markers are handled; a space before a held
note remains a pending word end until the next actual syllable.

Real imported USDB maps also contain `~ ` markers with their word-ending space.
The lyric renderer and library line text now recognize those continuations,
preserve the separator, and extend the displayed held syllable without modifying
the source chart. A silent hidden SubViewport render was inspected; no desktop
capture was used. The preview image is a synthetic phrase, not an imported song.

## Follow-up: original-vocal keyboard volume

Up/Down now adjust the original artist's separated guide track in 5% steps, with
a brief on-screen volume percentage and persistence. Existing plus/minus aliases
and V for toggling the guide remain available. Held-key repeats are limited to
one update per 120 ms; arrow navigation while paused and text editing do not
change volume. The backing track, microphone monitoring and microphone analysis
sensitivity are unaffected.

Word silhouettes and their triangulated meshes are cached in word-local
coordinates and translated while scrolling. Special note colors and each
singer's hit fills are clipped inside the silhouette. A growing hit segment
replaces its cached mesh instead of accumulating a new entry on each frame.
Geometry tests cover large pitch jumps at touching times, rests, alternating
steps, tiny notes and full bridge coverage. Rendering uses a single outer
outline per word, with labels above the voice trail.

Verification: **404 headless game checks** and diff whitespace checks passed.
The connected bodies and clipped hit fills were inspected in a clean 1920×1080
render using actual game components. A second render checked a single connected
word containing normal, golden and freestyle regions. Mixed freestyle regions
use an opaque gray fill so the underlying colored body cannot hide them. Tiny
word bodies and their outlines stay within their actual intervals rather than
overlapping the next word through the old four-pixel visibility minimum.

## Follow-up: end-to-start angled joins

Word connectors now attach at the facing rounded end caps instead of running
between note centers. The flat middle of each syllable remains intact, with a
short diagonal between the first note's end and the following note's beginning.
Anchors share the rounded-cap radius, avoiding outline spurs from a full-height
bridge beginning inside the curved cap. Tiny or overlapping inputs retain the
safe fallback; scoring, labels and timing are unchanged. The new geometry was
inspected in a clean silent 1920×1080 render without desktop capture.

Verification: **441 headless game checks**, including **122 ribbon geometry
checks**, and diff whitespace checks passed. Regressions verify that diagonals
no longer extend across the flat syllable centers while still filling the join.
