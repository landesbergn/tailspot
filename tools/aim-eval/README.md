# Aim eval

Scores how far the app's idea of where a plane sits on screen is from where
the plane really was, so a change to the aim maths can be judged with a
number before it ships. Built 2026-12-10 after PR #455 (smoothed compass,
exposure-time bracket) was closed: two weeks of field testing could not say
whether it helped.

## What is recorded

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
location. Both files are wrapped in `#if DEBUG`, so a TestFlight or App Store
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
`tools/aim-eval/main.swift` with the app's own `AimSample.swift` and
`Geo.swift`, so the scorer runs the projection code the app ships.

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
