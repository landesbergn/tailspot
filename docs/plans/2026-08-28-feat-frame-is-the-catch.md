# Frame is the catch — decision record + design (2026-08-28)

Noah's catch-UX redesign, decided over three interactive rounds in the "Catch
Logic Field Guide" artifact and implemented the same day on
`feat/frame-is-the-catch`. One principle: **pointing the camera is the aim.**
Every invisible circle (catch zone, lock zone, wide-tap search) is deleted, and
the screen edge becomes the only boundary.

## The model

1. **Any plausibly-visible plane on frame is catchable.** Press membership =
   bright (`.full`) visibility-tier planes whose projection lands on screen,
   demoted when the local sky grid reads a confident not-sky under the bracket,
   plus user-asserted planes (guaranteed), ranked by apparent angular size
   (arcmin — zoom never reorders), capped at **3** (`maxCatchTargets`).
2. **The button has one cause**: lit iff membership is non-empty; ×N = chosen
   count; a press catches exactly the chosen set. Disabled only on a
   member-less frame.
3. **Labels have three states**, driven by membership: `chosen` (full-bright,
   shows points — the press), `quiet` (bright-tier past the cap; exists only on
   >3-bright frames), `faint` (in the data, not in the press; tap to promote).
   **What you see full-bright is exactly what a press catches.**
4. **Framing is selection**: zoom or step to isolate. No pins.
5. **Tap = assertion** ("there's a plane here you're not showing me"): promotes
   a faint-tier plane, or rescues a `filtered` / `off-frame` plane from the
   empty-tap diagnosis. Asserted planes live while on frame + 15 s grace
   (`assertedGraceSeconds`), pruned at 1 Hz. ~~Tap on a bright plane = no-op;
   VoiceOver activation reads details.~~ Since 2026-12-12 a tap inside a lit
   plane's bracket skips it (see "Reopened 2026-12-12" below).
6. **Catch-time-only detector assignment** (no live tracking): per chosen
   target, ring-search the captured still anchored at its press-pose
   prediction (`CatchPhotoSnapper`), then enforce unique assignment
   (`resolveSnapConflicts` — no detection serves two brackets; loser falls
   back to geometry). **Membership is frozen at the shutter: vision moves
   brackets, never edits the caught set.**

## Decisions (locked 2026-08-28, don't reopen)

| # | Decision |
|---|---|
| D1·2 | Membership = bright tier; occluded demotes; tap promotes. Condition: verify `catch_pipeline_timing` during the Ring 0 soak (Release builds only — Debug snaps 3–5× slower). |
| D2 | Gates 1–3 unchanged (flag, never block). Gate 5 (uncertain aim) retired — its crosshair premise died with the model. |
| D3·2 | Max 3 per press; sight-confidence ranking (no centrality term); chosen three shown full-bright. |
| D4·2 | Detector at catch time only; unique per-target assignment; live tracking is the documented upgrade path (pipeline plumbing kept, `updateTarget` never armed). |
| D5 | Tap-rescue lives while on frame + short grace. |
| D6 | Faint tier stays dimmed — bright = in the press is load-bearing. |
| D7 | ~~Tapping a labeled plane does nothing (v1); VoiceOver reads details.~~ **Reopened and replaced 2026-12-12:** tapping a lit plane skips it, tapping it again restores it. |
| D8 | Bezel-edge ×N flicker ships raw; judge by feel. |
| D9 | Old machinery deleted outright, same PR. |
| D10 | One build, whole model, long Ring 0 soak before merge. |

## Reopened 2026-12-12: tap to skip (replaces D7)

A tester wrote: "Sometimes in Multi-catch, it selects a number of aircraft,
some of which are partly obscured by trees, etc, and I don't have luck trying
to deselect them." Noah had hit the same thing. Nothing could take a plane out
of a press: D7 made the tap a no-op, a stray tap could add a plane with no
undo, and the tree check counts partial cover as sky (the "uncertain" band,
allowed since July because cloud and haze read as buildings).

Noah saw four options as mockups on real screens (Claude Design canvas
"Multi-catch: keeping a plane out", artifact
`861c8fd3-d179-4c9c-9134-cd89c9bbb631`) and picked **A, before the shutter**:

- **One gesture flips a plane in or out of the press.** Tap inside a lit
  plane's bracket: it is skipped (grey brackets, struck callsign, SKIPPED),
  the ×N badge drops, and the next-ranked plane past the cap steps up. Tap a
  skipped plane: it comes back. One plane left is an ordinary single catch;
  none left greys the button like an empty frame.
- **A tapped-in plane can be tapped out.** A promoted faint plane goes back
  to faint, a rescued hidden plane goes back to hidden. This is the undo for
  a stray tap.
- **Lifetime:** a skip lasts while the plane is on frame plus the same 15 s
  grace an assertion gets, and every skip clears once a catch finishes.
