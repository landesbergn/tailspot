# Aim eval

Scores how far the app's idea of where a plane sits on screen is from where
the plane really was, so a change to the aim maths can be judged with a
number before it ships. Built 2026-12-10 after PR #455 (smoothed compass,
exposure-time bracket) was closed: two weeks of field testing could not say
whether it helped.

## What is recorded

There are two ways to collect: handheld, which happens by itself as you
catch and tap, and tripod sessions (below).

A Debug build on a device writes one line per event to
`Documents/aim/aim-<date>.jsonl` (`AimLog.swift`, `AimSample.swift`):

- **A catch.** Where geometry put the plane, and where the detector found it
  in the photo. A catch the detector could not find is recorded without a
  truth point, and counted.
- **An empty-sky tap.** A tap on sky with no label under it. The tap point is
  where the plane really was; the sample keeps the plane the app's diagnosis
  picked and every other plane in front of the camera.

Each line holds the camera pose, zoom, screen size, field of view, and each
plane's bearing, elevation, distance and visibility tier. It holds no
location. All of it (`AimLog.swift`, `AimSample.swift`, `AimTripod.swift`,
`TripodCapture.swift`) is wrapped in `#if DEBUG`, so a TestFlight or App Store
build contains none of this (Noah, 2026-12-06: recording is for his own phone
only). Nothing is uploaded.

## Using it

```
bin/aim-pull          # copy the samples off the phone (unlocked), then score
bin/aim-eval          # score the corpus again
bin/aim-eval --list   # one row per sample
bin/aim-eval --hfov 60 --vfov 75   # add a field-of-view variant
```

The corpus is `~/code/tailspot_utils/aim-eval/corpus` (outside the repo;
`TAILSPOT_AIM_CORPUS` overrides it). `bin/aim-eval` compiles
`tools/aim-eval/main.swift` with the app's own `AimSample.swift`,
`AimTripod.swift` and `Geo.swift`, so the scorer runs the projection code the app ships.

## Reading the scorecard

- **catches median / p90**: the angle between where the app drew the plane
  and where the detector found it. This is the number to drive down.
- **heading bias ± spread**: the median heading change that would have fixed
  each catch, and how much it varies. A large bias with a small spread is a
  steady compass offset. Negative means the compass read too high.
- **taps**: the same angle for empty-sky taps, measured to the plane the
  diagnosis picked. Looser, because the tap may have been meant for another
  plane. `--list` shows each one.
- **within 3°**: the share of all scored samples that land within 3° of the
  truth.

Each variant is a different way of projecting, scored over the same samples:
the shipped maths, lens-correct zoom, and a heading offset learned from the
last few confirmed catches. Add one by adding an `AimEval.Variant`.

## Eval sessions (raw recording)

The record button under the wrench on the catch screen (or the wrench switch **Eval session**) records everything the app takes in, so a
session can later be replayed against changed catch code. It is the start of
a replacement for the samples and tripod frames on this page; the replay tool
and the upload are not built yet.

One session is one folder, `Documents/eval/<utc>/` (`EvalSession.swift`,
`#if DEBUG`):

| File | What |
| --- | --- |
| `manifest.json` | App and device, both clocks at the start, zoom and screen size; at stop: length, sizes, battery, heat, dropped frames. No `end` means the app was killed mid-session. |
| `video.mov` | Every frame from the camera's video output, HEVC, portrait. |
| `frames.jsonl` | One line per video frame: index, capture time, arrival time. |
| `motion.jsonl` | Every CoreMotion sample (30 Hz): attitude, gravity, rotation rate, acceleration. |
| `heading.jsonl` | Every compass update: true and magnetic heading, accuracy, raw field. |
| `location.jsonl` | Every GPS fix. |
| `feed.jsonl` | Every `/v1/aircraft` request: when sent, when answered, the reply body verbatim or the error. |
| `events.jsonl` | Zoom changes and heat changes. |
| `aim.jsonl` | The aim sample of each catch and empty-sky tap. |
| `replay.jsonl`, `app.log` | The 1 Hz replay recording and the app log for the session. |

Every `t` is seconds on the uptime clock; `startedUptime` and `startedUnix`
in the manifest convert it to wall time. A session stops when the switch goes
off, the app leaves the foreground, or free space drops under 2 GB. Unlike
the aim samples, a session holds location and video.

```
bin/eval-pull         # copy sessions to ~/code/tailspot_utils/eval-sessions
```

Sessions are large. After pulling, delete them on the phone with **Delete
eval recordings** in the wrench panel.

## Tripod sessions

The second way to collect, for volume and for things a handheld catch cannot
show. Put the phone on a tripod pointed at a busy patch of sky, plug it in,
open the wrench panel and turn on **Tripod recording**. The phone stays awake
and every 3 seconds it runs the plane detector over the whole camera frame
and logs the pose it believed, every plane in data in front of the camera,
and every detection (`TripodCapture.swift`). Turn the switch off, or quit
the app, to end the session. `bin/aim-pull` brings it back with the rest.

Each session is `Documents/aim/tripod-<start>.jsonl` plus a folder of the
same name holding a small crop of each detection and a whole frame once a
minute, so a person can check what the detector locked onto.

Because the phone does not move, one true pose explains the whole session.
The scorer (`AimTripod.swift`) finds the heading and elevation under which
the most detections land on a plane's predicted position, then reports
against that solved pose:

- **compass error ± spread, drift**: reported heading minus solved heading
  over the session, and how much it moved from the first third to the last.
- **tilt offset**: solved minus reported camera elevation.
- **after solving, median / p90**: what is left once the pose is right. This
  is field-of-view and ADS-B position error, with the compass taken out.
- **timing**: how many seconds the real plane runs ahead of its predicted
  position along its track. Positive means labels trail the plane.
- **best-fit field of view**: only printed when planes crossed enough of the
  frame at 1x to tell.
- **per tier, in view / camera found**: how often the detector saw planes
  the app shows bright, shows faint, or hides.
- **seen by the camera but not fully labelled**: planes the detector found
  in three or more frames that the visibility filter hid or dimmed, with
  distance and elevation. This is the evidence for tuning the filter.

It refuses to solve when fewer than 20 detections agree on a pose, or when
a wrong pose explains nearly as many. It warns when the phone's tilt moved
more than a degree, which means the phone was bumped.

Limits: a tripod has no hand drift and no press-to-shutter lag, so those
still come from handheld samples. A steel tripod head can pull the compass;
compare a session on and off the tripod before blaming the app. Planes
smaller than the detector's floor (high cruisers) are under-counted, and it
needs daylight.

## What it cannot score

- A change to how the pose itself is produced (compass smoothing, the pose
  taken at exposure). Samples hold the pose the app used, not the raw sensor
  streams. Scoring those needs raw streams recorded around each event.
- A plane the detector cannot find and the user does not tap.
- Catches the app did not search the photo for: a multi-plane catch under the
  old catch rule, or a catch whose photo failed. They write no sample, so the
  catch count here can be lower than the catches made.
- Timing. Debug builds run the snap several times slower than Release.
- Catches made on a TestFlight or App Store build, and catches from before
  this existed. The stored catch rows lack the plane's track and the
  observer's altitude, and replaying them puts the prediction several
  degrees off (median bound 6.5° over 359 rows, 2026-12-10).