- **Hit area:** taking a plane out needs a tap within `labelSkipTapRadius`
  (70 pt) of the label centre. A near miss on a lit plane is still a no-op.
  Promoting and restoring keep the wider zoom-scaled radius.
- **What still holds:** lit = in the press, the badge equals the lit count,
  membership freezes at the shutter, and framing and zoom remain the main way
  to choose. The skip only ever removes a plane the rules chose; there is
  still no "catch only this one" pin.
- **Rule:** `resolveLabelTap` and `MembershipCandidate.isSkipped` in
  `CatchMembership.swift`; tests in `CatchSkipTests.swift`.
- **Telemetry:** `plane_label_tap` with `outcome` (skip, restore, unassert,
  unassert_skip, promote, ignored_near_miss, ignored_not_in_press) and
  `press_size_before`; `catch_press_with_skips` with `skipped_count` and
  `caught_count` on a press made with skipped planes on screen.

Shown and not built:

- **B, after the shutter:** a "Not this one" in the reveal and on the total,
  with multi-catch uploads held until the run is dismissed so a removed plane
  never reaches the server and the bonus recounts. Still the only fix once
  the shutter has fired; the Hangar delete remains the way to remove a plane
  afterwards.
- **C, a stricter tree check for multi presses:** would catch solid cover,
  miss most partial cover and drop real planes in front of cloud. Not measured.
- **A tap mark on tapped-in planes:** not built; a tapped-in plane looks like
  any lit plane and is removed the same way.

## What was deleted / kept

**Deleted from the frame mode:** `LockOnEngine` (idle/locked/sticky) + its
tests, `pinnedIcao` / `revealedIcao`, `catchZoneRadius` (100 pt), the 80 px
lock zone, the 250 px wide-tap search, `icaosInZone` / `catchCandidates` /
`dominantAimTarget` / `aimProminence` / `aimConfidence` (the A319 selection
machinery), the lone-plane rule (#145 — subsumed by the general rule), the
disabled-with-planes state, Gate 5, pre-press detector targeting, the
pinned/dimmed label hierarchy.

**Restored behind a switch (2026-09-02):** all of the above is back as
`CatchMode.legacy` (`CatchMode.swift`, `LockOnEngine.swift`) so the shipped
model and this one can be compared on ONE Ring 0 build from the wrench panel.
Debug builds only — Release resolves to `.frame` regardless of the stored
value. Every catch event carries `catch_mode`. The deletion above is still
the plan; it happens when the comparison is decided, by removing the two
files, the legacy tests, and the `.legacy` branches in `ContentView`.

**Kept unchanged:** the visibility filter + precision doctrine, gates 1–3 +
post-reveal Keep/Discard, the same-day-same-flight duplicate rule, the combo
table (×1.5/×2/×2.5/×3 — cap 3 means ×2.0 is now the practical max), the
shutter-press snapshot rule, grounded/far-tap toasts and the empty ripple,
`closestTargetIcao24` (as tap hit-test only).

**Regression bench:** replay `tapPin` events survive as ground-truth
*assertions*. `ReplayAnalyzer` simulates membership per tick (`chosenIcaos` +
the assertion-stripped `ambientChosenIcaos`); failure-mode 5 is now "ambient
membership excluded the plane the user testified they saw" (crowded out by
ranking), mode 8 is the membership-chose-invisible invariant tripwire. Missed
(1) / offset (3) / lag (4) / empty-tap scoring unchanged.

## Where things live

- Membership + assignment rules: `ios/Tailspot/Tailspot/CatchMembership.swift`
  (pure; tests in `CatchMembershipTests.swift` mirror the signed-off worked
  examples).
- View integration: `ContentView.swift` (projections + membership derived
  per-frame in the TimelineView; asserted-plane store + 1 Hz prune).
- Decision surface (rounds 1–3 + worked examples): artifact
  `bab0c99b-b6a4-483c-8a5f-3d9401bba7e7`.

## Ring 0 soak checklist (before merge)

- Button/badge feel: one cause, count = full-bright labels, bezel flicker
  verdict (D8).
- Dense-frame chosen-three sanity vs. what the eye says (SFO/OAK approach).
- Skyline occlusion demote (no strobing along rooflines).
- Tap promotion + rescue still land; grounded/far toasts intact.
- Multi-catch photo: three brackets, no double-assignment.
- `catch_pipeline_timing` unchanged (the D1·2 condition) — Release-class
  build or accept the Debug skew when reading. Split by `catch_mode`.
- Head-to-head vs the shipped model: flip the wrench-panel `Catch mode` row
  (FRAME ↔ LEGACY, persists on the phone), run the same sky under both, and
  compare `catch_performed` / `catch_pipeline_timing` / capture diagnostics
  (`selector` = `membership-v1` vs `prominence-v1`) by `catch_mode`. The
  LEGACY CATCH MODE badge under the zoom pill says which one is live.
