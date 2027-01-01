# Changelog

Historical per-session "Current state" entries. As of 2026-06-22, CLAUDE.md no
longer carries a live "Current state" block — the authoritative current status
lives in **PLAN.md §9**, and each completed round lands here, newest first.
Git history + PLAN.md §9 remain the authoritative record.

## 2027-01-01 — Dead code from the slop audit is deleted ([PR #561](https://github.com/landesbergn/tailspot/pull/561))

- A full-read audit (757 files, every finding challenged by a second reviewer) found about 11,400 removable lines. This PR takes the low-risk dead weight only: about 5,000 lines of non-test code and 600 lines of tests. Nothing a player sees changes.
- **iOS:** views nothing opened (`CatchCardView`, `TagRow`, `TypeBadge`), `ChallengePlacement`, `ModelSlot`, the `CardSetEntry.summary` blurbs nothing read, the streak debug-fire code, `ReplayReport.describe()`, and several dozen unused functions, parameters and one-line forwarders. `CatchCardView.swift` now holds only `CardPlane` and its builders.
- **Tests:** ones that only exercised deleted code are gone; ones that called a test-only wrapper call the production function. The `ScoringBonuses.displayPoints` assertions moved onto `PointsLedger` with the same totals.
- **Backend:** options nobody set are module constants; unused exports and fields are gone. No route, response shape or schema change, so nothing to deploy for old clients.
- **tools/, design/, marketing/, web/:** finished one-off scripts, mockups whose decision shipped, unused prototype components and CSS.
- **Kept on purpose:** `backfill-missed-catches.ts` (its header calls it the audit record), `marketing/releases/`, `ChallengeScorer`, `tools/authenticity-gate/tune.py`.
- **Not done yet from the audit:** duplicated logic, tests that cannot fail, comments, the medium-risk deletions (`CardSets.all` among them) and the bugs it found. The worst is that `scrubEvent` in `backend/src/instrument.ts` does not redact observer coordinates from Sentry events, because Sentry passes the request body as a string.
- On Noah's Mac the full iOS suite fails the same five hosted-screen tests with and without this change when the machine is under load; they pass when their suites run alone.

## 2027-01-01 — CI speed pass: backend tests three times faster ([PR #556](https://github.com/landesbergn/tailspot/pull/556), [#557](https://github.com/landesbergn/tailspot/pull/557), [#558](https://github.com/landesbergn/tailspot/pull/558))

- Backend tests: every test built its database from nothing (initdb plus 20 migrations, about 1,300 times a run). The helper now builds one per test file, copies it for each test, and closes each copy after its test. The CI job went from 7m42s to 2m35s, and `npm test` on a Mac from 230 s to 65 s.
- The backend suite runs as four parallel jobs plus a typecheck-and-lint job. The check is still called **Backend tests**; the wait is about 1m40s.
- A PR that only touches `backend/` and top-level docs skips the iOS suite, as website PRs already did. No iOS test reads a file under `backend/`; a PR that touches `contracts/` still runs it.
- **Backend tests** is now a required check on `main` (Noah's OK, 2027-01-01). Before, only **Unit tests** was, and a backend-only PR could have merged before its own tests finished.
- Not fixed: the iOS suite still takes 20 to 30 minutes. Turning off code coverage in CI made no measurable difference ([PR #559](https://github.com/landesbergn/tailspot/pull/559), closed).

## 2026-12-31 — Frame is the only catch rule ([PR #554](https://github.com/landesbergn/tailspot/pull/554))

- Noah called the frame-is-the-catch rollout finished (flag at 100% since 2026-11-15). The old zones-and-pins rule is deleted, so nobody gets it from this build on. Before, a session whose flag had not loaded yet, or a build without an analytics key, still ran the old rule.
- The yellow "NEW CATCH RULE (flag on)" pill at the top of the camera on Debug builds is gone. Nothing else on screen changes for a user who already had the flag.
- **Deleted:** `LockOnEngine.swift` (pin state machine, catch zone, dominance and aim-confidence scoring), `CatchMode.swift` (the flag read and the Debug override), the legacy branches in `ContentView` (render funnel, tap handler, Gate 5, diagnostics selector, pinned label style and its VoiceOver action), the `catch_uncertain_aim` event, the replay recorder's unpin writer, and the tests that only covered them. About 1,500 lines.
- **Kept:** `catch_mode` on `catch_performed` and `catch_pipeline_timing`, always "frame" from this build, because older versions still send both values. Old rows and recordings still decode (`uncertain_aim`, the "prominence-v1" selector, the replay `unpin` event).
- **The PostHog flag `frame-is-the-catch` is untouched and must stay on.** App Store versions up to 1.3.2 read it and fall back to the old rule when it is off or missing.
- The stored Debug override (`tailspot.debug.catchMode`) has no reader left; `RetiredDebugSwitches` still clears it.
- **Lost with the old rule:** the visual-confirmation field test recorded detector crops only while a plane was pinned. Nothing arms the live detector now, so a recording saves no crops until that is rebuilt.

## 2026-12-29 — One bracket size: 125 pt on the camera and in the photo ([PR #553](https://github.com/landesbergn/tailspot/pull/553))

- PR #545 made the saved photo match the camera by shrinking the photo's bracket from 140 pt to the camera's 110 pt. Noah wanted it bigger than 110, tried 140 on his phone and found that "a bit too big". A plane in the press now has a 125 pt bracket in both places, with the camera's 3 pt line.
- Faint and skipped planes keep their 96 pt bracket. The tap that skips a plane still reaches 70 pt from its centre, just outside the bracket.
- Merged before a real catch at this size (no planes nearby); Noah will adjust it later if it feels wrong.
- The Tailspot Wrapped crop stays tight, because photos taken on test builds of 2026-12-27 to 29 carry the 110 pt bracket.

## 2026-12-28 — The Map clusters its pins ([PR #551](https://github.com/landesbergn/tailspot/pull/551))

- A Hangar with thousands of catches could be killed by the watchdog on the Map screen, which built one SwiftUI view per catch.
- Catches within about 20 m share one spot (`MapSpot`, at most 1,000 on the map), and `MKMapView`'s clustering merges spots that would overlap. MapKit makes a view for every annotation before it clusters, so clustering alone still built 15,000 views. In the simulator the old map froze for 10 to 13 s opening 3,000 catches; the new one opens 15,000 with 215 views and froze for 0.15 to 0.5 s once MapKit was warm, and for up to 2 s on the first map after launch.
- A numbered bubble has a ring split by the rarities inside; each one present gets at least 3% of it, so a single legendary still shows. (Tinting the whole bubble by its rarest catch made 789 catches look legendary; Noah's pick of three options.) Tapping it zooms in at least twice as close, or lists the catches when they are all within 100 m.
- A rarity filter shows exactly that rarity; it used to show it and everything rarer (Noah, 2026-12-31). The last chip reads LEGENDARY in full.
- Pins are plain values read off the main thread (`MapPin`).
- **Stutter on a real phone (Noah, 2026-12-31).** A 90 s recording on his iPhone 16 (906 catches, 544 spots) put the map's own dots and bubbles at about 0.2 s of main-thread work, and Profile, alive under the pushed map, at 11.5 s of 26 s: its body re-ran 308 times and hashed every catch each time (28 ms typical, 101 ms worst). Profile now uses `HangarDerivedStore`, like the Trophies tab, and reads the catches only when one changes. Session replay's once-a-second screenshot (about 22 ms) is unchanged.
- **Taps on a dot or bubble act when the finger lifts.** MapKit's own selection holds each tap 0.5 s in case a second one follows; measured in the simulator, a tap now acts within 10 ms.

## 2026-12-27 — Guardrail gaps, part 2: the catch pipeline's rules have tests ([PR #547](https://github.com/landesbergn/tailspot/pull/547))

- Second of three PRs closing the gaps the 2026-12-26 bug review left open. 31 of its 32 are closed; every new check was seen to fail with its bug put back.
- **Rules moved out of `ContentView`, unchanged, so tests can call them:** which planes a press catches, the lone-plane fallback, the status pill, the plane on the early reveal card (which must not carry the route), bracket placement, the detector verdict per plane, the diagnostics blob, and composing and saving the photo.
- **The real `CatchUploader` is under test.** Its client, its 429 pause and its event sender are parameters now, and the test file's own copy of the upload loop is gone.
- **Fix:** when a catch's own upload and the foreground sweep overlap, both posted the row and both sent `catch_uploaded`. The second no longer sends the event. The cause of a doubled `catch_performed` is still unknown.
- `SourceWiringTests` reads the app's source for four rules that need a camera or a system prompt to run. Renaming a function it names fails it.
- **Found, not fixed, Noah's calls** (a third, the Quintet trophy nobody could earn, is fixed in PR #552): the create-challenge form trusts the handle on the phone, so a user whose handle the server refused is told to claim one with no way to do it there. A tap near the edge can let in a plane that is off the frame.

## 2026-12-27 — Guardrail gaps, part 3: layout checks on live screens ([PR #549](https://github.com/landesbergn/tailspot/pull/549))

- Last of three PRs closing the gaps the 2026-12-26 bug review left open; all 29 of its entries.
- **`HostedScreen.swift`** (tests) hosts a real screen in a phone-sized window and reads every label, frame and button from the VoiceOver tree. On top of it: screens fit an SE and the largest text size, buttons are 44 pt, camera overlays do not cover each other, photos and the map are masked in session replay, a list row shows the total the reveal celebrated, taps go where they should, and a Profile render makes one pass over the Hangar.
- It needs one private symbol to switch the VoiceOver tree on, in the test target only. If a future iOS drops it, these tests fail rather than pass quietly.
- **Moved, nothing visible changed:** the camera's floating layout is now containers in `ARScreenLayout.swift`; the reveal and the Hangar detail build their card with the same function; onboarding's permission rows and its prompts come from one list, so it cannot promise a prompt that never comes.
- Three tests that ended in `#expect(true)` now assert something.
- **Found, not fixed, both only at accessibility text sizes:** the challenge placement disc does not grow with its label ("10th" from the first accessibility size), and "TROPHIES" on the Profile is cut short at the largest.

## 2026-12-27 — Triplet replaces Quintet ([PR #552](https://github.com/landesbergn/tailspot/pull/552))

- Quintet asked for five planes in one frame, but a press catches at most three, so it could not be earned. Analytics show no unlock of it and no press larger than three. Noah's call: a three-plane trophy instead.
- Triplet ("Catch 3 planes in one frame") is secret and gold, like Quintet and Constellation. The roster version goes to 8, so the 26 people who have already caught three at once get it on the first launch after updating.
- A test makes the largest press the camera allows and requires it to earn every one-frame trophy, so a threshold above the cap fails CI.

## 2026-12-27 — Share sheet preview is masked in session replay ([PR #550](https://github.com/landesbergn/tailspot/pull/550))

- The share sheet's preview of the finished card now carries the same session-replay mask as every other view that shows a catch photo.
- New rule `photo-mask`: every `Image(uiImage:)` is masked in the same member, or listed with the reason it cannot show a user's photo.

## 2026-12-27 — Catalog defects: military types, set slots ([PR #548](https://github.com/landesbergn/tailspot/pull/548))

- The whole-catalog checks from PR #542 listed these as known defects; Noah asked for proposals.
- **Types.** Fifteen rows the generator's medium-wake fallback called narrow-body airliners are military (A-40, T-7, GJ-11, Kaan, KF-21, Kizilelma, Lightning, M-17, M-55, MiG 1.44, MQ-25, MQ-4, Su-47, X-47B, WB-57). Ten go from Common to Epic; the Kaan, KF-21, Su-47 and MiG 1.44 go to Legendary like the other current fighters and one-off prototypes; the WB-57 was already Legendary. The X-59 and White Knight Two are no longer airliners, and White Knight Two is Legendary like its successor Stratolaunch.
- None of the fourteen re-tiered military types is in the caught census, so no points should move. The server's new rows were loaded on 2026-12-31 (18 rows, points unchanged).
- **Sets.** Seventeen caught types filled no slot. Fifteen new slots (Cessna 340, XCub, SportCruiser, SportStar, Glasair, Navion, Pitts S-1, Stinson 108, TL-96 Star, Turbine Legend, Ranger R7, Hawker 4000, W-3 Sokół, Bird Dog, and a new "Fokker jets" set holding the 70 / 100); the Onex joins Sonex and the Sportsman joins GlaStar. All have card-back articles. New slots lower the completion percentage of the sets they join.
- The Sportsman's maker reads Glasair, not "New Glastar". Two regional prefixes that matched nothing are gone.
- `generate-type-info.py --only-entries` fetches articles for a few new slots without touching the other records.
- The eleven registry typecodes with no catalog row need none. A read-only look at production (2026-12-27) found no catch under any of them. `SB39` and `KODI` are retired codes for the Gripen and the Kodiak, which have rows under their current codes; `FFLO` and `VFHC` are drones; the other seven cover 19 planes.

## 2026-12-27 — Guardrail gaps, part 1: backend, scripts, lint, website ([PR #546](https://github.com/landesbergn/tailspot/pull/546))

- First of three PRs closing the gaps the 2026-12-26 bug review left open. It closes 36 of its 37; most checks were run on the source from just before the original fix and flag the old line. Skipped: the SwiftUI "publishing during view update" warning, which never appears in the CI log.
- **Backend.** `everyRoute.test.ts` walks the app's own route table: every route needs a rate limiter or a listed reason, and every GET must survive a dropped database connection. It found one that did not (`/v1/admin/registry-review`), now retried. `dbClient.test.ts` pins the pool options and requires one-shot commands to close the pool; three ingest commands never did and now do. Backend tests a PR changes also run as if it were 400 days later.
- **Lint.** Eleven more source rules and seven checks that need more than a pattern (a setting that is written and never read, a view nothing opens, a colour set with no colour, an icon button with no label, motion that ignores Reduce Motion, a test database that is not retained).
- **Scripts.** Both Xcode Cloud hooks are now run in CI on a copy of the project: the build number must be rewritten and the analytics key must arrive. The build-number hook no longer uses the macOS-only form of `sed -i`.
- **CI.** One iOS test over 90 s fails the run (the slowest today is 28 s). A PR that adds a package version with a known vulnerability fails; what is already on `main` stays with Dependabot's private alerts.
- **Website.** Button contrast, the hero photo on short phones and Reduce Motion are checked from the CSS.
- Four test databases that could crash a run at random are now retained.

## 2026-12-27 — 1.3.3 train opened

- 1.3.2 (build 142) is live on the App Store, so its train is closed to new builds. `MARKETING_VERSION` 1.3.2 → 1.3.3 in both config blocks of the app target. Noah's request.
- The weekly recap says "9 catches" where it said "9 planes caught" (Noah), because the number counts a plane once per day. Changed in the Hangar banner, the recap screen, the share image ("I made 9 catches this week") and message, the Profile card and the Monday notification.
- What a player can see in it so far, over 1.3.2: the UI audit ([PR #538](https://github.com/landesbergn/tailspot/pull/538)) and a catch as one plane per day ([PR #539](https://github.com/landesbergn/tailspot/pull/539)).

## 2026-12-26 — Guardrails from the bug history ([PR #542](https://github.com/landesbergn/tailspot/pull/542))

- Noah asked for CI checks that would have prevented past bugs, preferring simple ones (types, lint rules), and to keep going until they cover 90%. The history was read first: 419 distinct bugs from this file, git history and the lesson notes. Scorers then read the tests to say whether the same mistake would fail a pull request today. Before this change 173 would (41%). With it 241 would (58%, or 71% of the 339 a PR check could catch at all). 98 are still open, and 80 cannot be caught by a PR check (field and sensor behaviour, upstream feeds, production operations, taste). **The 90% target is not met.** The ledger and the list of 98 are in `~/code/tailspot_utils/guardrail-audit-2026-12-26/`. Verdicts came from reading tests, not running them, so the totals are about right and a single row is a good guess.
- **Warnings are errors in CI** for the app target (`TAILSPOT_STRICT_WARNINGS=YES`, wired through `Tailspot.xcconfig`; local builds are unchanged). Actor-isolation and deprecation warnings had been cleared by hand at least eight times after an Xcode Cloud archive listed them, and one was the streak-reminder crash (PR #230). Fifteen had crept back; they are fixed here with no behaviour change (default arguments that crossed the main actor now resolve inside the function, two environment values hold a named type in place of a bare closure).
- **`tools/guardrails/check.py`**, on every PR in the Linux job. Source rules keep one place for a job (deleting a catch, talking to PostHog, the replay mask, raw pitch), ban things that broke before (`print`, a nonisolated notification delegate, a hidden back button, system text colours, a fake ADS-B source in the app, retired names in copy), and ratchet patterns that exist in quantity (`try? save()`, fixed font sizes, `@Query` of every catch, paused timelines, a count beside a plural noun, raw error text, and in tests run-loop spins, shared defaults and `#expect(true)`). Config rules cover the project file (iPhone only, build number 1, one marketing version), Info.plist (usage strings, portrait, Game Mode off), the privacy manifest, the shared scheme, secret-shaped text and forbidden paths in tracked files, the workflows (permissions block, pinned actions, numbered macOS image), and the dark lock on the root scene. Sixteen source rules were replayed against the tree before the fix they are named for and fire there; so do the config rules for PRs #87, #317, #514, #189, #141 and #378. Four rules that could not be shown to fire on the original bug were dropped.
- **The backend test database rejects a query production cannot send.** A JS `Date` bound into a raw `sql` template passes on PGlite and throws in postgres.js; that shipped twice (PR #134, PR #288). The check runs in the test database's query logger, so every test is covered. Putting the PR #134 bug back fails 12 leaderboard tests.
- **`contracts/`**: 7 request bodies written by the app's encoders and 27 replies recorded from the real routes, read by `APIContractTests.swift` and `backend/test/contracts.test.ts`. Making a nullable field required on either side turns it red. It found no live mismatch. Not covered: requests with no body, URL paths, error bodies.
- **Catalog invariants** (`tools/test_catalog_invariants.py`, `tools/test_faa_typecode_map.py`, `CatalogSetInvariantsTests.swift`) walk every catalog row and rule. Eleven were replayed and fire on the pre-fix data. They found defects that exist today, listed as exceptions in the tests and not fixed here: 18 non-airliners typed as airliners (14 military or drone types tiered Common), 11 typecodes the registry emits with no catalog row, 17 caught types that fill no set slot, 9 with no card-back article, two regional prefixes that match nothing.
- **`web/tests/container/`** builds the nginx image and checks security headers, caching, invite links per User-Agent and the www redirect. Docker is not on the Mac, so it runs in CI only, where it passed.
- **CI.** Backend tests run on every PR and every push to `main` (they were limited to `backend/**`, so nothing re-ran them on `main` and a phone-side change could not fail the contract test). The catalog step runs every `tools/test_*.py`.
- Not added: a Release-configuration build in CI (one past bug, several macOS-runner minutes per PR); tests for the Xcode Cloud scripts (they use macOS `sed`); a dependency audit gate.

## 2026-12-26 — A catch is a plane on a day ([PR #539](https://github.com/landesbergn/tailspot/pull/539))

- Noah noticed the "planes caught so far" line on tailspot.app had fallen from about 42,000 to about 30,000. Nothing was lost: [PR #529](https://github.com/landesbergn/tailspot/pull/529) had switched every catch count to distinct planes per device.
- His call: a catch is a user + plane + day, everywhere. The same plane on a later day counts again; two records of it on one day count once. This replaces the distinct-plane rule of 2026-12-21.
- Production on 2026-12-26: 43,617 catch records, 43,051 catches by the new rule, 30,447 by the old one.
- Server: one definition in `backend/src/catches/catchDay.ts`, used by the leaderboard, the challenge scorer, the weekly and monthly crown inserts and `/v1/stats`. The day is the observer's solar day (`caught_at` shifted by one hour per 15 degrees of longitude), because the server stores no local day and a UTC date would split a California afternoon at 4 pm. No migration, no response-shape change.
- App: one definition in `Streaks.catchCount`, which uses the frozen day key. The Hangar pill, the camera's Hangar badge, the Profile's Catches stat, the Logbook trophies and the weekly recap use it.
- The Profile's Unique stat and the Airframes trophy track (Collector 25, World Tour 100, Globe Trotter 300) are back: they were removed only because they equalled the catch count, and they no longer do. 1.3.2, live since 2026-12-26, shipped without them, so App Store users get them back with 1.3.3.
- Not changed: points, stored crowns, `GET /v1/catches` `total`, Tailspot Wrapped (it counts planes), and the wide-body, narrow-body, regional, tier and night trophies (they count records).
- Cards follow catches (Noah): the Hangar's Catches list shows one card per plane per day. It used to fold every catch of a plane into one card showing the latest, which is why a Hangar with 858 catch records listed 791 cards. Now the list, its search count and the filter sheet's "Show N catches" match the pill. Deleting a card deletes that day's catch. A set's model page still shows one card per plane.
- The Map's summary panel counts catches the same way (it arrived with PR #538 on the distinct-plane rule). Its "sightings" line still counts pins, one per record.
- On Noah's iPhone 2026-12-27: the Hangar reads 892 where the leaderboard reads 825, because the server half was not deployed yet.
- Merged as 28e35bd0 and deployed 2026-12-27 (API v86, no migration; rollback v85). The website went from 30,826 to 43,499 and Noah's all-time leaderboard count from 825 to 892. Until 1.3.3 ships, App Store users on 1.3.2 see distinct planes in the app and plane-days on the leaderboard.

## 2026-12-27 — The bugs the comment audit found

- **Saved photo bracket.** The bracket burned into a catch photo was the old pinned one (140 pt, 2.5 pt stroke) while the camera shows 110 pt, 3 pt. `PlaneLabel` and `CatchPhotoComposer` now share one pair of constants. The Tailspot Wrapped photo crop is tighter to match (0.19 of the photo's width, was 0.25), so the burned-in corners stay outside it for old and new photos.
- **Heavy Metal** has always counted the A340; its text now says so ("Catch a 747, A380 or A340"). The text moved, not the rule, so nobody loses an earned trophy.
- **Tap to reveal** could accept a plane up to 52.5 km away, but the poll asked for a 50 km box. The box is now 53 km.
- **Streak reminder.** Its background fetch now loads `icao24`, which the weekly count reads, so rows no longer go back to the store one at a time.
- **MetricKit.** `hang_total_s` and `launch_time_ms`, due to go after 1.2.3, are no longer sent; no saved PostHog insight used them. Use the `_v2` fields.
- **Website.** Uncommon and epic use the app's text colours (`#4ECCA3`, `#AB78EA`; epic was pink), pinned by a test. The structured-data rating is rounded to one decimal, 4.8 from 21 ratings, and `web/deploy` compares it that way.
- **Backend test.** The "open challenges, soonest end first" test gave every challenge the same end, so it passed on tie order. Ends now run against creation order and the whole list is checked.

## 2026-12-26 — Docs and comments match the code; Sentry reports lose location ([PR #540](https://github.com/landesbergn/tailspot/pull/540))

- Noah asked for every doc in the repo to be read against the code and each stale line fixed, then the same for code comments. Dated records (this file, `docs/archive/`, eval reports) were left as written.
- **Docs.** `PLAN.md` §2 and §8 describe what is built (no ARKit, anonymous device token, in-process tile cache, adsb.fi with adsb.lol behind it, the FAA / DOC 8643 / tar1090 registry), and §9 entries whose PRs had merged say so. `backend/README.md` documents every registered route and env var. `docs/legal/` mirrors the hosted pages, and `app-privacy-labels.md` matches the privacy manifest. `CONTRIBUTING.md`, the tools, marketing and web READMEs and the GA drafts got path, flag and status fixes.
- **Comments.** About 410 corrected in 186 files, text only. The usual causes: OpenSky named as the current metadata source, wrench-panel controls removed on 2026-12-25, adsb.lol named as the primary feed, types that no longer exist, "not built yet" on things that shipped, and old constants.
- **Hosted pages.** The privacy policy is effective December 27, 2026, with a note at the top: it now covers challenges, the notification token, the phone's direction in a catch record, the handle on analytics, Sentry and Apple push, and per-catch deletion. The attributions page lists adsb.fi as the primary feed and credits plane-alert-db (ODbL), OurAirports and the VRS airline data.
- **Sentry.** Error reports and performance traces no longer carry location. `scrubEvent` already removed the token, the catch `observer` block and SQL parameters; it now also blanks the `/v1/aircraft` box and `/v1/routes` position in the request URL and query string, and the tile coordinates in upstream feed URLs (adsb.fi, adsb.lol, the keyed re-api) wherever breadcrumbs, spans or error text record them. `beforeSendTransaction` runs the same scrub.
- **Privacy §2.** The table said catch coordinates were for validation only and never shared, while §4 said Apple's geocoder gets them. It now names the place-name lookup and collection restore, and says the handle is also used in challenges and analytics.
- **Shipped 2026-12-27.** Backend first (release v85), then the website, since the policy describes the new scrub.

## 2026-12-26 — A Sentry alert can start the cloud triage run ([PR #541](https://github.com/landesbergn/tailspot/pull/541))

- Sentry's free plan notifies by email or by a webhook from an internal integration. The cloud task is started by an HTTP request that needs a bearer token, which Sentry cannot send. The backend now stands between them.
- **Endpoint.** `POST /v1/hooks/sentry` checks Sentry's signature (HMAC-SHA256 of the raw body, constant-time compare) and sends one fire request to the task. It forwards a short summary only (resource, action, issue id, short id, title cut to 300 characters, level, a `sentry.io` link, rule name), never the webhook body.
- **Off until set up.** It needs three Fly secrets: `SENTRY_HOOK_SECRET`, `TRIAGE_FIRE_URL` (must be on `api.anthropic.com`) and `TRIAGE_FIRE_TOKEN`. Until all three are set, and for a missing or wrong signature, it answers the 404 an unknown path gets. 30 requests per 10 minutes per IP; a caller over that gets the same 404, not a 429.
- **What starts a run.** An issue alert (`event_alert`), an issue `created` or `unresolved`, and a metric alert at `critical` or `warning`. Anything else (resolved, assigned, archived, `error`, `comment`, `seer`) is answered `ignored`.
- **Limits.** The same issue is relayed once per 10 minutes, and at most 20 fire requests go out per hour. Both are kept in memory, per machine, so two awake machines can relay one alert twice. That is harmless: the triage task claims each issue in its ledger before working on it.
- **Answers first.** Sentry counts a webhook as failed after 1 second, so the route answers 200 as soon as the checks pass and sends the fire request in the background (8 second timeout). A failed fire request is logged with its status code and the issue is freed, so the next alert for it goes through. Sentry does not see the failure.
- **Body limit.** Once it is on, this route takes up to 1 MB, because an issue alert carries the whole event. Every other route keeps 64 KB, and so does this one while it is off.
- **No loop.** A failed fire request is logged, never reported to Sentry, and the route does not count toward the 5xx-rate alert.
- Going live needs the three secrets, a deploy and the integration on an alert rule; the steps are in `backend/README.md`, "`POST /v1/hooks/sentry`". The API change is additive.
- Tested: 25 new route tests; backend typecheck, lint and the full unit suite pass. The fire request was tried by hand against the real task and started a run.

## 2026-12-25 — UI audit: labels that match what they do, one word per thing, each fact once ([PR #538](https://github.com/landesbergn/tailspot/pull/538))

- Noah asked for an audit of the UI against a public checklist of UI rules (plain text, less decoration, no repeated facts, no layout shift). The findings went to him as before/after mockups in a Claude Design canvas; he marked each fix yes or no there. This is the yes list. Left alone at his call: the steering pill, the tier on plane labels, the Hangar count badge, the Best Catch colour bar, the first-of-type sparkle and the Map's filter chips.
- **Words.** The camera button reads CATCH (it said CAPTURE) and VoiceOver reads the callsign, not the hex id. The camera says "plane" everywhere ("NO PLANES IN VIEW", "NO PLANES NEARBY", "NO PLANES HERE"). The Hangar's top bar says "Hangar"; its empty state is "No catches yet" with an "Open camera" button (it was "Go outside." and "Open AR view"). An uncaught model in Sets says "Catch one to add it to your Hangar."
- **Join a challenge.** The code-entry button is "Find challenge", because it only looks the code up; "Join" is the one button that joins. The heading and explainer are gone and the field has a visible label. After a network failure "Try again" re-runs the lookup.
- **Challenge detail.** On a live challenge the standings come before the invite, and the invite is one row at the foot (code on the left, an outlined "Share invite" on the right). The upcoming card's button also reads "Share invite". The header is unchanged: an earlier pass replaced it with one plain line and Noah asked for the "IN FLIGHT" header and its stats back.
- **Catch card ledger.** A duplicate says so once: one row, "ALREADY IN HANGAR +0", and no stamp on the callsign line. TOTAL shows only when there are two or more lines to add up; a single line is drawn at TOTAL's size. The multi-catch summary uses the same phrase.
- **Leaderboard.** The first frame draws the final layout with placeholder bars, so nothing moves when the board loads. The heading is "18th, 240 pts" and the gap and the reset are two lines; the gap says "pts" too ("10 pts behind @randy98"), so the whole screen uses one short form (Noah's call; VoiceOver still says "points"). The last tab is remembered. A player without a handle gets a "Claim a handle" button that opens the handle sheet there (`handle_claimed` gains the source value `leaderboard`).
- **Onboarding.** The step labels are gone (the progress bar says the same). The permissions step lists the two permissions iOS asks for; motion was listed and never prompted. Back is top-left, so the primary button no longer moves between steps. A second pass on 2026-12-26, from three more mockups Noah commented on: the welcome heading is "Spot the planes overhead" and its body is his two sentences ending "Tap Catch to add them to your Hangar"; both first steps say "Continue" with no arrow; the cyan and magenta glows behind the flow are gone; the two permissions sit in one card with plain icons and no tinted tiles; the handle step has no "HANDLE" or "SUGGESTIONS" labels and no status pill, and the rule under the field turns amber and says what is wrong ("Too short. Use 3 to 20 letters, numbers or underscores."). The permissions heading is "Two permissions to scan the sky" (Noah's wording). The welcome picture is now two of Noah's real catches (an A220 and a Global Express contrail) with the brackets the app drew and the label the camera showed, cross-fading every four seconds; with Reduce Motion on the first one stays. It replaced two plane symbols drawn on a gradient.
- **Profile, Hangar rows, Map.** The Rare+ tile is removed. A catch row keeps its chevron beside the score. The Map's panel reads "9 catches" over "12 sightings over 412 days": a catch is a distinct plane (PR #529) and the pins are sightings. An empty filter says "No catches match this filter", and Profile hides the Map tile when there are no catches.
- **Settings reminders.** Each of the three switches has a line saying what it sends, in place of the section footer. With notifications turned off in iOS the switches stay on screen, greyed out and drawn off, under a notice: "Notifications are off" and a filled "Open iOS Settings" button (it was a quiet "Open Settings" row under dimmed switches). Noah's call, after he turned down a version that hid the switches. The stored choices are untouched and come back when notifications are allowed.
- Tested: the full unit suite on the iOS 26.5 simulator passes except `RevealStallTests.chipsFinishPoppingAfterAStall`, which times out in a full local run ("the bonus round never popped") on unmodified `main` as well, passes when run alone, and is green in CI on `main`. Not yet checked on a phone; every changed screen needs a look there.

## 2026-12-26 — The registry import tries twice to install flyctl

- The daily run of 2026-12-26 failed before the import started: the flyctl install step asks `api.fly.io` for the latest version, got an error with an empty body, and failed in under a second with no message. Nothing was written. A re-run of the same job succeeded.
- The workflow now waits 30 seconds and installs flyctl a second time when the first attempt fails, with a warning on the run. Two failures still fail the job.

## 2026-12-25 — Eval session: record everything the app takes in (Debug only)

- Noah asked for the best design for eval data, "knowing the goal is creating data / replays to improve app and catch performance". The answer was to record raw inputs, so one recording can be replayed against any later change to the catch code. He said yes to building the recorder first and measuring it.
- A record button sits under the wrench on the catch screen in Debug builds: tap to start, tap to stop. While a session runs it is a red "REC 0:42" capsule, so a recording cannot be left on unnoticed (Noah, 2026-12-26). The wrench panel has the same control as a switch.
- The button is the same 44 pt disc as the account button, with a solid red dot. The first version was 32 pt and Noah found it "hard to find / press" (2026-12-31).
- `bin/deploy` no longer stops when the phone log stream cannot start. `bin/log-start` tries Wi-Fi, then the cable, and says why each failed; the deploy warns and carries on, since that capture is optional and never held the app's own logs.
- The stream itself was failing because `bin/log-start` ran an old Intel copy of `idevicesyslog` from `/usr/local/bin` that no longer runs on this Mac. It now uses the Apple Silicon copy and checks the phone is visible before starting.
- From the PR's review: a session cannot start while the previous one is still closing; buffered sensor lines are written to disk every 2 seconds, so a killed session keeps them; a stop caused by leaving the app holds a background task until its files are closed.
- New wrench switch "Eval session". While it is on, one folder (`Documents/eval/<utc>/`) gets: every camera frame as HEVC video with a line per frame giving its capture time, every motion sample, every compass update, every GPS fix, every `/v1/aircraft` reply verbatim, zoom changes, the aim sample of each catch and empty tap, the 1 Hz replay recording, and the app log. All records share one clock.
- When a session stops, the panel shows one line: length, size, size per minute, battery before and after, the hottest the phone got, and dropped frames. That line is the measurement this step exists for. Video is 12 Mbit/s at 1080p for now.
- A session stops itself when the app leaves the foreground or free space falls under 2 GB. "Delete eval recordings" in the panel clears finished sessions. `bin/eval-pull` copies them to the Mac.
- `EvalSession.swift` is wrapped in `#if DEBUG`, and so is each hook in the camera, sensor and network code, so TestFlight and App Store builds contain none of it (Noah, 2026-12-06: his device only).
- Not built yet: the upload to the backend, the Mac replay tool, and a held-out test set. The tripod logger and the aim samples stay as they are until the replay tool can replace them. No session has been recorded on the phone yet, so size, heat and battery are unknown.

## 2026-12-25 — Wrench panel trimmed

- Noah: "a lot there that isn't super necessary or relevant to test these days". He picked what goes. Removed switches: "New catch rule", "Live plane tracking", "Every plane is notable". Removed buttons: "Reset rating prompt", "Reset card peek", "Show almost-there card". Removed sections: the streak tools, cards vs leaderboard, and the nearby aircraft list.
- What is left: the GPS / ADS-B / sensor readouts, the replay recording row, "Fake a catch", and four switches ("Building/tree check", "Plane-in-photo check", "Act like a first-timer", "Tripod recording").
- Switch descriptions cut from an "On: … Off: …" paragraph to one short sentence each (Noah: "way too dense").
- A removed switch could have been left on with no way to turn it off, so a Debug build clears those stored settings once on its next launch (`RetiredDebugSwitches`) and takes the test star off any catch made with "Every plane is notable". The settings themselves still work from a launch argument for Simulator runs.
- [PR #468](https://github.com/landesbergn/tailspot/pull/468) (aim eval) merged 2026-12-25 as b68044e and is on Noah's iPhone. Still no recorded sample or tripod session.

## 2026-12-25 — Docs and website PRs no longer wait for a macOS runner ([PR #535](https://github.com/landesbergn/tailspot/pull/535))

- A PR that changes only `web/` or top-level Markdown has skipped the iOS suite since 2026-11-26, but the step that decided it ran inside the macOS job. So the PR still had to win a macOS runner to run a few seconds of shell. In this month's runner shortage the docs PR [#532](https://github.com/landesbergn/tailspot/pull/532) sat through five 15-minute queue timeouts in a row before a sixth try passed in 21 seconds. Noah said yes to changing it.
- `tests.yml` is now three jobs. **Scope and catalog tests** (Linux) makes the same decision with the same rule and runs the aircraft catalog tests. **iOS suite** (macOS) runs only when the decision says so. **Unit tests** (Linux) is the required check: it runs whatever happened to the other two and is green in two cases only, the suite passed, or the decision was to skip and the suite job was skipped. A failed, cancelled or timed-out job, or a decision job that gave no answer, is red.
- Unchanged: the allowlist and its fail-toward-running rule, the notice and summary on a skip, the full run on every push to `main`, the runner image and Xcode pin, the build caches, and the required check's name. No branch rule was changed.
- A PR that needs the suite still waits for a macOS runner, so the shortage can still cancel those. Re-running the failed jobs re-runs the suite and the required check.
- Tested: the decision and the pass/fail rule were run locally against 11 and 16 cases (docs only, web only, an iOS file moved into `web/`, an empty diff, a bad base commit, a push to `main`; every combination of job results). This PR changes the workflow, so its own run took the full-suite path. Not yet seen on GitHub: the skip path, which the next docs-only PR will be the first to take.

## 2026-12-24 — A cloud session answers registry review lines ([PR #527](https://github.com/landesbergn/tailspot/pull/527))

- Noah asked how the registry upkeep could correct itself through Claude. On 2026-12-21 he picked the middle option: a scheduled Claude session answers the review lines that are not his and merges them; he decides only lines that cross a tier or are on a military or notable airframe. On 2026-12-24 he chose to run it as a cloud session, so his Mac need not be on.
- The import enforces that split for answers nobody read. An answer whose `by` is `claude-auto` is held (ignored, the line stays) on a military or notable airframe, or when it takes theirs across tiers or to or from a type with no tier. Unattended answers count toward the brake's 25 caught planes; a person's still do not.
- `--review-out` marks each line with `owner` (`military`, `notable`, `tier` or null). The report's count table has a row for held answers.
- **Storage.** A cloud session has no database access, so each real import run saves one row in the new table `registry_review_runs` (migration 0018): its counts, the brake's numbers, each answer's outcome, and the review list with evidence for each line (the plane's newest 10 catches with callsign, time cut to the minute, type and tier; its first and last catch; its distinct callsigns). No device id, catch id or location is stored. A refused run saves status `refused`; a run that throws saves a `failed` row saying what went wrong, which stays off GitHub as before; that includes a failed download or a decisions file that does not parse, and a failed statement's values are left out because the re-score binds device ids and catch ids. `--dry-run` and `--plan-only` save nothing. The newest 30 rows are kept, and the newest applied row always. Without migration 0018 the run still works and says the list was not saved. Undo ignores the table.
- **Review of this change** found and fixed: the stored error text could carry device ids; the session's steps would have merged a pull request from a fork with the right branch name (it now checks the repository, the one file, that every added answer is `claude-auto`, and the three checks); a pull request left with a conflict was never closed; answers waiting for the next import were not counted against the brake. A `by` that is nearly `claude-auto` is refused when the file is read.
- **Endpoint.** `GET /v1/admin/registry-review` serves the newest row as `{ run, recent }` to a caller with `Authorization: Bearer <REGISTRY_REVIEW_TOKEN>`. A missing or wrong token gets the same 404 as an unknown path, and so does every request while the secret is unset or shorter than 32 characters. 30 requests per 10 minutes per IP; `Cache-Control: no-store`.
- **The session.** Its standing instructions are `backend/README.md`, "The unattended review": fetch the stored run, stop on a missing, failed or refused run, check its earlier answers against the run's outcomes, finish an earlier pull request, answer at most 10 lines a day from the stored evidence and a second source, open one pull request to the decisions file through the GitHub REST API, merge it when all three checks are green, and report to Noah. The token reaches it as a network secret it cannot read. It never runs an undo and puts no plane, catch or error text on GitHub outside the decisions file.
- The first version, for Noah's Mac, was written in this pull request and removed before it merged: two shell scripts under `backend/tools/` (one to create a read-only database login, one to run a command with it through a proxy). The login was never created.
- Not done yet: migration 0018 is not applied, `REGISTRY_REVIEW_TOKEN` is not set, the backend is not deployed, and the cloud environment and scheduled task do not exist. The steps are in the same README section, "Setup, once, by the owner".

## 2026-12-24 — The bonus round no longer freezes half-faded ([PR #534](https://github.com/landesbergn/tailspot/pull/534))

- Skidplate_73 reported a bonus round showing only its first choice, the rest fading out down the list, with some taps ignored. The screenshot matched a chip pop stopped about 0.1 s in.
- Cause: the reveal pauses its `TimelineView` when its animations finish, and the code relied on that pause drawing one last frame at the current time. It redraws with the last tick's date instead. When the main thread stalled during the 0.6 s pop, the pause arrived before the next tick and the choices stayed where they were. A choice at zero opacity takes no taps. The pause dates from PR #148.
- Fix: once the clocks settle, the card reads the settled time rather than the tick (`revealClockDate`). This covers the split-flap reveal and the bonus count-up too. The multi-catch summary paused the same way and gets the same fix; Tailspot Wrapped was already safe.
- `RevealStallTests` blocks the main thread mid-pop in a live reveal and compares it with one that didn't stall. It fails on the old code (iOS 26.5 and 27.0).
- Not fixed: whatever stalls the main thread at that moment. The reporter has the largest Hangar, which may be why they see it; not measured.

## 2026-12-24 — Tailspot Wrapped ([PR #533](https://github.com/landesbergn/tailspot/pull/533))

- Noah asked for a year in review. The first version (a night sky with a light per plane) was rejected: low-budget graphics, radial charts that confused, a last page nobody would share, an entry people would miss. 3D planes modelled in Blender were tried next and dropped, because the models were not good enough and could not cover a year of 10,000 catches. This version was approved as a playable web prototype first, then rebuilt in SwiftUI `Canvas`.
- **Every page is one thing from flying.** The count painted on a runway, places as passport stamps, the running total as a contrail with the best day marked, a seat map with a seat per day, a cabin window at the busiest hour, airport signs racing for most-caught type, an altimeter climbing past landmarks (Eiffel Tower, Burj Khalifa, Denver, Fuji, Kilimanjaro, Everest, the highest bird), a speed race (a sprinter, a car, a falcon, the fastest train, the speed of sound), the farthest catch drawn to scale, and a boarding pass for the longest route. The planes are the user's own cards and photos, never a drawing of one.
- **Catch of the year.** Up to five suggestions (rarest, closest, biggest and so on), or any plane from a searchable list. "Your rarest" and the rest are only said when they are true of the whole year, including planes that have no photo. The choice is kept for the year. It has its own share picture, and it appears on the last page: the whole year on a bag tag (Noah's pick of five concepts, 2026-12-24, without the barcode it was drawn with), with the count, up to four records and the catch of the year. Both are 1080 × 1920 and go out through the system share sheet.
- **Nothing advances by itself** (Noah). A Next button appears when a page has finished. Tapping the right side goes on early, the left side goes back, swiping down or the X closes. With Reduce Motion the pages are still; VoiceOver reads each page's numbers.
- **Ways in.** 15 December to 31 January. A banner at the top of the camera (Noah, 2026-12-24) is there from the third catch of the year until its X is tapped, whether or not Wrapped has been seen. Wrapped also opens full screen once, at launch or on a return from the background, when nothing else is on top and the year has at least three planes. A tapped invite or notification closes it first. The Hangar and the Profile have a large tile until it is opened and a small one after. The Hangar's can be hidden.
- **Smooth playing** (Noah found the first build glitchy on his phone). Text on the pages is drawn from cached outlines, because `Canvas` snaps letters to whole pixels and they jumped about on anything that moved. Work that used to land in the middle of an animation (making the cards, unpacking pictures, drawing a page for the first time) now happens before the story starts or while a page is at rest. A page stops redrawing once it is still, except the few with drifting clouds. Measured in the Simulator only: with 722 planes, 9 of the 13 pages had no frame longer than 34 ms, and the longest anywhere was 64 ms, on the runway once it had stopped.
- **Pages appear only when the year can fill them:** one plane gives three pages, a full year thirteen. Counts are distinct planes, the rule from PR #529.
- **Photos** are cropped around the plane again when the detector finds it. When it doesn't (a speck or a contrail), the crop stays wide around the saved bracket position, so the plane can be small or hard to see.
- **Times and routes.** A catch stores no time zone, so far from the phone's zone the hour comes from the longitude, plus summer time in the Americas and Europe; it is good to about an hour. Routes longer than any airline flies are treated as bad route data and skipped.
- On the phone only: no server change, no schema change. The year is computed off the main thread.
- Events: `year_wrapped_shown`, `_opened` (`via` launch, camera, hangar or profile), `_banner_closed`, `_dismissed`, `_closed` (furthest page, seconds), `_finished`, `_catch_chosen`, `_share_tapped`, `_shared` (the last two with the page).
- To see it without a camera (Debug, Simulator): `-tailspotWrapped`, with `-tailspotWrappedPlanes 3` for another size; `-uiTestHangar -tailspotWrappedPlanes 312` puts the tile over a seeded Hangar.
- Merged 2026-12-24 (050ce966); the test run on `main` passed. **Xcode Cloud build 141** (1.3.2) succeeded the same day from that commit. Since build 140 it adds Wrapped and nothing else.

## 2026-12-23 — Scoring v17 is live in production; Xcode Cloud build 140

- **The v17 rollout is done**, each step on Noah's go. On 2026-12-22: a full `pg_dump` (`~/code/tailspot_utils/db-snapshots/tailspot_api-2026-12-22-pre-v17.sql.gz`) and a Fly volume snapshot, then the 40 sailplane rows inserted into `typecodes` (2,613 → 2,653; 19 Epic, 16 Rare, 5 Uncommon), then the server deploy (API v83, from `main` at e50e825c). The dump showed production's type table matched the repo's exactly apart from those 40 rows.
- **The rescore ran on 2026-12-23**, from a checkout through `fly proxy`, after a dry run that Noah saw. It wrote 42,270 catches: 8 gained a tier and the other 42,262 only took the v17 stamp. Points went from 766,474 to 766,884 (+410): 4 catches to Rare (+230), 3 to Uncommon (+45), 1 to Epic (+135). They are the 8 catches of 7 planes the tier PR predicted. Every catch is now on v17 and a second dry run finds nothing to change. The before-copy of all 42,270 rows is `~/code/tailspot_utils/rescore-backups/2026-12-22-pre-v17.csv`.
- **Still untiered: 113 catches.** 103 have no typecode at all. The other 10 carry codes that have no table row on purpose: SHIP 4, BALL 2, GLID 2, ULAC 1, ZZZZ 1.
- **The Sailplanes set** ([PR #530](https://github.com/landesbergn/tailspot/pull/530)) was checked by Noah on his iPhone on 2026-12-22 and merged the same day (e50e825c).
- **The distinct-plane catch count** ([PR #529](https://github.com/landesbergn/tailspot/pull/529)): its server half is live (API v84, 2026-12-23). The website counter reads 29,600 against 42,298 catch rows. Builds up to 1.3.1 count rows locally, so their Hangar and Profile numbers can differ from the leaderboard's.
- **Xcode Cloud build 140** (1.3.2) succeeded on 2026-12-23 from `main` at 9547b871. Since build 139 it adds the sailplane tiers ([PR #528](https://github.com/landesbergn/tailspot/pull/528)), the Sailplanes set and trophies (#530) and the distinct-plane catch count (#529).
- **CI:** the test job on `main` for each of those three merges was cancelled after 15 minutes without ever getting a macOS runner, and passed on a re-run. No test failed. `main` was green before the build was cut.

## 2026-12-21 — A catch is a distinct plane ([PR #529](https://github.com/landesbergn/tailspot/pull/529))

- Noah saw "858 catches" in the Hangar's pill and "Show 791 catches" in its filter sheet. The pill counted catch records; the list and the sheet count cards, one per airframe. His rule: a catch is tied to a card, so three catches of one plane are one catch.
- App: the Hangar pill, the camera screen's Hangar badge and the Profile's Catches stat count distinct `icao24`s. The Profile's Unique stat is removed (it would equal Catches). The two new counts are computed in existing `.task(id: catches.count)` blocks, not in a view body.
- Trophies: the Logbook counts distinct planes. The Airframes track (Collector 25, World Tour 100, Globe Trotter 300 and its endless levels) is retired, Noah's pick, because it now matched the Logbook at 25 and 100. Holders lose those three trophies, and a player with repeat catches can drop below a Logbook level. `TrophyProgressInputs.totalCatches` stays the record count: the unlock center uses it to notice a new catch.
- Server: `catches` is `count(distinct icao24)` on the leaderboard, in the challenge scorer and in the weekly and monthly crown inserts, and distinct (device, plane) pairs on `/v1/stats`. Points still sum every row. No migration and no response-shape change. Deployed 2026-12-23 (API v84).
- The weekly recap (banner, share card and reminder push) counts distinct planes in the week.
- Left as they were: the other count trophies still count repeat catches, and stored crowns keep their old counts. Known gaps from the PR review, not fixed: the restore prompt and a challenge row's expanded catch log still show catch rows; Logbook earned dates keep the old rule; a Logbook level lost and earned back gets no unlock card; builds up to 1.3.1 count rows locally, so they will disagree with the server's numbers once it deploys.

## 2026-12-21 — A Sailplanes set and sailplane trophies ([PR #530](https://github.com/landesbergn/tailspot/pull/530))

- Noah asked for a set and a trophy for gliders, then chose both trophy shapes on offer. App only: no server change, no new scoring version.
- **Set.** A new family, Sailplanes, with 15 slots that cover the 40 sailplane codes from the tier change plus ICAO's two generic glider designators (GLID, GLIM). Slots match by typecode only, because "Discus", "Nimbus" and "Arcus" are words other makers use. A slot that holds several models (ASW 24 / ASW 28, the DG line, Duo Discus / Arcus) takes its tier from its commonest model. The old "Sailplane" slot in Sport & classics, which matched GLID alone, moved here as "Other sailplane" and keeps its id. Noah's three catches fill ASW 20, ASW 24 / ASW 28 and Ventus.
- **Card backs.** `CardSetEntry.groupedTypecodes` is new: other models that share a slot. They fill it like `exactTypecodes`, but each keeps its own card-back record, so an ASW 28 shows the ASW 28 article and photo, not the ASW 24's. All 26 grouped codes have a record. Two slots have an article but no photo that passes the licence check (Ventus, and the DG slot, whose article is the maker's).
- **Trophies.** Silent Flight is a secret feat for the first sailplane, like Whirlybird. Sailplanes is a three-level track for 5, 15 and 30 different sailplanes (distinct airframes). The ladder starts at 5 because the first glider is Silent Flight's, and its track stays off the Trophies tab, the chases and the "almost there" cards until that first catch (`TrophyTrack.hiddenUntilStarted`): a visible "0 of 5 sailplanes" would give the secret away. A sailplane is a typecode in the set, or an airframe broadcasting the glider emitter category (B1). Roster version 6 → 7, so anyone who already qualifies gets the unlock card on first launch of the build that carries it.
- `tools/generate-type-info.py` gained `--only-family <id>` (resolve one family and merge it into the existing file, leaving every other record untouched) and `TYPECODE_OVERRIDES` (hand-picked articles for the typecode pass). Only the sailplane records were added: 14 entries and 26 typecodes.
- The ladder's thresholds (5 / 15 / 30) and the hidden-until-first-catch rule were Claude's picks; Noah saw them in the review doc and kept them as built (2026-12-21). He checked the set on his iPhone on 2026-12-22 and it merged that day.

## 2026-12-21 — Sailplanes get a tier ([PR #528](https://github.com/landesbergn/tailspot/pull/528))

- Noah caught three gliders on 2026-12-20 (N20QS, an ASW-20C; N24TY, an ASW-24B; N88FD, a Ventus bT) and all three cards said Common. None had a tier at all. DOC 8643 lists no gliders, so the type table had no row for the codes the registry gives them (AS20, AS24, VENT), and a catch of a type with no row scores the unknown 10 and shows Common. In production 83 registry typecodes (54,365 planes) have no row. They account for 18 of 41,077 catches, 10 of them sailplanes.
- Noah's call: tier sailplanes with the existing GA fleet rule. The generator now adds 40 sailplane codes itself (`SAILPLANES` in `tools/generate-aircraft-types.py`), each a GA row with a display name and the presence tier: 5 Uncommon (ASW 20, ASW 27, Discus, G 103 Twin Astir, Ventus), 16 Rare (ASW 24, ASK 21, Duo Discus and others with 10 to 99 US planes) and 19 Epic (fewer than 10 US planes each). The table goes from 2,613 to 2,653 rows and no existing row changes. Scoring version 16 → 17.
- Evidence: the fleet and caught counts of those 40 codes were read again from production on 2026-12-21, counting US-registered planes only. The 2026-11-01 counts were two to five times higher (Ventus 636, now 173) because the registry import has since re-typed most of those planes, many of them to the generic GLID. No other row of the two CSVs was touched.
- Left out: the generic buckets GLID (3,412 US planes, 2 caught) and GLIM. A row would replace a catch's own make and model ("Glaser-Dirks DG 300") with the bucket's name, so they still score as unknown. Also out: balloons, airships and ultralights (BALL, SHIP, ULAC), and sailplane codes with no US plane, which the rule would call Common anyway.
- Known limits: the tier follows how the registry files a plane. The one Ventus 3E filed alone under VNTE is Epic while the 173 under VENT are Uncommon. Noah was asked and keeps those Epics as the rule gives them. DG1T holds 23 DG-800Bs beside the DG-1000s, so its row is named "DG 1000 / DG 800B". A sailplane catch does not fill the Sets "Sailplane" slot, which still matches GLID only.
- The table was not regenerated from ICAO. The live list has drifted from the committed file (4 designators added, 2 removed, 2 renamed), so only the 40 rows were added, exactly as the generator emits them.
- The production rollout (40 new `typecodes` rows, a server deploy, then the rescore) was finished on 2026-12-23: see the entry of that date. 8 catches of 7 planes gained a tier (the three from 2026-12-20, a DG1T caught twice, an LS8, a G 103 and an AS 33 Es).

## 2026-12-20 — The daily registry import opens no issue

- Noah does not want the review list tracked in public GitHub issues, even as a count. The workflow no longer opens one: the issue step, its text file and the `issues: write` permission are gone, and #524 is closed. The number of open lines is the "Review list" row of each run's summary. The steps to list the lines moved into the runbook ("Answering the review list").

## 2026-12-20 — The registry review issue says what to do (superseded the same day)

- Noah found issue #524 unhelpful: it gave a count and one command. The issue the daily import opens now explains what the lines are, that nothing breaks if they wait, and the steps to answer them, both through Claude and by hand. Its text is `.github/registry-review-issue.md`; #524 was rewritten with it.
- [PR #523](https://github.com/landesbergn/tailspot/pull/523) merged 2026-12-20 (046a31eb); the daily schedule is live.

## 2026-12-19 — Review answers applied in production; the registry import runs daily

- Production, on Noah's go: snapshot (`tailspot_api-2026-12-19-pre-0017.sql.gz`, 40,488 catches), then migration 0017 through the tracked migrate path (journal 17 → 18).
- Dry run from the PR #522 branch, rolled back: 425 rows, 208 caught planes re-typed, 508 catches re-scored (+518 points), 16 planes changing tier, which are the 16 tier-crossing answers Noah approved. No answer went stale. The points transaction was open 2.2 s and nothing waited on a lock.
- Applied from `main` at c057f965 after [PR #522](https://github.com/landesbergn/tailspot/pull/522) merged: run `da50a30b-c591-4748-8ec8-5db236244649`, the same numbers as the dry run, 0 rows skipped, 53 first-of-type flags granted and 24 cleared, 36 review lines left. Afterwards the database log showed only timed checkpoints, the API answered, and Sentry had no new backend issue. This is the first run with a catch log, so its undo restores catches exactly; undo was not exercised in production.
- 2026-12-20: one manual run of the workflow on the branch passed (Actions run 50672201853, import run `38464ba1-84b9-4015-bff6-c5a411a3e820`): 0 writes, 37 review lines, issue #524 opened with the count only. A Fly deploy token scoped to `tailspot-db` is enough for the proxy; it expires 2027-12-20.
- Correction to the entry below: the brake counts planes the fixed rules move, not planes moved by review answers, so this run would not have been refused without `--allow-large`.
- The daily schedule in `registry-import.yml` is on (06:23 UTC). It reads two repository secrets Noah added on 2026-12-20, `REGISTRY_IMPORT_DATABASE_URL` and `FLY_REGISTRY_IMPORT_TOKEN`; the existing `FLY_API_TOKEN` is the web preview's deploy token, which cannot reach the database and is read by pull-request runs, so the import has its own. The repository is public, so the production run keeps the report off GitHub: the job summary shows only the count tables, no artifact is uploaded, and a run with review lines opens one issue titled "Registry review list" (the number of lines, no plane) unless one is already open.

## 2026-12-19 — The owner's 24 registry review lines answered

- The 24 review lines the runbook reserves for the owner (the answer moves a caught plane across a tier, or the plane is military or notable) are answered in `backend/data/registry-review-decisions.json`, by Noah, as recommended from the FAA file and the catches' dates and callsigns. 18 take the other source: 10 move up a tier (Air Canada A220s stored as light aircraft, Gulfstreams stored as older models), 6 move down (a helicopter or small jet entry where the FAA now has a Cirrus, a Cessna 172 or a 737 MAX 8) and 2 are notable planes in the same tier. 6 keep ours: four military planes, a notable G700 and a Kenn Borek turbine DC-3.
- 311 of the 347 lines are now answered. 36 stay open, among them the military 62-4129 (stored KC-135, tar1090 says RC-135), which has no second source.
- Tiers were read from the app's bundled type table, not production's `typecodes`; the next import's dry run shows the real points effect before anything is written.

## 2026-12-19 — Registry review lines answered

- The import's review list had never been read in full: the report prints the first 100 lines. `registry:import` takes `--review-out <file>` and writes every line as JSON, each with its ready-to-edit decision; it works with `--plan-only`.
- A read-only plan against production (no transaction, no locks, nothing written) listed 347 review lines on 776 catches and 217 planned writes. One more read-only query fetched the first and last catch date and the callsigns of those 347 planes.
- 287 lines are answered in `backend/data/registry-review-decisions.json`, each with its evidence in `reason`. 190 take the other source: 138 Challenger 350s stored as 300s (FAA serial in the 350 range, airframe registered under that number before our first catch), 36 variants the FAA files under an older model's code (TBM 900 and 850, Falcon 8X, Citation M2, Learjet 40 and 75, the two JSX ATR 42-600s, one Baron), 7 US planes whose number the FAA now has on another aircraft, registered before every catch, 8 non-US planes caught on airline flights our stored type cannot fly, and one dated change (N724AM, a Global Express caught in July; the number went to a Global 7500 on 2026-12-10). 97 keep ours, where tar1090 is stale or coarser than the FAA model (E175s listed as E170, 737 MAX as 737-800, the Jazz CRJ705s as CRJ700).
- Not answered here. 24 lines go to Noah under the runbook's rule (the answer moves a caught plane across a tier, or the plane is military or notable); each has a recommendation in a local file. 36 have no second source yet: twelve Challenger 350s whose registration date is later than our first catch (the number may have been on an older airframe that day), WestJet marks that may have passed from retired 737-600s to MAX 8s, small Canadian aircraft with no airline callsign, a Citation M2 that neither source types correctly, and a Baron whose FAA type is itself wrong.
- Two faults the decisions file cannot fix, left for the type-system design: the import has a serial rule only for the Challenger 350, so the other serial-only variants are answered plane by plane; and the FAA lookup types Beech 95-55 Barons as the Travel Air (BE95).
- Nothing was written to production. The answers apply on the next import, which still waits for migration 0017 (Noah's go, snapshot first). About 190 caught planes change type in that run, more than the brake's 25, so it needs its dry run read and `--allow-large`.

## 2026-12-19 — Registry undo puts catches back exactly (migration 0017)

- The open item from the first import: `registry:undo` restored the registry exactly but re-derived first-of-type flags, so catch scores came back 385 points off on the first production run's undo dry run.
- The import's re-score now logs every catch it writes in the new `registry_catch_log` (migration 0017): the catch's type, tier, points, scoring version, press size and flag, before and after, in the same transaction as the write. A dry run leaves no log.
- Undo puts `before` back on each logged catch that is still as the run left it. A logged catch that changed after the run, and a catch of one of the run's planes uploaded after it, are re-scored against the restored registry with their flags left alone (`rescoreCatches` takes `catchIds` for this). The report counts each kind. Undo's statement count still does not grow with the run.
- Each run leaves a marker row in the log, so a run that wrote no catch is told apart from a run made before the log. A run with no marker, or any run on a database without the table, is undone the old way (refreeze re-score). Both points came from the PR's code review. That includes the first production run, so its undo is still 385 points off; exact scores for that one come from the pre-run dump.
- Tests: a catch frozen with a flag, score and version no re-score would derive returns to exactly that; a changed-since and an uploaded-since catch are re-scored while every other catch is exact; a run without a log behaves as before. Backend suite: 1,188 tests pass. Without the table the import refuses at the start, before any write.
- **Not applied to production.** Migration 0017 (one new table, nothing reads it but the import and undo) must be applied before the next import, with a snapshot first; that is Noah's go. Until then do not run `registry:import` from this code against production.

## 2026-12-19 — 1.3.1 live; post-release check; detector model loads off the main thread ([PR #518](https://github.com/landesbergn/tailspot/pull/518))

- 1.3.1 (build 138) has been live since 2026-12-16; Noah reported the approval on 2026-12-19. Tag `v1.3.1` pushed at `787923f8`.
- Post-release check, three days in (PostHog, Sentry, the App Store lookup; App Store Connect's own Crashes page was not opened): 35 people on 1.3.1 against 24 still on 1.3.0 over the last three days; 1,116 of 1,120 catches kept; no feed error shown; nothing new in Sentry since 2026-12-16; rating 4.75 from 20. Only three real new installs started on 1.3.1 (plus three App Review phones in Cupertino) and one of them caught a plane, so the first-catch funnel cannot be read yet.
- The two biggest Hangars. P40E: no hang and no kill in 2 days and 30 opens on 1.3.1. Skidplate_73: the kills while the app was in use (6 in 8 days and 914 opens on 1.3.0) have not come back in 3 days and 269 opens, but three other kills did: a launch watchdog kill on 2026-12-19, a "failed to terminate gracefully after 5 s" and a SIGSEGV with no frames.
- The launch kill, symbolicated against build 138's Xcode Cloud archive: the main thread was in `AirplaneDetector.init()`, the CoreML model load, reached from `ContentView`'s `@StateObject` `VisualConfirmationPipeline()`. Every launch loaded the model on the main thread before the camera screen existed, and `CatchPhotoSnapper` then loaded a second copy at the first catch.
- Fix: one detector, `AirplaneDetector.shared`, loaded once on first use. The pipeline starts that load in a background task when it is built and asks for the detector only on its detection queue; the snapper uses the same instance, so a catch pressed before the load finishes waits for it off the main thread and still gets its snap. Because both callers now share one model, `AirplaneDetector` runs one prediction at a time behind a lock (found in the PR's code review). The unused `isAvailable` is gone. `DetectorLoadOffMainTests` pins that building the pipeline asks for the detector once, off the main thread.
- Seen once, on one phone, so how common the launch kill is is not known. The other two kills have no readable cause and are not addressed. Ships in 1.3.2, whose train opened the same day ([PR #517](https://github.com/landesbergn/tailspot/pull/517)).
- Merged as 8fe24213 on green CI after Noah checked it on his iPhone (`bin/deploy`; installed binary checked for the change's symbols). `main`'s own run was green, then Xcode Cloud build 139 (1.3.2) was cut from 8fe24213 and succeeded. It carries only this change over 1.3.1.
## 2026-12-19 — 1.3.2 train opened

- 1.3.1 (build 138) has been live on the App Store since 2026-12-16 (iTunes lookup; Noah reported the approval 2026-12-19), so its train is closed to new builds. Tag `v1.3.1` pushed at `787923f8`. `MARKETING_VERSION` 1.3.1 → 1.3.2 in both config blocks of the app target.
- Noah's request. The first 1.3.2 build is Xcode Cloud run 139 (8fe24213, succeeded 2026-12-19).

## 2026-12-16 — 1.3.1 prepared and submitted to App Review (build 138)

- Noah asked to prepare 1.3.1 for general release. State found: 1.3.0 (build 129) is live; `main` is at `787923f8` with a green test run; Xcode Cloud build 138 was cut from it and has been with the external TestFlight group since 2026-12-15; no 1.3.1 version exists in App Store Connect yet.
- The listing doc got a 1.3.1 entry: draft What's New, promo text, tester notes, the privacy and screenshot re-checks (no change to either) and the soak numbers.
- Claude created the 1.3.1 version in App Store Connect as a draft at Noah's request (build 138, draft What's New). Noah rewrote the What's New and submitted the same day: waiting for review, release after approval, no phased release.
- `docs/ga/appstore-listing.md` is no longer tracked: Noah's call, it is gitignored from this change and lives as a local file. Its history stays in git.
- Soak is thin: four people across builds 136 to 138, two of whom made the 31 catches, no crash, one 1.1 s hang on a fresh install. Nobody with a Hangar in the thousands has run a 1.3.1 build.
- Found while checking the live version: the two biggest collections are being killed by the iOS watchdog on return to the foreground (`metrickit_crash`, 0x8BADF00D, 10 s; in 30 days 13 for Skidplate_73 on 1.3.0 and 26 for P40E on 1.2.6). The docs had this as hangs and stutter only. 1.3.1 carries the off-main launch and foreground work ([PR #474](https://github.com/landesbergn/tailspot/pull/474)) and the Hangar scrolling fix ([PR #475](https://github.com/landesbergn/tailspot/pull/475)); whether they end the kills is not known until those two players run it.
- Measured the one new whole-Hangar pass in 1.3.1 at size: `firstReconcileOfTenThousandCatchesNeverHoldsTheMainThread` (new, in `ServerScoreTests`) runs the first server-score pass over 10,000 uploaded catches with the main context holding every row. Debug, iPhone 17 simulator, three runs alone: about 3.8 s in all, in 51 main-thread pieces of 70 to 95 ms. The test fails if the pass stops being chunked or a typical piece passes 500 ms; it judges the median because, run beside the launch-budget suite, the heartbeat also recorded that suite's 3.4 s hold. Not covered: the screen redraws each of the 50 saves causes.
- Tags pushed for releases that had none: `v1.2.3` (40a30e2b), `v1.2.4` (588c37d7), `v1.2.6` (ce310859), `v1.3.0` (ad4707d4). 1.2.5 is left untagged; its shipped build's commit is not recorded.
- Backend, noted in passing: Sentry shows adsb.fi answering HTTP 429 twice since 2026-12-16 00:16 UTC (BROKEN-DARKNESS-5055-Y). Not looked into here.
- After it is live: tag `v1.3.1` at `787923f8`, then the post-release checks in CONTRIBUTING.md.

## 2026-12-15 — Opt out of iOS Game Mode ([PR #514](https://github.com/landesbergn/tailspot/pull/514))

- Noah and a few other users reported "Game mode enabled" on opening the app, covering the camera feed. It is iOS Game Mode, which iOS turns on for apps it treats as games; the App Store listing is in Games. Nothing in the app asked for it.
- `Info.plist` now sets `GCSupportsGameMode` (iOS 18+) and `LSSupportsGameMode` (iOS 26+) to false.
- Not done: checked on a phone. A Debug install may not show the banner at all if iOS goes by the App Store category, so TestFlight may be the first real check. Why it started recently is unknown.

## 2026-12-15 — Photo share image: tail number, points and place ([PR #512](https://github.com/landesbergn/tailspot/pull/512))

- Noah asked for the tail number and the point value on the photo share image, then the place. He picked layout N from fifteen mocked on a design canvas, after asking for the three things to read as separate pieces: the catch, the place and the score.
- The catch: the tag's second line is now "OPERATOR · TAIL" (operator grey and truncating, tail white and never cut). The tier moved out of it.
- The place: `Catch.placeName` in caps in a pill centred at the top (5.3% down; 14% down on the story size, under Instagram's account row). A long name is cut with an ellipsis inside the side margins. No place yet, no pill.
- The score: a round seal in the tier colour on the tag's top-right corner, tier name over "+500" (the card's own total: base plus bonuses, or the server's number). Noah dropped "PTS" and asked for a larger tier name.
- The seal hangs from the type name's last line, so a two-line name grows the tag up around it and the seal stays at one height on the canvas (`CatchSharePhotoLayout.sealRise`). The seal takes a quarter of the name's width, so a mid-length name ("BOEING 737 MAX 8") drops from 6.2 to 5.0 units to stay on one line before it wraps.
- `CardPlane` gained `registration` and `placeName`. The reveal's share sheet reads the place off the saved row, because the reverse geocode lands after the reveal's snapshot is built.
- The plane target on the 4:5 size moved from 40% to 37% down (the story size was already there). Review found the seal covering the bracket's bottom-right corner on about 1 in 10 of the 252 real catches at 40%; at 37% it is 1 of 252 and the whole bracket still shows on 98%.
- Tests: `CatchSharePhotoTests` pins the seal's height for one-line, shrunk and two-line names on both sizes, a five-digit total, the pill's position on both sizes, its absence without a place, and a very long place name. The same tests and renders were run on iPhone 17e, iPhone Air, iPhone 18 Pro Max and iPad mini simulators; the image is a fixed 1080 px canvas and came out the same on all four.
- Not done: seen on a real phone, or posted to Instagram to check the story pill against the real account row.
- Merged as cf570539 on green CI; `main`'s own run was green, then Xcode Cloud build 137 (1.3.1) was cut from it and succeeded. Since build 136 it carries this change, the ATR 42 tier and label changes ([PR #504](https://github.com/landesbergn/tailspot/pull/504)) and the D328 / DA50 / TAIL categorization batch ([PR #489](https://github.com/landesbergn/tailspot/pull/489)).

## 2026-12-14 — ATR 42 family to Uncommon, JSX and DA40 labels ([PR #504](https://github.com/landesbergn/tailspot/pull/504))

- Noah asked whether two Common cards were right: a JSX ATR 42-600 (callsign XE1196) and a Diamond DA40. The DA40 stays Common. The ATR 42 family (AT43, AT44, AT45, AT46) moves to Uncommon, Noah's call: about 200 fly worldwide against roughly 1,000 ATR 72s, and in the US only JSX's few 42-600s carry passengers. The ATR 72 stays Common. Pinned in the generator overrides, the catalog and the `fatr42` Sets slot. Scoring version 15 → 16.
- The ATR's card said "Private". JSX broadcast its 2-letter IATA code (XE1196), and the operator label only knew 3-letter designators. `Airlines.byIATA` is a curated list (one entry, XE → JSX), not a full IATA table, because two letters and digits is also a registration in many countries (HL1234, YV1234).
- The DA40 was named "DA-40 Katana". The Katana is the DA20; the generator's shortest-name rule picked the wrong ICAO row. Pinned to "DA-40 Star".
- Left as it is: the title "ATR ATR-42-600" repeats the make. All seven ATR types are named that way on purpose (the AT76 override), so changing it is its own decision.
- Merged as b59c8711. Rollout: five `typecodes` rows updated in production 2026-12-14 (AT43 to AT46 → uncommon, DA40 model; the live rows matched the repo, so no full `ingest:doc8643`), server deployed as API v81, `/healthz` and `/readyz` ok. Rescore applied 2026-12-15: 80 catches Common → Uncommon, 680,335 → 681,265 points (+930), 37,740 rows written, every catch now on v16 (this also cleared the restamp owed from v15). Before-copy kept outside the repo.
- Incident, 2026-12-15 15:37 to 15:47 UTC: a repeat `--dry-run` over `fly ssh console` hung API machine 1781232eb65d89 until it was restarted. Cause: memory. The machine has 256 MB and no swap; available memory went from 79 MB to 5 MB within minutes and load from 0 to 4, with no out-of-memory kill. Loading `dist/catches/rescore.js` costs about 90 MB before any row is read (measured locally), so a targeted `--icao24` run would not have fitted either. Earlier rescores worked because each ran seconds after a deploy restarted the server. Only one API machine normally runs, so for about 30 seconds (until Fly started the standby) no machine was healthy; the logs show two requests that never completed and no 5xx. Sentry was not checked for that window.
- From now on the rescore runs from a checkout through `fly proxy` (`backend/README.md`, "Running the rescore against production"). Through the proxy the dry run took 2 s and the apply 7 s.

## 2026-12-14 — Registry import rests between its bulk-write batches (backend)

- Why: the first production import caused one failed device sign-up, which the first-run entry below does not record. Sentry BROKEN-DARKNESS-5055-X: `POST /v1/devices`, "canceling statement due to statement timeout", 2026-12-14 05:37:44 UTC, one occurrence. The run wrote 334,000 registry rows in 146 s (05:21 to 05:26 UTC) and a full-size undo dry run rewrote them and rolled back (to 05:30). The database log then shows back-to-back checkpoints from 05:22 to 05:39 UTC ("checkpoints are occurring too frequently"). A streak-forgiveness read was cancelled in the same millisecond as the sign-up, and a best-effort registry upsert from the feed timed out at 05:29:24. No lock was involved, so the lock watcher saw nothing. Normal from 05:44 UTC; sign-ups carried on (5 devices created in the next two and a half minutes).
- `src/registry/pace.ts`: the no-points part now rests between batches, for three times the batch's own duration (30 s at most), plus 20 s whenever Postgres has started a write-volume checkpoint since the last batch (`pg_stat_checkpointer.num_requested`; where that view cannot be read only the duration rule applies). No rest after the last batch, so a daily run of one or two batches is not slowed; a first-run-sized run takes at least four times as long, and longer while checkpoints are firing. The report's result carries the time rested and the checkpoints seen; the CLI prints them. `--no-pace` turns it off for a throwaway database.
- Not paced: the points transaction (a few thousand rows) and the undo (one statement per kind in one transaction). The README now says not to rehearse a full-size undo straight after a large import, and to watch the database log and Sentry, not only locks.
- Tests: `test/registryPace.test.ts` (12). Not exercised against production: the checkpoint rule has only run against injected readings.

## 2026-12-14 — Weekly and monthly boards end at midnight Eastern (backend)

- Why: Noah asked for the contests to end at midnight ET. They ended at midnight UTC, which is Sunday 7 PM Eastern (4 PM Pacific), in the middle of the US evening.
- `backend/src/identity/windows.ts`: a week starts Monday 00:00 `America/New_York` and a month on the 1st 00:00, following daylight saving (two weeks a year are 167 or 169 hours). No timezone library: midnight Eastern is whichever of 04:00 and 05:00 UTC reads as hour 0 of that date through `Intl.DateTimeFormat`.
- Changeover: the week of Monday 2026-12-14 and December 2026, and everything before them, keep their 00:00 UTC start. Each period ends where the next starts, so those two run five hours long (to 05:00 UTC on Dec 21 and Jan 1). Champions already decided are untouched, and a never-decided old week is still decided on its UTC bounds.
- Functions renamed without the `Utc` suffix (`weekStart`, `nextWeekStart`, `previousWeekStart`, `monthStart`, `nextMonthStart`, `previousMonthStart`, `periodKey`); the route and both decide-on-read loops step with them, not with 7-day arithmetic.
- No app change and no migration: the app's countdown and "resets Jan 1" read `resetsAt`, the weekly recap derives the week's Monday from `resetsAt` in UTC (04:00 or 05:00 UTC is still that Monday), and `week_start` / `month_start` stay the Monday and the 1st.
- Tests: `test/windows.test.ts` rewritten (UTC periods unchanged, the changeover hour by hour, winter, summer, both daylight-saving weeks, year wraps) and a new `test/leaderboardEasternWindows.route.test.ts` (the changeover week and month end to end, a summer week, a backfill across the change).
- Merged as e79c27bd ([PR #506](https://github.com/landesbergn/tailspot/pull/506)) and deployed the same day (API v80), before the first changed boundary. Live check: `window=week` `resetsAt` 2026-12-21T05:00:00.000Z, `window=month` 2027-01-01T05:00:00.000Z, standings and last week's champion unchanged.
- Known side effect: east of about UTC+4 the Monday 9 AM weekly recap opens before the board closes and shows no rank until it does (1 PM in Bali). The app compares the server's last closed week with the recap's local week; nothing on the server fixes it.

## 2026-12-14 — Backup-feed alert names the real fault (backend)

- Why: on 2026-12-14 adsb.fi was down from about 14:50 to 15:05 UTC (requests timed out, then HTTP 521). The backup served everything, but the Sentry warning said "adsb.fi is slow (no answer in 2 s)". Each request to a dead primary reports twice, "slow" when the hedge starts and the real error a few seconds later, and the alert used whichever report crossed the five-minute line, which is usually the hedge.
- `SustainedFallbackAlerter` now remembers the last error that was not a hedge starting and reports that one. It forgets it when the primary next serves, so a primary that is only slow still reads as slow. It also forgets it once a hedge has gone 30 s with no failure after it: a primary that answers late loses the race to the backup and nothing reports that, so without this an old 521 would stay in the title while the feed was only slow.
- Merged as 866ceac1 and deployed 2026-12-14 (API v79). `/healthz` and `/readyz` ok after the deploy. Not yet seen in Sentry: it shows at the next backup-feed spell.

## 2026-12-13 — First registry import applied to production (run `517542a9-9e1d-4649-a604-06515c98cdb6`)

- Noah's go, after two clean dry runs. Run from commit 286daff8 (the code of PRs #501 and #502) through `fly proxy`, with a watcher that would stop it on a lock waiter or a points transaction open for more than 60 s. A dump was taken just before (`~/code/tailspot_utils/db-snapshots/tailspot_api-2026-12-13-pre-import.sql.gz`, and the catches table alone as `catches-pre-import-2026-12-13.copy.gz`), plus a volume snapshot.
- Written: 334,243 registry rows (10,871 inserted, 308,513 filled, 12,731 corrected, 2,128 changed with a new dated entry). The no-points part (331,143 rows) took 146 s in short batches. The points transaction (3,100 rows, the re-score of 3,667 catches of 972 caught planes) was open for 4.8 s. No session waited on a lock at any check. Points over those catches 41,533 → 44,047 (+2,514); first-of-type flags 165 granted, 47 cleared. 119 planes changed tier, 8 of them down (N212NB, UH1 → B212, epic → uncommon, 6 catches of one player, −470; seven Citabrias CH7B → CH7A, −100 in all).
- Checked after: `/healthz` and the leaderboard 200; `rescore --all --dry-run` on the server read 0 changed (667,959 → 667,959); 334,243 change-log lines, 2,128 history rows, 319,586 serials stored.
- Left for review, nothing written: 337 review lines (149 Challenger 300/350 by serial, 110 FAA against tar1090, 57 non-US type differences, 21 FAA model changes) and 206 caught US planes whose identity is unproven. "Points if theirs" was measured for the first 200 lines (the cap).
- Undo, tried as a dry run against this run: 78.5 s in one transaction, no conflicts, the registry put back exactly (10,871 deleted, 321,244 fields, 2,128 changes). **Its re-score is not the exact inverse for first-of-type flags**: it read −2,899 points where the run gave +2,514. The undo re-derives the flags by the one rule (earliest catch of the pair), and some flags frozen at upload before the run did not follow that rule, so it would grant 49 and clear 155 where the exact inverse is 47 and 165. An exact restore of catch scores is the catches copy from the pre-run dump. To fix: have the import log each re-scored catch's previous projection so undo restores it instead of re-deriving.
- `REGISTRY_FEED_TYPES=1` set on `tailspot-api` afterwards (Noah's go; `fly secrets set`, release v78). Before: all 2,613 typecodes the server knows are in the app's bundled list, and the registry types outside it are the generic designators the feed also uses (GND, GLID, ULAC, BALL). After: the first 8 stamp passes skipped none, took 12 ms median and 33 ms at most, and feed response times were unchanged (cold 1.10 s mean, cached 0.04 s, as before). Turn it off with `fly secrets unset REGISTRY_FEED_TYPES -a tailspot-api`.
- The app half ([PR #498](https://github.com/landesbergn/tailspot/pull/498)) merged as ecd962d2 at Noah's instruction, installed on his phone with `bin/deploy` (binary checked for the change's symbols) and Xcode Cloud build 136 (1.3.1) cut from it: SUCCEEDED. Not field-checked on the phone yet when the build was cut.
- Not done: the version restamp (`npm run rescore`) has not run (33,371 catches still carry scoring version 14, same points); the app PR #498 is open; the daily schedule is off (no secrets yet).

## 2026-12-13 — Cards follow the server ([PR #498](https://github.com/landesbergn/tailspot/pull/498), iOS half)

- Why: a card's type, tier and points were computed on the phone (type from the live feed at the press, tier from the bundled table, bonuses from the phone's own Hangar), while the leaderboard is computed on the server from its registry. Noah's N901DM card said "Piper PA-46-500TP Meridian, Uncommon, +30"; the server scored a piston PA-46, Common, 15.
- Noah's rules: the server's registry is the one answer for a plane's type, and a card can lose points. The points on a device's cards must add up to its leaderboard points.
- New optional `Catch` fields (additive): `serverTypecode`, `serverRarity`, `serverPoints`, `serverFirstOfType`, `serverGuessCorrect`, `serverPressSize`, `serverSyncedAt`, plus a one-time audit copy of what the phone recorded (`phoneTypecode`, `phoneModel`, `phoneManufacturer`).
- One write funnel, `Catch.applyServerScore` (ServerScore.swift), fed by the upload reply, a Hangar restore, and a new reconcile pass. When the server's typecode differs, the row's typecode, model and manufacturer are rewritten from the bundled table for the server's typecode, so names, Hangar groups, sets, trophies and the type collection all follow the server. If the bundled table lacks the server's code (an older app), the row keeps its current names and stored type until the reconcile fills names from the list's typecode join; nothing is blanked. The original stored type is kept too (`phoneAircraftType`). A nil server typecode leaves the phone's type alone (the server has no answer), but the tier and points are still the server's.
- `Catch.resolvedRarity` returns the server's tier once it has answered. Card points come from `PointsLedger`: the total is the server's, and the breakdown lines (base, first of type, multi-catch, notable, guess) come from the server's flags and are fitted to that total. A line that can't be made to add up is left out; if nothing fits, only the total shows. Several bonuses are always equal (25%: double catch, type guess, route guess; 50%: triple, notable, first of type), so the fit keeps the lines the server confirmed and drops first a multi-catch line that rests only on the phone's press count (the server's reply for the first row of a press says 1). The Hangar detail card now also shows a guess line when the server paid one (it never did before, so its total could not match).
- Reconcile (`ServerScoreReconcileManager`): pages `GET /v1/catches` (500 per page) on foreground at most once a day, once after each app update, and at the next foreground after an upload reply shows a multi-catch press (the server raises the earlier rows of a press when the later ones land) or a guess re-credit is applied. The request is taken at the start of a pass, so one made while a pass pages survives it. It matches rows by `serverUuid` and never creates, deletes or re-uploads anything, and it skips rows that have no `serverUuid`. The diff runs on a background context and the writes land on main in chunks of 200. On any error, 429 included, it stops quietly and waits 15 minutes before it tries again. It reports `server_score_synced` (server_total, changed, type_changed, points_delta).
- The reveal at catch time is unchanged (phone-computed). When the reply lands, the stored card settles to the server's values with no notice.
- Wrench panel (Debug): a CARDS VS LEADERBOARD line with the sum of the card points for uploaded catches (`CardPointsSync.uploadedTotal`), this device's all-time leaderboard points, and a button that runs the reconcile now.
- `GET /v1/catches` gains `pressSize` per catch on the server side; the client decodes the `pressSize` key when present and otherwise keeps the phone's press size, which the ledger fit treats as unconfirmed.
- Visible change, also for catches the server has not answered yet (offline, upload pending): the Hangar detail card and the share cards now show the guess, multi-catch and notable lines the Hangar row already counted, so their TOTAL there can be higher than before. They now agree with the Hangar row.
- Tests: `ServerScoreTests` (reply saved, fallback, names follow the server typecode, ledger fit including a tier drop, reconcile by uuid, schedule, N901DM end to end) and a visual pass, `ServerScoreSnapshotTests`. Renders: `~/code/tailspot_utils/registry-audit-2026-12-12/cards-follow-server/`.

## 2026-12-13 — Registry undo works at the size of the first run ([PR #502](https://github.com/landesbergn/tailspot/pull/502))

- Why: undo walked the change log one line at a time inside one transaction, three or more queries a line. The first production run logs about 334,000 lines, so its undo was not usable through a proxy, and an apply without a working undo is not recoverable quickly.
- `undoRun` is set-based: lock the run's rows, judge every line in one query (same checks, same order, same messages), then one statement per kind of line (insert, field write, change, back-date) joined to `registry_change_log` in the database, the undo's own log lines in one insert, and the re-score of the caught planes whose type moved. Still one transaction, all or nothing. The report keeps the first 1,000 conflicts and counts them all (`conflictsTotal`); `lockedMs` and the progress lines say how long the transaction was open. A run with two lines for one plane is refused (the import writes each plane once).
- `src/tools/registry-import-roundtrip.ts` and a new step in the registry-import workflow's PR job: apply the import to the throwaway Postgres (now version 17, as production), undo it, and fail unless the registry, its history and every catch's score are as before. This is the only place the raw SQL of the import, re-score and undo runs through postgres.js against a real server before production.
- Tests (`test/registryUndo.test.ts`): 3,600 lines put back exactly with the same statement count as 15; each of the five refusals, writing nothing; an unknown run, an undo run, a run undone twice; a full fixture run with caught planes restored to the catch; a back-date undone.
- Production, same day: PR #501 merged. The import dry run completed against production: the points transaction was open for 3.1 s (11 minutes and stopped before #501), no session waited on a lock, nothing written. It would write 334,243 rows, re-score 3,665 catches of 972 caught planes (41,513 → 44,027 points) and leave 337 review lines. Not applied.

## 2026-12-13 — Registry import: bulk re-score, plan-only mode, locks held for the writes only (branch `registry/import-fast-rescore`)

- Why: the first production dry run of the import was stopped after 11 minutes with its points transaction still open. The re-score sent one query per catch and per plane, and the run went through `fly proxy`, so every query paid a network round trip while about 900 registry rows stayed locked. Nothing was written and no other session was ever blocked, but the apply would have held the same locks for as long. The tests ran on an in-process database, where a query costs nothing.
- `rescoreCatches` resolves types in memory from bulk reads (history rows, current `registry` typecodes, rarities; 1,000 keys a query) and writes with `UPDATE ... FROM (VALUES ...)`, 500 rows a statement. The rule is `resolveRarity`'s, through the shared `finishResolution`; the arithmetic is the canonical scorer's, through the new pure `scoreResolved` (`scoreCatch` is now `resolveRarity` then `scoreResolved`). A targeted run counts presses for its rows' devices only.
- The import measures the review lines ("Points if theirs") after the points transaction has ended, on a dry run too, so report-only work never holds the run's locks. On a dry run they are measured against the registry as it is; the report says so.
- The run's own changes (rules 3b, 4a), all dated at the transaction's start, are written 500 rows a statement (`batchChange`: one statement ends the current rows into `registry_history` and overwrites them, with `changeEntry`'s refusals applied row by row). `--plan-only` against production on 2026-12-13 counted 2,125 changes in the points transaction; one at a time that was some 17,000 queries inside it.
- Known and NOT fixed here: `registry:undo` still works one change-log line at a time in one transaction. Undoing the first run (about 334,000 lines) that way is not practical through a proxy. It has to be batched before the first apply.
- `npm run registry:import -- --plan-only`: reads and counts, opens no transaction. The import prints each stage with the elapsed time on stderr, including how long the points transaction was open.
- Tests (`test/rescoreBulk.test.ts`): the query count of a re-score is the same for 4 planes as for 400 (targeted with the refreeze, default and `all`, dry run and apply); the bulk resolver agrees with `scoreCatch` for a current row, an ended entry, a missing row, an unknown typecode and a Legendary airframe; no `FOR UPDATE` after the points transaction ends; plan-only sends only SELECTs.
- Production on 2026-12-13: database dumped and volume snapshot taken, migrations 0015 and 0016 applied, backend v77 deployed, `rescore --all --dry-run` read 665,193 → 665,193 with 0 changed. The import has not run; the version restamp (`npm run rescore`) has not run.

## 2026-12-13 — Daily registry import: corrections automatic, changes dated, a review list for the rest (branch `registry/daily-import`, not yet a PR)

- Why: the registry is only as current as the last full `ingest:faa`, which overwrites every US row (it would blank types on hundreds of caught planes) and cannot tell a correction from a change. Noah's rules (2026-12-13): a correction is applied and re-scores past catches automatically, up or down; a change is never applied to the past; where the job cannot prove which, for a caught plane, it writes nothing and lists the line for review.
- `npm run registry:import`: downloads the FAA file and tar1090-db, plans every plane with a pure planner (`src/registry/importPlan.ts`, rules 1 to 5 in backend/README.md, "Daily registry import"), applies the plan in two parts under one run id: first the writes that cannot move points (serial, name and registration writes; inserts and type writes of uncaught planes) in short batched transactions, then ONE all-or-nothing points transaction with the type writes on caught planes, the changes, the decisions, their change-log lines and one targeted `rescoreCatches({ icao24s, refreezeFirstOfType: true })`. US planes are matched by serial number (stored from the first run on); other planes by registration.
- Safety: the dry run counts the no-points part and runs the points transaction rolled back, so it reports exact points and first-of-type moves; a brake refuses a run that would move points on more than 25 caught planes (any type write on a caught plane, fills and inserts included, plus caught changes) or write more than 2,000 rows unless `--allow-large`; a failed or truncated download writes nothing and exits non-zero; only the points rows are re-read `FOR UPDATE`, and any row that changed since the plan, or a plane caught since the plan that was planned as uncaught, is skipped for the next run. Changes are dated at the points transaction's start; catches of a changed hex at or after it are re-scored. Review-line points effects are measured after the commit, one savepoint per line, in a transaction that is always rolled back (at most 200, the report says when capped).
- Identity: a caught US plane with no stored serial whose FAA model names differ from ours (or none stored) is "identity unproven": no serial or names are written (only a missing registration, and a type for a typeless plane), a type difference is a review line, and without one the report counts it. A type difference that only a serial rule makes (Challenger 300/350) goes to review even with equal names. A new FAA serial still wins over a decision in force (the decision is reported stale). A hex on two MASTER.txt rows is ambiguous and left alone. A decision's `changeDate` must carry `Z` or an offset.
- Audit and undo: migration 0016 adds `registry_change_log` (one line per written row, before and after). `npm run registry:undo -- --run <id> [--dry-run]` restores a run and re-scores, refusing if any row changed after it.
- Review decisions live in `backend/data/registry-review-decisions.json` (seeded empty), changed by pull request: `keep_ours`, `take_theirs`, `take_theirs_as_change` with a `changeDate` (which can back-date a change the import already recorded). A decision applies only while its signature (our and their registration and type) matches; a stale one brings its line back.
- `rescoreCatches` and `loadHistory` accept a transaction handle; `entries.ts` gains `backdateChange`. `ingest:faa` now refuses a non-empty registry without `--force` and carries the serial on every row.
- `.github/workflows/registry-import.yml`: pull requests run the import end to end as a dry run against a throwaway Postgres with a fixture registry and fixture sources; the production run is `workflow_dispatch` only, needs secrets `REGISTRY_IMPORT_DATABASE_URL` and `FLY_API_TOKEN` (not created), and opens or replaces one "Registry review list" issue. The daily schedule is in the file, commented out.
- Sanity runs of the planner on the real files (FAA 2026-12-11, tar1090-db 2026-12-13), no database: an empty registry gives 599,274 inserts (319,962 FAA, 279,312 tar1090). A synthetic registry built from the FAA file under the old lookup gives 8,727 type corrections (3c, same FAA model), 66,537 type fills, 319,962 serials stored for the first time, 279,312 tar1090 inserts; 11,662 planes where tar1090 disagrees with the FAA type, 9,785 of them covered by the drift files. With the audit's 1,046 caught US planes as the caught set: 898 caught planes corrected in the points transaction, 160 review lines (148 serial-rule Challenger lines, 12 3f), 598,228 rows in the no-points part, 0 identity unproven (the synthetic registry takes its names from the FAA file, so this case cannot show; the real registry's count comes with the first dry run), 0 ambiguous FAA hexes.
- Review fixes (2026-12-13): the two-part apply, the identity-unproven guard, the serial-rule review, the brake count, the serial check under decisions, ambiguous FAA hexes, the plan-to-apply race, zoned `changeDate`, and the workflow's proxy check, issue-size cut and report artifact.
- Not applied to prod. Order: snapshot, migration 0015, deploy, `rescore --all --dry-run` Δ 0, migration 0016, `registry:import --dry-run --allow-large` reviewed by Noah, then apply with `--allow-large` (runbook in backend/README.md).

## 2026-12-13 — Feed types come from the registry, behind a switch ([PR #497](https://github.com/landesbergn/tailspot/pull/497))

- Why: the phone shows a caught plane's type from `GET /v1/aircraft`, which carries the outside network's community type. The server scores the same catch from its own `registry` table, so a card and the leaderboard could disagree. Decision: the registry is the one answer.
- With `REGISTRY_FEED_TYPES=1`, each fresh upstream snapshot has its `typecode` and `registration` replaced by the registry's value wherever the registry has a non-null one (`src/registry/feedStamp.ts`). Anything the registry lacks passes through and is still saved into the registry by the enrich sink, which sees the feed's original values. Old apps follow with no change. The wire shape is the same; `category` is not type-derived and is left alone.
- One batched query per upstream fetch, inside the single flight, capped at 250 ms. A DB error or timeout serves the snapshot unstamped with one warning a minute; at most one lookup runs at a time and a failure pauses lookups for 30 s, so a slow database cannot fill the shared connection pool. Cache hits do no DB work. Each fetch logs `position feed registry stamp` counts (seen, replaced, filled, unchanged) so the feed-versus-registry disagreement can be watched.
- Off by default and byte-for-byte unchanged when off. It must not be turned on until the registry backlog fix (the 2026-12-12 audit's wrong types) is applied in production, or those types go onto cards.

## 2026-12-12 — Tap a lit plane to skip it ([PR #482](https://github.com/landesbergn/tailspot/pull/482))

- A tester could not keep tree-covered planes out of a multi-catch, and neither could Noah. Nothing could take a plane out of a press: tapping a lit plane was a deliberate no-op (decision D7 of the frame-is-the-catch plan), and a stray tap could add a plane with no undo.
- Noah saw four options as mockups on real screens (Claude Design canvas "Multi-catch: keeping a plane out") and picked the before-the-shutter one. D7 is reopened and replaced; the plan doc records the decision and what was not built.
- Tap inside a lit plane's bracket and it is skipped: grey brackets, struck callsign, SKIPPED, and the ×N badge drops. Tap it again and it is back. With more than three planes in view, the next one steps up into the free slot. One plane left is a single catch; none left greys the button.
- A plane you tapped in can be tapped out again: a promoted faint plane goes back to faint, a rescued hidden plane back to hidden.
- A skip lasts while the plane is on screen plus 15 seconds, and all skips clear after a catch. Taking a plane out needs a tap within 70 pt of its label; a near miss still does nothing.
- VoiceOver: a lit or skipped label is a button that makes the same flip.
- New events: `plane_label_tap` (with `outcome`, including the taps that still do nothing) and `catch_press_with_skips`.
- Frame catch rule only. Nothing changes after the shutter: removing a caught plane is still a Hangar delete. No SwiftData or server change.

## 2026-12-13 — Dated registry entries: corrections re-type past catches, changes never do (scoring v15) ([PR #496](https://github.com/landesbergn/tailspot/pull/496))

- Why: the registry had one undated row per hex, and every rescore re-read it, so a hex or registration that moved to another aircraft (c013c3 / C-FHMO: Bell 206, then an Air Canada A220) would re-type every past catch of it. Noah's rule (2026-12-13): a correction (same aircraft, wrong data, e.g. N901DM stored as `PA46`, really a `P46T`) re-scores past catches, up or down; a change never does.
- Schema (migration 0015, additive): `registry` gains `serial` and `valid_from` (both nullable); new table `registry_history` holds ended entries with `valid_from` / `valid_to` and `ended_reason`. `registry` stays the current entry, so every existing reader is unchanged.
- Scoring: `resolveRarity(icao24, at)` uses the entry that covered the catch's own `caughtAt` (one query, as before). Upload, the type-guess check, press reconcile, guess re-credit and rescore all pass the catch time; `GET /v1/catches` returns the registration that covered each catch. `CURRENT_SCORING_VERSION` 15; with `registry_history` empty the v14→v15 rescore is a zero-delta (tested).
- `src/registry/entries.ts`: `correctEntry` (edit in place, no history) and `changeEntry` (move the current entry to history at `at`, refuse overlapping periods and a future `at`, `at` may be back-dated).
- Rescore: `--icao24` / `--icao24-file` re-score every catch of the given hexes; `--refreeze-first-of-type` (corrections only) puts each first-of-type flag in scope on the earliest catch of its (device, type) at or after the first flagged catch in the table, grouping every catch by its re-derived type. Re-runnable: a second run changes nothing. The dry run lists each move, its points, and any other-hex catch rewritten with its re-derived type. The default and `--all` rescore still never recompute a flag.
- FAA and fill-missing upserts never blank `serial` or touch `valid_from`. The daily importer that decides correction vs change is separate work.
- Not applied to prod. Order when it is: snapshot the DB, migration 0015, deploy, then `rescore --all --dry-run` must show Δ 0.

## 2026-12-13 — Registry types: 737 MAX and five other variants split from their families, and a weekly drift check

- Noah, after the Air Force One row turned out to be typed B742: are other registry rows stale? An audit of all 15,888 caught airframes against tar1090-db found 1,457 type disagreements, 272 of them tier-changing. Nothing has been applied to production. (The code fix first went up as PR #490, closed unmerged for unrelated reasons; this round carries it over.)
- 737 MAX typed as 737 NG (806 caught airframes, 3,285 catches): ours. The FAA files the MAX as `737-7`, `737-8`, `737-8200`, `737-9`, `737-10` with no customer code, and the map builder's rule `^737[\s-]*8` matched them. Fixed with end-anchored MAX rules ahead of the NG ones.
- Five more families checked against the FAA model string: T206H/TU206/TP206 → T206, T182/T182T → C82S and TR182 → C82T, PA-46-500TP/600TP/701TP → P46T/M600/M700, A36TC/B36TC → BT36. Left alone because tar1090 is the wrong one: `172R` is the 1996-on fixed-gear Skyhawk, `182T`/`182S`/`182R` are normally aspirated model letters, U206 is not a turbo.
- Challenger 300 vs 350 (148 caught): one FAA model code, `BD-100-1A10`. The serial number tells them apart (20501 and up is CL35), so the ingest applies that (`refineTypecodeBySerial`).
- The map was regenerated from the FAA file dated 2026-12-11. Ten Hughes 369 codes that had fallen out when the type was renamed in `AircraftTypes.json` have a family rule again; nine new codes and a second Challenger code came along. `typecodeMap.test.ts` pins the committed map for every code touched.
- New: `npm run registry:drift` finds the next mistake of this kind without the production database. It computes our type for every US plane in the FAA file (the same function the ingest calls), looks up tar1090-db's type for the same hex, groups by FAA model code and reports each code where tar1090's majority (at least 80% of at least 5 typed planes) differs from ours. Disagreements where tar1090 is the wrong one are in `backend/data/registry-drift-accepted.json` with a reason, and come back if either side's type for the code changes. Code in `backend/src/registry/`; the FAA download helper moved to `backend/src/ingest/faaDownload.ts` and the report table helpers to `backend/src/reportText.ts`, both shared with the notable refresh.
- `.github/workflows/registry-drift.yml`: weekly, opens or replaces one "Registry lookup drift" issue while there is a new finding or a baseline line, and closes it when both are empty. On pull requests that touch the map, its build script, the data files, `src/registry/**` or `src/ingest/faa.ts` it runs as a dry run and fails on a new wrong-type finding.
- The check splits what it finds. **Wrong type** (our map gives a type, tar1090's 80% majority is another) is the mistake and fails the pull-request check unless the code is in `data/registry-drift-accepted.json` (decided: we are right, with the evidence) or `data/registry-drift-baseline.json` (undecided, with why). **Unmapped** (our map gives nothing) is a gap, since the daily import fills the type from tar1090 per plane; it is counted and the 30 biggest listed, and never fails. A code in both files is an error. The weekly issue lists new findings first, then the baseline, and closes when both are empty.
- Triage of the 105 wrong-type codes the first run found (FAA file 2026-12-11, tar1090-db 2026-12-13), decided from DOC 8643, the FAA characteristics table (`tools/data/faa_aircraft_characteristics.xlsx`) and ACFTREF engine and seat columns, never from tar1090's majority alone: 36 are ours and fixed, 28 are accepted with the evidence (25 where we were already right and 3 after a fix, so 105 codes in all; the accepted file now has 44 lines), and 44 are not proven and sit in the baseline with the reason. 1,487 unmapped codes (31,015 planes) are gaps.
- Fixed in the map (36 codes, 3,207 planes): Champion/Bellanca/American Champion 7ECA, 7AC and 7BCM to CH7A; Mooney M20R to M20P (the Ovation is not turbo); PA-28RT-201T to P28U and PA-31T1 to PAY1 (DOC names both); Cessna 501 to C501, 551 to C551, T240 to C240; Beech F90 to BE9T and 58TC to B58T; EMB-145XR to E45X and EMB-135BJ to E35L; Bell 212 to B212; Maule M-4, M-5, M-6 to M4, M5, M6 and M-7-420 to M7T (they were all M7); Taylorcraft DC-65 to TAYD; Aero Commander 680FL to AC6L; Lancair LC-40-550FG to COL3; 777-2xxLR (customer codes carry letters: -2DZLR, -2FBLR) to B77L, the Maule 420 turboprops (M-7-420, MX-7-420) to M7T and Columbia-badged LC40 to COL3; the Maule MT-7-420 and MXT-7-420 stay as they were because ACFTREF files them as reciprocating and turboshaft. Each has a spot check in the build script and a line in `test/typecodeMap.test.ts`.
- Left in the baseline (44): Cessna 525 (one FAA model holds CJ1 and CJ2), the 65-A90 King Air lineage, the Bellanca 14 and Aeronca 65-T families, Cessna 207 and T337G, the other 7-series Champions (7EC, 7FC, 7KCAB, 7CCM, 7DC, 7HC, 7ACA), Mooney M20S/L/V, PA-28-201T, PA-32RT-300 and 301T, DCO-65, AT-301, LC42-550FG, UH-1N, 680FL(P) and the Taurus.
- Seen and left alone: the stale mictronics and adsb.lol rows and the untyped airframes from the audit, which need a guarded delta against prod (see PROPOSAL.md).
- Write-up with the per-group evidence and delta files: `~/code/tailspot_utils/registry-audit-2026-12-12/proposal-2026-12-13/PROPOSAL.md`.

## 2026-12-12 — The interim Air Force One is a 747-8, and it fills the VC-25 slot ([PR #487](https://github.com/landesbergn/tailspot/pull/487))

- Noah checked Planespotters: `af83f3` is the ex-Qatari 747-8 (MSN 37075), now the "VC-25B Bridge", in service as Air Force One since 2026-07-01. tar1090-db, hexdb and plane-alert-db all say B748. Our registry row said B742, from an adsb.lol import on 2026-10-10 that was never refreshed.
- Prod: the registry row is now B748 (source `manual`), and a full rescore restamped the two catches' typecode (2 rows, Δ 0 points). Their frozen first-of-type flags are unchanged.
- App: the Military set's "Boeing VC-25 (Air Force One)" slot now fills for the three presidential airframes by hex (`CardSetEntry.airframes`), since one is a 747-8 no model token would match. Its description no longer says all three are 747-200s. The set and trophy de-duplication keep a listed airframe's key separate from an ordinary plane of the same type.
- The serial is 25-3300 in some sources and 25-33000 in others; left as is.
- Merged 2026-12-13 and on TestFlight in 1.3.1 Xcode Cloud run 134 (40666e9), which also carries the bracket-snap changes (#480, #485). Not yet checked on a phone.
- Audit of every caught airframe's type against tar1090-db (15,888 airframes): 1,457 disagree. 799 are 737 MAX 8/9s our FAA map types as 737-800/900 (3,261 catches, same tier); 272 airframes (538 catches) differ in tier; 91 come from the mictronics and adsb.lol imports, mostly re-registered Canadian marks and reassigned hexes. Upstream is not always right (it calls Horizon E175s E195s), so nothing was changed. Files: `~/code/tailspot_utils/registry-audit-2026-12-12/`.


## 2026-12-12 — Bracket snap: contrail stage and zoom reach ([PR #485](https://github.com/landesbergn/tailspot/pull/485))

- Noah: two catches "had fast but inaccurate bracket snapping" (UAL1970, an A319 at 6.9 km; AIH2821, a 747 at FL353 with a long contrail). The plane was plainly visible in both photos and the bracket sat a third of the frame away.
- What the rows say: both are `snapOutcome: fallback`. Neither stage answered, so the bracket was drawn on the compass prediction. It was fast because there was nothing to do.
- UAL1970: the plane was 273 ref px from the prediction and the speck stage's pick radius is 180 (`speckReason: too_far`). The compass was about 7° off, which is normal; at 2.14x zoom the same angle is 2.14 times as many pixels. The radii never accounted for zoom.
- AIH2821: the compass was about 20° off (456 ref px at 1.17x), and the plane was the tip of a contrail. The speck stage drops a streak by design (`speckReason: no_candidate`), and the plane is under the detector's size floor.
- Fix 1, `ContrailFinder`: finds a long, thin, straight, bright trail on open sky and snaps to the plane's end of it (the end still in view, or the brighter and narrower end). Runs only for a target at or above 7,000 m, after the detector and the standard speck search found nothing. Reach is 450 ref px at 1x, scaled by zoom up to 3x.
- Fix 2, zoom reach: when everything else found nothing and the zoom is 1.15x or more, the speck search runs once more with both radii multiplied by the zoom (capped at 3x). The wider window takes in cars and walls, so this pass also requires the blob's background to be at least 60% as bright as the window's bright level.
- Stage order is detector, speck, contrail, zoom reach, each only when the ones before found nothing. Catches that snapped before snap the same way now. Only detector snaps count for the L4 gate, as before.
- Check on the 770 photos pulled 2026-12-10, replayed through a command-line build of the Swift code: the contrail stage answered on 7 of 91 high-altitude catches, all seven on the plane, and on none of the other 84. Without the altitude gate it fires on road stripes, lens flare and roof edges (32 false ends on about 650 low-altitude photos), so the gate stays. The zoom reach added 10 answers on 105 zoomed catches. Noah marked them on 2026-12-12: 7 right, 1 wrong, 2 he couldn't tell. The wrong one (a Global Express at 27 km, 2.5x zoom) is a bright dot 300 px from a prediction that sat on the plane's own short contrail, too short for the contrail stage. That is 7 of 8 judged, against 63 of 68 for the standard speck stage in November, so the zoom reach ships as is.
- Cost: both new stages run only on catches that would otherwise fall back. The whole fallback path took a median 114 ms a photo on the Mac (max 480 ms). The zoom reach scans a large window: the replay process peaked at 211 MB on the UAL1970 photo. Not measured on the phone.
- Telemetry: `catch_photo_snap` gains `source` values `contrail` and `speck_zoom`, plus `contrail_reason` and `zoom`. `catch_photo_snap` also gains `speck_zoom_reason`. The diagnostics blob gains `contrailReason` and `speckZoomReason`; `snapStage` can now be `contrail` or `speck_zoom`.
- The two catches on Noah's phone were repaired: the old bracket painted out and redrawn on the plane, and the crop focus moved through `DebugFocusHeal` (Debug builds only: reads `Documents/focus-heal.json` once at Hangar open). Originals are kept in `~/code/tailspot_utils/snap-tuning-2026-11/heal-2026-12-12/originals/`.
- Code review of the PR found five things, fixed before merge: a trail whose plane had left the frame could put the bracket on its faded tail end (the end in view must now be at least 70% as bright as the trail); the contrail window did not grow with the zoom the way its reach did; a second contrail out of reach could still veto the answer (fixing this is what took the replay from 5 answers to 7); the heal file was deleted even when it matched no catch; and the zoom reach left no reason in the diagnostics.
- Tests: `SnapReachTests` (contrail decision rules, zoom reach, stage order, the heal file).
- Seen and left alone: the detector's fine ring covers about 286 of its 300 ref px, so a plane near the edge of the radius is clipped by the last tile; that is the other reason UAL1970 was missed.
## 2026-12-12 — Air Force Two is Legendary, by callsign (scoring v14) ([PR #483](https://github.com/landesbergn/tailspot/pull/483))

- Noah asked whether Air Force Two had the same treatment as Air Force One. It did not, and it cannot be done by airframe: AF2 is whichever plane carries the Vice President. His call: go by callsign.
- A catch whose own callsign is exactly `AF1` or `AF2` is Legendary whatever plane flew it. Server: `scoreCatch` now takes the catch's callsign and `isLegendaryCallsign` (`backend/src/catches/legendaryAirframes.ts`) lifts the tier; upload, rescore, press reconcile and guess re-credit all pass it. App: `AircraftNaming.rarity(forTypecode:icao24:callsign:)` on the catch card, reveal and Hangar. One canonical list, `legendary-callsigns.json`, pinned by parity tests on both sides.
- Only the tier changes, as with Air Force One: typecode and first-of-type are untouched, other bonuses scale with the Legendary base. The live label before a catch still shows the type's tier.
- Also notable by callsign (Noah: "AF2 should also be notable"). A plane flying as AF1 or AF2 carries the notable flag on the live feed, named "Air Force One" or "Air Force Two", and a claimed upload is confirmed by callsign (`backend/src/notable/callsigns.ts`). Server only; the app already reads the flag from the feed. Going forward only, so past catches are not flagged.
- Merged, deployed and rescored the same day. The rescore changed no points: no one had caught AF2, and the two AF1 catches were already Legendary. The Legendary card is in 1.3.1 TestFlight build run 133 (30b0795), which also carries the launch fix (#474). Not yet seen against a real AF2 flight.

## 2026-12-12 — Route quiz: only ask when the plane agrees with the filing ([PR #477](https://github.com/landesbergn/tailspot/pull/477))

- A tester reported the "where's it coming from / headed?" quiz sometimes has faulty data; Noah has seen it too. The only free route data (adsb.lol's standing data) is keyed by callsign with no flight date, so it returns whatever that callsign was last filed for. The July gates only asked whether the plane was near the filing's corridor, and the app quizzed on any route it had.
- PostHog, 4 weeks to 2026-12-12: about 2,400 rounds shown a month. Players are right about 75% of the time by the app's own verdict, but the server paid the bonus on only 59 to 65% of uploaded guesses, so roughly one answered round in six showed a bonus that was never paid.
- Backend: every route now carries `confidence` ("high" or "low") from `assessRoute` in `adsblolRoutes.ts`, which compares the filing with the plane itself. Enroute, the ground track must point within 60° of the filed destination (catches a callsign filed A → B flying B → A). Within 60 km of an endpoint, climb or descent is checked: climbing next to the filed destination or descending next to the filed origin is low. Past 20 km from the origin the track must have turned toward the destination (catches a stale filing that only shares the departure hub). Cruising altitude over an endpoint, more than 100 km beyond an endpoint, missing airport coordinates, or nothing to check a direction with are all low.
- The gates that withhold a route are unchanged, so cards and older app versions see the same routes as before. `confidence`, `filing`, `check` and the check's margins are additive fields on `route` in `/v1/aircraft` and `/v1/routes`.
- The feed normalizer now passes the vertical rate through (`verticalRateMps`, additive), and `/v1/routes` accepts `alt` and `vrate`.
- The upload re-check resolves with the catch's recorded plane position (and track and vertical rate when the app sends them). It used to resolve the bare callsign, so every guess on a multi-leg filing scored wrong on the server. A guess is accepted against either endpoint of any leg the position allows.
- A catch-time route lookup that lands while the poll's own lookup for the same callsign is in flight now waits for it. It used to answer "no route", which skipped the quiz in the window where the route arrives one poll late.
- Server log: one "route guess verdict" line per route guess, and a warning "route guess verdict mismatch" when the app's verdict (new optional `guess.localCorrect`, never scored) differs. The July game-layer plan promised this log; it had not been built.
- App: the quiz runs only when the route's confidence is not "low". A missing field (older server) behaves as before. The route still shows on the card.
- App: wrong options never come from the same metro (within 80 km, or the same city name) as the correct answer or the route's other endpoint. The distance weighting used to favour LGA as a wrong answer against JFK.
- Telemetry: `guess_round_shown` and `guess_round_answered` carry `route_source` (feed or catch_time_resolve), `route_filing`, `route_confidence`, `route_check`, the check's margins, `asked_endpoint`, `asked_icao`, `callsign` and both endpoints. New `guess_round_suppressed` counts rounds the confidence gate declined (fired before the cadence roll, so about two in three would have been rounds). `catch_uploaded` gains `guess_local_correct` and `guess_verdict_mismatch`.
- Code review (medium) found five things; three fixed: a lookup waiting on one already in flight is capped at 2 s (it could have sat behind two upstream timeouts), the re-check widens to several legs only when the upload carried no track, and the verdict log is written once per fresh catch, not on replays (now tested). Left as is: the enroute track check can mark a wide arrival pattern 60 to 100 km out as low; `guess_round_suppressed` by `route_check` will show how often.
- Backtest, 13 minutes of live traffic around 12 hubs: 163 flights seen landing or taking off give the true airport for one end. Of 853 samples with a route shown, the filed airport was wrong on 8.6%; among those the gate still calls confident it is wrong on 3.0%, for 7.2% of rounds dropped (a fifth of the dropped ones had a correct filing). The run added one check: a plane below 3,000 m more than 120 km from both filed airports is using a third airport (`low_far_from_endpoints`). What still passes is a wrong filing on a plane already above 3,000 m near a third airport. Small sample, US-heavy; scripts and data are outside the repo.
- Not caught, by design of the data: a stale filing whose geometry agrees with the real flight (same hub, similar direction; an arrival into a shared hub; a departure inside 20 km of the runway). A test pins one such case. Only per-flight data fixes these.
- Open for Noah: whether a low-confidence route should be hidden or marked on the card (today it shows as before), and whether to pay for FR24. The comparison and costs are in `~/code/tailspot_utils/route-quiz-accuracy-2026-12/README.md`.
- No schema change and no migration. Merged and the backend deployed 2026-12-12 on Noah's go (Fly v75): `/v1/aircraft` routes carry `confidence` and `check` in production. The quiz gate and metro exclusion reach players with the next 1.3.1 build; until then apps ignore the new fields and get only the upload re-check fix.

## 2026-12-13 — CI: compiled code is reused between iOS test runs ([PR #494](https://github.com/landesbergn/tailspot/pull/494))

- Every iOS run compiled the app, the tests and the PostHog packages from scratch: about 5.7 min on a 3-core runner. `tests.yml` now turns on Xcode's compilation cache (`COMPILATION_CACHE_ENABLE_CACHING`) and keeps it, with the cloned packages, in the Actions cache.
- Runs on `main` save the cache after a green run; PR runs only read it. The cache is looked up by a hash of each compile's inputs, so a changed file compiles as usual. It starts over on `main` when it passes 1.5 GB (a bigger cache takes longer to restore than it saves), and a restore that fails part-way is cleared before the build.
- Measured on the same code the same afternoon: 30.1 min for the run that filled the cache, 22.7, 19.1 and 22.3 min for the next three runs that read it (406 cache hits, no misses). Uncached runs that day took 27 to 29 min. The compile went from about 6.7 min to 2.9 min; restoring the cache costs 1.2 to 1.8 min of that back.
- Locally a clean build goes from 74 s to 11 s. The cache only hits when the build paths match the run that filled it.
- One run failed while testing this: the runner could not download the cache or fetch PostHog from GitHub. A network fault on that runner; a re-run passed.
- Seen and left alone: with the compile cached, the slowest parts of the build step are the asset catalog compile (about 2.4 min of waiting) and the wait for the simulator after the build (1.7 to 7.8 min). Those are next if CI time matters again.

## 2026-12-12 — CI: two waits removed from the iOS test job ([PR #486](https://github.com/landesbergn/tailspot/pull/486))

- Noah: with four sessions open, every merge makes the other PRs re-run a 23-minute iOS job. Measured the last green run on main: about 4 min of setup before the build starts, 7 min of package fetch and build, 11 min of tests.
- The "background" simulator pre-boot in `tests.yml` had no `&`, so it waited out the boot (about 1 min), and the "Show toolchain" step after it waited another 2.5 min, all before the build started. The boot is now a real background job and the toolchain listing runs only when the job fails.
- `renderReveals()` in `CardFillLayoutTests` took 178 s in CI, the slowest test by far: 38 reveal screens, each mounted and then given 3.5 s for the reveal's wall clock. It and `renderDetails()` (44 s) now mount every screen first and wait once. Locally (iOS 26.5 Simulator): 155 s → about 12 s and 38 s → about 9 s. All 76 PNGs are byte-identical before and after.
- No test is skipped and no assertion changed.
- Measured in CI after the change: the card-fill suite went from about 280 s to about 100 s, and a whole job saves roughly 2 to 3 minutes. Most of that is the tests; the boot fix mostly moved its wait into the build and test step. Runner speed varies by more than the saving from day to day (main took 24 min on 2026-12-12 and 28 to 29 min on 2026-12-13), and a run can also queue for a runner (11 min for one PR run).
- Noah's call the same day: the "branch must be up to date" rule on `main` is off (ruleset `main protection`, `strict_required_status_checks_policy: false`). "Unit tests" is still required on every PR. Two green PRs can now break main together, so the run on each push to main is the backstop and main must be green before a TestFlight build. Revisit with a merge queue if main goes red more than once or twice.

## 2026-12-12 — Launch and foreground stop walking the Hangar on the main thread ([PR #474](https://github.com/landesbergn/tailspot/pull/474))

- A tester with thousands of catches: "When I fire up the app, the game nag banner sometimes slows me down." Which banner is not known yet (Noah to ask). This round removes the launch cost that grows with the Hangar and changes no screen or prompt: Noah's call (2026-12-12) is to understand the report before touching any launch prompt.
- Measured at 10,000 catches on an on-disk store (Debug build, iOS 26.5 Simulator, `LargeHangarLaunchBudgetTests`; a phone's optimized build is several times faster, the ratio is what carries over). Main-thread work at cold launch: 4,788 ms before, 721 ms after. Each return to the foreground: 2,104 ms before, 4 ms after.
- Launch, before: two full fetches of every catch (566 + 564 ms; `RootView` and the camera screen each ran an `@Query`), the trophy diff (3,625 ms: a hash, a full `Trophies.inputs` pass and one achievement-date probe) and the press-size backfill (33 ms). After: one fetch (529 ms, the camera screen's `@Query`) and the trophy diff's hash and ledger check (192 ms). The inputs pass and the press-size scan run on a background context (`HangarBackgroundWork`) and hand back plain values.
- Foreground, before: three full main-thread fetches (the streak re-plan twice, the forgiven-day check once), each with its own pass over the rows. After: one background read of three columns feeds the streak re-plan, the Monday recap plan and the forgiven-day check; the second re-plan only runs when the forgiven list changed.
- The off-main trophy diff is the first diff of a launch only, and only at 500 catches or more. Smaller Hangars and every later diff (after a catch, a sheet close) are synchronous as before, so the seed still lands before a new user's first catch and a celebration is still queued by the time the reveal closes. If the background context saw a different Hangar than the screen holds (an unsaved row), the old path runs.
- What a returning user may notice: after an update that adds trophies, the cards now appear about a second after the camera instead of together with a frozen first second.
- Still on the main thread at launch: the camera screen's `@Query` of every catch (about three quarters of what is left). Removing it means the catch flow stops reading the whole Hangar from memory; not attempted here because another session is working in `ContentView`.
- Not changed: `TailspotApp.init`. Opening the store took 1 to 3 ms at 10k rows; MetricKit, PostHog setup and the Challenges model do not scale with the Hangar, and PostHog has to be up before the first frame for app-open capture and the catch-rule flag.
- New `launch_timing` event, once per cold launch: `init_ms`, `camera_ms` (init start to the camera screen's first task) and `catch_count`, so launch time by Hangar size can be read from real phones.
- Code review found two crashes in the new background paths, both fixed before merge: a press-size fix applied to a row deleted while the scan ran, and the launch diff reading rows it held across a wait. Fixes are now fetched by id, and the diff re-checks its rows after each wait.
- A second full run measured 4,988 → 880 ms at launch and 2,066 → 15 ms per foreground; the Mac was under load from other builds both times.
- Not field-tested: nothing was deployed to a phone. Tests: full `TailspotTests` suite green locally.

## 2026-12-12 — Bracket snap: fewer model passes, same answers ([PR #480](https://github.com/landesbergn/tailspot/pull/480))

- Noah, 2026-12-10: can the catch-photo bracket snap be faster? About three quarters of catches are planes too small for the detector, so the usual catch paid the worst case: 18 model passes.
- Where the time goes (Mac, optimized build of the app's own snapper, sensor-sized 2268×4032 stills): one model pass is about 28 ms and 25 ms of that is the model itself. A detector miss was 604 ms: 18 passes 518 ms, JPEG decode and upright redraw 43 ms, coarse downscale 23 ms, speck stage 17 ms. Not measured on a phone.
- Change 1: the coarse pass runs one crop on the prediction instead of nine. Since the snap radius came down to 300 px in August, that one 640 px crop already holds every point a snap may land on. A detector miss is now 10 passes.
- Change 2: a multi-plane press decodes the JPEG and builds the coarse image once and shares them (`CatchPhotoSnapper.snapOutcomes`). It did both once per target.
- After: one target, detector miss 604 → 368 ms. Three targets, all missing, 1,810 → 965 ms. `catch_pipeline_timing` gains `snap_passes` so the field numbers can be read against the pass count.
- Backtest, old code against new, on the 252 August labeled photos and the 451 November holdout photos with the saved bracket painted out (the app searches the still before the bracket is drawn):
  - Starting where each catch started: 702 of 703 give the identical point. The one that differs is a streetlight head the old outer tile snapped to (the plane is 900 px away); the new code leaves it unsnapped.
  - Starting 60 to 330 reference px away, two starts per photo: 1,403 of 1,406 identical, 1 moves under 3 px, 2 differ. In one the old code snapped to a utility-pole crossarm and the new code does not. In the other the old outer tile found a real small plane the single crop misses; the speck stage then puts the bracket 7 px from the same spot. The bracket is right, but that catch no longer counts as detector evidence for the plane-in-photo check.
- Not shipped, measured for Noah: asking the speck stage right after the first detector crop finds nothing. It cuts the average from 7.7 passes to 5.3, but on one holdout photo it snaps to a gull instead of the airliner the detector finds, and it turns some detector snaps into speck snaps, which the plane-in-photo check does not count.
- The replay tool leaked memory and took Noah's Mac down on 12-10 and 12-11. It now runs 100 photos per process, one process at a time, with a 3 GB kill switch. Harness and results: `~/code/tailspot_utils/snap-speed-2026-12/`.
## 2026-12-12 — 1.3.1 train opened

- 1.3.0 has been live on the App Store since 2026-11-30 (App Store Connect: READY_FOR_DISTRIBUTION), so its train is closed to new builds. `MARKETING_VERSION` 1.3.0 → 1.3.1 in both config blocks of the app target.
- First 1.3.1 build is Xcode Cloud run 132 (8aa3a1b, succeeded 2026-12-12). It carries everything merged since build 130, including the Air Force One Legendary tier on the catch card and the Hangar scrolling fix (#475). Not yet checked on a phone.

## 2026-12-12 — Hangar scrolling on big collections ([PR #475](https://github.com/landesbergn/tailspot/pull/475))

- A tester with thousands of catches (handle Skidplate): after a handful of military catches, scrolling back through the Catches list "tended to stutter and stop occasionally".
- Evidence from real users: `metrickit_hang` from handle P40E (13 hangs in 21 days, up to 10 s) on builds 124 and 129, symbolicated against the Xcode Cloud archive dSYMs, puts the app frames in `HangarRecentView.body` → `derived` (the per-render cache check). Skidplate's phone sent no hang reports, so his stutter is inferred from the same code path, not seen.
- Cause 1: each render of a Hangar page hashed every catch to decide whether its cache was fresh. At 10k catches in a Debug simulator build that hash is about 215 ms per page; a plain re-render is now an identity check of the row array (about 2 ms).
- Cause 2: the backfill that runs when the Hangar opens wrote each metadata or route result onto the catch as it arrived. Each write made all three kept-alive pages hash and re-derive at once: about 1.1 s of main-thread work per resolved plane at 10k (plus a 1.3 s trophy pass when its memo missed), wherever the user was in a scroll. Fresh routeless catches (military callsigns) are exactly the rows it looks up.
- Now the lookups write nothing as they go. Everything found lands in one write once no list is scrolling, or as the Hangar closes. The pages (`HangarDerivedStore`) notice a change through Observation, a context save, or a changed row list; a field write waits for the scroll to stop and then only the visible page re-derives (0.4 to 0.6 s at 10k for Catches in the same Debug build: one hash and one derivation, once, with the list at rest). Inserts and deletes still re-derive in the same frame.
- The backfill's memory of failed lookups now survives a relaunch (`BackfillNegativeCache`, UserDefaults). Before, the first Hangar open of every launch re-asked for every routeless or unknown airframe. A miss is retried after 7 days, or after 6 hours while the catch is under two days old.
- The Trophies tab's achievement-date search runs only while that tab is the visible page and between scrolls. It used to start on every Hangar open, whichever tab was showing.
- Nothing visible changes. The one behaviour difference: a backfilled operator, type or route can appear up to a scroll later than before, and a stale hidden tab refreshes about a quarter second after it is shown.
- Tests: budget tests at 10k catches for `CatchFingerprint.of`, `TrophyInputsToken.of`, both list pages' full derivation, a plain re-render (no hash, no derive) and a write during a scroll (nothing until idle, then one pass); unit tests for the store, the scroll tracker, the single write and the persisted misses.
- Not verified without Noah's phone: that the stutter is gone on a real big Hangar, and the release-build timings (all numbers above are Debug simulator, on a loaded Mac).
- Looked at and left alone: PostHog session replay captures the window on the main thread about once a second. posthog-ios 3.60.1 has `screenshotModeBackgroundCapture`, which the SDK marks experimental and warns may freeze the app on first capture; pausing replay during a scroll would leave holes in recordings. Either needs a device profile and Noah's call. Also left: `WeeklyRecap.lastWeek` on open, and the Hangar's four separate `@Query` fetches.

## 2026-12-12 — Air Force One scores as Legendary (scoring v13) ([PR #476](https://github.com/landesbergn/tailspot/pull/476))

- Noah, after two players caught AF1 (a USAF 747-8, hex `af83f3`) for 225 and 250 points: it should be worth much more. By typecode it was an ordinary Epic 747-8.
- The three presidential 747s (`adfdf8`, `adfdf9`, `af83f3`) are Legendary by ICAO hex, whatever their typecode. Server: `backend/src/catches/legendaryAirframes.ts`, checked first in `resolveRarity`. App: `AircraftNaming.rarity(forTypecode:icao24:)` for the catch card, reveal and Hangar; the live label before a catch is unchanged. One canonical list, `legendary-airframes.json`, pinned by parity tests on both sides.
- Merged, server deployed and rescored the same day. The two existing catches went 225 → 1,125 and 250 → 1,250 (500 base + 250 first-of-type, since it was each player's first of the type, + 250 notable + 125 or 250 for a double or triple press). The rescore also healed one unrelated catch (unknown → rare, +40). The app side reaches players with the next build. Only the tier changes: first-of-type still goes by typecode and is not automatic for these airframes.

## 2026-12-12 — Notable list: a refresh command and a monthly run

- Noah asked how to keep the notable list up to date. Three things go stale: upstream's list, US registrations reissued to another aircraft, and reviewed celebrities whose jet is sold. Until now the first two were manual and nothing prompted them.
- `npm run notable:refresh` (in `backend/`) fetches upstream and the FAA registry, rewrites the snapshot, and prints a report: planes added, removed and changed, and the rows that need a decision. `--dry-run` reports only.
- The registry check is `backend/src/notable/registryAudit.ts`. It flags a US row when the registry shows a different aircraft type under an owner whose name does not match. It reports and never drops: run against the hand audit of 2026-12-12 it found 21 of the 22 wrong-aircraft rows, and also flagged 13 rows that the audit kept (new jets bought through a differently named company, such as Michael Jordan's and Steve Ballmer's, and upstream type typos). So the rule is a lead for a person, not a decision.
- A keep decision goes in `backend/data/notable-registry-accepted.json`, recorded against the registry record it was made on. The row is quiet until that record changes. The 13 are recorded there.
- `.github/workflows/notable-refresh.yml` runs the command on the 3rd of each month, pushes the new snapshot to the branch `automation/notable-refresh`, and opens an issue with the report and a link that opens the pull request. It opens an issue because this repo does not let workflows create pull requests, and a pull request opened by a person runs CI where one opened by a workflow would not. A pull request that touches the refresh code gets a dry run.
- Limits: the check cannot see a registration that moved to another aircraft of the same type, an owner change on the same aircraft, a row upstream lists as "Private", or anything outside the US. The one wrong-aircraft row it missed (N70727) was a "Private" row.
- The snapshot is unchanged here. Upstream has removed one plane since 2026-11-21; the first monthly run will pick that up.
- Not verified: the monthly job's push and issue steps. They can only run once the workflow is on `main`.

## 2026-12-12 — Filter button and sheet on the Catches list ([PR #470](https://github.com/landesbergn/tailspot/pull/470))

- Noah's ask: make notable planes findable in the Catches list. Search already matched the word "notable", a notable plane's name and its category (since #438), but nothing on screen said so.
- A filter button now sits at the end of the search field. It opens a sheet with four groups of chips: Notable, Tier, Maker and Airline. Each chip shows how many catches picking it would leave: the counts follow the typed text and the filters in the other groups, and a value that would leave nothing disappears (Noah's ask after the first device check). One value per group; groups combine with each other and with typed text. The button at the bottom of the sheet counts what is left ("Show 3 catches").
- Maker and Airline show the six most-caught values; "All N" opens the full list. Airline uses the card's operator label, so "Private" and "Operator unknown" are values.
- While a filter is on, the button turns cyan with a count and a line of tags sits under the field ("Epic ✕", "Boeing ✕", "3 of 777"). Tapping a tag takes that filter off. With no filter on, the list starts right under the field as before.
- A value only shows when it would do something: Notable once a notable plane is caught, and a group once the Hangar holds two or more values of it. The button follows the search field, so it appears from six cards up.
- First built 2026-12-11 as an always-on chip row under the field (Notable plus tiers). On Noah's 777-catch Hangar the row overflowed, jumped when a chip was picked and added clutter, and it had no room for maker or airline, so he moved to the filter button (option G in the Claude Design mocks, chips sheet).
- Code: `HangarGrouping.SearchFilters` / `SearchOptions` / `searchOptions(for:)`, `HangarFilterSheet.swift` (sheet, chips, `FlowLayout`), the button and tags in `HangarRecentView`. No schema, backend or analytics change.
- Noah checked it on his phone 2026-12-12 ("Looks good"). Not yet in a TestFlight build.
- Tests: `HangarSearchTests` (each filter, combinations, what the sheet offers and in what order, a filter the sheet no longer offers is dropped); visual pass in `NotableSnapshotTests` (`renderHangarCatchesList`, `renderFilterSheet`).

## 2026-12-11 — Celebrity only for reviewed, named airframes ([PR #471](https://github.com/landesbergn/tailspot/pull/471))

- Noah, from a tester's catch of N830EC that read "Celebrity · Areus Trilogy LLC": a jet that can't be tied to a specific person is a business jet under the company's name.
- A row in upstream's celebrity category is now a `celebrity` only when its hex is listed in `backend/src/notable/reviewed.ts`. Of the 81 rows: 60 stay as they were, 3 company-registered jets carry the owner's name (Tyler Perry, Phil McGraw, Mukesh Ambani; each checked against registry mirrors and press on 2026-12-11), 16 become business jets under the company's name, the Prince of Monaco's aircraft moves to government, and N830EC is dropped. Three upstream misspellings are fixed.
- N830EC is dropped because the registration moved: registry mirrors show it on a 1987 Cessna S550 owned by Avfrac NB LLC since 2025-02-24, not the Challenger 350 upstream lists. A US hex follows the N-number, so any US row can go stale this way. The other US rows were audited the next day (below).
- Only those rows of the committed snapshot changed (5,138 → 5,137 airframes; celebrity 81 → 63, business 905 → 921, government 616 → 617). Running the generator on the 2026-12-11 upstream file reproduces them. A test holds the snapshot to the reviewed lists.
- Each reviewed celebrity is pinned to upstream's operator as it read at review. If upstream later edits the row (a sale, a reassigned registration), it falls back to a business jet and the snapshot test fails until someone reviews it again. Code review asked for this, so a listed hex cannot carry a new company name as a celebrity.
- Audit of every US row (2,359) against the FAA registry file dated 2026-12-10, at Noah's ask: 22 more rows star the wrong aircraft and are dropped (13 special, 8 working, 1 business). They are mostly old Erickson Skycrane, NASA and Department of Justice registrations that now sit on drones, a balloon, light helicopters and small planes. The snapshot is 5,115 airframes after both changes. Also found, not acted on: 30 rows where the owner replaced the aircraft and kept the registration (still right), 149 same-type rows whose registered owner changed since 2024 and looks unrelated (unchecked), and 545 rows not on the registry (government and military, or deregistered). The audit cannot see a registration that moved to another aircraft of the same type, an owner behind a trustee, or anything outside the US.
- `backend/data/NOTICE.md` said the server reads upstream once a day. It never has; the sentence is gone.
- No points move and no app release is needed. Existing catches keep the kind and name frozen on their row, including the one N830EC catch.
- The PostHog "Notable planes" dashboard lookup was extended the same day from 12 to 24 planes (every notable plane caught by 2026-12-10). No build that sends `notable_name` has reached players yet, so the lookup still needs extending by hand.
- Merged 2026-12-12 (950ed897) and deployed the same day as API v72 on Noah's go. After the deploy `/healthz` and `/readyz` were ok, and the snapshot on the machine had Tyler Perry as a celebrity and none of N830EC or the dropped registrations.

## 2026-12-11 — Phone test builds are optimized

- Noah asked whether the bracket snap could be faster. PostHog, 30 days to 2026-12-11: real users (13,440 catches on store and TestFlight builds) wait a median 0.77 s from press to reveal, 0.40 s of it in the snap; Noah's `bin/deploy` builds (110 catches) took 2.19 s, 1.91 s of it in the snap. The slowness he felt was the unoptimized Debug build, not the product.
- `bin/deploy` now builds Debug with the optimizer on (wrench panel and other `#if DEBUG` tools kept). `--no-optimize` restores the old build. The project file, tests and CI are unchanged.
- Not measured yet: the snap time on an optimized phone build. The first catches after the next deploy will show it in `catch_pipeline_timing` (`$app_build` "1.0").
- An optimized build has no `Tailspot.debug.dylib`; the code is in the `Tailspot` binary itself, so the check for a stale deploy reads that file.
- Parked: a separate attempt to trim the snap's search passes. Its offline replay tool leaked memory to 30–40 GB and crashed Noah's Mac (kernel panics 2026-12-10 18:38 and 20:05). The saving for users would be about 0.2–0.3 s on slower catches. Not resumed without Noah's say.

## 2026-12-10 — Aim eval: record and score where planes really were ([#468](https://github.com/landesbergn/tailspot/pull/468))

- [PR #455](https://github.com/landesbergn/tailspot/pull/455) (smoothed compass, exposure-time bracket, per-frame plane motion, the night-sky fix) is closed unmerged, Noah's call. Field sessions on that build (16 catches, Dec 1-2 and Dec 6-7) showed no regression and no clear gain: the exposure pose moved the bracket 0-10 pt, and snap corrections stayed at 34-63 pt against the 45 pt baseline. The misses were a steady compass offset and visible planes filtered out for distance. Its branch `claude/catch-mechanism-improvements-5c28d0` is kept.
- Noah wants a way to test and verify aim changes before any of it comes back. This round is the first piece: a Debug build now writes an aim sample for every catch (where geometry put the plane, where the detector found it) and every empty-sky tap (the tap is where the plane was), to `Documents/aim/` on the phone.
- `bin/aim-pull` copies the samples off the phone and `bin/aim-eval` scores them: angular error, signed heading bias and its spread, taps by reason, and the same samples re-scored under other projections (lens-correct zoom, a heading offset learned from recent catches, a different field of view). The scorer compiles the app's own `Geo.swift`, so it runs the shipped projection.
- Recording is Debug-only by construction: `AimLog.swift` and `AimSample.swift` are wrapped in `#if DEBUG`, samples hold angles and no location, and nothing is uploaded (Noah, 2026-12-06: his own phone only).
- Tripod mode (Noah, 2026-12-11: both ways of collecting should be available). A wrench switch, "Tripod recording", keeps the phone awake and every 3 seconds runs the detector over the whole camera frame, logging the pose, every plane in data and every detection, with a crop of each detection (`TripodCapture.swift`). The phone is fixed, so the scorer solves the one true pose from the planes themselves (`AimTripod.swift`) and reports compass error and drift against it, what is left after the pose is right, ADS-B timing lag, a best-fit field of view, and the planes the camera saw that the visibility filter hid. Debug-only like the rest.
- Found on the way: the catch rows already on the phone cannot be scored after the fact. They lack the plane's track and the observer's altitude, so a replayed prediction is off by a median bound of 6.5° (359 rows).
- Not covered yet: changes to how the pose is produced (that needs raw sensor streams around each event), planes the detector cannot find and nobody taps, and a camera frame saved with each tap. No samples exist yet; the first scorecard needs a field session. Details: `tools/aim-eval/README.md`.

## 2026-12-11 — Rating ask follows a trophy celebration ([PR #469](https://github.com/landesbergn/tailspot/pull/469))

- Noah asked why new users were not producing new App Store ratings. The prompt is not broken: of 22 people first seen since 2026-11-02 who reached the threshold (3 catches on 2 days), 20 were asked. Asks fell from about 33 a week to about 4 when the 120-day spacing shipped (#366), because releases no longer re-ask the existing base, and only about 1 in 7 new people ever qualifies. US ratings: 19, unchanged since 2026-11-15.
- The one thing the prompt did wrong: a catch that unlocked a trophy dropped the ask, so the app's best moment was the one moment that never asked. Now the ask waits for the celebration (unlock cards or the recap) and fires when the user dismisses it. Noah's call, 2026-12-11.
- Unchanged: the threshold, once per version, 120 days between asks, and every other claimant (save-failure toast, streak prompt, Hangar jump, an open sheet) still drops the ask. A near-miss nudge on its own still drops it too, since it is not a win.
- `review_prompt_requested` now sends `trigger: post_trophy_celebration` for these asks, so the handoff can be counted apart from `post_catch_reveal`.
- The decision is a pure function, `ReviewPromptPolicy.postRevealAction`, with tests. The wiring in `ContentView` (the overlay's `onDisappear`) is not covered by a test.
- Code review found one bug, fixed: the sheet was presented 0.8 s after the decision with no second look, so a shutter press or a second trophy in that gap could put the rating sheet over a catch and spend the 120-day stamp. The wait now comes first and the screen is checked again before anything is stamped. This also covers the plain post-reveal ask, which had the same gap.
- Merged 2026-12-11 (45983a4) after Noah checked the handoff on his phone. Not yet in a TestFlight build.

## 2026-12-10 — Sentry alert titles say what is going on ([PR #466](https://github.com/landesbergn/tailspot/pull/466))

- Noah's ask: the titles in Sentry did not say what was happening. "Position feed fallback sustained for ~6 min" on 2026-12-11 01:37 UTC was adsb.fi answering HTTP 521 for 30 minutes while the backup served every request.
- All seven in-process alerts now have a title that says what is wrong, how it reaches users and whether there is anything to do, for example `On backup feed, users unaffected: adsb.fi is down (HTTP 521), 6 min so far` and `OUTAGE, users see errors: adsb.fi and adsb.lol re-api both failing, 16 min so far`. The wording lives in `backend/src/monitoring/alertTitles.ts`; the full list is the Alerting table in `backend/README.md`.
- Code review caught two things, both fixed: the backup-feed alert would have said users were unaffected during a full outage (it fires on the main feed's failures alone), and several titles ran past the roughly 100 characters Sentry shows. Titles now lead with the user impact and a test holds them under 100.
- Alerts are filed under "backend monitor". They used to show the request that happened to trip them ("GET /readyz", the caller's user agent).
- The upstream's error, the counts and a `what_to_do` line are attached to the event, and each event has an `alert` tag.
- Not changed: fingerprints (existing issues keep their history), levels, how often each alert fires, the Sentry rules, and the Fly log lines. One level did change, on Noah's call: the backup-feed alert is a warning while the backup is serving, so it shows in Sentry and no longer emails (rule 6197797 emails for error and above). With the backup failing too it is still an error.
- Backend only. Merged and deployed 2026-12-10 as API v71; `/readyz` ok after the deploy. No alert has fired since, so the new titles have not been seen in Sentry yet.

## 2026-12-10 — Backup feed budget ([PR #464](https://github.com/landesbergn/tailspot/pull/464), API v70)

- 2026-12-08: adsb.fi timed out from 21:01 to 22:49 UTC. The backup (keyed adsb.lol re-api) carried it, answered exactly 300 requests by 21:43:49, then answered 429 until 22:00. For those 16 minutes there was no feed: 69 `/v1/aircraft` 503s and `/readyz` down. All four alerts fired. It was the first real test of API v68; the hedge played no part because adsb.fi was fully down.
- Cause: the re-api key allows 300 requests a clock hour and 1,000 a day (adsb.lol's portal, Noah's screenshot 2026-12-09), not the 7,200 a day we had been told. Nothing counted requests to the backup, and the hedge cap (3,000 a day) was above the real daily limit.
- Fix: `QuotaProvider` (`backend/src/providers/backupQuota.ts`) counts every request sent to re-api and keeps them under both limits. The hour is spent evenly: when the backup is ahead of pace, a tile it answered less than 30 s ago is served from cache, and a tile with nothing that recent is always asked for.
- The limits are constants in code (`REAPI_LIMITS`), Noah's call over env values. Sentry reports when our budget, not adsb.lol, is what holds the backup back, so a raised limit upstream does not go unnoticed.
- Hedge cap cut from 3,000 to 200 a day. The circuit breaker now waits out the whole Retry-After of a 429, 403 or 401, up to an hour; on 12-08 its 10-minute ceiling drew a second 429.
- Replay of the logged 12-08 requests through the real code, with the dark 16 minutes filled in at the rate of the 16 before: 297 requests sent in the 21:00 hour, none refused by the hard limit, and no refused refresh had a cache older than 30 s.
- Still true: 1,000 a day is about 3.3 hours of backup at the hourly maximum, and about three tiles watched all hour is what 300 an hour can cover. A longer or wider outage still ends in 503s. Not checked: how many users saw the error pill on 12-08.
- Code review found 4 issues, all fixed: paced refusals would have raised a false "Position feed DOWN" alert, they made `/readyz` probe for itself and spend backup requests, a backup request that failed counted as a recent answer, and a long Retry-After was assumed to mean the day was spent. `POSITION_PROVIDER=adsblolreapi` is budgeted too.
- Backend tests pass (826).
- Merged 2026-12-10 (a2f9d7b) and deployed as API v70 at 15:41 UTC. It was the only backend change since v69, with no migration. After the deploy: `/healthz` and `/readyz` 200, `/v1/aircraft` served 32 planes from adsb.fi, no startup errors in the Fly log, no new Sentry issues. The budget only acts while the backup carries traffic, so production has not exercised it yet. Rollback: `fly deploy --image registry.fly.io/tailspot-api:deployment-01M94BB87FF35VH4J4K2J41KM1 -a tailspot-api` (v69).

## 2026-12-05 — Notable planes dashboard names the plane ([PR #463](https://github.com/landesbergn/tailspot/pull/463))

- The PostHog "Notable planes" dashboard (id 2397047) has a `notable_for` column on both tables: who or what the plane is (Kylie Jenner, United States Coast Guard).
- `catch_uploaded` gains `notable_name`, sent when the server names the plane. The dashboard queries read it first.
- Catches from builds before this change carry no name, so the queries fall back to a fixed lookup of the 12 planes caught by 2026-12-05, copied from `backend/data/notable-airframes.json`. A notable plane caught on an older build after that date shows a blank until the lookup is extended.

## 2026-12-05 — Sling 4 → Uncommon ([PR #460](https://github.com/landesbergn/tailspot/pull/460), API v69)

- Noah's call: the Sling 4 cleared the GA Common floor by one Bay Area airframe, but its ~350 US fleet says Uncommon. Pinned SLG4 to Uncommon in the generator overrides, the catalog and its Sets slot. Scoring version 12.
- Deployed and rescored 2026-12-05: 62 catches changed, +444 points (28 Sling 4s +310; 34 previously unresolved catches +134).

## 2026-12-05 — Feed failover: hedge and last resort (API v68)

- adsb.fi has been slow and sometimes timing out since 2026-12-02 17:25 UTC: 11 fallback alerts in about 22 hours, one burst of `/v1/aircraft` 503s, and `/readyz` downtime 20:26–20:42 UTC.
- [PR #458](https://github.com/landesbergn/tailspot/pull/458): after 2 s without an answer from the primary feed (`FEED_HEDGE_AFTER_MS`), the backup is asked too and the first good answer is served. The backup used to start only after the primary failed, up to 8 s later.
- Hedging stops after 3,000 requests in a UTC day, to keep the re-api key's 7,200 a day for a real failover.
- Investigated from the Fly logs and metrics on 2026-12-04. adsb.fi was degraded (29% of requests hit the 8 s timeout); our machine was healthy. The 503s came when the backup timed out too: re-api failed at least 20–27% of requests in the 18:00 and 20:00 UTC hours on 12-02 (adsb.lol's status tracker recorded re-api answering in 15.7 s at 18:01 UTC, though it never marked it down). Of 101 `/v1/aircraft` 503s, 62 went out with both circuit breakers open and no feed asked, 15 with adsb.fi's open and re-api failing, 23 with both feeds timing out.
- A replay of the logged requests through the real code: the hedge cuts responses over 5 s from 294 to 48 and leaves 503s unchanged; the last resort cuts 503s by about a fifth (95 → 76 with both, rerun after the review fixes). The minutes when both feeds are down are not fixed by either.
- Same PR, second change: a feed that was only skipped for an open circuit is asked anyway before a request fails, unless it had answered 429, 403 or 401.
- The spell ended by itself (last fallback alert 2026-12-03 23:16 UTC). About 6 users saw the error pill on 12-02, all `http_503`; the pills on 12-03 were phone-side network errors, not this.
- Code review found 7 issues (a stuck alerter, sequential last-resort calls, no limit on them, and four smaller ones), all fixed before merge. Backend tests pass (797).
- Merged 2026-12-05 (feb493d) and deployed as API v68. `/healthz` and `/readyz` were green after the deploy. No real slow spell has tested it yet.

## 2026-12-01 — Share sheet cut to two pages: Photo and Card ([PR #457](https://github.com/landesbergn/tailspot/pull/457))

- Noah's call: the sheet only needs Photo (grid / story) and Card (grid / story). Square and the full-height Card page are gone, and the old Post and Story pages are now the Card page's two sizes.
- One row of chips under the preview: Photo / Card, a hairline, Grid / Story (4:5 / 9:16). The size applies to both pages. A catch without its own photo gets the Card page and the size pair alone.
- The story BACKGROUND picker is cut (Noah's call): Card at Story size uses the blurred catch photo when there is one, else the rarity glow. `catch_share_backdrop_selected` is no longer sent.
- Instagram Story switches to the story size and Instagram Post to the grid size, on whichever page is showing.
- Funnel `format` values stay `photo`, `photo_story`, `post` and `story`; `square` and `card` stop arriving from this build on.
- Noah checked the final build on his iPhone on 2026-12-03 and approved the merge. Not in a TestFlight build yet.

## 2026-11-30 — Share sheet: Photo page gets a story size ([PR #457](https://github.com/landesbergn/tailspot/pull/457))

- Noah posted the 4:5 Photo image to his Instagram story and it was the wrong shape. The Photo page now has a SIZE row under the chips: Grid (4:5, 1080×1350, as before) and Story (9:16, 1080×1920).
- Story size is its own render, not a stretch: same tag, lifted above the bottom 14% that Instagram's reply bar covers, with the plane landing 37% down, between the account row and the tag.
- Instagram Story, tapped from the Photo page, switches to the story size and opens Instagram's story editor on that image (no sticker layer). Instagram Post switches back to Grid. Save, Copy, Messages and More send the size on screen. The funnel reports the story size as format `photo_story`.
- The story crop may zoom to 2.0× (the grid stays at 1.6×), because a portrait photo fills 9:16 exactly and a low plane can only rise above the tag by zooming. Replayed over 252 real catches: plane visible on 251, whole bracket in the clear on 96%. 5 new tests; full TailspotTests passed.

## 2026-11-29 — Bracket snap finds distant planes ([PR #456](https://github.com/landesbergn/tailspot/pull/456))

- The photo bracket stayed on the geometric prediction in most catches because the plane is a speck below the YOLOX detector's size floor. A new second stage, `SkySpeckFinder`, runs only when the detector finds nothing: it looks near the prediction for one small, isolated, high-contrast blob on smooth sky and snaps the bracket and photo focus to it. It abstains on texture, pole tips, wire and twig fragments, big blobs and rival specks.
- Tuning set (Noah's August labels, 153 detector-miss photos with a labeled plane): 90 on the plane, 1 wrong, 7 on photos he marked unsure. Holdout (451 photos pulled 2026-11-29, 313 detector-miss; Noah marked every pick on 2026-11-30): 107 answers, 63 on the plane, 5 wrong, 38 he couldn't tell (mostly night or blurred), 1 not reviewed. Where he could tell, 93% are right. His review also tightened the search radius from 240 to 180 reference px, since a third of the picks beyond 180 were wrong. Write-up: `tools/visual-confirmation/EVAL-2026-11.md`.
- Unchanged: catches the detector snaps, the L4 detector gate (it reads detector hits only), and multi-plane presses (a detector snap wins any conflict with a speck snap). `catch_photo_snap` gains `source` (`detector` / `speck`).
- Added 2026-12-10, after a first field check where 11 catches could not show which stage had moved the bracket: each catch's diagnostics blob now records the snap outcome, the stage that found a point (`snapStage`), the prediction the search started from (`snapPredictedX/Y`, in `photoFocus` space) and, when the speck stage declined, why (`speckReason`, plus `speckRejects` counts per gate). `catch_photo_snap` gains `speck_reason`. Counting only: no decision changed. In those 11 catches an offline replay suggests about 3 speck snaps (2 on the plane, 1 probably on lights in a tree at night), and two daytime planes with contrails that neither stage snapped.
- Code review before the merge found two rare failures, both fixed: a non-finite predicted point would have lost the whole diagnostics blob, and a prediction absurdly far outside the photo could have crashed the speck stage.
- Merged 2026-12-11 at Noah's go, after a first field check on his phone (11 catches, too few to confirm or refute the holdout numbers). Not in a TestFlight build yet. Night picks can't be confirmed from the photo by a person; they sit as close to the prediction as confirmed daytime picks, which is the only evidence for them; Noah chose to keep night snaps on (2026-11-30). Known misses are isolated sky objects (birds, a towed banner, lens dust).
## 2026-11-29 — 1.3.0 build 130 on TestFlight

- Xcode Cloud run #130 (bbc2efc, `main`) succeeded; build 130 is VALID in App Store Connect. It adds to build 129 the share sheet's Photo page ([PR #452](https://github.com/landesbergn/tailspot/pull/452)) and the fill-only photo-focus backfill ([PR #453](https://github.com/landesbergn/tailspot/pull/453)).
- 1.3.0 stays submitted with build 129 (WAITING_FOR_REVIEW). 130 is for TestFlight testing; swapping it into the submission is Noah's call.
- Not checked yet: the Photo page on a device, and App Store Connect crashes for 130.

## 2026-11-29 — Photo-focus backfill fills, never overwrites ([PR #453](https://github.com/landesbergn/tailspot/pull/453))

- Found while building the share sheet's Photo page. The one-time `photoFocus` backfill, run by every new install on its first Hangar open, replaced a stored focus whenever its colour scan of the photo was more than 0.03 away.
- A replay of the shipped Swift recovery over Noah's August photo pull: on 207 photos taken since the field existed, it would move 53. Contact sheets show about 13 of those landing clearly off the bracket, on blue sky that passes the cyan gate, a cyan sign, or a tinted windshield. The stored point (the composer's, where the bracket was drawn) was right.
- Now the pass only fills a catch with no focus, and skips the file read and scan otherwise. Tests in `CatchPhotoFocusRecoveryTests`; the full TailspotTests suite passed.
- Not repaired: crops a past run already moved, since the original points weren't kept. On Noah's pre-July catches the stored points are stale and the scan is right, but nothing rewrites them now.

## 2026-11-29 — Share sheet: Photo page ([PR #452](https://github.com/landesbergn/tailspot/pull/452))

- New first page in the catch share sheet, shown when the catch has its own photo: the photo full-bleed at 1080×1350 (Instagram portrait), a dark tag with the type, OPERATOR · RARITY in the tier colour and ALT / SPD / DIST, and a small "Caught on Tailspot" mark. Modelled on the hand-made "Caught at Fleet Week" slides.
- Noah's picks from Claude Design options: a new page in the existing sheet (opens first), automatic crop, no headline. Instagram Post now sends whichever feed shape is on screen (Photo or Post).
- The crop moves the stored `photoFocus` (the bracket the camera baked into the photo) to 40% down, zooming at most 1.6× and always covering the canvas. Replayed over 252 real catches: whole bracket visible on 98%, plane on 100%. 15 new tests in `CatchSharePhotoTests`; full TailspotTests passed.
- Installed on Noah's iPhone with `bin/deploy`; the launch step hit a locked phone, so it has not been opened yet.
- Found, not fixed: the one-time `photoFocus` backfill can replace a correct stored focus with a wrong recovered one.

## 2026-11-29 — 1.3.0 submitted for App Review

- Noah submitted 1.3.0 with build 129 (ad4707d), release type "after approval", no phased release. State: WAITING_FOR_REVIEW.
- Noah wrote the final What's New himself (recorded in `docs/ga/appstore-listing.md`).
- After release: tag `v1.3.0` at ad4707d; check App Store Connect Crashes, ratings and the PostHog funnel for 1.3.0.

## 2026-11-29 — Release renumbered to 1.3.0; build 129

- Noah created the 1.3.0 App Store version in App Store Connect, so the 1.2.7 train ships as 1.3.0: `MARKETING_VERSION` 1.2.7 → 1.3.0 in both app-target config blocks. Build 129 has the same code as build 128.
- Readiness checked on 2026-11-29: builds 125–128 are VALID with no TestFlight crash submissions; PostHog shows 7 testers and 176 catches on build 127 and 3 testers and 7 catches on build 128 overnight; real notable catches happened on 126 (working) and 127 (celebrity).
- What's New draft is in `docs/ga/appstore-listing.md`. Submission, phased release and manual release are Noah's.

## 2026-11-28 — 1.2.7 build 128 on TestFlight

- Xcode Cloud run #128 (f160550, `main`) succeeded. It adds to build 127 (ad51d72, 2026-11-24): the lighter bonus-round chips ([PR #446](https://github.com/landesbergn/tailspot/pull/446)), the gold notable plate and matching card-back line ([PR #447](https://github.com/landesbergn/tailspot/pull/447)), and the SH33 categorization batch ([PR #440](https://github.com/landesbergn/tailspot/pull/440)).
- Build 127 (the Hangar notable row, [PR #441](https://github.com/landesbergn/tailspot/pull/441)) was cut 2026-11-24 but not recorded here at the time.
- Checked first: App Store Connect has no 1.2.7 version yet (1.2.6 is the newest, READY_FOR_SALE), so the train still takes builds.
- Not checked yet: App Store Connect crashes for 127 and 128, and the card-back notable line on a device.

## 2026-11-28 — Notable plate: gold name, centered line ([PR #447](https://github.com/landesbergn/tailspot/pull/447))

- Noah, from a celebrity catch (N810KJ): the name on the photo's notable plate is now gold, like the star and the category, instead of white.
- The one-line plate centers the star, name and category instead of aligning their baselines, which left the small caps category ("CELEBRITY") sitting low beside the larger name. The two-line layout for long names is unchanged.
- The card back's notable line now mirrors the plate: star and name on the left, category on the right, all in gold (before: "★ NOTABLE" in gold on the left, the name in white on the right). With no name it shows "NOTABLE · CATEGORY".
- Noah checked the front plate on his iPhone; the card-back change compiles but was not yet seen on the device.

## 2026-11-28 — Bonus round: lighter, tighter chips that follow Bold Text and Dynamic Type ([PR #446](https://github.com/landesbergn/tailspot/pull/446))

- Noah noticed the "Where's it headed?" round looked heavier and bigger on 1.2.7. Cause: [PR #438](https://github.com/landesbergn/tailspot/pull/438) removed the height squeeze that had been shrinking it, so the text showed at its full designed size.
- Noah's spec, picked from mocks A–F: question 16pt medium (was 17 semibold), chips 14pt regular mono (was semibold), 10pt vertical padding, 6pt between chips, 10pt from the question to the first chip. A 44pt minimum chip height keeps the HIG tap target on the iPhone SE, where the spec alone measured 42.5pt.
- The question and chips now follow Bold Text (one weight step heavier) and Dynamic Type (scaled with the body style, capped at xxxLarge so the card still fits) through a new `GuessRoundFont` modifier.
- New `GuessRoundChipsTests` checks the Bold Text weight mapping and renders SE, iPhone 16 and Pro Max in default, Bold Text, large text and answered states. Full TailspotTests suite passed; deployed to Noah's iPhone and approved.

## 2026-11-26 — CI skips the iOS suite on web-only PRs, with a full run on main (branch `ci/skip-ios-tests-web-only`)

- Noah asked for faster CI on website PRs. A PR whose every changed file is under `web/` or is a top-level Markdown doc no longer runs the simulator suite; anything else, including backend-only PRs, runs it as before.
- This revisits the path-gated skip reverted on 2026-08-15 ([PR #191](https://github.com/landesbergn/tailspot/pull/191)), whose risk was a silent green check with no tests run. The new version: the rule is an allowlist that falls back to running (an empty file list or a git error runs everything); a skip posts a notice and a job summary listing the files; and every push to `main` now runs the full suite, so a skip that hid a break turns `main` red on the merge.
- The required check keeps its name, **Unit tests**, and still reports on every PR. Each push to `main` runs in its own concurrency group, so a later merge can't cancel an earlier one's run and each merge gets its own result. Renames are listed under both paths (`--no-renames`), so moving a file out of `ios/` into `web/` still runs the suite.
- The rule was tested locally under bash and zsh against web-only, mixed, docs, workflow and empty changes. An early version that used `! pipeline` gave the wrong answer under zsh for a mixed web and iOS change; it was rewritten to read the same in any shell.

## 2026-11-26 — Invite page shows the challenge and fits one screen ([PR #444](https://github.com/landesbergn/tailspot/pull/444), deployed)

- After Noah's first Instagram test of [PR #442](https://github.com/landesbergn/tailspot/pull/442) (the page appeared): the title is now the challenge's own name, with a line under it for the creator, how many have joined and when it ends ("From @noah · 4 of 10 in · Ends in 23h"). It comes from the existing public `GET /v1/invites/:code/preview`, so there is no backend change.
- Copy cut: the tagline and the "Have Tailspot? Open it, go to Challenges..." help text are gone. The code sits in one row with its Copy button under "Or join with code".
- The page now fits one Instagram browser screen (rendered at 393 × 650): Open in Tailspot comes first, then the code, then Get Tailspot.
- Ended or cancelled challenges show a note and keep only Get Tailspot; a full one shows a note. If the preview request fails, the generic title stays and the rest works.
- Deployed to tailspot-www as release v32 (rollback target v31) before the merge, at Noah's request to test it in Instagram; the merged `web/` files match production. Web only. Not verified yet: the real page in Instagram, and whether Open in Tailspot opens the app.

## 2026-11-26 — Challenge invite links work inside Instagram ([PR #442](https://github.com/landesbergn/tailspot/pull/442), deployed)

- A challenge invite (`tailspot.app/c/CODE`) tapped inside Instagram did nothing. Its in-app browser never hands the tap to iOS, so the universal link can't open Tailspot, and it drops the 302 to the App Store.
- nginx now serves `invite.html` at `/c/CODE` to in-app browsers (Instagram, Facebook, Threads, TikTok, Snapchat, X, LinkedIn; the new `$in_app_browser` map) as well as to link-preview bots. Everyone else still gets the 302.
- `invite.html` gained a body: an Open in Tailspot button that links to the other associated host (`tailspot.app` and `www.tailspot.app`), since a universal link only fires on a cross-host tap; the code with a Copy button for Challenges → Join with code; the App Store link; and on iPhone an `x-safari-https://` link to open the listing in Safari.
- Web only. No app or backend change. The PR preview deploy confirmed the nginx config loads.
- Merged as 05d0c7e and deployed to tailspot-www (release v31; rollback target v30) the same day, on Noah's go. Checked on both hosts: a plain request still gets the 302, an Instagram user agent gets the page, preview bots get the Open Graph tags, and the association file is still 200 JSON.
- Not verified: a real tap in an Instagram story or DM, with and without Tailspot installed. Whether Instagram lets the cross-host button open the app is unknown; if it doesn't, the page falls back to the code.

## 2026-11-23 — Notable planes merged; 1.2.7 build 126 on TestFlight

- [PR #438](https://github.com/landesbergn/tailspot/pull/438) squash-merged to `main` (69aa7ae) on green CI, after Noah's device checks. `main` now matches the deployed server (API v67).
- Xcode Cloud run #126 (69aa7ae) succeeded. Build 126 adds to 125: notable planes (gold star, caption on the photo, +50% going forward), the catch card that fills the phone with consistent text sizes, and the notable analytics.
- Test cleanup: the server holds no catch stored as notable (checked read-only; 28,852 catches, 471 uploaded since the v67 deploy). PostHog keeps 13 test events from Noah's device (9 `catch_performed` with `notable_kind = test`, 4 `catch_uploaded` claimed and unconfirmed, 2026-11-22 to 2026-11-23); single events cannot be deleted, and the Notable planes dashboard excludes them. Leave them out of any claimed-versus-confirmed rate.
- Not yet seen on a device: a real notable catch paid by the server; Share-button taps on a card whose text is scaled.
- Next: check App Store Connect crashes for 126, catch a real notable plane and confirm the row stores `notable_kind`, then decide on submitting 1.2.7 (Noah's call).

## 2026-11-22 — Notable planes live on the server (API v67, migration 0014)

- Noah gave the go for the server rollout. In order: volume snapshot `vs_DRbmgZ2Mg0pU9RjqbbG3zB` of `tailspot-db`; migration 0014 through the tracked `db:migrate` path (journal now 15; `catches.notable_kind` and `notable_name` exist, nullable); `fly deploy` of the branch at c0c4e2a, both machines on v67.
- Checked after the deploy: `/readyz` ok; `GET /v1/aircraft` over New York returned one aircraft with a `notable` object (a business jet), so the snapshot file is in the image; 28,381 catches, none notable, and no points moved.
- Not checked: a catch upload against v67. None arrived in the minutes after the deploy.
- No rescore was run and none is needed. Older app versions are scored as before.
- The server was deployed from the unmerged branch. Until [PR #438](https://github.com/landesbergn/tailspot/pull/438) merges, a deploy from `main` would put the old server back; that is harmless while no notable catch exists.
- Next: the app on Noah's phone for a device check, then merge and a TestFlight build.

## 2026-11-21 — Notable planes: a gold star, a name at the reveal and +50% (scoring v11) (branch `claude/notable-planes-feature-a4225e`)

- Some individual airframes are worth more than their type: a head of state's transport, a team plane, a celebrity or company jet, a warbird, a firefighting tanker. The server now recognises them by ICAO hex and the app marks them. Built on the branch; not merged, not deployed, not shipped.
- Noah's calls: scope is "names plus working aircraft"; the live label shows a gold star and hides who it is until the catch; the bonus is +50% of base; private individuals' jets are named as the source lists them.
- Source: [plane-alert-db](https://github.com/sdr-enthusiasts/plane-alert-db), a community list under ODbL 1.0. The server loads a committed snapshot of it at boot, `backend/data/notable-airframes.json`: 5,138 airframes (working 2,002; special 1,512; business 905; government 616; celebrity 81; team 22). There is no runtime fetch. The snapshot is regenerated with `npm run notable:snapshot` when a release train opens, and the diff is read before it is committed.
- Mapping rules live only in `backend/src/notable/mapping.ts`. Each upstream category maps to one of six kinds through an allow-list, so a category upstream adds later is excluded until someone maps it. Routine military, police and air-ambulance airframes are out. Upstream's tag columns and category names never leave the server.
- API, additive: an optional `notable` object (`kind`, `label`, optional `name`) on each `GET /v1/aircraft` plane (absent for an ordinary plane); `notable` as an object or `null` in the `POST /v1/catches` response and on each `GET /v1/catches` row; and an optional `notableClaim: true` in the `POST /v1/catches` body. Older builds ignore all of it.
- Scoring v11: a notable catch earns +50% of its base, additive with first-of-type, the guess bonuses and the multi-catch bonus.
- Going forward only (Noah, 2026-11-22: "only applies to catches going forward and included in this release"). The app sends `notableClaim` for a catch it showed as notable; the server confirms it against its own list and freezes the result on the catch row (`notable_kind`, `notable_name`; migration 0014, two nullable columns). The scorer reads the row and never looks the airframe up. So: catches made before this release never gain a star or a bonus, older app versions are scored exactly as before, no rescore is needed, and a later change to the list cannot move points on an existing catch.
- App: gold star on the live label; a gold-edged caption on the bottom of the photo (the name and the category) and a gold NOTABLE PLANE ledger row on the reveal, the settled card and the share cards; one NOTABLE line on the card back; a star and a gold name line on the Hangar row. The names are searchable, and the word "notable" works like a tier name.
- Trophies: one, Star Sighting (catch a notable plane).
- `Catch` gains three optional fields (`notableKind`, `notableLabel`, `notableName`; additive), set at catch time. Past catches are left alone: there is no backfill. A Hangar restore brings back the stars the server stored.
- Deploy order, each server step on Noah's go: snapshot the DB, apply migration 0014, deploy the server, then the client. No rescore.
- Reach is small: of 13,433 airframes caught since 2026-06-26, about 141 are in scope, covering about 205 of 28,324 catches (0.7%). Both figures were measured before the last mapping changes, so they are approximate.
- Settings credits gain "Notable aircraft data: plane-alert-db contributors (ODbL)"; `backend/data/NOTICE.md` carries the attribution.
- Simplified the same day at Noah's request ("is this as simple as it can be?"): removed the daily refresh from GitHub and its size floors, body cap and `NOTABLE_REFRESH` switch (the committed snapshot is now the only data, so no third-party text reaches the app unreviewed); removed the Notable chip from the Catches search field; removed the Who's Who and Four of a Kind trophies.
- The star is per catch (Noah, 2026-11-22): a Hangar row shows the star and name line only when the catch it shows earned the bonus. Before, any notable catch of the airframe starred the row.
- The plate became a caption on the photo (Noah, 2026-11-22, after the first device check): the boxed plate under the callsign made the card crowded and about 100 points taller than the screen, so the detail view scrolled a short way and stopped. Noah picked "caption on the photo" from four mockups. A notable card is now the same height as an ordinary one.
- The card fills the phone (Noah, 2026-11-22: "can the card be more extended to fit the full length of the phone"). On the reveal and the saved-catch screen, a card shorter than the screen grows its photo (never past square) until it fills the space; everything under the photo is unchanged, and cards that already fill or scroll (long names, the SE) are as before. The saved-catch screen's bottom gap went from 40 pt to 8. `FlipCard`'s back face is now an overlay so a grown card can shrink again. Rendered at 375×667, 393×852, 402×874 and 440×956 (`CardFillLayoutTests`). Not yet exercised on a device: the reveal animation, the bonus-round chips, photo zoom and taps on the card back.
- Card-fill follow-up (2026-11-22): the first fill layout drew the text under the photo at different sizes from the old layout on some phones. It now reproduces the old sizes on nine screen sizes (375×667 to 440×956) and four cards, checked by `textUnderThePhotoIsTheSameWithAndWithoutTheFill`; `screensStopLayingOut` fails if either screen keeps re-laying out. Three reveal cases differ from the old layout by one pixel. The old layout itself draws ALT/SPD smaller on some sizes (414×896, and short cards); that was left as it was.
- The photo also shrinks (Noah, 2026-11-22: a three-line name with three bonus rows overflowed the saved-catch screen on an iPhone 16). A card too tall for the screen takes height back from the photo, down to 60% of its normal height (the bonus-round chip height on the reveal), before it scrolls. That card now fits on every size from 375×812 up; on the SE the photo sits at its floor and the card scrolls. With a two-line caption at the floor the photo is tight. One earlier full run had a single failure in `CatchPhotoViewerSnapshotTests/sheetViewerFillsScreen` (a fixed 1 s wait); it passed alone and in the next full run.
- Text under the photo is consistent (Noah, 2026-11-22: text "can dynamically resize based on phone size, within reasonable limits and ensuring readability"). It draws at its designed size times the card width scale on every phone; the old accidental squeezing (ALT/SPD small on 414×896 and on short cards, route codes small beside large ALT) is gone, along with the code that reproduced it. When a card is too tall even with the photo at its floor, everything under the photo scales together by one factor, to 0.88 at most (`ShrinkToFitLayout`), then scrolls. Only the tall test cards on the SE still scroll. The chips-up state keeps full-size text. The scaled text is drawn with a transform; sharpness on a device is unchecked.
- Code review of the card-fill, caption, debug-switch and analytics commits (2026-11-23): nothing serious. Fixed: a Debug test star is inert outside Debug builds and never sends a claim or lands in the catch event; `notable_in_view` counts only planes the visibility filter was showing; VoiceOver names the notable plane on the saved card; the shrink layout places with the factor it sized with; the share card badge stacks above a two-line caption; `notable_confirmed` is sent only for a claim. Left: Share-button taps under scaled text need one device check; a redundant frame in `FlipCard`; the reveal measures its text several times per frame.
- Analytics: `catch_uploaded` gains `notable_kind`, `notable_claimed`, `notable_confirmed`, `origin_icao` and `dest_icao`; `catch_performed` gains `notable_in_view` (starred planes on screen at the press). PostHog dashboard "Notable planes" (id 2397047) lists every notable catch, planes caught, catches by player and unique planes per day; it excludes `notable_kind = test`.
- Debug wrench switch "Every plane is notable" for testing without a real one (Debug builds only).
- Reworked 2026-11-22 to going-forward only (above). That removed the retroactive rescore, the phone's one-time backfill of past catches and the server's "ask the directory on every read" paths.
- Not verified: a real device, a live server, the Settings credit row render, and the Dockerfile `COPY` line for the snapshot (no Docker build was run).
- Tests: backend 769 passed; iOS 2,417 passed, 0 failed on the iOS 26.5 iPhone Air simulator.
- Code review fixes (2026-11-21): catch responses always carry `notable` (object or `null`), so the app can tell an older server from "not notable" and clears a star the server did not pay for; names are cleaned of control and format characters. Review doc: `docs/reviews/2026-11-21-notable-planes.html`.

## 2026-11-21 — Multi-catch bonus live on the server (API v66, rescore applied)

- Noah gave the go for the server steps and, after reviewing the dry run and examples, for the rescore.
- Volume snapshot `vs_Pye92D8L2lxsKbA02MmMDZ` of `tailspot-db`, then migration 0013 through the tracked `db:migrate` path (journal now 14). Backfill: 828 rows in presses of two, 138 in presses of three, 8 in presses of four, 26,963 single.
- API release v66 from `main` at 14de0c5 (rollback target v65). `/healthz`, `/readyz` and `/v1/leaderboard` return 200; no unresolved Sentry issues in the 24 hours around the deploy.
- Rescore v9→v10: dry run and apply agreed. 489,536 → 494,064 points (+4,528) on 974 multi-catch rows for 42 players; every other row restamped with no point change (two unknown rows resolved to common at +0). A second dry run finds nothing left to change.
- Standings: top ten all-time unchanged; this week chemtrailsarereal 9th → 7th and mach_1170 7th → 9th; this month chemtrailsarereal and baby_plane_sp0tter swap 6th and 7th. Past weekly and monthly crowns are frozen and unchanged.
- The app side is in TestFlight build 125 (1.2.7), not yet on the App Store. Users on 1.2.6 earn the bonus on the server but see no DOUBLE / TRIPLE CATCH line.

## 2026-11-20 — 1.2.7 train opened with the multi-catch bonus (branch `claude/catch-multiplier-scoring-a94f12`)

- 1.2.6 is live on the App Store (Noah), so `MARKETING_VERSION` goes 1.2.6 → 1.2.7 in both app-target config blocks.
- The multi-catch bonus ([PR #428](https://github.com/landesbergn/tailspot/pull/428), entry of 2026-11-13) passed Noah's field test on 2026-11-19 and merges into `main` as the first change of the train. Merged as 1d4b6e7; TestFlight build 125 cut from `main` at that commit and succeeded.
- Not done: the server half (DB snapshot, migration 0013, API deploy, rescore dry-run, rescore). Each step waits for Noah's go. Until then the app shows the bonus and the leaderboard does not pay it.

## 2026-11-19 — 1.2.6 submitted to App Review

- Noah submitted version 1.2.6 with build 124 (ce31085). State: waiting for review; release type after-approval, so it goes live when approved; phased release off.
- Submitted after one day on build 124. No catch had been made on 124 by then, and badge sharing, the "On final" card and a forgiven day on a TestFlight install had not been seen on any build.
- After it goes live: App Store Connect crashes for 1.2.6, the first-catch funnel by version, production push tokens, then tag `v1.2.6`.

## 2026-11-19 — App Store Trophies slide redrawn for 1.2.6 (branch `marketing/1-2-6-trophies-slide`)

- The 1.2.5 slide 5 showed hex medals in gold and platinum, which the Trophies rebuild ([PR #425](https://github.com/landesbergn/tailspot/pull/425)) removed.
- New slide 5 shows the Trophies tab: an "On approach" chase card and three level rows with the ring badge. Noah picked it over an unlock-moment version.
- New folder `marketing/releases/v1.2.6/` with the deck source and all seven slides at 1206 × 2622 and 1320 × 2868. The other six slides match 1.2.5 pixel for pixel.
- Uploaded to App Store Connect on 2026-11-19: slide 5 replaced in both screenshot sets of version 1.2.6. No app change.

## 2026-11-18 — TestFlight build 124 for 1.2.6 (branch `claude/1-2-6-changelog-ed4cf0`)

- Build 124 cut from `main` at ce31085 and succeeded. It is build 123 plus the five set slots ([PR #433](https://github.com/landesbergn/tailspot/pull/433)), and is the build meant for the App Store.
- The multi-catch bonus ([PR #428](https://github.com/landesbergn/tailspot/pull/428)) is held for 1.2.7 (Noah).
- Readiness read before the cut: `main` green and no Sentry issues, but builds 121 to 123 saw one real tester (12 catches over 3 days) plus Apple's test devices, no `trophies_tab_viewed` on a store build, and no `trophy_near_shown` on any build.
- Push registration ([PR #427](https://github.com/landesbergn/tailspot/pull/427)) is confirmed on a store-signed install: one production token from build 122, registered 2026-11-16.
- Not done: the soak on 124, App Store Connect crash check, screenshot check against the new Trophies tab, release notes. Docs only; no code change.

## 2026-11-17 — Five set slots for caught types that had no home (branch `claude/add-to-set-4baa1f`)

- Noah's ask: a player's Boeing E-3B Sentry catch filled no set slot. A check of every military type players have caught found four more with no slot.
- Military set: Boeing E-3 Sentry (`E3TF`, `E3CF`), AH-64 Apache (`H64`), CH-53 Sea Stallion / Super Stallion (`H53S`, `H53`), Grumman E-2 Hawkeye (`E2`). Vintage & warbirds: Consolidated PB4Y-2 Privateer (`P4Y`).
- Tokens are full designators, never the bare name: "sentry" would pull in the Lancair Sentry 4T, "apache" the Piper PA-23, "privateer" the `PVTR` amphibian.
- Card backs: `TypeInfo.json` gains an `entries` record for each slot. The CH-53, E-2 and Privateer had no record before. `tools/generate-type-info.py` gains four Wikipedia title overrides; only the new records were kept from the regeneration.
- The E-6 Mercury already had a slot ([PR #328](https://github.com/landesbergn/tailspot/pull/328)); no change.
- Not done: military types nobody has caught yet (B-52, B-1, B-2, F-15, F-16, F-22, F-35, A-10, V-22, P-3 and others) still have no slot.
- Tests: seven catalog rows and slot assignments in `SetsCoverageTests.swift`.

## 2026-11-15 — Frame catch rule rolled out to everyone; multi-plane catches get a detector verdict (branch `claude/catch-rule-experiment-33d5ad`)

- Rollout: PostHog flag `frame-is-the-catch` went from a 50/50 split to 100% (flag version 6). No code change; users get the frame rule at their next cold launch or return from the background. Builds older than 1.2.4 (111), and sessions where the flag hasn't loaded, still run legacy because the code default is `.legacy`.
- Why now: Noah asked for an interim read on day 6 of the A/B planned to run to 2026-12-21, and chose to roll out. 57 people, no flips. Share of open days with a catch: frame 0.58 (23 people) vs legacy 0.50 (34), 74% chance frame is better, below the pre-set 90% bar, so a tie decided by Noah. Existing users only: 0.68 vs 0.65.
- The A/B notebook's "confirmed share" guardrail looked bad for frame (33% vs 64%) but was not a fair comparison: a detection counts as corroborated even on planes too small to expect one. Counting only `catch_detector_gate` rows inside the envelope, frame was 11 of 54 and legacy 45 of 116; without one heavy frame user, 11 of 31. Per-person averages 33% vs 45%, inside noise.
- Evidence gap closed: a frame multi-plane press already searched the still once per plane to place brackets, but only single catches recorded the result. Now every searched plane gets a `catch_detector_gate` event and a `detector_verdict` on its `catch_performed` row.
- `catch_detector_gate` gains `targets` (planes in the press) and `snap_conflict` (the search found a plane but a nearer target claimed it). Older builds send neither; read them as 1 and false.
- Suspicion is unchanged: only a single-target in-envelope miss can join the shadow signal, and only with enforcement on (`DetectorGate.raisesSuspicion`). Legacy multi-catches (zone clusters) are still not searched and carry no verdict.
- Tests: three new cases in `DetectorGateTests.swift` (the two new properties, and the suspicion rule).
- Still open: delete the legacy rule and make frame the code default after a watch period.

## 2026-11-15 — Push registration works on App Store and TestFlight builds (branch `fix/push-registration-app-store`)

- Found while testing the forgiven-streak-day push ([PR #426](https://github.com/landesbergn/tailspot/pull/426)): the production `devices` table held one `apns_token`, a sandbox token from Noah's development build on 2026-09-28. No released install had ever registered, so no challenge "overtaken" push has reached a real user since they shipped on 2026-09-27.
- Cause: `PushEnvironment.current()` read `embedded.mobileprovision` and returned nil when the file was missing, and `PushRegistration` skipped registration on nil. Apple strips that file from App Store and TestFlight builds, so only development-signed builds passed the check.
- Fix: new pure `PushEnvironment.resolve(provisioningProfile:isSimulator:)`. Simulator → nil. Real device with no profile → `production` (a store build; TestFlight uses the production gateway too). Real device with a profile → what the profile says, as before. The profile parser is unchanged.
- Tests: five new cases in `PushTokenClientTests.swift` for the rule (no profile, development, production, profile without push, simulator).
- Not verifiable on a development build, which always has a profile. Needs a TestFlight build: after one is installed with notifications allowed, `devices` should start showing rows with `apns_environment = 'production'`.
- No backend change. Existing installs register on their first launch of the fixed build if notification permission is already granted.

## 2026-11-14 — Forgiven streak days (branch `claude/streak-forgiveness-extensions-15f61d`)

- Noah's ask: forgive a day for everyone (an FAA ground stop, say) so a missed catch doesn't break anyone's streak, with a push to announce it.
- **Covered days** (`StreakCover.swift`): a forgiven day holds a streak together but never adds to its count, so every counted day is still a real catch. `Streaks.currentStreak` / `longestStreak` take the covered set; `Streaks.coveredDays()` is the one funnel the Profile, the reveal chip, the reminder planner, the weekly recap and the secret streak trophy all read.
- **Backend.** New `streak_forgiveness` table, public `GET /v1/streak-forgiveness` (60 s cache, 120/min per IP), and `npm run streak:forgive -- --day … --reason … [--push-title … --push-body … --min-build N | --only-device <id>] [--dry-run] [--remove]`.
- The app fetches the list on every foreground and applies it locally, so people with notifications off are covered too. The push is only the announcement and goes to devices whose recorded build is at least `--min-build`, because older builds ignore forgiveness.
- `--only-device <device id>` sends the push to one device with no build filter, for a test send before a real broadcast. Test against a far-past day such as `2000-01-01` and `--remove` it afterwards.
- The server now stores the build a push token came from (`devices.app_build`); it used to be logged and dropped.
- **Server deployed 2026-11-14 18:35 PT** as API release v65 (rollback target v64), from the PR branch, which was level with `main`. Migration 0012 was applied to prod first through the tracked `db:migrate` path (journal now 13), after volume snapshot `vs_4aqGB1vkBl9tPM8YAwoBJg`. Verified: `/healthz`, `/readyz`, `GET /v1/streak-forgiveness` returning `{"days":[]}`, no new Sentry issues, and `streak:forgive --dry-run` against prod (writes nothing). The app half is not released yet.
- **Field test 2026-11-15 (Noah's iPhone, 25-day streak, no catch yet that day).** Declared the day forgiven with no push: the toast and the Profile "No catch needed today" line both showed. A single-device push (`--only-device`, run on the Fly machine) arrived. `--remove` took the day back and the list is empty again. The first build with forgiveness will be 123 or later (122 is `main` with only the push registration fix, [PR #427](https://github.com/landesbergn/tailspot/pull/427)), so a broadcast uses `--min-build` of that build. A broadcast reaches nobody until store installs register tokens, which #427 fixes and a TestFlight install has yet to confirm.
- **Merged 2026-11-15 as 171c4b3; TestFlight build 123 (1.2.6) cut from it.** Build 123 = build 122 plus forgiven days and the multi-plane detector verdict change (#429). Broadcasts use `--min-build 123`.
- A forgiven day older than 7 days stays cached even if the server stops listing it, so an empty server list can't break old streaks; newer days follow the server, which is how a mistake is taken back.
- App surfaces: the Profile streak row reads "No catch needed today" on a forgiven day, one toast says why ("No catch needed today: FAA ground stop."), and the 5pm reminder skips forgiven days. The reminder can still fire on a day forgiven after the app was last opened, because the app can't be woken to cancel it.
- **Narrowed 2026-11-14 (Noah).** Earned freezes and a manual repair were built in the same round and then cut from this change: they soften every streak, can't be field-tested without missing days, and nothing yet says broken streaks are what loses people. They are parked, complete with tests, on branch `claude/streak-freezes-repair` and plug into the same covered set.
- The broadcast goes to everyone with notifications allowed, not only people with streak reminders on. Respecting that toggle is a separate change.
- **Deploy order:** apply migration `0012_streak-forgiveness.sql` to prod, then deploy the server, then ship the app. An un-migrated database fails device registration once the new server is live.
- Tests: `StreakCoverTests` (15) plus the existing streak suites (full `TailspotTests` 2,041 passing); backend `streakForgiveness.route`, `forgiveStreakDay`, `pushToken.route` (45).

## 2026-11-13 — Trophies rebuilt as levels, trophies and chases (1.2.6 train opens) (branch `claude/trophies-rebuild-738248`)

- Why: PostHog showed trophies were earned by accident and by volume, not chased. Four of the ten most-earned were secrets, trophy count tracked catch count, the heaviest players had run out, nothing was shareable, and the tab had no analytics.
- Existing achievements keep their ids, thresholds and ledger. `TrophyTracks.swift` groups them into 15 tracks with numbered levels, treats the rest as feats (secrets stay hidden), and picks up to three live chases.
- The ten pure-volume tracks (Logbook, Airframes, Heavies, Single aisle, Regionals, Rare finds, Days out, Night, Route calls, Points) are endless: past their hand-set levels they continue on a generated 1 / 2.5 / 5 series (Logbook 1,000, 2,500, 5,000…), twelve levels each, ids like `logbook.lv6`. Their ring is one arc toward the next level. Airlines, Places, Sets, Types and Heritage stay capped. Roster version 6.
- Levels read "Level 3 of 4" in plain digits; sections are On approach, Levels and Trophies; the post-reveal card is headed "On final".
- 13 new top levels (roster version 5), such as Airlines 60 and 100, Heavies 150, Rare finds 75. A reseed that grants more than three shows one recap, not a card each.
- The Trophies segment is rewritten: chases, a row per track, a feats grid, one glyph-ring badge everywhere, a badge detail sheet with the level ladder and a share card. The hex icons are deleted.
- The catch reveal is unchanged. When a catch leaves a track level one or two short (and unlocks nothing), an "On final" card (almost there) follows the reveal, once per level. A progress row on the reveal was built first and dropped: it made tall cards scroll (Noah, 2026-11-13).
- New events: `trophies_tab_viewed`, `trophy_detail_opened`, `trophy_share_opened`, `trophy_share_completed`, `trophy_near_shown`. `trophy_unlocked` gains `track` and `level`.
- Built by three Sonnet subagents (model, tab, reveal) with a review after each. Not yet checked on a device.
## 2026-11-13 — CLAUDE.md cleanup (branch `claude/claude-md-cleanup-6fcac8`)

- Both CLAUDE.md files trimmed to Anthropic's current guidance (under 200 lines, nothing Claude can read from the code, plain wording): root 203 → ~130 lines, `ios/CLAUDE.md` 225 → ~140.
- Working model updated: Noah weighs in on UI, workflows and product; code decisions are Claude's, without narration.
- Removed the doc-staleness Stop hook (`bin/doc-staleness-check`). It only fired on `main` with unpushed commits, which branch protection rules out, so it never ran.
- New `.claude/rules/` holds path-scoped rules (analytics identity, the `Catch` model contract, ADS-B errors) that load only when Claude touches matching files. `.gitignore` now keeps `.claude/` local except `rules/`.
- Test-timing measurement steps moved to CONTRIBUTING.md.

## 2026-11-13 — Multi-catch is a real thing: a paid bonus, a steady button, no wait (branch `claude/catch-multiplier-scoring-a94f12`)

- Noah: multi-catch "should be an actual thing". The ×1.5–×3 combo was removed on 2026-10-23 because the server never paid it, the button flickered between ×2 and a single catch, and the reveal took seconds to open.
- **Scoring v10 (Noah's numbers).** Each plane in a press of two earns +25% of its own base; each in a press of three or more earns +50%. Additive, like first-of-type and the guess bonus, so they stack without compounding. A rare caught in a double is 50 + 13.
- **The server decides, with no new wire field.** Every row of one press already carries the same `caughtAt`, so the server counts the distinct airframes a device caught at that instant (`press_size`, migration 0013). When a second plane of a press arrives, `reconcilePress` re-scores the first. Builds already on phones get the bonus without an update. Only fresh planes count: an already-caught plane makes no row.
- **Past multi-catches are paid too.** Migration 0013 backfills `press_size` for every old press; the v9→v10 `npm run rescore` then adds the bonus. That is the combo the reveal showed from 2026-05-21 to 2026-10-23.
- **App.** `Catch.pressSize` (optional, additive) is set at catch time and backfilled for old and restored rows by the same rule. The reveal page, the multi-catch summary, the Hangar row, the detail card, the share card and the weekly recap all show a "DOUBLE CATCH" / "TRIPLE CATCH" line through `ScoringBonuses`, pinned to the server's fractions by `scoring-bonuses.json`.
- **Steady button (`PressHold`).** A plane the rules chose stays in the press for 0.6 s after they drop it, while it is still on screen. Joining is immediate, a plane that leaves the frame goes at once, and the press never grows past its cap. Both catch rules; who qualifies is unchanged, so the A/B is not disturbed.
- **No wait.** A multi-catch now opens its reveal at the tap, as single catches have since 2026-08-13: each fresh plane starts from live feed data and the viewfinder frame, and its photo and route arrive when the pipeline finishes. PostHog (60 days, Release builds): the old flow took 1.2 s at the median and 1.8 s at p90 under the new catch rule, mostly one detector search per plane. `catch_pipeline_timing` reports the new path as `mode: multi_shell`.
- Not changed: who is in a press under either rule (the A/B reads 2026-12-21), and the pipeline's own speed (each plane's detector search still decodes the photo again).
- Code review fixes (2026-11-15, [PR #428](https://github.com/landesbergn/tailspot/pull/428)): the rescore re-counts presses and raises a stale `press_size` (covers a press uploaded between migration 0013 and the deploy, and a failed insert-time count); `reconcilePress` and `recreditGuess` each write only if the row is as they read it; `CatchDeletion` lowers the press size of the other planes when a plane is deleted before it uploads; `CatchBackfill.pressKey` matches presses to the millisecond.
- Wrench panel rebuilt (2026-11-15, Noah: "basically unusable"): it had grown past the screen, with switches under the capture button, buttons on top of the bottom bar, and streak buttons truncated to "S…". It is now one scrolling, near-opaque card that ends above the capture button: readouts, then ACTIONS and STREAK as two-column grids with whole labels, then SWITCHES, then the nearby list. Debug builds accept `-tailspotShowDebugPanel` to open it at launch.
- **Needs Noah's go-ahead, in this order:** snapshot the DB, apply migration 0013 to prod, deploy the API, then dry-run the rescore and review the delta and any changed weekly or monthly winner before applying it.

## 2026-11-12 — Placeholder callsigns show the tail number (branch `claude/catch-000000-issue-5eeec5`)

- Noah's Challenger 300 catch (N549FX, 2026-11-08) read "00000000 · PRIVATE". The plane's transponder broadcast all zeros as its flight ID, and adsb.lol passes that through.
- New `Callsign.clean` treats a blank callsign, or one with no letters and no non-zero digits, as no callsign. It runs on feed decode (new catches never store one) and at the display and route-lookup sites that read stored catches, so old rows render right without a data change.
- Cards now name a plane by its callsign, else its tail number (the Hangar row's order). That applies to every callsign-less catch, not just placeholders.
- Route backfill skips placeholder callsigns instead of looking up `/v1/routes/00000000`.

## 2026-11-12 — Scoring v9 live on prod (tier audit server rollout, #406)

- 1.2.5 went live, so the server half ran in the documented order: DB volume snapshot, `typecodes` ingest from the shipped `AircraftTypes.json`, deploy (API v63), rescore dry run, review, apply.
- 744 of 24,627 catches changed tier; leaderboard total 411,450 → 428,681 (+17,231). Biggest moves: Common → Uncommon 559 (+7,093), Common → Rare 104 (+5,340), Common → Legendary 4 (+2,450); Epic → Rare 13 (−862). All-time top 8 unchanged.
- Earlier the same night (2026-11-11), API v62 shipped the weekly recap's `lastWeekRank` / `lastWeekPoints` with scoring held at v8.

## 2026-11-11 — Bonus round shows up more often (branch `feat/guess-round-cadence-2in3`)

- PostHog: since the 2026-08-25 bump, about 13% of catches got the route bonus round, sliding to about 10–11% in early November. Players answer about 88% of the rounds they see.
- `GuessScheduler` now rolls 2-in-3 (was 1-in-2) with no forced gap after a round (was 1 catch). Eligible catches go from about 1 in 3 getting a round to about 2 in 3, so roughly 25% of all catches instead of 13%. Noah's call.
- The gap guard stays wired; `minimumGapCatches` set back to 1 restores it.
- Eligibility is the bigger limit: only about 40% of catches are fresh single catches with a usable route. Not changed here.
- Client-only cadence change: no backend, scoring or schema change. `GuessSchedulerTests` updated for back-to-back rounds and the new long-run band.

## 2026-11-10 — Card-back descriptions for the rare tail (branch `claude/missing-back-description-d34937`)

- Tester report: an EDRA Paturi card back had no description. Only the 302 family-set variants had a Wikipedia article bundled; everything outside the sets showed none.
- The TypeInfo generator now matches every other typecode in `AircraftTypes.json` to its article, with strict checks (aircraft short description, matching designator or numbers, no disambiguation pages). 885 of 2,311 now have one. Wikidata specs only ride along when the article names the exact variant.
- The card back uses the family article when there is one, else the typecode's. Family records are unchanged.
- The Paturi stays blank: Wikipedia has no article on it.

## 2026-11-09 — Weekly recap in the Hangar (branch `claude/weekly-recap`)

- New banner above the Hangar's segment switcher: "YOUR WEEK · NOV 2 – 8 / 9 planes caught", shown all week for the previous Monday-to-Sunday week when it has catches. X hides it until the next week.
- A Monday 09:00 notification ("Your week in planes") opens the recap directly. It only goes to people who already allowed notifications and caught something that week, stays quiet on the camera, and has a "Weekly recap" toggle in Settings.
- The leaderboard's champion banner is now a gold plaque under the podium, and on the WEEK tab it also shows how you finished last week, with a link to your recap.
- The plaque shows the champion's final points (frozen on the server when the week or month closed). The recap's X now sits exactly where the leaderboard's does, so it no longer jumps when the recap opens.
- Champion and your week are now one plaque row: the champion on the left, your finish ("#12 · your week") as a chip on the right Until the rank is known, the chip is just a "Your week ›" button.
- From the Leaderboard or Profile the recap now opens one level down with the back chevron (titled "Your week"), not as a second sheet whose X never quite lined up with the one under it. The Hangar banner and the Monday notification still open it as a sheet with the X.
- Profile gets a LAST WEEK card under the numbers (mini bars, planes, your rank, points and new types) that opens the recap.
- Finish 1st, 2nd or 3rd and your recap turns gold, silver or bronze, with a medal, "You won the week" / "Second place" / "Third place", and a matching share image.
- Tap opens the recap card: catches per day with the count on each bar, new tails, the standout catch (tap opens its detail), and last week's final weekly rank, points, new types and the current streak. "Share my week" sends a 9:16 image plus text with the "Weekly Recap" App Store campaign link.
- Backend: the week leaderboard's `me` adds `lastWeekRank` / `lastWeekPoints` (additive). Until it's deployed the rank shows "—".
- Everything except the rank is computed on the device from the Hangar, with the streak engine's frozen day keys.
- Stress pass at the top of the board (470 catches in a week, a 140-catch day, 90 new types, a 312-day streak, five-digit points, a four-digit rank, a week spanning two months): everything fits. One fix: on the podium share image the badge line squeezed a long headline to "I caught 470 planes this w…"; the headline now keeps both lines and the photo gives up the height. `WeeklyRecapStressSnapshotTests` keeps the renders.
- Events: `weekly_recap_shown`, `weekly_recap_opened`, `weekly_recap_dismissed`, `weekly_recap_shared`.
- Tests: `WeeklyRecapTests` (week math, new counts, standout, points, copy, presentation) and a `WeeklyRecapSnapshotTests` visual pass.

## 2026-11-05 — Leaderboard catch count matches the Hangar (branch `claude/catch-count-discrepancy-61f350`)

- Noah's Hangar showed 588 catches and the all-time leaderboard 605. The 17 extra were catches deleted before #295, when a Hangar delete never reached the server.
- New one-time launch reconcile (`HangarReconcile.swift`) deletes those server rows for every user: server catches missing from the Hangar, caught on or after the oldest Hangar catch. It skips on an empty Hangar or a restore prompt, refuses if more than half would go, and reports `hangar_reconciled`.
- Policy: the phone is the source of truth. The same run re-sends phone catches the server is missing, and never deletes a catch on the phone.
- The Hangar list's long-press delete now fires `catch_deleted` (the event moved into `CatchDeletion.delete`); before, only deletes from the catch detail screen were counted.
- Tested on Noah's phone: prod went from 605 to 588, matching the Hangar.

## 2026-11-05 — Hangar detail opens the catch you tapped (branch `claude/swa503-picture-misalignment-6ca661`)

- Field report: tapping today's SWA503 in the Hangar opened SWA4842 from Jul 23, with a different photo, route and date. Both were catches of the same Southwest 737, so they share one Hangar row.
- The cell renders the row's most recent catch, but the detail rendered its earliest (`row.firstCatch`). The detail now renders `row.mostRecent`, so the card always matches the cell. No "first caught" line was added (Noah's call).
- `CatchDetailViewTests` pins the detail's catch to the cell's.
- Delete (the detail's trash button and the row's long-press menu) now removes only the catch on screen: its photo, its row and its server copy. It used to remove every catch of the airframe, including ones the screen never showed. Both sites share `CatchDeletion.delete`; `CatchDeletionTests` cover it.

## 2026-11-05 — Full-screen catch photo: working X, true full screen, smooth zoom (PR #411)

- Tester report: after a catch, the full-screen photo's X sat under the status bar and did nothing. The open viewer was hosted inside the morph layer's `.ignoresSafeArea()`, which removed its top inset.
- The open viewer is now its own full-screen cover, so it fills the screen from a sheet (the Hangar detail) too, not just from the reveal.
- The zoom never actually animated: the morph view was inserted in the same update that animated it, so SwiftUI drew it at the end value. Tap-open and close now start their spring from the morph's `onAppear`. The X fades in, and the morph carries the hero's rarity border so it no longer pops back on landing.
- Tests mirror both hosts (reveal cover, Hangar sheet): viewer presented, black to the top edge, X below the status bar.

## 2026-11-04 — Card back: full airline list (branch `claude/airline-table-clarity-expand-681562`)

- The catch log's "+N MORE" row on the card back now ends in "SEE ALL ›" and opens a sheet listing every airline you've caught that type with, with counts. Same tap and swipe handling as the Wikipedia "MORE ›".
- A "YOUR CATCHES BY AIRLINE" label over the rows was tried and removed on the device pass; the sheet keeps it as its header.

## 2026-11-01 — Aircraft tier audit, two rounds (PR #406, branch `fix/full-aircraft-tier-audit`)

- Round 1 (2026-10-25), curated: 309 tier changes and 187 category corrections across 348 entries. BelugaXL and Dreamlifter Legendary; A300-600 Epic → Rare, 727-200 Legendary → Epic. Fixed over-broad airliner prefixes and military-role omissions; removed dead overrides.
- Round 2 (2026-11-01), evidence: uncurated fixed-wing GA was a blanket Common, and 1,640 of those types had never been caught. Now tiered by real catches (prod `catches`, 11,165 airframes) and US fleet (prod `registry`), both checked in under `tools/data/`. 1,188 types move up from Common; thinly caught classics (PA-24, C180, Beaver, the RVs) become Uncommon. Curated tiers untouched.
- Scoring version 9. Reload `typecodes` before deploying the server, then rescore. Production untouched so far.
- `tools/test_aircraft_tiers.py` now runs in the every-PR Unit tests job. Decisions, rule, ledger and rollout: [tier audit](docs/reviews/2026-10-25-tier-audit.md).

## 2026-10-31 — Beauty pass (branch `claude/beauty-pass-2026-10-31`)

- Seven per-surface design audits from rendered screens, skeptic-verified; ~35
  craft fixes across the HUD, reveal, Hangar, Profile/Settings, restore,
  Challenges and share; a before/after visual check per surface, with its
  regressions fixed or reverted.
- New Brand helpers: `monoTight` (tight B612 commas/periods) and `Font.eyebrow`.
- Device pass: Noah preferred the original one-line code + city guess chips;
  the split chip was reverted.
- Multi-catch rebuilt: each plane plays the real single-catch reveal in turn
  (progress strip, chime ladder), then a summary card in the reveal's style.
  The magenta fan of tilted holo cards is gone.
- Big swings left for Noah's call (B612 on artboards, onboarding back chevron,
  create-sheet rebuild, Hangar glyph, 1ST badge). Review doc in `docs/reviews/`.

## 2026-10-31 — Faster local test runs (branch `claude/test-suite-speed`)

- Snapshot helpers no longer block the main thread: nine `RunLoop.main.run(until:)`
  settle spins became `await Task.sleep` of the same length. Local in-process
  time, best of four: 154.7 s → 117.2 s. The four suites that write the handle
  into `UserDefaults.standard` nest under one `.serialized` parent so their
  awaits can't interleave.
- LargeHangarBudgetTests measures its 10k full `Trophies.inputs` pass once for the
  three checks that compare against it.
- CI comment corrected: with `-parallel-testing-enabled NO` Swift Testing runs
  serially, so CI time is unchanged. CLAUDE.md → Tests gains the no-spin rule
  and how to measure.

## 2026-10-30 — One way out of every screen (PR #398)

- From Gary's tester letter: X top right closes any screen back to the camera,
  chevron top left goes back a level, both 44 pt drawn (`ChromeButton`;
  native `Button(role: .close)` on system toolbars). "Done" is gone; forms keep "Cancel".
- Reveal and trophy: readable 14 pt "Continue" instead of faint 11 pt "tap to
  continue"; new `reveal_dismissed` event (method + dwell).
- Profile/Leaderboard X needing two or more presses: the camera stop under an
  open sheet detached the preview layer's session, which left the sheet's
  toolbar buttons waiting for a second touch. The preview now hides while
  stopped instead (`CameraPreview.setSessionActive`).
- `ChromeButton` drew at 58 pt on device: `.buttonStyle(.glass)` pads its
  label, by a different amount on iOS 26.5 than 26.6+. It is now a fixed
  44 pt circle with `.glassEffect(.regular.interactive())`, pinned by a
  layout test; the catch card's top gap is back to 16 pt.
- Profile's Share moved top-left so the X has the top-right corner alone.
- Audit and decisions: `design/back-controls-audit.html`.

## 2026-10-25 — Frame-is-the-catch behind a PostHog flag (branch `feat/frame-catch-flag`, PR #229)

- The new catch rule now ships dark. PostHog boolean flag
  `frame-is-the-catch` turns it on per person or cohort; off, unloaded or
  keyless means the shipped rule, so App Store behaviour is unchanged.
  The value changes only at cold launch or foreground, never mid-aim.
- Debug builds: the wrench "New catch rule" switch overrides the flag on
  this phone, with "Follow PostHog" to drop the override; NEW CATCH RULE
  badge under the zoom pill while the new rule is live.
- Merged 56 main commits. Streak debug tooling kept from main; first-label
  tap telemetry wired into both modes' tap paths.

## 2026-10-25 — Catch card backs (PR #388)

- Every catch card turns over (3D flip, button or swipe) to a back with the
  Planespotters photo of the airframe (else a Commons type photo), "you and
  this type" from the Hangar, bundled Wikidata specs, and a live Wikipedia
  summary. Hangar detail and the reveal (reveal fetches nothing until the
  first turn-over). New `catch_card_turned` event. Detail in PLAN §9.
- Type photos 286 → 301 of 302: the generator also tries an article's other
  photos (Cessna 152 now uses its own article, photo and specs).
- Device-pass changes: "NO PHOTO AVAILABLE" panel instead of the sky
  placeholder; YOU AND THIS TYPE is first caught plus a catch log by operator
  (catch count and family progress dropped); the Wikipedia teaser opens a
  sheet with the whole intro paragraph.

## 2026-10-24 — Security audit (branch `worktree-security-audit-2026-10`)

- Four parallel reviews (backend auth, backend catches/challenges, web + CI,
  iOS), each finding re-verified against the code before fixing. No authn
  bypass, IDOR, SSRF or injection.
- Backend: generic 5xx bodies, Sentry param scrub, `caughtAt` range,
  callsign bounds, IPv6 /64 keys,
  handle race → 409, dependency bumps. Web: headers on every response, HSTS,
  pinned flyctl action. iOS: replay masks for the map and coordinates,
  https-only external links, path-safe ids. Open items in PLAN §9.

## 2026-10-24 — Upgrade-launch budget test (branch `test/big-hangar-launch-budget`)

- `LargeHangarBudgetTests` now covers the first launch after a trophy
  roster bump (1.2.2 → 1.2.3 went 3 → 4) on a 10,000-catch Hangar with an
  undated ledger: four trophies granted, one inputs pass and at most one
  date pass, under a wall-clock ceiling. A DEBUG-only counter (`TrophyAchievementDates.prefixEvaluations`)
  makes the date-pass check exact; the clock alone let a 20-pass launch
  through. About 2 s of CI.

## 2026-10-23 — "Make the app much better", batch 1 + wave 2 (PRs #355–#363, #366–#370)

- Batch 1 (integrity, measurement, polish): route-guess bonuses reach the
  server again, activation telemetry, memoized trophies, four earnable
  trophies, the leaderboard standing line, MetricKit, set correctness,
  accessibility, reminders honesty.
- Wave 2 (Noah's calls): Share on every reveal, honest multi-catch points,
  120-day rating spacing with Rate/Feedback rows, one notification re-offer,
  a steering pill for first-timers, and a one-time re-credit of past guesses
  (backend deployed 2026-10-23).
- Detail in PLAN §9.

## 2026-10-20 — adsb.fi becomes the primary feed (branch `claude/adsbfi-primary`)

- Second outage, caught by the new alerts within 5 minutes: adsb.lol 429'd
  the dedicated IP. Its headers publish the real limit, 500 requests per day
  per client, which the once-a-minute readiness canary alone exceeded.
- Default chain is now adsb.fi primary, adsb.lol fallback (and routes).
- The canary answers from phones' own recent successful fetches and only
  fetches for itself without that proof. Upstream 4xx errors log the
  rate-limit headers.

## 2026-10-19 — adsb.fi becomes the fallback feed (branch `claude/adsbfi-fallback`)

- airplanes.live still 403s from the dedicated egress IP; its error body asks
  projects to email for access. A fallback that cannot be reached is none.
- `AdsbFiProvider`: the adsb.lol client pointed at adsb.fi's v3 path (same
  rows, same `now`). Default composite is now `adsblol+adsbfi`;
  `POSITION_PROVIDER=airplaneslive` remains for if access is granted.
- Attribution for adsb.fi on the site's attributions page and the Settings row.

## 2026-10-19 — Feed-outage alerting (branch `claude/tailspot-monitoring-alerts-1d2fb3`)

- Sixteen days of 503s from `/v1/aircraft` (adsb.lol 429 + airplanes.live 403
  against Fly's shared egress IP) reached Noah through users, not monitoring:
  the uptime monitor watched `/healthz`, `/readyz` checked only the DB, and the
  Sentry rule emailed once per new issue.
- `/readyz` now probes the position feed through the live tile cache
  (`src/routes/feedProbe.ts`) alongside the DB; the uptime monitor points at it.
- A second in-process alerter reports "both providers failing" as a fatal
  Sentry message, separate from the degraded "serving the fallback" one.
- New Sentry rule re-notifies hourly while an error-level issue keeps firing;
  new PostHog alert on unique users seeing the error pill.
- Root cause (shared egress IP reputation) fixed the same night: Noah OK'd a
  static egress IP (`fly ips allocate-egress`, 209.71.113.155); adsb.lol
  answered it within three minutes and the feed recovered.

## 2026-10-11 — Classic-jet tiers (branch `fix/classic-jets-tiers`)

- From Noah's Fleet Week weekend review: T-33 → epic; Sabreliner 40/60 and
  75/80, Learjet 23/24, Jet Commander → rare; Sabreliner names fixed.
  Scoring version 8. Build 107.

## 2026-10-11 — Warbird names and tiers (branch `fix/warbird-names-tiers`)

- Noah's T-33 catch read "Lockheed AT-33", Common. Fixed names for T33, P38,
  F86, A1, TBM, T6, SPIT, MG15, MG17; re-tiered ten warbirds (rare/epic).
- Sets: Hornet / Super Hornet slot; the Daher TBM slot excludes the TBM
  Avenger. Scoring version 7.

## 2026-10-10 — Catch uploads without a callsign (branch `fix/catch-upload-422`)

- `POST /v1/catches` 422'd any catch whose `callsign` key was absent, which
  is how iOS encodes a nil callsign (`encodeIfPresent`). Planes with no
  flight id (military MLAT, much GA) never uploaded; the app retried them
  forever and logged nothing. Present since June.
- Server: absent callsign ≡ null; every 422 logged with its reason.
- iOS: callsign encodes as an explicit null (ships in 1.2.2).

## 2026-10-10 — Fleet Week catch audit (branch `claude/review-recent-plane-catches-cccd5f`)

- Noah's SF Fleet Week catches: Patriots Jet Team L-39 (common, too low), USAF
  T-6A shown as "Hawker Beechcraft 3000", P-51 shown as "A-36 Mustang", and
  AF9E20 (a VQ-3 E-6B out of Travis, per the ADSBx db, tar1090-db, its adsb.lol
  track and the airshow lineup) with no type at all.
- Prod registry heal: reviewed fill-missing delta from that day's ADSBx
  `basic-ac-db` (39,713 rows), guarded against changing any existing value,
  backups kept; `rescore` moved 102 Unknown catches up for +1,040 points.
- `AircraftTypes.json`: name overrides for TEX2 / P51 / F18S / F18H, military
  category for F18H / F18S / TEX2, re-tiers (Hornets legendary, TEX2 epic, L39
  rare), scoring version 6. Vintage T-6 set slot excludes TEX2.
- Correction to the first-pass analysis: the "11 Unknown military catches"
  were duplicate-catch telemetry rows, not Unknown catches. The real gap was
  that two catches (U-2, E-6B) never uploaded, which led to the 422 finding
  (split into its own task).

## 2026-10-05 → 10-07 — Share sheet: shapes + destinations (branch `claude/serene-feynman-x71op3`, PR #317)

- The share pill on the catch detail screen opens a new `CatchShareSheet`
  (Strava / Spotify pattern): a swipeable preview of every shape on top
  (Post 4:5, Square 1:1, Story 9:16, full Card, with named chips), and
  destinations underneath. What you see is what you send: Save, Copy,
  Messages and More act on the shape on screen.
- Destinations: Instagram Story, Instagram Post (each flips the preview to
  its shape), Messages (composer with image + App Store link), Copy (image
  to clipboard), Save (to Photos), More (system sheet with the link).
- Story background picker: blurred catch photo, rarity glow, or dark.
- Instagram Story goes straight into Instagram's story editor (card sticker,
  `InstagramStories`) once `META_APP_ID` is set; until then a flattened
  1080×1920 image through the system share sheet.
- Fixed on device 10-07: Instagram showed "Content currently unavailable"
  for SwiftUI `ShareLink` items (lazy Transferable image + text), so every
  destination now hands a plain `UIImage` to `UIActivityViewController`,
  Instagram's without text. Save Image was missing because the app never
  declared `NSPhotoLibraryAddUsageDescription`; added.
- Post/Square card (`CatchShareCompactCard`): header aligned to the photo
  edges, concentric photo corners, split-flap name runs the card width,
  points on the callsign baseline.
- Messages tile in Messages green with a white bubble (Strava's share row).
- Share funnel fully instrumented (`CatchShareAnalytics`, 10-08):
  `catch_share_opened` (share pill, its pre-sheet meaning),
  `_format_selected` (format + via swipe/chip/destination),
  `_backdrop_selected`, `_destination_tapped`, `_completed` (+ method: the
  chosen activity type, sent, saved, copied, instagram_handoff),
  `_cancelled`, `_failed` (Save: photos_denied / error), `_closed` (shared,
  formats_viewed, last_format). Save moved to PhotoKit so success and
  refusal are observable; a refusal offers Settings.
- Tests: every format's pixel size + catch-photo pixels, transparent sticker
  corners, Instagram URL + pasteboard keys, hosted share-sheet snapshots
  per page (`CatchShareSheetSnapshotTests`).

## 2026-10-04 — 1.2.1: fix the 1.2.0 launch hang on big Hangars (branch `fix/trophy-backfill-launch-hang`)

- A public user upgrading 1.1.1 → 1.2.0 (build 102, live 2026-10-03) with
  ~4,700 catches got a black, frozen screen on six launches over ~11 minutes,
  until one launch stayed open long enough to finish. Shipping as 1.2.1. 1.2.0's trophy-date backfill searched
  chronological prefixes of the whole Hangar for every earned trophy,
  synchronously in the launch `.task`, and wrote the dates once, at the end.
  For 4,600 catches that was 36 s on the simulator, so the watchdog killed
  the app, nothing was saved, and the next launch started over.
- The launch pass now spends at most one prefix pass (a fast path that dates
  every trophy the newest catch crossed, which covers live unlocks). The rest
  runs in `TrophyUnlockCenter.finishAchievementDates()`. It sleeps 10 ms
  between passes, saves each date as soon as it is found, and stops on
  cancellation or if a catch it is reading gets deleted. The Trophies tab
  uses the same async path.
- Each pass is also ~6× cheaper. Nearly all of `Trophies.inputs` (~2.7 s
  per pass for 4,600 catches, optimized build) was the Set Master check: every
  locked set entry scanned every catch with substring matches. It now scans
  `CardSets.distinctMatchKeys`, one key per distinct (typecode, model,
  canonical) tuple, keeping the first occurrence, so the result and the
  catch that fills each slot are identical. One pass went 2.65 s → 0.42 s,
  the full date search 34.6 s → 5.6 s. The Sets screen uses the same keys.
  This also speeds up the single pass 1.1.1 already ran at launch and on
  every catch.
- Known leftovers: the async backfill still runs each pass on the main
  thread (worst case ~0.4 s hitches for a few seconds after an upgrade,
  once). The Trophies tab can run a second backfill alongside the launch
  one; the results are the same, the work is duplicated.

## 2026-10-02 — Fewer false "Tailspot unreachable" pills (branch `unreachable-pill`)

- Most of these pills weren't outages. Metadata lookups run in `.task(id:)`s
  that SwiftUI cancels whenever the visible set or the lock target changes.
  The cancellation (`URLError.cancelled`) raised the pill straight away,
  usually right as the last plane left the frame, which is when the
  empty-sky pill shows. Cancellations are now ignored everywhere
  (`ErrorCopy.isCancellation`), and metadata failures no longer raise the
  pill at all. Only the position poll does.
- Cold start and resume: the first poll failure used to surface at once.
  The grace is now time-based: 8 s with no data or stale data (>60 s old),
  30 s with fresh data. During the short grace the empty-sky pill says
  RECONNECTING…. `stop()` resets the failure streak so it can't carry over
  a background trip.
- Weak signal: timeouts and DNS failures now read "WEAK CONNECTION —
  RETRYING" instead of blaming Tailspot. Refused connections, HTTP errors
  and decode failures still read "Tailspot unreachable".
- New telemetry: `adsb_fetch_error_shown` (once per surfaced streak: bucket,
  error code, streak length) and `adsb_fetch_recovered` (every streak,
  including the quiet ones).

## 2026-09-30 — Challenges discovery dot on the Profile tile (branch `challenges-profile-dot`)

- The Profile Challenges tile now carries the cyan discovery dot until the
  hub has been opened once, the same dot as the Leaderboard flag. Before
  this, the flag inside the Leaderboard sheet was the only cue that the
  feature existed, for new users and for people updating alike.
- The catch screen's bottom-bar Leaders button gets a slightly bigger
  (11 pt) dot under the same condition, for discovery only. A user in a
  challenge sees no count there, so the AR view stays quiet. This overrides
  spec §3.4's "no dots on the AR bottom bar" (Noah, 2026-09-30).
- `ChallengeEntryIndicator` is the one rule for both entry points: the count
  of challenges you're in wins, then the dot, then nothing.
  `ChallengeDiscoveryDot` is the shared view. The tile's VoiceOver value
  reads "new" while the dot shows.

## 2026-09-30 — Change your handle from Profile (branch `handle-edit-sheet`)

- Tapping the handle (or avatar) on Profile opens a half-height sheet to
  change it: field prefilled, Save in the top bar, a note that the old
  handle becomes free for anyone. A small pencil marks the handle as
  editable. "CLAIM YOUR HANDLE" opens the same sheet in its "Pick a handle"
  mode instead of pushing Settings. Design picked from three mocks
  (sheet / inline / pushed screen); no confirm step and no suggestions on
  "taken" (Noah, 2026-09-30).
- Settings' SPOTTER section is now one `Handle @x ›` row that opens the same
  sheet, replacing the always-editable field and Save button.
- `HandleClaimer` is the one claim round-trip for the sheet and the
  Challenges claim card, and `HandleRules` the one format check (ASCII only,
  matching the server). A failed save no longer keeps the new handle on the
  phone; the old Settings save did, which is one way a device ends up
  showing a handle the server never recorded.
- `handle_claimed` gains `source` values `profile` and `settings`, and a
  `failed` result for network errors.

## 2026-09-29 — Handle sync failures reported (branch `handle-sync-telemetry`)

- A TestFlight tester (blue_hour) got "Claim a handle first" when creating a
  challenge. Their phone had `blue_hour` from the old shared onboarding
  chips, but a throwaway install (0 catches, likely App Review) had claimed it
  on the server on 2026-07-28. `HandleSyncer` hit a 409 on every foreground
  and only logged it, so they were also missing from the leaderboard for two
  months. Fixed in prod by clearing the handle on the throwaway device; the
  tester's app reclaims it on next open.
- `HandleSyncer` now sends `handle_sync_failed` with `result` = `taken` or
  `transient` and the `handle` it tried, so stuck devices show up in
  PostHog. It fires on every foreground a device stays stuck; count distinct
  persons. The 422 revert keeps its existing `handle_claimed` event.
- Not a bug: PostHog person `handle` does update on rename. SQL that reads
  `person.properties.handle` off events gets the value at ingest time
  (person-on-events), so old events show old names; query the `persons`
  table for the current one.
- Still open: challenge create/join sheets gate on the local handle, and a
  409 is not surfaced to the user in the app.

## 2026-09-29 — Standings catcher count

- All Time, Weekly, and Monthly show at most 50 positive-point public catchers,
  followed by “N more catchers” when more than 50 qualify in that period.
  Removes the anonymous-global footer. The additive `totalCatchers` response
  field counts enabled, named catchers with positive period points before the
  row limit; older servers omit the footer. Deploy the backend before the app.

## 2026-09-29 — Challenge invite link preview (branch `challenge-invite-preview`)

- Sharing a challenge invite into Messages showed the App Store listing
  image, because the invite link redirects there. The share sheet now
  supplies its own link metadata: a rendered card with the creator, the
  challenge name, its window and the code (`ChallengeInviteCard.swift`),
  so iMessage shows that instead. Other apps that fetch the link
  themselves are unchanged.

## 2026-09-28 — Review fixes for #287 / #294 (branch `fix/review-schedule-slack-air-beetle`)

From Noah's `/code-review` of #287, #293, #294 and #295.

- **Scheduled start (#294):** a stale start was moved to exactly the
  15-minute limit, so it went stale again within the minute and a Create
  tap could silently do nothing. It now moves to the first whole minute at
  least `minLead + 60 s` out, and `submit()` re-runs the check before its
  guard.
- **Air Beetle slot (#287):** `RV6` is ICAO's code for the AIEP Air Beetle,
  but Van's RV-6/6A catches carry it too, so a Van's RV-6 filled the Air
  Beetle slot — both by the code and by the display name the naming table
  builds from the code. `CardSetEntry.ambiguousTypecode` keeps the code for
  rarity but matches `modelTokens` against the catch's own recorded model
  only; the Air Beetle sets it.
- **Deployed:** the #295 delete route shipped as **API release v43**
  (2026-09-28, no migration); phones' queued deletes send on next open.

## 2026-09-27 — Challenges UI tweaks (branch `worktree-challenges-ui-tweaks`)

Seven device-screenshot notes from Noah, client only.

- **Tap the invite code to copy it** (copy glyph beside CODE, flips to COPIED
  with a haptic; `challenge_invite_shared` with `method: copy_code`).
- **Scheduled start:** the date picker's range is fixed at render, so a start
  at the edge went stale while the sheet sat open and the picker showed a time
  the form called "too soon". The sheet now re-checks every 15 s and moves a
  stale start to the earliest valid minute with a note ("Moved to 5:02 PM:
  starts need at least 15 minutes' notice so friends can join."). Backstop
  messages say which rule broke and name a time that works ("Too soon…",
  "Too far out… pick Oct 11 at 4:45 PM or earlier").
- **Clear (x) button** in the challenge name field.
- **"No contest" reads "Tie"** when two or more spotters finished (the server's
  `no_contest` with ≥2 is always 0–0); a solo no-contest keeps "No contest".
- **Standings discs** show the ordinal only ("T-1st" overflowed 34 pt); tied
  rows say "tied · N catches".
- **Profile tiles:** Map and Challenges match heights, share a fixed icon slot,
  and the subtitle wraps to two centered lines instead of shrinking edge to edge.
- **Join preview:** the details and rules cards span the full width.
- **Round 2 — counts, not sentences:** the Profile Challenges tile and the
  Leaderboard flag carry a small cyan count badge of the challenges you're in
  (live + upcoming; `ChallengesModel.activeCount`). The tile's headline subtitle
  and the Leaderboard's live strip are gone, and `ChallengesEntryCopy` (the
  sentence builder that fed both) was deleted. The hub's IN FLIGHT challenges
  are compact rows ("2nd · 380 pts · 48m left") like ON DECK and FLIGHT LOG.

## 2026-09-27 — Deleted catches stop counting (branch `fix/deleted-catch-stops-counting`)

Bug (Noah): deleting a catch in the Hangar only deleted it on the phone. The
server kept the row, so it still counted toward leaderboard points and live
challenge scores, and came back on a Hangar restore.

- **Backend:** `DELETE /v1/catches/:catchUuid` (bearer; per-IP meter before
  auth, then the per-device upload limiter; 400 on a malformed uuid; **204
  whether or not a row existed**, so retries are safe). Hard delete scoped to
  the caller's device: nothing references `catches`, so there is **no
  migration**, and every reader (leaderboard windows, challenge scorer,
  restore, stats) drops the catch without a filter change. Frozen results
  (decided weekly/monthly crowns, finished challenges' frozen standings) are
  not recomputed.
- **App:** `CatchDeletionSync` — both Hangar delete paths capture the catches'
  `serverUuid`s before `modelContext.delete`, queue them in UserDefaults, and
  send the DELETEs; the queue drains again on every app open, so an offline
  delete lands later. A device with no stored token skips the network (it
  never uploaded anything). `CatchUploader` now skips rows deleted mid-sweep
  and, if a delete lands while a POST is in flight, queues a delete for it.
- **Deploy order: backend first**, but either order is safe: the route never
  404s (it answers 204 for a missing row), so the client treats a 404 as "this
  server doesn't have the route yet" and keeps the delete queued.
- **Review fixes (local high review, before PR):** SwiftData's `isDeleted` is
  only true between `delete()` and `save()`, so the uploader now treats a row
  that left its context as gone. The server keeps no tombstone, so the app
  keeps a bounded **deleted ledger**: after each POST the uploader checks it
  and re-sends the delete if the POST landed after the DELETE. Hangar restore
  skips ledger uuids and discounts unsent deletes from the server total. The
  queue is MainActor-serialised with one drain at a time (a concurrent
  read-modify-write could drop a uuid). The drain runs off the foreground
  path; a network error, 401/403 or 429 stops the pass; an unreadable token
  keeps the queue. Backend: deletes have their own 120/min limiter, log
  `{deviceId, removed}`, and re-run the post-catch challenge evaluation so the
  stored placements stay current (it never pushes the deleter, and a delete
  can't make anyone else's placement worse). A server-side tombstone table
  (migration) would be the sturdier fix for resurrection; parked.
- Not retroactive: catches deleted before this ship are still on the server.

## 2026-09-27 — Trophy achievement dates — branch `codex/trophy-achievement-dates`

- Earned trophy cards now show a separate “Achieved” strip with a localized date, matching the approved option C. The strip stacks at accessibility text sizes and VoiceOver includes the date.
- Recover catch-based dates from the first qualifying chronological prefix under the current trophy rules. Persist dates separately from celebration acknowledgments so skipping a celebration, restarting, or deleting catches does not move an existing date. Restores recover dates from catch history.
- Record the first new grounded-catch event timestamp. Legacy events and leaderboard trophies without source timestamps show “Date unavailable”; a repeat event or later leaderboard fetch never becomes a fabricated achievement date.
- Added coverage for upgrades, restores, first threshold crossings, guess streaks, persistence, and missing external dates, plus native standard/accessibility renders. Physical-device review remains pending because the phone was unavailable.

## 2026-09-27 — Challenges UI pass (PR #290, branch `worktree-challenges-ui-pass`)

Three rounds of Noah's notes from device screenshots, all client copy/layout
except the invite-code length.

- **Hub:** empty state reads "Spot with friends" / "Invite up to 10 friends for
  a head-to-head spotting challenge."
- **Create sheet:** one-line name, the character limit only appears (amber)
  once exceeded; Start (NOW / SCHEDULE) uses the same `GlassSegmentedSlider`
  as Duration; the scheduled date picker has its own card; the end line is
  centered text under the slider; the "You're in as soon as…" footer is gone.
- **Detail:** the header card no longer repeats the name. `ChallengeShareSheet`
  (the post-Create pop-up) is deleted; the inline **INVITE MORE** card holds
  the code and one **Invite now** button. Copy link and the "Anyone with the
  link…" line are gone (the share sheet has its own Copy).
- **Join sheet:** the code-entry button reads **Join now**; help copy shows a
  6-character example.
- **Leaderboard:** the live-challenge chip keeps the checkered flag, drops
  "IN FLIGHT", and sits above the Week / Month / All time slider.
- **6-character invite codes** (was 8; ≈30 bits, limiter-backed). Old codes
  stay valid: backend `normalizeCode`, app `InviteCode.normalize`/`parse` and
  the web `/c/` nginx route accept 6 or 8. **Ship the app before the backend**
  — installed builds only parse 8.
- **Test fix:** `backend/test/overtakenRoute.test.ts` (from #288) pinned T0 to
  2026-09-26 12:00Z while the uploaded catch's `created_at` is the DB's real
  `now()`; it went red for everyone once real time passed the 24 h window.
  T0 is now anchored to the real clock.

## 2026-09-26 — Challenge push notifications (backend): APNs sender, push-token route, overtaken detection — branch `feat/challenge-push-overtaken`

Backend half of "someone just passed you in your challenge". The iOS client is
being built in parallel against this contract. Nothing here can fail a catch
upload, and the whole feature is off unless three separate things are true:
APNs credentials are set, `CHALLENGES_ENABLED=true`, and the device has
registered a token.

- **Migration 0011 (`0011_push-tokens-overtaken.sql`) — apply BEFORE deploying.**
  Five nullable columns, no backfill: `devices.apns_token` /
  `apns_environment` / `apns_updated_at`, and
  `challenge_participants.last_placement` / `overtaken_notified_at`. There is
  no Fly `release_command`, so migrations are manual —
  `DATABASE_URL=… npm run db:migrate` first, then deploy.
- **`POST` / `DELETE /v1/devices/push-token`** (bearer, 30/h per device, per-IP
  metered before the token lookup). Body `{ token: 64–200 hex, environment:
  "sandbox"|"production", build? }` → 204. Registering a token **clears it from
  any other device row that holds it**: a restore or reinstall can hand one
  phone's APNs token to a second anonymous identity, and if both kept it one
  phone would get another identity's notifications.
- **`src/push/apns.ts`** — a dependency-free sender. The ES256 provider JWT is
  `crypto.sign` over two base64url segments with `dsaEncoding: "ieee-p1363"`
  (the default DER encoding yields a token Apple rejects as
  InvalidProviderToken), cached 50 minutes; the wire protocol is one HTTP/2
  POST to `/3/device/<token>` on Node's built-in `http2`. `ApnsTransport` is
  the seam tests inject a fake into. Unset credentials → a no-op transport that
  logs `push disabled` once at boot.
- **`src/challenges/overtaken.ts`** — after a *fresh* catch the route schedules
  (via `setImmediate`, after the reply) an evaluation for that device: for each
  LIVE challenge it is in, re-derive the standings and compare each
  participant's placement with the remembered `last_placement`. Worse = passed.
  One push per person per challenge per 30 minutes; never the uploader, never
  without a token, never to a disabled device, never for an upcoming, finished
  or cancelled challenge. Copy: **"You got passed" / "@ada just passed you in
  Weekend Flyoff. You're now 2nd."** when we can prove the uploader did the
  passing, else the nameless **"You've dropped to 2nd in Weekend Flyoff."**
  (ties read "tied for 2nd"). A 410 or `BadDeviceToken` / `Unregistered`
  clears the token. **`last_placement` is seeded inside the create and join
  transactions**, under the challenge row lock, best-effort via a SAVEPOINT —
  null means "never evaluated" and never notifies.
- **Review round (PR #288).** Seven findings, all fixed with tests. The one
  that mattered: a JS `Date` interpolated into a raw `sql` template reaches
  postgres.js unconverted and crashes the bind, while PGlite serialises it
  happily — so in production *every* evaluation would have thrown into the
  outer catch and sent zero pushes, with the whole suite green. Now the
  column helpers (`lte`/`gt`) do the encoding, and a test walks the bound
  parameters of a whole evaluation asserting none is a `Date`. Also: the
  evaluation now runs under the same challenge row lock `join` takes (two
  simultaneous uploads pushed the same person twice and clobbered each
  other's placements); a transient send failure keeps that participant's
  baseline so the next catch retries instead of losing the notification; a
  token moving between devices logs a warn with both device ids; the HTTP/2
  send resolves on a silent stream teardown instead of hanging forever; and
  the route test drives the after-reply work through an injected scheduler
  rather than sleeping.
- **Second review round (`/code-review`, ten findings, all fixed).** The
  severe one: the APNs sends ran sequentially *inside* the transaction holding
  the challenge `FOR UPDATE`, so nine recipients × a 5 s deadline was a 45 s
  lock — and `statement_timeout` is 5 s, so every concurrent join, leave,
  finalize and standings read on that challenge would have 500'd for real
  users. The evaluation is now three phases: decide + write under the lock,
  **send in parallel outside every transaction**, then a short compensating
  transaction that restores the baseline and cooldown for sends that failed
  retryably. Also: the push no longer names the uploader unless they
  demonstrably crossed that participant this round (a stale baseline could
  blame the wrong friend); a send timeout now destroys the cached HTTP/2
  session instead of leaving a half-open one to time out every later send; a
  403 `ExpiredProviderToken` is transient *and* invalidates the cached JWT
  rather than being retried for 50 minutes; `createApnsTransport` mints one
  JWT at boot so a mangled `APNS_KEY_P8` degrades to the no-op sender instead
  of pinning every baseline open; baseline seeding moved back INSIDE the join
  transaction (outside it, it raced an evaluation and could stamp a stale
  placement over a fresh one → a false "you got passed"), kept best-effort
  with a SAVEPOINT; a stale session's late error can no longer evict its
  replacement; every path that strips a push token nulls all three columns
  through one helper; and `build: null` is accepted as "no build".
- **An un-migrated deploy is worse than "no pushes"** — Drizzle names every
  schema column in its INSERTs, so without 0011 device registration and
  challenge create/join fail too. Pinned by a test; README says so plainly.
- **Secrets to set before this does anything** (see backend/README.md):
  `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, optional `APNS_BUNDLE_ID`.
- **Tests: 443 → 515.** Route tests for the token lifecycle, JWT/config/no-op
  tests for the sender, and overtaken tests that spend most of their length on
  the negatives (cooldown, uploader, tokenless, disabled, not-live, dead-token
  cleanup) — the ways this feature turns into spam.

## 2026-09-26 — Challenge notifications v2: daily nudges, camera silence, tap routing, APNs registration — branch `feat/challenge-notifications-v2`

Phase 3's notification half. A 3d or 7d challenge used to go silent between
"it started" and the last hour; a challenge banner could cover the
viewfinder; and tapping one dropped you on the catch screen with no idea
which challenge it meant.

- **Two new local moments** (`ChallengeReminders`): `daily` for the 3d/7d
  presets, 17:00 local (`StreakReminders.reminderHour` — one app, one
  evening hour) on every full day strictly after the start day and strictly
  before the end day, identifier
  `tailspot.challenge.<id>.daily.<yyyy-MM-dd>`, title "Day 3 of 7"; and
  `midway` for 24h only, at `startsAt + 12h` when that falls between 08:00
  and 21:00 local, otherwise the next 09:00, skipped if it lands within 2 h
  of `ending_soon`. Both carry the standings when the app knows them
  ("You're 2nd in Weekend Flyoff.") and a neutral line when it doesn't. The
  placement comes from `ChallengesModel.details[id].me` and is deliberately
  allowed to be stale — every sync re-plans from scratch. A daily or midway
  never shares a day with ending soon or finished (the rule is about the
  endgame, not about two banners a day — a 24h challenge starting at 10:00
  does fire `starts` at 10:00 and `midway` at 22:00), and never a moment in
  the past.
- **Camera silence.** Challenge notifications — local AND remote — now obey
  the streak reminder's rule: `willPresent` returns
  `StreakReminders.foregroundPresentation(cameraFrontmost:)` for anything
  carrying a `challengeId` or a challenge identifier. Silent on the
  viewfinder, banner everywhere else. Streak behaviour untouched.
- **Tap routing.** `didReceive` reads `userInfo["challengeId"]` and hands it
  to `ChallengesModel.openChallenge(id:)`, which parks a `pendingDetailId`
  the same one-owner way `pendingInviteCode` works: `ChallengeInviteRouter`
  runs the dismiss-then-present sequence onto `PrimarySheet.challenges`, and
  the hub inside it (source `deep_link`, the only consumer) pushes the
  detail. Fires `challenge_reminder_opened` with `challenge_id` + `moment`.
  The `ChallengesModel` is now built in `TailspotApp.init` and handed to the
  delegate there, because a cold-start tap arrives before any view exists.
- **APNs registration (client half).** New `AppDelegate` via
  `@UIApplicationDelegateAdaptor` — SwiftUI has no equivalent of
  `didRegisterForRemoteNotificationsWithDeviceToken`. Registers at launch
  when notifications are already authorized, and right after the challenge
  permission ask succeeds. The token is hex-encoded and POSTed to
  `/v1/devices/push-token` by `PushTokenClient`
  (`{token, environment, build}`, bearer, 15 s, 204), idempotent against
  `tailspot.push.lastUploaded` so the every-launch re-register doesn't POST
  every launch — and a FAILED upload remembers nothing, so it retries.
  `aps-environment` is read back out of `embedded.mobileprovision` at
  runtime ("development" → "sandbox"), because sending a sandbox token to
  the production gateway is the classic silent-push failure. Simulator or
  no profile → registration is skipped entirely.
  `Tailspot.entitlements` gains `aps-environment` = `development` (Xcode
  flips it to production at archive).
- **Still Noah's, before any of the remote half works:** enable **Push
  Notifications** on the App ID and upload an **APNs key** — until then a
  signed device / Xcode Cloud build fails to sign. The backend half (the
  `overtaken` push) is being built in parallel to the payload contract
  written down in `ChallengeNotificationRouting`.

Review doc: `docs/reviews/2026-09-26-challenge-notifications-v2.html`.

## 2026-09-21 — Challenge invite links open the app (universal links) — branch `feat/challenges-universal-links`

`https://tailspot.app/c/CODE` now opens Tailspot straight into the invite's
join sheet, and sends everyone else to the App Store. No landing page —
Noah's call: the link either opens the app or sells it.

- **Web (`web/`):** `public/.well-known/apple-app-site-association` claims
  `/c/*` for `G9FJX2A5TA.com.landesberg.Tailspot`; nginx serves it as
  `application/json` with no-cache (the file has no extension, so it would
  otherwise go out as octet-stream) and 302s the invite shape — 8 characters
  from the code alphabet (A–Z minus `I`/`L`/`O`, plus `2`–`9`),
  case-insensitive, optional trailing slash — to the attributed App Store
  link (`ct=Challenge Invite`). A code that could never exist (`/c/K7M4QD2O`,
  `/c/short`) 404s rather than making a pointless App Store trip, and the
  regex is quoted because nginx reads a bare `{8}` as a config block and
  refuses to start. The dot-directory reaches the image
  through the existing `COPY public/ …` (a directory source copies dotfiles;
  there's no `.dockerignore`).
- **Entitlement:** `ios/Tailspot/Tailspot/Tailspot.entitlements` with
  `applinks:tailspot.app` + `applinks:www.tailspot.app`, wired into both
  config blocks of the app target only.
- **Routing:** `TailspotApp` handles `.onOpenURL` *and*
  `.onContinueUserActivity(NSUserActivityTypeBrowsingWeb)` — a cold launch can
  arrive as either, and wiring one gives the classic "works from Notes, not
  from Messages". Both parse with `InviteCode.parse(url:)` and park the code
  on `ChallengesModel.pendingInviteCode`. A pure
  `ChallengesModel.inviteRoute(verdict:code:)` turns (verdict, code) into
  `join / updateRequired / unavailable / waitForConfig`; `waitForConfig` is
  the cold-launch case and `openInvite` refreshes the config itself so the
  code resolves instead of hanging.
- **Presentation:** `PrimarySheet` gains `.challenges` (a `ChallengesSheet`
  shaped like `LeadersSheet`), and its `ChallengesHub(source: "deep_link")`
  picks the pending code up and opens its existing join sheet with
  `via: "universal_link"` — so the spec's `challenge_invite_opened` fires once,
  with the challenge id and joinability status. `ContentView.body` grew **no**
  new modifier links (it's at the type-check budget): a zero-size
  `ChallengeInviteRouter` rides the existing `.overlay` and owns the
  "update to join" alert; the kill switch uses the existing toast slot.
- **One owner, one order.** `consumePendingInvite(for:)` lets *only* the hub
  the link opened (`source == deep_link`) take the code — a hub already on
  screen under Profile or Leaders sees the same route change and would
  otherwise swallow it during its own sheet's teardown. And nothing presents
  on top of a sheet: `ChallengeInvitePresentation` dismisses what's open,
  waits out the dismissal, then presents, and drops the pending code only
  **after** presenting, so an alert or toast that never reached the screen
  can't take the invite with it.
- **Tests:** +23 (route derivation for every verdict, pending-code
  set/replace/clear, the cold-launch refresh, URL → route end to end, the
  www/lowercase/trailing-slash link shape, the fourth `PrimarySheet` id, who
  may consume the code, and the dismiss → settle → present → clear order).
- **Not verified end to end yet**, and it can't be from here: Noah must enable
  Associated Domains on the App ID, the site must be deployed, and Apple's CDN
  copy of the AASA can lag hours. See PLAN §9 phase 3.

## 2026-09-21 — Challenges review fixes (client) — branch `fix/challenges-client-review`

Thirteen findings from the phase-2 client review, plus seven follow-ups from
the review of the fixes themselves, each with a test.

- **Refreshes can't fight each other.** `ChallengesModel.refreshList` takes a
  generation ticket, so an overlapping hub `.task`, pull-to-refresh and
  scene-phase refresh can no longer let a stale (or failed) response overwrite
  a fresh list. `cancel()` falls back to a list refresh when the row isn't in
  `open`, instead of dropping it.
- **Reminders can actually be delivered.** Nothing in the flow ever asked for
  notification permission, so challenge reminders never scheduled for anyone
  who had not met the streak pre-prompt. The model now asks once, after the
  first create or join; Settings' "Challenges" toggle asks on turn-on and
  re-plans in both directions (off removes pending reminders immediately); a
  "starts" moment needs 60 s of daylight; and `challenge_reminder_scheduled`
  fires per newly-scheduled identifier, not on every sync.
- **Two analytics/UI lies fixed.** `challenge_invite_shared` now fires on a
  completed share (a `UIActivityViewController` wrapper reports the real
  activity type) rather than on the tap that opened the sheet, and the detail
  screen polls only while live — an upcoming challenge sleeps until its start,
  a finished one stops, and a load that has never succeeded keeps retrying so
  the error card still heals itself. A failed catch-log load shows a retry
  instead of a permanent spinner, and the view analytics fire on the first
  *successful* load.
  - **Breaking for queries:** `challenge_invite_shared.method` changed domain.
    It used to be the constant `"share_sheet"` for every share-sheet send;
    it now carries the chosen activity type
    (`com.apple.UIKit.activity.Message`, `…PostToFacebook`, …), with
    `"share_sheet"` only as the fallback when iOS reports a completed share
    without naming the activity. `"copy_link"` is unchanged. Filter on the
    property's *presence*, not on `= 'share_sheet'`, and treat counts before
    and after this build as different metrics (the old ones counted sheet
    openings).
- **Edges the server would have rejected.** Invite codes strip all whitespace
  and newlines (matching the backend's `[\s-]` in practice — JavaScript's
  `\s` also matches U+FEFF, which `whitespacesAndNewlines` does not), a null
  `creatorHandle` decodes to
  "spotter" instead of throwing away the row, the create sheet keeps a
  16-minute lead so the server's 15-minute check can't 422 a valid-looking
  form, and a blank server message no longer renders as ".".
- **The DEBUG wrench stopped eating compass taps.** It now stacks below the
  account button, clear of the caution banner's region (Release layout
  unchanged), and the banner became a real `CautionBadge` view so the width
  test measures the shipping thing. The strip's geometry now lives in
  `TopStripLayout`, which the view lays out with and both layout tests measure
  from — so the gate is on the constants ContentView reads, not on numbers
  retyped in a test. Review doc:
  `docs/reviews/2026-09-21-challenges-client-review-fixes.html`.
- **Reminder syncs are serialized.** Two overlapping ones (Settings' re-sync
  against a foreground refresh; a create against the permission ask) each read
  the pending list before the other's adds landed, so both reported the same
  reminders as newly scheduled.

## 2026-09-21 — Challenges review fixes (backend) — branch `fix/challenges-backend-review`

- `join()` now re-reads `finalized_at` and `ends_at` (not just `cancelled_at`)
  under the challenge row lock, so a join racing the freeze is `closed`
  instead of landing in a challenge that will never score it.
- `leave()` moved into a transaction that takes the same `FOR UPDATE` lock and
  re-checks cancelled / finalized / ended; D6 (creator leaving an upcoming
  challenge cancels it) happens under that lock too.
- `join()`'s capacity count now excludes disabled devices, matching
  `participants()` / `participantCount()` — a 9/10 invite preview with
  `canJoin` can no longer 409 as full.
- Growth attribution locks the device row before the "never joined before"
  check, so one new device joining two challenges at once can't claim the
  first-join credit twice.
- Six regression tests in `backend/test/challengesStore.test.ts` (all six fail
  on the pre-fix store); `challenges_pending_finalize_idx`'s comment no longer
  claims a finalization sweep that doesn't exist.

## 2026-09-15 — Challenges v1, phase 2 (client core) — branch `feat/challenges-client`

The whole client half of Challenges, built in parallel by three agents against
one service contract and stitched together at the end:

- **Foundation (pure, 100+ tests):** wire models aligned to the built backend,
  `ChallengeTiming` (status, countdown copy, placement labels),
  `ChallengePlacement` (competition ranking mirroring the server), `InviteCode`
  (31-symbol alphabet, normalize, URL parse), `ChallengeReminders` (the
  StreakReminders-shaped pure planner), `ChallengeBuildGate` (the config
  verdict).
- **Contract:** `ChallengesService` protocol + `ChallengesError`;
  `FixtureChallengesService` with a demo world covering every state; the
  `@Observable` `ChallengesModel` (config verdict, open/history, cached details
  and logs, hub-seen / results-seen flags, the `headline` the entry points
  share).
- **Network + notifications:** `ChallengesClient` over URLSession (bearer from
  the account client, 15 s timeout, every status code mapped) and
  `ChallengeReminderScheduler` (local notifications for starts / ending soon /
  finished, own identifier prefix and Settings key, streak slot untouched).
- **Screens:** hub, create sheet, join sheet, detail (all states, winner moment
  with Reduce Motion, expandable catch logs, share + copy link), shared views;
  33 snapshot states + logic tests.
- **Integration:** Profile's Leaders tile → Challenges tile with the headline
  subtitle; Leaderboard toolbar flag with the one-time discovery dot and the
  live strip under the switcher; Settings → REMINDERS → Challenges toggle;
  one app-wide model injected from `TailspotApp`, refreshed on foreground.
  DEBUG builds pass `Int.max` as their build so a local `bin/deploy` (build 1)
  never reads as update-required.
- Everything is DEBUG-visible today but DARK in production until the backend
  flag flips; the hub explains itself when the server says no.

## 2026-09-15 — Challenges v1, phase 1 (backend) — branch `feat/challenges-backend`

The server half of head-to-head / small-group Challenges, built from the
decision-ready spec (`docs/reviews/2026-09-15-challenges-v1-spec.html`, D1–D19
all answered). **Deployed dark**: nothing answers until `CHALLENGES_ENABLED=true`.

- **Migration `0010_challenges.sql`** (apply MANUALLY before the deploy, as
  always): `challenges` (with the `kind` quest seam), `challenge_participants`
  (with `joined_as_new_device`), `challenge_results` (frozen placements),
  `devices.referred_by_challenge_id`, and the composite
  `catches_device_caught_idx (device_id, caught_at)`.
- **`src/challenges/`**: `scorer.ts` (the `ChallengeScorer` interface + the one
  v1 implementation, standard points over `[starts_at, ends_at)` with
  `created_at <= ends_at` — no grace), `placement.ts` (competition ranking,
  shared ties, No Contest), `codes.ts` (8-char unambiguous invite codes),
  `store.ts` (create / join / leave / cancel / standings / catch log /
  decide-on-read finalization / referral stamping).
- **Routes** `src/routes/challenges.ts` + `src/routes/invites.ts`, every bearer
  route on the hardening pattern (per-IP meter before the token lookup,
  per-device meter after, 404 not 403 for non-participants, disabled devices
  invisible), plus `GET /v1/challenges/config` — the flag / TestFlight-only /
  minimum-build signal the app and the landing page read.
- **Tests**: 37 new (`challenges.route.test.ts`, `challengesPlacement.test.ts`)
  over PGlite covering the window edges, the no-grace boundary, late joins,
  ties, No Contest, cancel/leave rules, frozen results under a rescore,
  authorization, disabled devices, full challenge, code limiter, profanity,
  referral attribution and the config endpoint. Suite: 428 passing.
- Nothing in `ios/` or `web/`; phase 0 (navigation) and phase 2 (client) are
  separate branches.

## 2026-09-15 — Challenges phase 0: Leaders on the bar, account button top right — branch `feat/challenges-nav`

Opens the v1.2 train (`MARKETING_VERSION` 1.2.0). The Challenges feature
(head-to-head and small-group competitions) was specified in full first —
`docs/reviews/2026-09-15-challenges-v1-spec.html`, nineteen decisions
answered by Noah — and this is the first of its phases: the navigation
change, client only, nothing behind it yet.

- **Bottom bar is Hangar / Capture / Leaders.** The leaderboard was two taps
  deep (Profile → Leaders) for a destination people open a lot; it is now one
  tap. The glyph is the same `list.number` as the Profile tile.
- **Account button top right** (44 pt circle, `person.fill`) opens the
  unchanged Profile sheet. DEBUG builds keep the wrench to its left.
- **One `primarySheet` enum** (`PrimarySheet.swift`) replaces the two
  `showHangar` / `showProfile` Bools and their two `.sheet` + two `.onChange`
  chain links with one of each. `ContentView.body` is at the compiler's
  type-check budget, so adding Leaders as a third Bool was not an option.
  Every "is a sheet up?" gate (camera occlusion, trophy and restore overlays,
  the streak ask, the review prompt) now reads `primarySheet == nil`, so
  Leaders behaves exactly like the other two.
- **`LeadersSheet`** hosts `LeaderboardScreen` in its own NavigationStack
  with a Done button; the screen itself is untouched.
- The compass-banner stack's inset is now 16 leading / 60 trailing: the badge
  is ~307 pt at default type, so a symmetric 60 would wrap it on every phone
  and a symmetric 16 slid it under the new button. A test pins the width.
- New snapshot harness `LeadersSheetSnapshotTests`; review doc
  `docs/reviews/2026-09-15-challenges-phase0-nav.html`.

## 2026-09-12 — Altitude + speed units in Settings — branch `feat/unit-settings`

Noah asked for a units preference: altitude in feet or meters, speed in knots,
mph or km/h, and (second round, same day) distance in km or miles, honoured
everywhere the app shows any of them. The audit found one formatting
chokepoint — `CardPlane.altText` / `speedText` / `distText` in
`CatchCardView.swift` — that every reveal, settled card, Hangar detail, model
slot and share card flows through, plus a handful of loose strings (the AR
overlay's VoiceOver label, the beyond-eyeshot toast, the Debug aircraft list)
and four trophy summaries with units baked into the copy.

- **New `UnitPreferences.swift`:** `AltitudeUnit` (ft / m), `SpeedUnit`
  (kt / mph / km/h) and `DistanceUnit` (km / mi) as `String`-raw enums (the
  raw value is the persisted form), each with `format(...)` from the SI
  value, and an `@Observable` `UnitPreferences.shared` backed by
  `UserDefaults` (`tailspot.units.altitude` / `.speed` / `.distance`).
  **First-launch defaults are localized** (Noah's call, third round): they
  follow the phone's measurement system (`Locale.measurementSystem`, i.e.
  iOS Settings → Language & Region → Measurement System) via
  `DisplayUnits.localized(for:)` — metric → m / km/h / km, US and UK → ft /
  mph / mi. Knots is never a default. A stored choice always wins, so this
  only affects a key that was never written — which means **existing users
  who never opened Settings → UNITS also move** from the old ft / kt / km to
  their locale's set on update. Storage stays SI everywhere — `Aircraft`, `Catch`, the wire DTO,
  replays, telemetry are untouched; only formatting changes.
- **`CardPlane.altText(fromMeters:unit:)` / `speedText(fromMps:unit:)`** take
  the unit as a defaulted parameter that reads the shared preference. Because
  that read happens inside a SwiftUI body, Observation re-renders any live
  card (a Hangar detail open in another tab) the moment the picker flips.
  Speed now groups thousands like altitude ("1,008 km/h").
- **Settings → UNITS** section between REMINDERS and ABOUT: three rows
  ("Altitude", "Speed", "Distance") with trailing segmented pickers bound via
  `@Bindable`, same header treatment as the other sections, no footer (Noah
  cut the explanatory copy).
- **Distance** goes through `CardPlane.distText(fromMeters:unit:)`; the two
  inline `"%.1f km"` duplicates in `ContentView`'s card builders now route
  through it too (so the 0-sentinel renders "—" on those paths as well).
  The AR overlay's VoiceOver line ("12 kilometers away" / "7 miles away"),
  the far-tap toast ("Nearest plane is 52 km out" / "32 mi out" —
  `TopToast.message(distanceUnit:)`, the enum is nonisolated so the caller
  passes the unit) and the Debug list's range column follow it.
- **Trophy copy follows the units:** Sky High ("40,000 ft" / "12,192 m"),
  On the Deck ("3,000 ft" / "914 m"), Speed Demon ("520+ kt" / "600+ mph"
  / "965+ km/h") and Long Lens ("25 km" / "15.5 mi") gain a `unitSummary`
  over a `DisplayUnits` snapshot; `Achievement.displaySummary` renders it in
  `HangarTrophiesView` and `TrophyUnlockView`. The Speed Demon copy used to
  say mph while every card said kt; it now matches whichever the user
  picked. Thresholds are unchanged.
- **Debug aircraft list** shows `FLxxx` in feet mode and whole meters
  otherwise.
- **Tests:** new `UnitPreferencesTests` (formatting per unit, persistence
  round-trip through a throwaway suite, fallback on unknown stored values,
  trophy copy). `CatchTests` pins the shared preference around the
  stored-catch formatter assertion and adds a metric case. Metric renders
  added to the Settings, settled-card and reveal snapshot harnesses.

## 2026-09-06 — Reveal CTA off-screen on iPhone SE — branch `fix/reveal-cta-short-screens` (PR #254, draft)

First TestFlight report from a small phone: an iPhone SE (3rd gen) tester on
1.1.1 (90) caught a Bell 206 JetRanger / LongRanger — a name that wraps to three
split-flap rows — and had "no way to proceed": the reveal filled the screen with
no "tap to continue / View in Hangar" row. Cause: the reveal stacked the card
above the CTA in a fixed column; the card (~624 pt) plus the CTA strip (~71 pt)
overflowed the SE's 647 pt safe area, and the `GeometryReader` top-aligns an
overflowing child, so the whole strip fell below the screen edge. The static
snapshot harness only ever rendered at 393×852. Any two-line name with a route
was already at the edge on the SE.

- **Fix:** the card region is a vertical `ScrollView` with the CTA strip pinned
  below it (`revealColumn`); the dismiss/skip catcher moves into the scroll
  content's background so tap semantics are unchanged. The card goes through a
  tiny `CompressedHeightLayout` (proposes zero height, reports the child's
  size) so it takes **the same size it always has**: the old
  `VStack { Spacer; card; Spacer; cta }` offered the card about a third of the
  screen, so the card has always laid out at its compressed minimum — route
  codes/names and the readouts (`minimumScaleFactor` text) scaled down — on
  every device. That is the card every user has seen. A bare scroll view
  proposes unbounded height, un-squeezes it, and made cards that used to fit (a
  one-line name on the SE, a two-line one on a 6.1") scroll by a few points —
  caught by the before/after device matrix. A min-height frame then does what
  the two Spacers did: a fitting card centers, a taller one scrolls. No padding
  or Spacer inside the scroll content: under the unbounded proposal even
  `Spacer(minLength: 0)` reports 8 pt, a phantom scroll where a card just fits.
  **Open design question surfaced:** the card's intended type sizes (21 pt
  route codes, full-size readouts) have never rendered on a phone; whether to
  keep the squeeze as the design or re-tune the card to fit unsqueezed is a
  separate call.
- **Tests:** `RevealShortScreenTests` hosts the live view in a `UIWindow` at the
  SE (375×647) and iPhone 16 (393×759) safe-area sizes — ImageRenderer draws
  `ScrollView` content blank. Lessons that cost iterations: async sleeps, not
  `RunLoop` spins (a spin blocks the main-actor `.task` that flips `settled`);
  `ignoresSafeArea` on the root so the window size means the device safe area;
  poll for state under the parallel full suite. Three 375×647 static cases
  added to `RevealSnapshotTests` through a `scrolls: false` mirror. Debug
  ✦ Catch gains the three-line Bell 206 preset. **Device matrix:** the opt-in
  `RevealDeviceMatrixRenderTests` (`TEST_RUNNER_TAILSPOT_MATRIX=<tag>`) hosts
  the live reveal at five safe-area sizes × four card configurations; the
  before/after sheets are in `docs/ui-sweeps/2026-09-06/reveal-short-screens/`.
- **Found, not changed:** the chips-up bonus-round card is taller than EVERY
  phone's safe area even squeezed (the 16 Pro Max included — the matrix's
  "before" row has no CTA on any device): "tap to continue" was off-screen for
  the whole round everywhere, the ledger cut, and on the SE the last chip and
  SKIP were unreachable. It now scrolls with the CTA pinned. A live test for
  that state was not stable under the parallel suite and was dropped.
- **Audience (PostHog, 30 d):** 2 SE users + 2 iPad users running the iPhone
  app in a 375×667 compatibility window, of ~110.

## 2026-09-06 — API hardening, phase 1 — branch `feat/api-hardening`

Noah asked whether the API was publicly queryable. Reading the routes said no
user data leaks without the owning device's bearer token, but the follow-up
"is it secure?" audit — three reviewer agents (security on Opus, infra, iOS)
over a draft plan — overturned the draft's order and found two live problems:
every per-IP rate limit was bypassable by spoofing `X-Forwarded-For`
(`trustProxy: true` trusted the whole chain; reproduced against prod), and the
rate-limiter and tile-cache maps grew without bound. Shipped as one backend PR:
`Fly-Client-IP` keying via a single helper with `trustProxy` off; bounded maps;
limits on the unmetered aircraft/metadata/catch-list routes plus a pre-auth
per-IP limiter on bearer routes; request/connection/statement timeouts, a 64 KB
body limit, a Fly concurrency block, Node heap sizing; version off `/healthz`;
Sentry scrub of the token and observer coordinates; sustained-fallback alert;
and `devices.disabled_at` (migration 0009) as the revocation lever with an
operator script. App Attest and Cloudflare were argued down to "in reserve";
anti-cheat enforcement was shown to be a no-op until the app sends pose data.
Tests 350 → 391.

## 2026-09-05 — authenticity warnings retired; strong indoor suppression retained

The user-facing authenticity prompts were doing more interrupting than
correcting, so the catch path is now fail-open throughout: no pre-catch warning,
no post-reveal Keep/Discard question, and no upload quarantine. Legacy rows with
`suspectReason` set are released by `CatchUploader`; the field remains only for
SwiftData migration compatibility.

Strong whole-frame `.notSky` evidence still suppresses all aircraft labels after
five sustained one-second samples, including explicit tap reveals, and clears
the current lock so it cannot remain silently catchable. The suppression is
silent and ambiguous or dark frames fail open. Existing gate event names
continue for historical trend continuity, while `catch_performed.sky_verdict`
ties the whole-frame result to the exact catch. A private PostHog review queue
can use that catch-spine event to flag repeated strong indoor signals across
multiple days. That queue is intentionally a human-review lead, never an
automatic cheating verdict.

## 2026-09-05 — Precision-tap reveal — PR #248

Field miss, Berkeley 08:46 PDT: Noah tapped six times on a plane he could
plainly see — WGN211, a Western Global 747-400 freighter at 35,000 ft, 33 km
out over the coast — and got the NO AIRCRAFT HERE ripple every time. The
replay + PostHog showed the app knew exactly which plane it was (each tap
0.5–3.5° from its projection, compass fine, position fresh) and hid it on
purpose: the 18.7° elevation put the visibility cap at ≈ 9.7 km and tap-reveal
reach at ≈ 29 km, 4 km short; the contrail allowance only starts at 30°. The
beyond-eyeshot toast was suppressed too, because a 16 km plane 55° off-aim
counted as revealable.

Decision: keep default visibility as is, but a targeted tap must reveal and
make the plane catchable. New classifier reason `filtered-precise` — a hidden,
airborne, above-horizon plane within `precisionTapRevealMaxOffsetDeg` (2.5°) of
the tap reveals + force-locks like `filtered`. Sized on recorded offsets:
Dumbarton ≥ 9.6° (untouched), NYC couch 11/12 ≥ 5.3° with one 1.8° admission
(accepted trade, pinned by `couchTapsStayRefusedExceptTheOneDeadOn`). Today's
recording is redacted and committed as a permanent `FieldReplays` regression,
run through a new shared `emptySkyTapCandidates` test harness. Diagnosis
lesson: HogQL datetime literals are project-local time, not UTC — a UTC window
returned zero rows and briefly looked like a missing session.

## 2026-09-01 — v1.1.1 train opened — branch `chore/open-1.1.1-train`

v1.1.0 went live on the App Store on **2026-08-29 16:10 UTC as build 89** — the
first build carrying the streak-reminder tap crash fix (#230, merged 00:29 UTC
that morning), so the SIGABRT that hit TestFlight builds 86/87 never reached the
public. That makes **db3d274** the release boundary, and everything on `main`
after it is the 1.1.1 train. `MARKETING_VERSION` 1.1.0 → 1.1.1 in both
app-target config blocks; `CURRENT_PROJECT_VERSION` stays 1 (Xcode Cloud's
`ci_pre_xcodebuild.sh` sets the build number from `CI_BUILD_NUMBER`).

The train is one feature and a run of polish:

- **#241 monthly leaderboard champions.** A MONTHLY CHAMPION laurel on Profile
  beside the weekly one, and a monthly champions list on the month window.
  Backend migration `0008_wandering_ultimo.sql` creates `monthly_champions`.
  Prod is already deployed and migrated — `GET /v1/leaderboard?window=month`
  returns a populated `monthlyChampions` — so the server-before-client rule is
  satisfied rather than pending. The API is additive and the client decodes
  with `decodeIfPresent`, so live 1.1.0 clients are unaffected. Watch item:
  `ensureMonthsDecided(now)` runs on every leaderboard read, Profile's
  all-time call included.
- **#238 top HUD banner stacking.** A tall compass warning overlapped the
  indoor hint and the transient toast, because all three were separate root
  overlays pinned at a fixed 60 pt. One layout owner now.
- **#235 / #233 accessibility text sizes.** The map's rarity filter chips
  overflowed and clipped; the Profile stats row broke outright. Both hold at
  the largest Dynamic Type sizes.
- **#237 singular copy.** "1 catches" / "1 sightings" on Hangar and Map, fixed
  through a new `CountCopy` helper.
- **#234 catalog contrast.** Uncaught-aircraft rows were too faint to read.
- **#231 / #240 set coverage.** Recent aircraft families, plus the Bell 505.
  Data only, but users see new fillable slots.

No SwiftData schema change in the range, so the local-only Hangar carries no
migration risk. Suite green (1,180 tests, 0 failures). First-catch onboarding (R4/R5) is
still unmerged on `worktree-first-catch-brainstorm` (PR #225) and moves to
v1.2, which is why 1.1.1 is scoped as fixes-and-polish rather than held.

## 2026-08-31 — PostHog instrumentation audit + fixes — branch `worktree-posthog-instrumentation-fixes`

Worked a 7-item external PostHog fix list against the codebase and against
live project data. **Four of the seven needed no code change** — they were
already shipped, or rested on a premise the data contradicts. Checking first
mattered: one item, applied as written, would have re-introduced the
duplicate-person bug it was trying to fix.

**Verified, no change needed:**

- **Duplicate event names (item 1).** `app_opened` (648 events) and
  `handle claimed` (13) are real, but every row is from **0.5.0**, last seen
  2026-08-02 and 2026-07-29 — both were already removed from source, and no
  shipped version still fires them. The lowercase `Application opened` /
  `installed` / `backgrounded` variants **do not exist in this project**: they
  are PostHog's built-in default event *definitions*, listed next to real
  events in the schema and flagged "not seen in the last 30 days". Only the
  canonical `Application Opened` / `Installed` / `Backgrounded` are ingested.
- **Identify at handle-claim (item 2).** Already called at both claim sites
  (`OnboardingFlow`, `SettingsScreen`), at registration, and re-asserted on
  every launch from the locally cached handle. The prescribed fix — **use the
  handle string as the distinct ID** — was rejected: handles are mutable, so
  every rename would mint a fresh person (more duplicates, not fewer); it
  breaks the 1:1 person↔backend-device mapping that catches and the
  leaderboard join on; and swapping distinct_id under the SDK is precisely the
  bug class #76/#98 fixed. Measured state is already clean: **50 persons, 50
  distinct handles, 48 with a handle set** across 90 days of `catch_uploaded`.
- **TestFlight/emulator separation (item 6).** The SDK already sets both flags
  — 227 TestFlight vs 2589 production events over 30 days, `$is_emulator`
  uniformly false. Option B (tag + filter) is therefore already satisfied at
  the source; a separate TestFlight PostHog project was rejected because it
  splits every funnel across the Ring 2 → Ring 3 boundary and re-opens the
  gitignored-secrets worktree trap. **Noah's call (2026-08-31): TestFlight
  events stay in the production data, unfiltered — no dashboard filters
  either.** Testers are real users catching real planes, the volume is small,
  and because `$is_testflight` rides every event the split is available at
  query time whenever a number needs it. Nothing is lost and the decision is
  reversible. Worth knowing when reading a rate: TestFlight is ~8% of events
  but ~20% of *persons* (10 of 49) — testers catch in bursts, so event share
  understates their weight in any per-user conversion figure. Item closed with
  no action.

**Changed:**

- **`first_plane_catch` enriched (item 3).** Now carries the full airframe
  identity in the same vocabulary as `catch_uploaded` — `registration`,
  `typecode`, `manufacturer`, `model`, `operator_name`, `category`,
  `callsign`, plus an explicit `duplicate: false` (a first catch cannot be a
  duplicate) — so "what kind of catch converts a user" is answerable from the
  event alone. Deliberately **not** carrying `points`, `place_name`,
  `first_of_type` or `guess_*`: `fireFirstCatch` runs on the catch tap, before
  the upload round-trip and before the async reverse-geocode, so those values
  do not exist yet. Sending them would mean zeros and blanks, which read as "a
  0-point catch in nowhere" rather than "not known yet"; they live on the same
  catch's `catch_uploaded`, joinable on `icao24` + person.
- **`manufacturer` kept, `make` rejected (item 4).** Renaming would split every
  historical `catch_uploaded` across two keys with no backfill, and shipped
  builds keep sending `manufacturer` from users' phones for months — the
  additive-only rule applies to analytics keys too. Decision recorded in
  `CatchTelemetry.uploadedProperties` so it is not re-litigated.
- **`handle` as an EVENT property (item 5).** Added to the six catch-spine
  events (`catch_uploaded`, `catch_performed`, `first_plane_catch`,
  `catch_deleted`, `streak_extended`, `trophy_unlocked`) so leaderboard and
  "who caught what" SQL is a single-table scan instead of a person join, and
  so the handle is frozen as it was at catch time. Stamped at the **one shared
  funnel** (`Analytics.capture` → `AnalyticsIdentity.withHandleProperty`)
  rather than threaded through each call site: the property builders stay pure
  and unit-testable, and a new catch-spine event cannot ship missing the
  handle. Gated by the same claimed-handle rule as identify, so an
  un-onboarded user never ships the `spotter_42` placeholder.
- **Catch-tap sequence documented (item 7)** in `CatchTelemetry.swift`. The
  supplied diagram was wrong in two ways, both corrected against the code and
  against production event streams: `catch_suspected` fires **after**
  `catch_performed` (since the 2026-07-04 post-catch-confirm model the gates
  flag, they never block, so the catch is already committed before we record
  that it looked suspicious), and `catch_uncertain_aim` / `catch_blocked_*`
  are **not** dead ends — a real stream shows `catch_uncertain_aim` followed
  by `catch_uploaded` on the same icao24 nine seconds later. The only true
  dead end is `grounded_catch_attempt`. Also noted: `catch_performed` >
  `catch_uploaded` is expected (duplicates and discarded suspects never
  upload), not loss.

**Independent re-review (2026-08-31), not taking the audit list's framing.**
Three findings the original list missed, one of them a self-correction:

- **Dropped the `duplicate: false` the list asked for on `first_plane_catch`.**
  It is `false` on every event that will ever be emitted, so it carries no
  information — and it imported `catch_uploaded`'s *server*-dedup property name
  onto a local-only event, making a two-name problem a three-name one. Absence
  says the same thing for free. Caught reviewing my own diff.
- **`is_duplicate` vs `duplicate` is a real naming trap, now documented.**
  `is_duplicate` on `catch_performed` is the LOCAL verdict (already in this
  device's Hangar): 1788 true / 3479 false, ~34% of taps. `duplicate` on
  `catch_uploaded` is the SERVER's verdict: 59 true / 3288 false, ~1.8%. An 18x
  rate apart, answering different questions, behind near-identical names — a
  query conflating them is badly wrong. Not renamed, for the same reason
  `make` was rejected: renaming splits history and breaks shipped builds.
  Documented loudly in `duplicateProperties` instead.
- **`catch_deleted` now carries `source`** (`suspect_discard` | `hangar_delete`).
  The event fires from two paths that mean OPPOSITE things for the north-star
  and were indistinguishable in the data: 131 deletes over 90 days, only 43 of
  them suspect discards — so two thirds of the "deny signal" was routine Hangar
  tidying. Additive, so events from builds already on phones simply have no
  `source`; absent means unknown, never either value.

Considered and rejected: merging `catch_local_gate` / `catch_detector_gate` /
`catch_pipeline_timing`, which fire near 1:1 with `catch_performed` — the
volume saving is irrelevant at this scale and it would break every existing
dashboard and all history.

17 new tests (7 for the handle decorator, 5 for the facade wiring that actually
stamps it, 5 for the catch-property builders); full `TailspotTests` suite green.

## 2026-08-28 — Streak reminder funnel telemetry — branch `feat/streak-reminder-telemetry`

Two soak days of 1.1.0 couldn't answer "has anyone seen the notification
pre-prompt, accepted it, or received a reminder?" — the funnel's only
instrumented step was the system permission dialog (`permission_outcome`),
which had zero notification outcomes on every device. Now each step reports:

- **`streak_ask_shown`** (`streak_days`) — the pre-prompt card presented.
  Fired at the real promotion site only; the wrench's 🔔 Ask card sets a
  `streakAskFromDebug` flag so forced cards stay out of telemetry (the
  debug-seam rule).
- **`streak_ask_response`** (`accepted`, `streak_days`) — "Notify me" vs
  "Not now". Accepts hand off to the system dialog, whose result stays in
  the existing `permission_outcome` (`permission: "notifications"`).
- **`streak_reminder_scheduled`** (`day_key`, `streak_days`) — a reminder
  armed for a NEW (day, stake) pair. `sync` re-arms the slot many times a
  day, so the fire is deduped through a pure `scheduledStamp` persisted in
  UserDefaults — re-arming the same evening at the same stake is state
  maintenance, not news.
- **`streak_reminder_delivered`** (`foreground`, `presented`,
  `streak_days`) — at most once per local day, from whichever path sees it
  first (shared dayKey stamp): the delegate's `willPresent` for foreground
  deliveries (`presented: false` = the camera-silence rule suppressed the
  banner — delivered and suppressed are different facts), or a
  delivered-list scan at the top of `sync` for background deliveries —
  placed BEFORE sync retires the delivered copy, because a backgrounded
  delivery runs no app code and that copy is its only evidence. Debug
  fires have their own identifier and stay invisible here.
- `streak_reminder_opened` (tap) already existed — the funnel's last step.

Tests: ask-response/delivered property builders, the scheduledStamp dedupe
identity (new day or new stake = news), and the nil-streak scanned-delivery
shape. 1,175 tests green.

## 2026-08-27 — Snap radius 700 → 300 ref px, from a 285-photo labeled eval — branch `worktree-snap-radius-tuning`

Noah asked to re-tune the catch-photo bracket snap now that his phone holds a
real corpus. Pulled all 285 catch photos + the SwiftData store off the device,
joined `catch_photo_snap` telemetry per catch, and Noah click-labeled the true
plane position in every photo (the July labeler UX, corpus 4× bigger). Findings:
snapped catches are near-perfect (32/34 on-plane, 1–6 px from the label); the
77% fallback rate is the detector genuinely unable to see ~12 km / ~13 px
planes (2/89 visible even at conf 0.10 full-frame) — so recall is a zoom
question, not a gate question; and every verifiable wrong snap grabbed a wrong
object (a streetlight head, a bare twig tip, a parked Ryanair tail) at
correction ≥ 207 pt, while every verified-correct snap corrected ≤ 147 pt.
`maxSnapRadiusPixels` 700 → 300 splits those populations with margin on both
sides (`centerAcceptRadiusPixels` 340 → 150 keeps the early-exit proportion);
fleet-wide it converts the 12% of prod snaps with > 175 pt corrections into
geometry fallbacks. Tested and rejected: lower confidence floors, expected-
footprint gates, wider radii. A refused snap falls back to the geometric
bracket — the app's majority path already — so the failure mode is the
pre-July behavior, not a lost catch. Labels + method now in
`tools/visual-confirmation/labels-2026-08.json` / `EVAL-2026-08.md`. Review
doc and walkthrough artifacts published in-session. Residual known miss: a
bird 25 pt from the prediction — indistinguishable from a small plane at 12 px.

## 2026-08-26 — Reveal streak line moves into the card ledger — branch `worktree-streak-ledger-row`

Field report from Noah's Embraer 175 catch: the streak line looked squished.
Root cause: the free-floating prose line ("🔥 2 day streak") sat between the
card and the CTA with no minimum gap of its own, so on a tall card (route +
bonus round) the layout's spacers collapsed and three small centered lines
packed into the bottom strip. Mocked four options (spacing fix, ledger row,
single footer bar, scaled-up beat); Noah picked the **ledger row**: the streak
now renders inside the card's entry-stamp row — "🔥 N DAY STREAK" left,
"ENTRY #N" right — in the card's mono-caps readout voice, one brightness step
above the entry stamp (muted vs. faint), flame in `alertCaution` amber. This
supersedes the 2026-08-19 "prose reward line" call. The strip below the card
is now just the CTA row, with real minimum air (26pt above, 30pt below). Like
the entry stamp, the streak hides while bonus-round chips occupy the card and
returns when they collapse. VoiceOver copy unchanged (streak was already in
the card's combined label + settle announcement).

## 2026-08-25 — Streak reminders: day-1 counts, nudge at 17:00 — branch `worktree-streak-threshold-1`

First field report on the streak reminder was its own absence: Noah's 1-day
streak sat at risk with no nudge, because day-1 was below
`StreakReminders.minimumStreak` (2) by design. His call, superseding
2026-08-19: a single catch day already IS a streak worth protecting —
**`minimumStreak` 2 → 1**, and **`reminderHour` 18 → 17** (5pm local) so the
nudge lands with more usable daylight. The constant is shared by the reminder
planner, the reveal chip and the permission ask, so all three move together:
the "1 day streak" chip now shows on the first catch, and the notification
pre-prompt lands on the first reveal instead of the second day. No copy
changes — the 2026-08-19 copy deliberately named neither the hour nor the
threshold. Tests updated (day-1 caught-today schedules tomorrow at stake 1;
day-1 through-yesterday nudges this evening — the exact field case; the
scheduling window now closes at 17:00 sharp; ask eligibility from streak 1),
and the v1.1 scope doc's R2/AE1/AE2 re-amended.

## 2026-08-25 — In-app review prompt after the nth catch (v1.1 R7) — branch `feat/review-prompt`

The App Store rating ask: right after a catch's reveal closes, once the
Hangar says the user is sticky. First StoreKit code in the app. (First cut
triggered on the trophy-celebration drain per the scope plan's AE5; Noah
redirected to catch-count mid-round — simpler and more predictable — and
asked for the threshold to come from data.)

- **Thresholds from the prod catches table (39 devices, 2026-08-25):**
  ≥**3 total catches** — the later-day return rate flattens at ~91% from
  catch 2–3 — AND ≥**2 distinct catch-days**, because 14 of 33 devices hit
  their 3rd catch in a single day (the airport rapid-fire triple) and a hot
  first session isn't a comeback. The day-1 triple crowd defers to their
  next catch day, which ~91% reach. Day buckets via `Streaks.dayKey` (the
  frozen insert-time label — one-owner rule).
- **`ReviewPrompt.swift`**: pure `ReviewPromptPolicy` (directly testable)
  + `@MainActor ReviewPrompter` (UserDefaults stamp,
  `review_prompt_requested` analytics, the `AppStore.requestReview(in:)`
  call — injectable for tests). DEBUG-only stamp reset.
- **Trigger wiring:** the ask is the LOWEST-priority claimant of the
  post-reveal moment funnel (`presentSuspectReviewIfNeeded` →
  `maybeRequestReview`): the save-failure toast, the streak pre-prompt, the
  suspect Keep/Discard review, a Hangar jump, and a pending trophy
  celebration all claim the moment first. Contested → dropped, not queued —
  eligibility is durable, so it re-tries when the next reveal closes.
  Never-during-capture/reveal is structural (the funnel runs at reveal
  dismissal).
- **Once per release:** at most one request per `MARKETING_VERSION`,
  stamped on REQUEST because StoreKit never reports whether the sheet
  actually appeared (Apple's own 3-per-365 display cap and system-wide
  opt-out sit underneath; dev builds always display, TestFlight never).
- On-device testing: wrench → **✦ Catch** → dismiss the reveal → sheet;
  **★ Rearm** clears the version stamp for repeat runs (no reinstalls —
  the Hangar is local-only).
- Tests: the policy table (incl. the day-1-triple case) + prompter
  stamp/re-arm across "launches". OQ3 resolved: nth-catch reveal
  dismissal. No Settings toggle — the system's review-request opt-out
  covers it.

## 2026-08-25 — Catch photo tap-to-zoom — branch `feat/catch-photo-zoom`

Tapping the card photo now opens a full-res pinch-zoom viewer
(`CatchPhotoViewer`) instead of dismissing the reveal (or doing nothing on the
Hangar detail). Pinch 1x–6x, double-tap toggles 1x/3x toward the tap, single
tap or the X pill closes. Opening is a Photos-style interactive morph
(`HeroZoomModel`/`HeroZoomSource`/`HeroZoomOverlay`): a pinch starting on the
card hero grows the full image out of the card toward full screen live under
the fingers — release past ~30% progress commits into the viewer, under it
the photo settles back into the card; a tap plays the same morph
automatically, and closing morphs back. The morph starts pixel-aligned with
the hero's focus crop (shared `FocusFill` math) and lands on the exact
aspect-fit frame the viewer's scroll view computes, so both handoffs are
seamless. The model is `@Observable` (Observation), not ObservableObject —
under default MainActor isolation the ObservableObject conformance trips an
isolated-conformance error at `@ObservedObject` use sites. The zoom host is a `UIScrollView` via
`UIViewRepresentable` — a deliberate UIKit exception to the SwiftUI-first rule
(`viewForZooming` gives Photos-grade pinch anchoring, pan clamping, and
rubber-banding for free). Reveal wiring widens the card's hit-testing gate
(chips shown OR settled-with-photo) so only the hero gesture captures: margin
taps still dismiss, pre-settle taps still skip the animation, and photo taps
while the bonus chips are up now zoom instead of counting as skip+dismiss.
Hangar detail: user-photo heroes open the viewer; Planespotters heroes keep
their TOS-required link-out (the hero's VoiceOver label is now
caller-supplied). `RevealPhoto.cachedDecode` exposed so the viewer opens
synchronously on the card's already-decoded bitmap — no loading beat. Viewer
replay-masked like every user-photo surface; opens fire
`catch_photo_viewer_opened` (source: reveal/detail, method: tap/pinch). New
`CatchPhotoViewerSnapshotTests` visual-pass harness renders the viewer at 1x
and driven to 3x. Full suite green.
## 2026-08-25 — McDonnell Douglas gets its planes back — branch `feat/mcdonnell-douglas`

Prompted by Noah's MD-11 catch reading "Boeing MD-11". ICAO DOC 8643 lists the
types still in production at the 1997 Boeing merger (MD-80/90 family, MD-11)
under manufacturer BOEING; spotters — and every livery those airframes wore —
say McDonnell Douglas. Generator `OVERRIDES` now pin MD-11, MD-81/82/83/87/88,
MD-90 to McDonnell Douglas and unify the DC-9 series (DOC 8643 split its five
variants between DOUGLAS and MCDONNELL DOUGLAS); the 717 stays Boeing — the
only one of the line actually delivered as one. Names re-derive from typecode
at display time, so shipped catches re-label with no migration.

Accuracy ride-alongs: the type classifier now checks the narrow-prefix list
before the heavy-WTC fallback, fixing three heavy-by-weight NARROW-bodies that
sat in `wide` (707-300, DC-8-60, DC-8-70 — WTC H but single-aisle).

Sets: `fam-md` reworked into the Long Beach family tree — DC-9 (epic) →
MD-80 series (one slot spanning 81/82/83/87/88; the old per-variant tokens
silently orphaned MD-81/83/87 catches) → MD-90 → Boeing 717. New
`fam-md-heavies` wide-body family: DC-10 + MD-11 (both epic — the MD-11 is
catchable at OAK nightly via FedEx/UPS; the DC-10 is fire-bomber-rare).
`FamilySetsTests.douglasFamilyTree` pins slot membership; naming pins added
for the whole line; `DouglasSetsSnapshotTests` renders the re-labeled card
(SetDetailScreen/SetsBrowser aren't ImageRenderer-able — List/LazyVStack).
## 2026-08-25 — Route flash before the bonus round + cadence bump — branch `fix/route-flash-guess-cadence`

Trigger: Noah's field report — the real route flashed on the reveal card, then
the bonus-round question overtook it (leaking the answer).

**Root cause:** a PR #184 (early reveal shell) regression. The shell presents
at tap time carrying the feed route, but the guess question only lands when
the pipeline finishes (~1.4 s). The route row's ceremony fade-in (t 0.66–0.82
of a 1.7 s common-tier reveal) — or instantly, on tap-to-skip — beat the
masked prompt whenever the feed already carried the route. **Fix:**
`shellCardPlane` withholds the route entirely; the card's DIST fallback fills
the slot, and at pipeline end the loader swaps plane + row + guess in one
MainActor pass, so the slot resolves atomically to either the real route or
the masked prompt — the leak is impossible by construction.

**Cadence bump (Noah's call):** the round was too rare — PostHog (60 days):
246 rounds shown against 2,336 recorded catches (~10.5%), and it performs
(228 answered vs 23 skipped). `GuessScheduler` roll 1-in-3 → **1-in-2**, min
gap 2 → **1**: steady state ~1 round per 3 eligible catches, roughly double.
Scheduler + reveal-snapshot tests re-pinned to the new numbers.

## 2026-08-25 — PostHog flush batching (v1.1 battery item R9) — branch `perf/posthog-flush-batching`

Closes out the v1.1 "two deferred battery items" from the 2026-07-17
performance audit. Only one needed code: the other — camera power-down behind
sheets (R10) — turned out to have already shipped inside PR #148 itself
(`CameraPreview.isActive` stops the `AVCaptureSession`, and with it frame-tap
delivery, whenever a sheet occludes the AR view or the app leaves the
foreground); PLAN §9's deferred list predated the branch growing it and is now
corrected.

**Flush batching:** `flushAt = 1` had the SDK waking the radio for a network
POST on every product event AND every session-replay snapshot — continuously,
for the whole time the app was open; the audit rated it the biggest remaining
controllable battery drain. Now `flushAt = 10` with the 30 s interval timer
(10 over the SDK-default 20 is Noah's middle-ground call — battery isn't a
live complaint, so bias toward a smaller crash-loss window and fresher live
data; with replay snapshots at ~1/s that's a POST roughly every 10 s, still
~10× fewer radio wakes than per-event). The 2026-06 reason for per-event
flushing — short sessions losing replay recordings because they never hit a
flush trigger — no longer applies on the pinned posthog-ios 3.60.1: both the
event queue and the (now separate) replay-snapshot queue are file-backed on
disk, so anything unsent when the app dies goes out on next launch, and the
SDK force-flushes both queues on `didEnterBackground` unconditionally. The
residual loss window is a session killed mid-flight and never relaunched.

Mechanics: SDK setup split into `PostHogSessionReplay.makeConfig(projectToken:)`
so the posture is unit-testable without touching the process-global
`PostHogSDK.shared`; new `PostHogConfigTests` pins the flush numbers AND the
replay/privacy flags (screenshot mode, unmasked text/images, lifecycle events
on, screen-view autocapture off) so neither posture regresses silently. The
stale "SDK flushes eagerly (flushAt = 1)" comment on `Analytics.flush()`
corrected.

**Needs live verification** (the audit's own caveat): after a few field
sessions, confirm recordings still land in PostHog (replays were historically
flaky for OTHER reasons — whole sessions can be absent; check live data before
blaming the batching). Remaining audit deferrals (GPS accuracy, BGRA→4:2:0,
projection consolidation, detector internals) stay deferred per Noah's
no-GPS/no-camera-internals scope call.

**Found while verifying: the keyless-worktree telemetry hole.** Noah's first
device test showed zero events, and PostHog live data proved it predated this
change: the dev phone's last event was **2026-08-19** — every per-feature
worktree `bin/deploy` since then shipped a silently keyless build, because
the PostHog key lives in the gitignored `Tailspot.secrets.xcconfig`, which
fresh worktrees don't carry, and keyless builds no-op all analytics + replay
by design. Fix: `bin/deploy` now copies the secrets file from the primary
checkout when a worktree lacks it (via `git rev-parse --git-common-dir`),
and prints a LOUD keyless warning when no copy exists anywhere. Flush
batching itself was innocent — ingestion from real users was healthy
throughout.

## 2026-08-25 — App Store link rides in every catch share — branch `feat/catch-share-store-link`

v1.1 item R6 (the organic-install loop). The catch share previously sent a
rendered card image with no link at all — the friend who received the app's
best artifact had no path to install it.

- **`CatchShare.storeURL`** — geo-neutral App Store campaign link
  (`…/app/apple-store/id6773470079?pt=119286625&ct=Tailspot%20Catch%20Share&mt=8`).
  Same provider token as the website's badge links; its own campaign name so
  in-app shares and tailspot.app installs read separately in App Analytics.
- **`CatchDetailView`** threads it through `ShareLink`'s `message:` — the one
  attachable item stays the card image, and the catch line + link travel as
  accompanying text. Messages/Mail deliver both; text-hostile targets
  (Instagram stories) drop the text and share the card alone, no worse than
  before. **The link sits mid-sentence on purpose** (Noah's device pass): a
  URL that stands alone or ends the message gets inflated by Messages into a
  full rich-preview bubble — stacked under the card image that crowded the
  canvas. Words on both sides keep it a plain tappable link in one short
  text bubble. The true single-bubble share (the card as the link's own OG
  preview) needs a hosted per-catch share page — noted for v1.2, where it
  pairs with the shareable report card.
- New **`catch_share_opened`** event (rarity, has_photo) via the same
  simultaneous-gesture pattern as `profile_share_opened` — opened, not
  completed; completion isn't observable.
- **Profile/invite share now links the store directly too** (Noah — reverses
  the 2026-08-08 leave-it-on-the-site call: the hop bought a nicer OG preview
  but cost a step). Own campaign `Tailspot Profile Share`; with no image
  attached it renders as ONE rich store-listing bubble in Messages. Both
  surfaces build through the new `AppStoreListing.url(campaign:)` helper —
  the provider token lives in one place.
- `CatchShareLinkTests` pins the URL shape (geo-neutral path, `pt`, `ct`,
  `mt`) and that the two surfaces carry distinct campaigns.
- **Profile share button re-chromed the iOS 26-native way** (device pass:
  the hand-drawn cyan disc floated inside the toolbar's own Liquid Glass
  capsule — double chrome, read as a UI bug). The custom padding/background
  circle is gone; `.buttonStyle(.glassProminent)` + `.tint(cyan)` lets the
  system's toolbar glass carry the brand accent, sized and aligned like its
  Done sibling.

## 2026-08-24 — Identification heal + full sets coverage — branch `feat/sets-coverage`

Trigger: an App Store review ("could include more plane types and models")
prompted a fleet-wide audit of both identification coverage and set coverage.

**Identification (prod data, no code):** of 2,455 catches, 16 resolved to
"Unknown". Healed 7 airframes in the prod registry (11 catches): three
brand-new Airbus A321neos (N681FR/N614DN/N54561 — the registry snapshot
predated their FAA registrations), a NetJets Global 7500 (N195QS), a Falcon 7X
(N843GP — previously believed a garbled-hex permanent unknown), Croatia
Airlines A220-300 9A-CAR, and the FlyNYON doors-off tour Bell 206 N401FN —
caught by four different users, identified via its FAA reserved-N-number Mode-S
octal + adsb.lol emitter category A7 (rotorcraft) + flight profile. Two
remaining temps (N136HY, N163MT) are FAA **PIA privacy addresses** —
unidentifiable by design; three garbled hexes stay permanent unknowns. Catches
re-derive via the server rescore (null-rarity rows) + client `CatchBackfill`.

**Sets (client):** replayed the `CardSets` matcher against the full prod type
census — 49 of 155 distinct caught types (~6% of catches) matched NO family
set, topped by PC-12 (34), Bell 206 (23), Hawker 800XP (7). Every one of the
2026-08-12 round's "watched-not-added" types has since been caught, so this
round adds gap chunk C: **Turboprop singles** (PC-12, TBM, Kodiak, Beaver),
**Commuter props** (Islander, Twin Otter, Saab 340, L-410, Beech 99),
**Military** (C-130, C-17, KC-135, C-5, Black Hawk, Chinook, HH-65),
**Classic bizjets** (Learjet, Hawker 800, Beechjet), **Light jets** (HondaJet,
PC-24, Eclipse), **Vintage & warbirds** (Stearman, Cub, DC-3, T-6, P-51),
**Sport & classics** (Mooney, Grumman AA-5, Musketeer/Sierra, Van's RV, Icon
A5, Tecnam) — plus slots/renames in existing families (737-600, MD-11,
G200/G280 + G500/G600 + G700/G800, Bell 206/429, H130/H160, Cessna
150/177/180-185/207/310, Piper Seneca/M-Class/Apache-Aztec-Pawnee, King Air
90/100, Travel Air/Duchess). Token-bleed traps audited and pinned by test:
bare "mustang" (P-51 vs Citation Mustang), "ec-130" (Hercules variant vs H130
heli), "406"/"310" (DOC-8643 quirks vs Cessna). New `SetsCoverageTests` embeds
the census snapshot and fails if any prod-caught type is ever orphaned again.
Result: **0 of 155 types orphaned** (was 49). 1,104 tests, 0 failures.

## 2026-08-24 — Recent row shows the full point total — branch `feat/recent-row-full-points`

The Hangar Recent card's trailing readout showed base plane value only
(`rarity.basePoints`), so a catch the reveal celebrated as +875 listed as
"500 PTS" — the earned bonuses vanished after the reveal. Design settled in a
mock round (5 options + refinements, plus a blind second-Claude design review
that ranked the micro-ledger first): the readout is now the **full display
total** in the rarity tint over a tiny "base +bonus" micro-ledger in the same
tint (the reveal ledger compressed to one line; bonus-less rows keep the quiet
PTS caption), and first-of-type rows cap the make/model line with a gold
sparkle — gold now means "first" and nothing else on the card. New pieces:
`ScoringBonuses.displayPoints` (shared total math, era-aware for the legacy
+10% route fraction) and `HangarGrouping.firstOfTypeRowIDs` (one O(n) pass,
anchored on each row's displayed catch, cached alongside the rows in
HangarRecentView's derived cache). Sets cards unchanged. iOS suite green;
TailCard snapshots re-eyeballed incl. the three new bonus cases.

## 2026-08-24 — Zero-point rank fix + per-catch immediate upload — branch `fix/zero-point-rank`

A new user reported ranking "~458th" right after their first catch. Root cause
was a compound: catches only uploaded on the next foreground transition, so the
server saw the fresh device at 0 points — and `myStanding`'s createdAt tiebreak
ranked a 0-point device behind **every device row ever registered** (497 in
prod, ~92% zero-catch drive-by installs), i.e. the rank shown was the device-
table census. Fixes:

- **Backend:** `myStanding` returns `rank: 0` ("unranked") for zero in-window
  points — wire stays a plain int because shipped clients decode `rank` as
  non-optional (ProfileScreen already renders rank < 1 as "—"). Also skips the
  full-table ranking scan for that case.
- **iOS:** leaderboard "YOU" row renders rank 0 as "—" (+ accessibility copy);
  ContentView fires `CatchUploader.uploadPending` immediately after a catch
  saves and after a suspect Keep, so points reach the server before the user
  first opens Profile/Leaderboard (scene-activation sweep stays the retry net;
  overlap is safe — serverUuid dedupe).

Backend 341 tests green (incl. new census-rank regression test); iOS suite
green. Deploy order: server before client, as always.

## 2026-08-19 — Catch streaks, protection reminders + the narrowed duplicate rule — branch `feature/catch-streaks-v11`

The v1.1 lead feature, converged from the two parallel head-to-head builds
(#196 base, #195's trophy alignment and toast consolidation grafted in; both
head-to-head PRs close unmerged).

- **The duplicate rule narrowed, and it ships here on purpose.** A catch is a
  duplicate only for the same airframe + same callsign + same local day
  (`Catch.isDuplicate`, replacing lifetime-per-airframe `Catch.exists`). The
  same tail tomorrow — or this evening under a new flight number — is a full
  catch with its own row, photo, points and upload. That's what makes the
  streak honest: under the old gate a day of familiar planes wrote no row, so
  a rows-only streak broke silently and the evening nudge false-fired minutes
  after a real catch. Missing callsigns collapse to same-day airframe identity
  so one parked plane can't be farmed. No backend change, no migration.
- **Engine (`Streaks.swift`):** frozen per-catch day labels
  (`Catch.caughtDayKey`, stamped at insert — travel can't re-bucket history),
  UTC key arithmetic (DST-proof), and the grace rule (a live streak reads
  through yesterday until a full empty day passes). Now the single owner of
  day bucketing: `Trophies.inputs` reads it, so the secret 7-day trophy and
  the Profile card count the same run.
- **Surfaces:** Profile streak card (current + best + at-risk line), a
  "DAY N STREAK" chip on the reveal's settled frame, and a Settings REMINDERS
  section (mute toggle, permission-denied state with Open Settings and
  heal-on-return; toggling on when undetermined fires the system ask).
- **Reminder (`StreakReminders.swift`):** one local notification slot at 18:00
  local, planned by a pure matrix-tested decision function, re-planned after
  each catch / foreground / timezone change / toggle, never fired for a lapsed
  streak. Threshold **2 days** (Noah, 2026-08-19 — the scope doc's R2/AE2 were
  amended from 3). In the foreground it stays silent on the camera and
  presents everywhere else; tapping it lands on the viewfinder with the stake
  restated as a toast. No APNs, no new capability.
- **Design pass (Noah, 2026-08-19):** the streak reads "11 day streak", not
  "DAY 11 STREAK", and is set in PROSE — the one deliberate exception to the
  mono-for-data type rule, because this is the reward talking to you rather
  than a readout. The reveal's bordered capsule is gone (it was a second
  outlined container sitting under the card's own outline); it's now a bare
  line where the count carries the weight and "day streak" recedes. On the
  Profile, `best` moved onto the title baseline — as matching numbers at
  opposite ends of the card, "6 day streak … 6 best" read as a duplicate.
  The permission card is Noah's copy, prose buttons, with "Not now" one
  weight down from "Notify me".
- **Best streak folded into the state line** (Noah, 2026-08-20): it was a
  matching number at the far right, which at "12 day streak … best 12" read
  as a duplicate rather than a record being matched. Now a suffix — "Extended
  today · best 9", or gold "your best yet" once you match it, and suppressed
  entirely while the streak is at risk so the amber warning owns the one
  accent on that line.
- **Wrench panel gains a STREAK row** (DEBUG-only, absent from Release): force
  a streak length, flip at-risk/safe, fire the real reminder six seconds out,
  open the permission card unlatched, and reset. Without it the only way to
  see any of these surfaces is to catch on N consecutive days and wait for
  18:00. The override is UserDefaults-backed (it has to survive the relaunch a
  notification test involves) and printed back in amber whenever it's live.
  It never writes a `Catch` row — the Hangar is local-only and rows upload,
  so seeded catches would pollute the real collection and the leaderboard.
- **🔔 Fire fixed** (2026-08-20): pressing it appeared to do nothing. Two
  causes, both real. The button sits ON the camera, which is the one place
  the foreground rule deliberately shows nothing — so a correct suppression
  and a broken notification were the same observation. Debug fires now carry
  a marker that lets them through, and the delegate reports what it decided
  ("suppressed (on camera)" / "banner shown") into the panel readout. And the
  debug fire shared the real notification identifier, which `sync()` clears
  on every foreground — backgrounding the app to watch for the banner and
  coming back deleted the pending test. It has its own slot now. The readout
  also names the states that swallow a notification silently: DENIED,
  banners-off, and (as a hint) Focus/DND.
- **Fixed: the Profile and the catch reveal reported different streaks**
  (2026-08-21 field report — 12 on the Profile, 26 on the next reveal). The
  streak maths was correct; the DEBUG override was half-wired. It
  short-circuited `Streaks.summary`, which the Profile uses, while the catch
  path re-derived the streak by calling `Streaks.currentStreak` directly and
  never saw it. Fixed structurally rather than patched: the override now
  applies inside `Streaks.daySet` — the one funnel every display reader
  shares — and the catch path calls `summary(catches:assumingCatchOn:)`
  instead of re-deriving. Two call sites computing the same number two ways
  was the actual defect. A forced streak also now prints a **DEBUG** badge on
  the Profile card itself (the wrench panel knew; the screen telling the lie
  didn't), and `streak_extended` telemetry reads a new rows-only
  `realDaySet`, since a wrench-forced number must never land in PostHog.
  Regression test pins that both paths agree on the same Hangar.
- **Profile declutter, first cut** (Noah, 2026-08-24): the stats strip and
  the streak card share one container split by a hairline. They were two
  stacked cards on a screen that is already a column of seven of them, and
  they're the same thought — "your numbers" — so they stop competing as
  separate ones. Seven cards became six; nothing else on the page moved.
  Explored four bigger regroupings alongside it (open hero, one sheet, score
  hero, a boarding-pass flight strip) and Noah took only this. Also: the
  flame now centres on its text everywhere. `.center` aligns the SYMBOL's
  layout box, but `flame.fill`'s ink sits high inside it, so all three
  flames (Profile card, reveal line, permission card) carry a small
  `.offset` that moves the drawing without disturbing the layout.
- **Toasts consolidated:** grounded / far-tap / save-fail / streak share one
  `topToast` slot, so two capsules can never stack — and `body`'s modifier
  chain gets shorter, not longer (the PR #184 type-check budget).
- **Telemetry:** `streak_extended`, `streak_reminder_opened`,
  `permission_outcome` (notifications).
- Tests: `StreaksTests`, `StreakRemindersTests`, the duplicate-rule matrix in
  `CatchTests`, plus snapshot additions (Profile at-risk/safe, Settings
  denied, reveal chip). Full `TailspotTests` green.

Field test pending: reminder delivery, the permission flow and cancel-on-catch
can't be verified on the simulator.

## 2026-08-17 — v1.1 scope set on the Flight Plan board — branch `docs/v1-1-flight-plan-scope`

Planning round, docs only. Noah and Claude re-prioritized the release plan from
first principles on an interactive decision board (29 opportunities, four
problem spaces), replacing the 2026-07-21 v1.1 ordering:

- **v1.1 "Habits & housekeeping":** streaks + guardrailed local reminders,
  scoped first-catch onboarding, in-app review prompt, App Store link in catch
  shares, catch-photo zoom, the two deferred battery items, GA triage.
- **Push alerts demoted to v1.2** (local notifications and client-side
  mechanics cover the habit loop; APNs is reserved for server-known events).
  **Head-to-head promoted into v1.2**, which Noah chose to keep as one long
  train alongside quests. **Account deletion demoted off the critical path**
  (anonymous identity; Apple approved v1.0 with handles live; residual review
  risk accepted).
- New requirements doc: `docs/plans/2026-08-17-1443-feat-v1-1-release-scope-plan.md`.
  PLAN §9 carries the new ordering.
- Same-day amendment: the **duplicate-catch rule narrows** in v1.1. A catch is
  a duplicate only for the same airframe + same callsign + same local day
  (today's gate is lifetime-per-airframe); other re-sightings become full
  catches with their own row and points.

## 2026-08-16 — Trophy altitude thresholds fixed, "Mile High" → "Sky High" — branch `trophy-altitude-fix`

A user field report caught the "Mile High" badge unlocking at 39,950 ft: the
"above 40,000 ft" copy was enforced as a rounded 12,000 m (= 39,370 ft).

- **"Sky High"** (renamed from "Mile High" — it was never about a mile) now
  gates at the exact conversion, 12,192 m = 40,000 ft. The achievement id
  stays `milehigh` so TrophyLedger/recap history and the unlock-seen state
  survive the rename. Holders in the 39,370–40,000 ft window (incl. the
  reporter) silently lose the badge on next derive — accepted, by design of
  the fix; trophies are a pure projection of the Hangar.
- **"On the Deck"** had the same rounded-metric bug in the generous
  direction: "below 3,000 ft" checked ≤ 1,000 m (3,281 ft); now ≤ 914 m.
- **Speed Demon left alone** (600+ mph checks ≥ 268 m/s = 599.5 mph —
  half-a-mph lenient, deliberately kept).
- Regression tests pin both exact thresholds, including the reported
  39,950 ft catch as a non-earner.

## 2026-08-15 — CI: simulator pre-boot kept, path gating tried and reverted — branches `ci/faster-pr-tests`, `ci/revert-path-gating`

CI-only round (no app code), two PRs in one day:

- **Kept: simulator pre-boot** (PR #190). The 8½-minute `xcodebuild test` step
  was ~4 min of dead time booting a simulator clone *after* the build
  finished. The device now boots in the background right after the Xcode pin
  (overlapping the ~2.5 min build), and `-parallel-testing-enabled NO` makes
  xcodebuild use that pre-booted device instead of a fresh clone. Verified:
  post-build gap 3m52s → ~64s, identical 914 tests / 119 suites either way
  (Swift Testing's in-process concurrency is unaffected). Expected iOS PR job
  time ~5–6 min on an average runner (both validation runs landed on slow
  VMs, so wall-clock evidence is from phase timings, not totals).
- **Reverted: path gating** (PR #190, backed out same day). A three-job
  variant skipped the macOS suite for backend-/web-/docs-only diffs behind a
  fail-closed gate that kept the required **Unit tests** check name. It
  worked in validation, but its failure mode (classifier bug → green
  required check with zero tests run) is silent, and Noah chose not to carry
  that risk for ~10 min saved on non-app PRs. `tests.yml` is back to one
  always-run **Unit tests** job; the guard-comment atop the file says not to
  re-propose skipping without a loud backstop (e.g. full suite on every push
  to `main`).

`CONTRIBUTING.md` (workflow bullet + "What runs where") updated to match.

## 2026-08-14 — tailspot.app is a one-screen App Store badge page — branch `web-hero-app-store-badge`

Marketing-site round (no app code). The landing page was a scrolling three-part
pitch — hero, "How it works" 01/02/03, closing "Get Tailspot" CTA. It is now a
**single screen**: nav + hero + footer, no scrolling, with Apple's badge as the
only call to action.

- **Apple's "Download on the App Store" badge replaces both text CTAs** — it is
  now the nav button (40px, Apple's on-screen minimum) *and* the hero CTA (48px).
  The artwork is `app-store-badge.svg` unchanged; the old bordered `.nav-cta`
  pill is gone. **Two deliberate departures from Apple's badge guidelines, at
  Noah's request:** two badges in one page layout, and hover/press motion. The
  motion lives on the `.badge-link` wrapper and scales uniformly (144x48 hero,
  120x40 nav), so the artwork itself is never distorted or recoloured — noted in
  comments at both call sites and in `style.css`.
- **CTAs animate:** lift + cyan glow on hover with an overshoot easing, a fast
  ease-out press to 0.96 on click. `prefers-reduced-motion` drops the transforms
  entirely rather than leaving them to snap.
- **"How it works" and "Get Tailspot" removed**, with them the `#how` nav link
  and hero button that pointed at the now-missing anchor, and the dead
  `.section` / `.features` / `.feature` / `.cta-final` CSS. Headline trimmed to
  "Catch the planes flying overhead." (the "Build your collection." line and the
  "Free on iPhone…" note are gone, along with `.accent` / `.hero-note`).
- **Fitting one screen:** `body:has(.hero)` is a 100svh flex column with the
  hero absorbing the slack, scoped so the inner pages still scroll normally.
  Its children need an explicit `width` — their `margin: 0 auto` is an auto
  *cross-axis* margin, which suppresses flex stretch and would otherwise shrink
  the nav and footer to content width. The HUD mockup is sized off the viewport
  **height**, not just its column width, and its internals moved from fixed px
  to container units (`cqw`) so it keeps its proportions as it shrinks. Floor is
  200px — below that the label's minimum type stops scaling and collides with
  the reticle — and under that floor the mockup hides instead (iPhone SE
  portrait, every phone in landscape; it's decorative and `aria-hidden`).
  Swept 19 viewports, 1512x982 down to 568x320: no overflow on any.
- **All eight App Store links now carry the campaign URL**
  (`/app/apple-store/id6773470079?pt=119286625&ct=Tailspot%20Website&mt=8`) —
  both badges plus the footer link on all six pages — so website installs are
  attributed in App Analytics. The `apple-itunes-app` smart banner can't carry
  the token (Apple's meta tag has no field for it) and is unchanged.

## 2026-08-14 — error-copy pass: human transport errors, compass-flow coherence, save-fail toast — branch `error-copy-pass`

Every user-facing error/warning/failure surface was audited into an interactive
review artifact ("Every Way Tailspot Fails" — 55+ surfaces reconstructed with
verbatim copy, 15 flags, 16 proposed rewrites); Noah reviewed per-item
(11 approve / 3 revise / 2 reject — the Settings handle strings stay as-is)
and this round applies the decisions:

- **`ErrorCopy` (new)** — the one place transport errors become human copy.
  Two buckets (your connection / Tailspot's side) × two voices (mono-caps
  pill / prose). The AR status pill renders `NO INTERNET — RETRYING` /
  `TAILSPOT UNREACHABLE — RETRYING` via new `ADSBManager.lastErrorUserMessage`
  (the raw transport string stays in `lastError` for the debug list + logs);
  the leaderboard error card renders the prose pair ("You're offline —
  reconnect and try again." / "Couldn't reach Tailspot. Try again in a
  moment." — deliberately the restore card's phrasing) and can no longer leak
  `AccountError.notRegistered`'s developer copy.
- **Outage honesty:** the pill's error variant now renders even with planes on
  screen (was empty-sky-only — a total backend outage was invisible while
  labels coasted on extrapolated positions).
- **Compass coherence:** new `CompassAccuracy.goodDeg = 15` shared by the
  banner-clear and the calibration sheet, which had hardcoded ±10° — a user
  at ±12° watched the banner vanish while the sheet still read amber, and
  `compass_calibrated` never fired for that recovery. Sheet copy per Noah's
  pass: "labels" everywhere (never "AR brackets"), headline threshold
  interpolated from the constant, tightened subheads + explanation rows.
- **Doubt dialog:** the multi-catch question moved into
  `CatchSuspicion.multiQuestion` beside its five siblings and lost its
  hedging parenthetical ("3 of those were hidden or very far — did you
  really see them?"); the buttons now agree in number with the question
  ("I saw them — keep" / "Discard them" when >1 row is flagged).
- **A failed catch save finally says so** — "That catch didn't save — try
  again." toast, `alertWarning` red border (data loss is what red is reserved
  for), flushed when the reveal dismisses so the full-screen reveal can't
  swallow it. Shares the far-tap overlay link rather than adding one —
  `body`'s chain is at the type-check budget (PR #184).
- **Handle field:** the "● AVAILABLE" pill is gone — it promised the server's
  answer with only a local regex in hand; the problem pills (TOO SHORT /
  TOO LONG / BAD CHARS) remain, and a quiet field is the "go" signal.
- Six new `ErrorCopyTests` pin the buckets and exact strings (including the
  `notRegistered` no-leak guarantee and the `AccountError.transport` unwrap);
  suite green.

## 2026-08-13 — capture tap acknowledged instantly; reveal presents as a split-flap loading shell — branch `feature/capture-feedback`

Field report (Noah): pressing CAPTURE felt laggy — the button gave no
response until the whole pipeline (shutter → detector → bracket bake → save)
finished, ~1.4 s of dead air, with the only mid-pipeline "feedback" being a
main-thread compose hitch. Four changes, mocked first in the "Silent Second"
artifact (interactive frame-by-frame storyboard, Noah approved 2026-08-13):

- **Same-frame tap acknowledgment:** impact haptic + white shutter flash at
  the top of `performCatch`, and the capture button now renders
  `captureInFlight` (spinner) — the latch nothing previously read. Bundled
  into one `CaptureFeedback` ViewModifier because `ContentView.body` is a
  single expression at the compiler's type-check budget.
- **Early reveal shell (single-target path):** the reveal presents at TAP
  time over tap-time data — dedup verdict + entry number moved ahead of the
  shutter (cheap local fetches), callsign/typecode/rarity/route ride the live
  feed via `shellCardPlane` — and the pipeline feeds finished results (photo,
  healed route, row, guess question) through the new `RevealLoader`
  (`@Observable`, first Observation use). **Photo slot while loading: the
  tap-time viewfinder freeze-frame** — `VisualConfirmationPipeline` retains
  the newest tapped frame (~8 fps, so ≤ ~125 ms old) and the shell shows the
  ACTUAL scene until the composed shot swaps in. (v1 used the illustrated
  `SkyPlaceholder` here; Noah's device pass called it low-quality filler —
  it's back to permanent-photo-less duty only, and the no-camera loading
  edge gets a quiet dark panel instead.)
  The reveal's own ~2 s split-flap settle covers the fill window, so loading
  reads as ceremony. `CardPlane` stays an immutable snapshot — the loader
  REPLACES it wholesale, never exposes live rows. Multi-catch keeps the
  settled flow. Late edges handled: a guess question landing post-settle pops
  via `onChange`; a suspect review landing post-dismiss presents itself.
- **Bracket compose off-main:** the 12 MP decode + bake + re-encode + disk
  write moved into a detached task (was a synchronous MainActor block that
  froze the preview); the composed JPEG is pre-decoded off-main into
  `RevealPhoto`'s cache so the shell's photo swap-in is a cache hit.
- **`catch_pipeline_timing` telemetry:** shutter/snap/compose/present/total
  ms per capture tap — the storyboard's numbers were estimates; the field
  will say where time actually goes.

Suite green incl. the new reveal-shell snapshot states (cache-hit,
cache-miss, freeze-frame, no-frame — all eyeballed). Two device passes:
the first flagged the illustrated placeholder as loading state (replaced
with the viewfinder freeze-frame, second commit); the second approved.
**Merged to main 2026-08-14.**

## 2026-08-13 — compass-calibration step removed from onboarding — branch `remove-onboarding-calibration`

Noah's call: the step was confusing and getting in the way. The funnel data it
was instrumented for (2026-07-09) agrees — it wasn't gating completion, just
adding a mostly-skipped screen:

- **Since 2026-07-09:** 48/49 users who reached the calibration step completed
  onboarding, but only **11/48 (23%) calibrated in-flow — 77% skipped**.
- **`OnboardingFlow`** back to 3 steps: welcome → permissions → handle; the
  "Claim handle" CTA now completes onboarding directly (`finish(claimResult:)`
  fires `onboarding_completed` + latches). Step labels renumbered ("STEP n / 3",
  handle = "FINAL STEP"); the quiet-skip footer state (`primaryIsSubtle`) died
  with the step.
- **Telemetry:** `ActivationTelemetry.stepName(3)` no longer names
  "calibration" (reports `step_3` like any unknown index);
  `onboarding_completed` drops the `calibrated` property (old events keep
  theirs). The compass triad (`compass_caution_shown` / `compass_sheet_opened` /
  `compass_calibrated`) is untouched — it instruments the surviving surface.
- **`Figure8Animation` moved** to `CompassCalibrationSheet.swift` — the in-AR
  loud banner → sheet path (2026-07-13) is now the only calibration coaching,
  and the sheet is the animation's only consumer.
- **Tests:** step-name + completed-properties assertions updated; onboarding
  snapshots render 0–2 with the SE-height render now on the handle step.
- **History note:** second removal of this exact step — cut 2026-05-27
  (v0.1.2, tester feedback), reintroduced 2026-07-09 as a measurable bet.
  The bet is now settled by data; don't re-add without new evidence.

## 2026-08-13 — catch_performed enriched with plane identity + base points; catch_uploaded gains bonus outcomes — branch `claude/catch-performed-enrichment`

`catch_performed` (the north-star event) now answers "which plane / which
flight / worth what" directly, without a HogQL join to `catch_uploaded`:

- **`catch_performed` +=** aircraft identity off the fresh `Catch` row —
  `registration`, `typecode`, `manufacturer`, `model`, `operator_name`,
  `callsign`, `category` — plus the as-observed route (`origin_icao` /
  `dest_icao`) and the tier's `base_points`. Same key vocabulary and
  omit-blank rule as `catch_uploaded` (helper hoisted to a shared
  `addNonBlank`), so the two events join cleanly.
- **Honesty split (why some asks stayed off it):** `place_name` is
  reverse-geocoded *async post-save*, so it isn't known when the event fires
  — "where" stays on `catch_uploaded` (PostHog GeoIP covers coarse where on
  every event); "when" is the event timestamp itself; the awarded
  points/bonus TOTAL is decided at reveal/upload by the server, so it also
  stays on `catch_uploaded`.
- **`catch_uploaded` +=** the bonus outcomes inside its authoritative
  `points`: `first_of_type` (server verdict, +50% already in points) and —
  only when a guess round actually ran — `guess_kind` + `guess_correct`
  (server verdict preferred, frozen local verdict as old-backend fallback;
  gated on `row.guessKind` because the backend echoes `guessCorrect=false`
  for guess-less catches, which must not land as a recorded wrong answer).
- All keys omitted when unknown — absent means "not known / not applicable",
  never "" / null / false-by-default. Four new `CatchTelemetryTests` pin the
  enriched shapes + omit rules; suite green.

## 2026-08-13 — route-guess bonus re-balanced +10% → +25%, GOING FORWARD only — branch `claude/route-guessing-bonus-25-rlymmj`

The route-guess bonus round now pays **+25% of base** (was +10%), matching the
type-guess fraction — **for catches made from 2026-08-13T00:00:00Z on** (Noah's
call: the re-balance does not apply historically). The fraction is ERA-AWARE,
keyed off each catch's own `caughtAt` — never the scoring or display moment —
so old catches keep their +10% on every surface and under any future rescore.
Changed at the canonical source and everywhere the parity net pins it:

- **Canonical:** `tools/generate-aircraft-types.py` / `scoring-bonuses.json` —
  `routeGuess` 0.1 → 0.25 plus two NEW keys pinned by both parity suites:
  `routeGuessLegacy` (0.1) and `routeGuessCutover` (unix seconds; all values
  stay JSON numbers so the strict decoders keep working).
- **Backend:** `guessBonus(base, kind, caughtAt)` picks 0.25 or the legacy 0.1
  by `caughtAt < ROUTE_GUESS_REBALANCE_CUTOVER`; the upload path scores by the
  wire `caughtAt` (a delayed offline upload of an old catch still earns +10%)
  and the rescore job feeds each row's stored `caughtAt` through — with the
  era added to its memoization key, so mixed-era rows of one airframe can't
  share a score. **`CURRENT_SCORING_VERSION` 3 → 4** (the fraction logic
  changed), and the v3→v4 rescore is **zero-delta by construction** — no prod
  rescore needed (only a row caught post-cutover but scored by a still-v3
  server in the deploy gap would move). Suite green (336, two new era tests).
- **iOS:** `ScoringBonuses.routeGuess` 0.25 + `routeGuessLegacy` /
  `routeGuessCutover`; `guessBonus(base:kind:caughtAt:)` mirrors the server's
  era pick (default "now" serves the live reveal, which is post-cutover by
  construction — its "25% ROUTE BONUS" ledger label and "BONUS ROUND · +25%"
  eyebrow stay hardcoded); the Hangar-card path passes `row.caughtAt`.
  `ScoringPointsParityTests` pins the new keys + both era ladders (post
  [3, 5, 13, 25, 125] = the type ladder; pre [1, 2, 5, 10, 50]).
- **Compat:** additive with respect to shipped builds — old clients' "10%"
  label is display-only while the server awards the era fraction; deploy the
  server first as usual.

## 2026-08-13 — `GET /readyz` DB readiness probe for uptime monitoring — branch `claude/readyz-db-ping`

Alerting round (with Noah, remote): the external uptime monitor (Sentry monitor
8072647, created today) watched `/healthz`, which deliberately skips the DB — so
a dead Postgres looked "up" and only surfaced as a trickle of Sentry 500s. New
**`GET /readyz`**: 200 only when the process is up AND Postgres answers `SELECT 1`
within 3 s (hung-socket cap via `Promise.race`), else 503. Probe resolved lazily
per-request (the established lazy-store pattern) so DB-less tests never touch
`DATABASE_URL`; tests inject `readyProbe` for success/failure/timeout/default-probe
cases (+4 tests, 338 green). `/healthz` stays DB-free on purpose — Fly restarts
machines failing that check, and restarting the API over a DB outage adds churn.
After deploy, repoint monitor 8072647 at `/readyz`. Same round, outside the repo:
Sentry MCP connected (org `noah-lc`), uptime monitor created, PostHog crash alert
+ zero-DAU canary added, stale OpenSky Fly secrets removed.

## 2026-08-12 — catch-card identity row unified across reveal + detail — branch `claude/catch-card-consistency-05mrcm`

The row under the split-flap name drifted between the two card surfaces: the
catch-time reveal showed only `● COMMON`, while the Hangar detail showed
`● COMMON · BRITISH AIRWAYS … BAW380` (carrier muted, flight right-aligned).
Per Noah: drop the rarity word from that row and show `FLIGHT · CARRIER`, both
in ink, the same on both cards.

- **New shared atom `identityRow(...)`** in `CatchRevealView.swift` (next to
  `statCell`/`ledgerRow`) renders `● BAW380 · BRITISH AIRWAYS` — tier-tinted
  dot kept as the rarity accent, flight + carrier both `RP.ink`. The rarity
  WORD still appears in the ledger's base line, so no information is lost.
  Falls back to the rarity label when a catch has neither callsign nor
  carrier, so the row never renders as a lone dot. Both `CatchRevealView` and
  `SettledCatchCard` call it, so the surfaces can't drift again; the share
  card inherits via `SettledCatchCard`. The reveal's `· ALREADY CAUGHT`
  duplicate tag still appends.
- **Catch-time carrier now derives like the detail's**: ContentView's
  `CardPlane` uses `Airlines.operatorLabel(operatorName:callsign:)` (recorded
  operator → callsign-prefix airline → Private/unknown) instead of the raw
  stored `operatorName`, so the reveal and the detail show the same airline.
- **Detail-screen spacing pass**: the chrome-pills → card gap shrank from
  ~28 pt of dead air to 12 pt (scroll content top padding 72 → 56, and the
  card's extra 8 pt top padding removed).

## 2026-08-12 — Shared catch cards: photo unmasked in the share render — branch `claude/photo-mask-catch-cards-vzpghs`

Field report (Noah): shared catch cards still covered the hero photo with a
yellow no-entry mask. Root cause: `.postHogMask()` isn't inert under
ImageRenderer after all — the SDK modifier injects hidden UIKit tag views
around the photo (on iOS 26+ including a FULL-SIZED frame-capture overlay for
layer-backed SwiftUI), and ImageRenderer draws platform views as the yellow
no-entry placeholder. PR #137's "inert" claim was wrong, and the visual-pass
snapshot harness (no assertions) let it regress silently; the 2026-07-21
marketing round had already hit the identical failure (see that entry). Note
`postHogMask(false)` does NOT avoid it — the SDK still injects the tag views
and only flips their redaction flag.

- **`CatchPhotoReplayMask.swift` (new)** — the one way photo views opt into
  replay masking: `.catchPhotoReplayMask(_:)` applies `.postHogMask()` only
  when masking isn't disabled via the new `\.replayMaskingDisabled`
  environment flag (structurally — the modifier isn't applied at all, since
  a disabled mask still injects tag views). `RevealPhoto`, `CatchCardView`'s
  photo, and `FocusThumbnail` all route through it.
- **`CatchShare.uiImage` sets `\.replayMaskingDisabled` on the offscreen
  share tree.** No privacy change: those pixels never reach the screen, so
  session replay can't capture them; every on-screen tree keeps the default
  and stays masked (the GA posture from #137 is intact).
- **`ShareCardMaskRegressionTests` (new)** — a real assertion this time:
  renders the production share path with a solid-magenta catch photo and
  requires a large magenta region in the output pixels. With a mask tag view
  back in the tree, the placeholder covers the hero and the count drops to
  ~0.

## 2026-08-12 — sets curation: helicopter set, data-driven gap fill, title consistency — branch `sets-curation`

Trigger: Noah's Cape Air Cessna 402 catch (Newbury MA) had no set slot to fill.
Instead of one-off patching, the whole catalog was audited against the prod
catch histogram (1,032 catches → per-typecode counts, read-only), so every
addition is backed by real catches:

- **New "Helicopters" family set (8 slots)** — R44, Bell 407, H125/AStar, H135,
  H145, S-76, AW139, AW109. Rotorcraft were the single biggest curation hole:
  33 prod catches (B407 alone = 17, the most-caught uncovered typecode) had
  zero slots anywhere. Noah's healed Bavarian-police H145 fills `fh-h145`.
- **Cessna 402 slot** in the Cessna family (the trigger), **Pilatus PC-12** in
  General aviation (16 catches, second-biggest gap), **Hawker 800 + Learjet**
  slots in Business jets, a **737 Classic** slot (-300/-400/-500, one slot —
  freighter-era variants are too rare for per-variant quests), and a new
  2-slot **Airbus A340** family (rare-tier quest; A340-600 caught twice).
- **Token fixes for silent fall-throughs:** EMB-545 Legacy 450 (3 catches) now
  fills the Praetor 500 slot ("legacy 450"/"e545" tokens); the short-winglet
  E75S (2 catches) now fills both E175 slots ("embraer 175" token — its
  canonical name "Embraer 175" matched no e175/e-175 substring).
- **Title consistency (Noah's ask):** "Airbus A320 Family" → "Airbus A320",
  "Boeing 787 Dreamliner" → "Boeing 787", "Bombardier (Business)" →
  "Bombardier Business Jets" (kept ≤ the 26-char precedent — the browser row
  is `lineLimit(1)`).
- **Watched, not added** (zero catches in 1,032): HondaJet, PC-24, TBM,
  Twin Otter, Beech 1900, PA-31, C310/C421. Add when the histogram says so.

Verified: full TailspotTests green (FamilySetsTests pins every new entry's
rarity to AircraftTypes.json and all IDs unique). ImageRenderer visual pass
hit a known wall — SetDetailScreen's `List` and the browser's lazy stack are
UIKit-backed/viewport-dependent (same class of limitation as the glass-capture
lesson), so the visual check is the device deploy.

## 2026-08-08 — tailspot.app points at the App Store — branch `feat/app-store-links`

The site still said "Coming soon" and "Currently in private TestFlight beta" the
day the app went live. Now it links the listing
(`https://apps.apple.com/app/id6773470079`):

- **Hero + "Get Tailspot" CTAs** are real links reading "Download on the App
  Store" (both were inert `<span role="text">` placeholders), the nav "Get the
  app" button points at the listing, and the beta note became "Free on iPhone.
  Requires iOS 26.2 or later" — 26.2 verified against
  `IPHONEOS_DEPLOYMENT_TARGET`, not assumed.
- **Footer gained an App Store link on all six pages** (incl. `404.html`, whose
  footer omits Support).
- **`apple-itunes-app` meta tag** added, so iOS Safari visitors get the native
  Get banner — the phone they're browsing on is the device that runs the app.
- **Geo-neutral `/app/id…` URL, not the `/us/` form** Apple hands you from the
  US storefront: availability is worldwide and Apple redirects each visitor to
  their own storefront, so the `/us/` variant would have sent every
  international visitor to the wrong store.

Verified by rendering the page locally, not just by reading the diff: the hero
CTA changed from `<span>` to `<a>`, and `.content a { color: cyan }` would have
overridden the filled button's dark text — it doesn't, because that rule is
scoped to `.content` and the hero isn't inside it. `.cta-row` already had
`flex-wrap`, so the longer label wraps to its own line and reads fine.

**Follow-up (same day, branch `feat/app-store-badge`): the official Apple badge.**
The custom cyan "Download on the App Store" button was brand-styled text
imitating Apple's badge. Replaced with Apple's real artwork, used verbatim
(`web/public/app-store-badge.svg`, byte-identical to Apple's `black.svg` —
verified by SHA-256), per
[Apple's badge guidelines](https://developer.apple.com/app-store/marketing/guidelines/#section-badges):

- **One badge per layout**, in the "Get Tailspot" section — subordinate to the
  hero message, as Apple requires. The hero CTA was reworded to **"Get the app"**
  so it no longer imitates badge text; nav and footer stay plain text links.
  (Side benefit: the shorter label lets both hero CTAs sit on one line again.)
- **Black badge, not white** — and the first attempt got this backwards.
  Apple's black badge is *preferred*; white is sanctioned only when black
  "appears visually heavy." On `#0A0E1A` the reverse holds: the white badge is a
  white-filled block that dominates the layout, while black reads as a subtle
  outlined pill. Caught by rendering both and comparing, not by reading the SVG.
- **48 px tall** (Apple's web minimum is 40), height-only sizing with `width:auto`
  so the SVG's viewBox drives the aspect ratio and it can never be stretched;
  clear space ≥ ¼ the badge height. The CSS rule carries a **do-not-add-effects
  warning** — the site's `.btn-primary` cyan glow must never leak onto it, since
  Apple prohibits shadows, highlights, and animation on the badge.
- **Required trademark attribution** added to `attributions.html` (the site's
  legal-notice surface, linked from every footer), using the international form
  since availability is worldwide, plus an explicit non-affiliation line.

Also **PLAN §9: put the App Store listing into the app's share sheets** (v1.1
ride-along). The gap is bigger than expected — `CatchDetailView` shares a
rendered card *image* with **no link at all**, so the best artifact the app
produces gives a recipient no path to install. `ProfileScreen`'s invite already
shares `tailspot.app`, which now forwards to the store, so it's recommended to
stay as-is (richer OG preview, and it's the Spotter Pass attribution surface).

## 2026-08-08 — 🚀 GA: v1.0.0 live on the App Store + post-GA release process — branch `docs/post-ga-release-process`

**v1.0.0 (build 83) was approved and released on the App Store 2026-08-08.**
Submitted 2026-07-21, rejected once under 5.1.1(iv) (the onboarding
pre-permission CTA read "Allow permissions"; Apple requires neutral wording —
fixed to "Continue" in #170), resubmitted 2026-08-04, approved 2026-08-08.

Docs-only round rebuilding the development lifecycle around the fact that there
is now a production audience that can't be messaged, running a binary that
can't be recalled.

- **`CONTRIBUTING.md` rewritten around four rings** — `bin/deploy` (Noah's
  phone) → `main` (nobody) → TestFlight (invited testers) → App Store (public).
  **TestFlight's job changed**: it was the release, it is now the *soak* — the
  last place a bad build costs a message instead of a review cycle, and the only
  place the app runs on hardware that isn't Noah's iPhone 16. New: a soak table
  (same-day for copy → 3+ days for SwiftData changes), a per-release checklist,
  a post-release 48-hour watch (ASC crashes, Sentry, PostHog funnel *by version*,
  and — new at GA — **ratings and reviews**), and a hotfix path that skips
  patience but not process.
- **The versioning rule INVERTED, and the old one would have failed loudly.**
  Pre-GA guidance (in both `CLAUDE.md` and `CONTRIBUTING.md`) was "keep the same
  `MARKETING_VERSION`, let the build number increment" — correct for TestFlight,
  where Beta App Review clears additional builds under an approved version
  faster. It is **wrong for the App Store**, which requires a new, higher version
  string per public release: 1.0.0 build 84 cannot follow 1.0.0 build 83. Now
  **one `MARKETING_VERSION` per public release, bumped when the train opens, not
  at submission** (bumping at submission ships a version string nobody soaked).
  Cost, stated honestly: one Beta App Review per train. Only the app target's two
  config blocks get edited — the `1.0` values on the test targets never ship.
  `CURRENT_PROJECT_VERSION` still stays `1` and is still rewritten to
  `CI_BUILD_NUMBER` by `ci_pre_xcodebuild.sh`.
- **Backend discipline written down**: additive-only with respect to shipped
  clients (old builds live on phones for months), server deployed *before* the
  client that needs it, DB snapshot before Drizzle migrations.
- **`docs/ga/appstore-listing.md`** relabelled — its checklist is the *one-time*
  first-submission record, not a per-release list; the nutrition-label table is
  what stays live. Fixed a stale line: export compliance is now permanently
  resolved via `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO`, so the
  per-upload question no longer appears.
- **PLAN §9** records GA, the process change, and promotes **in-app account
  deletion (5.1.1(v))** onto the v1.1 critical path — it was the top latent
  rejection risk, and v1.1's push alerts deepen the account, which makes the gap
  more conspicuous rather than less.

**Deliberately not built (Noah's call, correct at current user counts):** remote
feature flags / kill switches and a client-version header to the API. iOS has no
rollback, but with few users a bad release can still be fixed by shipping
forward; revisit when it can't. Phased release is used instead — it's a free
checkbox at submission and the closest thing to a rollback iOS offers.

## 2026-07-21 — Dead-code cleanup sweep — branch `chore/dead-code-cleanup`

Full-repo dead-code audit (three parallel sweeps: iOS, backend/web, repo-level
tooling), every candidate hand-verified before removal. The repo turned out
clean — past feature removals (OpenSky, mock mode, type-guessing, the guess
cover machinery) left only comments behind. What was actually dead:

- **iOS:** `HangarFilter` (an unreferenced Hangar filter enum in
  `HangarView.swift`, zero call sites) and `ClaimHandleResponse` (a private
  DTO in `TailspotAccountClient.swift` that `claimHandle` never decoded).
- **Backend:** `selectProvider` now **throws on an unknown
  `POSITION_PROVIDER`** (e.g. the long-removed `"opensky"`) instead of
  silently degrading to the fallback pair — a misconfigured deploy fails
  loudly at startup (new test in `fallback.test.ts`). No dead endpoints,
  modules, or npm deps found; all 10 routes have live iOS callers.
- **Docs:** `docs/testflight-handoff.md` → `docs/archive/` (it documents the
  since-removed OpenSky credential pipeline end-to-end; the live ship process
  is CONTRIBUTING.md). PLAN §9's pointer updated.
- **Leak hygiene:** `.gitignore`'s `pulled-replays/` widened to
  `pulled-replays*/` — an untracked `pulled-replays-new/` (live GPS + ADS-B
  session data) was escaping the rule on its `-new` suffix alone and one
  `git add .` away from being committed.

Deliberately KEPT (verified intentional, not dead): `FailureMode.swift` + the
bundled `scoring-*.json` (test-kept regression bench / parity fixtures that
ship in the app bundle by design), `GuessKind.type` + its scoring branch (the
backend wire contract the client never sends), and the backend's ~30
only-locally-referenced exports (test surface). Local git hygiene handled
outside the PR: stale merged-PR branches + clean worktrees pruned; the
`tailspot-reveal-bound` worktree removed on Noah's call (its uncommitted
4-file diff saved out-of-repo first).

**Rider: the "random tests fail at 0.000 s" CI/local flake FIXED.** This PR's
own CI failures forced the diagnosis: the test-host app CRASHES mid-run
(xcresult "Crash: Tailspot at \<external symbol\>"; crash report:
EXC_BREAKPOINT on the main thread, `__NSFireTimer` → SwiftData autosave →
`_SwiftData_SwiftUI` observer) — SwiftData's deferred autosave timer fires
AFTER a per-test in-memory `ModelContainer` deallocs, killing whichever
suites are in flight. Hence random 0.000 s victims each run: whole clone
batches on CI, the TrophyUnlockCenter batch locally, and two crash reports
already sitting on disk from 07-20. `CatchBackfillTests` and
`MarketingSnapshotTests` already carried the known workaround (leak the tiny
in-memory stores for the process lifetime); a new shared
`TestContainerRetention.retain(_:)` now applies it to EVERY
container-creating suite (13 sites across 9 test files). Reproduced locally
on run 2 of a 3-run hunt before the fix; full suite green after.

## 2026-07-21 — Typecode-map gap fix: ATR / Pipistrel / Tecnam — branch `fix/typecode-map-atr-pipistrel-tecnam`

A catch-review pass found 7 of 377 prod catches with no make/model category.
Root causes: 3 foreign airframes caught before feedEnrich shipped (PR #65) that
no registry source knows (likely garbled hexes — absent from fresh basic-ac-db,
adsbdb, hexdb); 2 US hexes absent from the FAA snapshot; and 1 real map gap —
JSX's ATR 42-500 (N401JX): ACFTREF spells the make "ATR-GIE AVIONS DE TRNSP
REGION", which never matched the map builder's canon table. Fixed by adding
ATR/Pipistrel/Tecnam make-canon prefixes + family rules to
`build-typecode-map.py` (7 new spot-checks, 35/35 pass) and rebuilding the
committed map against a fresh ACFTREF: **+87 entries, 0 changed, 0 removed**
(all 9 ATR codes, Pipistrel Virus/Sinus/Taurus/Alpha/Panthera/Velis, Tecnam
P92→P2012). Remaining unmapped tail mass is all drones (DJI/Zipline/…) —
correctly unmappable. Post-merge (applied 2026-07-21): 964-tail registry delta
via psql + rescore healed the N401JX catch (null rarity → AT45/common, Δ +0
pts — first-of-type is a frozen upload-time verdict, so it does NOT apply
retroactively; a null-typecode upload is never first-of-type). The other 6
uncategorized catches are permanent unknowns: absent from FAA MASTER, fresh
basic-ac-db, adsbdb and hexdb alike — likely garbled hexes.

## 2026-07-21 — v1.1 planning round (post-submission re-prioritization) — branch `docs/v1.1-plan`

With v1.0.0 submitted to App Review (2026-07-21, Waiting for Review), re-ranked
PLAN §9 for the first post-GA release. Decisions (Noah's calls): v1.1 is a
**fast follow (~1–2 weeks after approval)** headlined by **rare-plane push
alerts** (#9, promoted from post-GA parking), with ride-alongs: the deferred
battery/perf items from the 2026-07-17 performance pass, a hard/rare trophy
addition round, and reactive GA triage (bugs, perf, device compatibility from
the launch cohort). L4 enforcement flip + onboarding iteration stay data-gated;
Spotter Pass invites deferred to a v1.2 candidate; photo upload/sync (#58)
explicitly held for its own decision. Doc-only round — details in the new
§9 intro paragraph.

## 2026-07-21 — Submitted to the App Store (v1.0.0) + tailspot-www: legal pages live, /support

GA milestone: **Noah submitted Tailspot 1.0.0 for App Review** (first App Store
submission; Waiting for Review). Supporting work this round:

- **tailspot-www deployed from `web/`** — the rewritten privacy policy + ToS
  (effective 2026-07-11, PR #137) are finally live; the site had still been
  serving the stale June-11 pages. Also new: **`/support`** (a single mailto
  button to support@tailspot.app — the App Store listing's support URL), a
  Support footer link on every page, and a `.content a.btn-primary` contrast
  fix (`.content a`'s cyan beat `.btn-primary`'s dark text — cyan-on-cyan
  button).
- Process note: the /support page originally shipped 2026-07-20 via deploys
  built from a live-machine reconstruction (curl'd site + `fly ssh` nginx conf)
  because a macOS TCC failure made all of ~/Desktop unreadable mid-session;
  this round re-synced everything into the real `web/` source, which is again
  the single source of truth.

## 2026-07-20 — App Store screenshot set (6 slides, all iPhone sizes) — branch `feat/appstore-screenshots`

GA prep (PLAN §9 #8): the full store-ready screenshot set, generated end-to-end
rather than waiting on the field session. Two new durable pieces plus the deck:

- **`marketing/app-store-screenshots/`** — the ParthJadhav app-store-screenshots
  editor (Next.js, `npm install --legacy-peer-deps && npm run dev`), seeded with
  a 6-slide iPhone deck (`app-store-screenshots.json`, git-tracked) in a new
  **"tailspot-dusk"** theme: brand navy/cyan, the onboarding dusk-sky gradient
  as every slide's backdrop, CSS twin-contrail decorations (`Contrail` in
  `slide-canvas.tsx`), one inverted cyan pop slide. **Export bundle** produces
  all four required sizes (1320×2868 → 1125×2436); `export/` is gitignored
  (regenerable; zips land in `~/Downloads`).
- **`MarketingSnapshotTests.swift`** — renders the six source captures from the
  real screens with fixture data (17-catch Berkeley hangar, DLH454 A380 story
  across slides 1–2, epic 747-8F guess round). Card shots via ImageRenderer;
  the glass-bearing screens (Hangar/Leaderboard) captured **off the booted
  simulator's real screen** via `tools/marketing-shot-watcher.sh` + a
  flag-file handshake, because BOTH offscreen capture APIs (drawHierarchy,
  layer.render) relocate `.glassEffect` backdrop layers to the window origin.
  Also: window-hosted Hangar tests must retain their in-memory ModelContainer
  for the process lifetime or `CatchBackfill`'s task traps post-dealloc. The
  whole suite is a capture harness, not a regression net, so it's gated
  behind `TEST_RUNNER_MARKETING_CAPTURE=1` (skipped in CI — the on-screen
  shots crashed/idled on CI's watcher-less parallel clones).
- Copy is Noah's (2026-07-20 review): sentence-style headlines, no label
  eyebrows. Slide 1 stays a stylized stand-in until the field session; the
  slide-2 "collection" shot is the settled A380 card stacked over a prior
  catch in the same dusk sky — since 2026-07-21 (Noah's follow-up) the card's
  hero photo IS the slide-1 AR lock-on moment, rendered to a JPEG and fed in
  via `CardPlane.photoURL` (drawHierarchy render for this shot: `.postHogMask`
  wraps the photo in a UIKit tag view, which ImageRenderer draws as the
  yellow no-entry placeholder).

Mid-session note: macOS revoked the session's ~/Desktop TCC access partway
through round 1 (worked around via Finder AppleScript copies + an ios/ mirror
in /tmp); access restored before this branch landed.

## 2026-07-20 — Handle-gate hardening: leet normalization + surfaced 422 + strand repair — branch `fix/handle-gaps`

GA prep, from Noah's "do I have checks on explicit usernames?" review. The
server-side blocklist was solid (3–20 char `[A-Za-z0-9_]` regex, substring
profanity list, leaderboard only ever shows server-claimed handles) with two
gaps, both closed:

- **Leetspeak evasion (backend).** `containsProfanity` now checks a second,
  normalized form — underscores stripped, digits folded (`0→o 1→i 3→e 4→a
  5→s 6→g 7→t 8→b 9→g`) — so `sh1t` / `n1gg4` / `f_u_c_k`-style spellings
  are caught. Widens the deliberate Scunthorpe over-block slightly; the
  suggester vocabulary is regression-tested clean. **Requires a backend
  deploy to take effect.**
- **Client swallowed the rejection (iOS).** The claim UIs distinguished only
  409; a profanity/validation **422 fell into the offline fallback** — the
  explicit handle persisted locally with no error, and `HandleSyncer`
  re-claimed it every foreground, forever. Now: `AccountError.handleNotAllowed`
  (422) surfaces "That handle isn't allowed" in onboarding + Settings
  (telemetry `handle_claimed result=not_allowed`), is never persisted, and
  `HandleSyncer` treats it as terminal — reverting a legacy-stranded local
  handle to the last server-confirmed value (or the placeholder) so the
  device UI matches the public identity and the retry loop ends
  (`HandleSyncerTests` pin both repair paths).

## 2026-07-20 — Onboarding feedback: copy trims + AR-viewport welcome visual — branch `feat/onboarding-feedback`

Noah's simulator run-through of onboarding, three items:

- Dropped "Tap below — iOS will ask for camera and location." (the Allow
  permissions button says it) and "Real name stays private." (the handle
  step never asks for a real name, so the reassurance read as noise).
- **Welcome visual replaced:** the mock collection card gave way to a
  miniature of the actual AR experience — the REAL `LockBrackets` (now
  internal, was private to ContentView, so the mock tracks the HUD) + the
  ambient callsign pill over a dusk-sky viewport, with a second dimmed
  contact for depth. The card is the reward; the viewport is the app.
  Rendered via `OnboardingSnapshotTests` and eyeballed before shipping.

## 2026-07-20 — Warning sweep: Swift 6 isolation, deprecated Text `+`, publish-during-view-update — branch `fix/build-warnings`

Four compiler warnings + five runtime SwiftUI warnings from Noah's build:

- **Swift 6 isolation (2):** `CatchBackfill.client` (referenced from a
  default argument, which evaluates outside the enum's MainActor) and
  `ObservedAircraft.catchSizeFloorArcminutes` (read by a nonisolated
  telemetry builder) → both `nonisolated static let` (immutable Sendable).
- **Deprecated `Text + Text` (2, iOS 26):** `HangarRestorePromptView`
  photo caveat and `PublicScreens` champion banner → `Text` interpolation
  (`Text("\(Image(...)) …")` / interpolated styled `Text` segments).
- **"Publishing changes from within view updates" (ADSBManager ×3,
  ContentView ×1):** SwiftUI runs a `.task` body synchronously inside the
  view update that attaches it (up to the first suspension), and the
  ADS-B loops are spawned from view-update contexts (startup `.task`,
  scenePhase/arOccluded onChange — the perf-pass resume paths) with
  publishes in their first slice. Fix: every loop now hits a suspension
  point before its first state write — the indoor-streak loop sleeps
  first (streak needs 5 ticks anyway; nothing observable changes), and
  both ADS-B loops open with `await Task.yield()` to escape the spawning
  update pass. Poll cadence and the immediate first fetch are unchanged.

## 2026-07-20 — Authenticity-gate moderation for GA: warm bar 0.07→0.10, occluded texture bar split — branch `tune/gate-moderation`

Noah's pre-GA report: the "go outside" state and the "did you really see
it?" question both fire too aggressively. 30 days of enforcing telemetry
agreed, and located both problems in two specific dials:

- **Indoor gate (`SkyCheck.warmThreshold` 0.07 → 0.10).** The ambient
  `pointedIndoors` state ("Not many planes indoors." + total ambient-label
  suppression) blocks on warm light at 0.07 — but 30 of 36 field `notSky`
  blocks sat at warmth **0.04–0.096**, the outdoor evening/golden band,
  while the clearly-indoor cluster reads **0.11–0.19** (corpus warm
  ceilings ~0.13+). The threshold sat directly on top of outdoor warm
  light. Raised to 0.10 (same bump in `LocalSkyGate.warmThreshold`, in
  lockstep as before).
- **Occluded gate (`LocalSkyGate`: new `texOccluder = 0.10`, split from
  `texSmooth = 0.014`).** The "did you really see it?" question fired on
  ~15% of catches and, where answered, was overridden with Keep **22 of 31
  times (~70% false)**. Joining every flag to its recorded patch features:
  the false flags cluster at texture 0.02–0.09, cool, with sky in frame —
  **cloud/haze under the bracket**, which the single smooth-sky bar
  (calibrated on clear sky) read as a building. True occluders (NYC cheat
  frames, warm-lit facades) read ~0.10+ texture or 0.13+ warmth. The cool
  branch now blocks only at `texOccluder`+; between the bars is
  `uncertain` (allow, silently). `texSmooth` still owns the confident-sky
  verdict and the sky-fraction tile test, unchanged.

**Validation.** The original labeled corpus images are no longer on disk;
the field telemetry replaced them (and is better for this change — both
edits only *shrink* the block set, so the only question is whether frames
that should still block stay above the new bars; they do). Re-scored on the
30 days: occluded flags drop **39 → 8** (17 of the 22 Keep-answered false
flags removed, every high-texture/warm true block kept). Nothing that
previously passed changes behavior. `tools/authenticity-gate/
score_local_gate.py` + CALIBRATION.md updated to match. North-star note:
this *improves* catch-confirmation signal — a 70%-wrong question trains
Keep-mashing.

**Deliberate costs** (both owned by backlogged successors): mildly-warm
interiors (0.07–0.10) now slip the indoor gate like cool-lit ones always
have — the learned indoor/outdoor classifier is the real fix; cool
mild-texture occluders (gray building, overcast) slip the occluded gate —
queued for the L4 detector gate (in shadow) to own.

## 2026-07-20 — Empty-sky-tap honesty: far-toast subject rescue + literal toast + starved-poll retry — branch `fix/far-toast-diagnosis`

Field report (Noah, 2026-07-19, driving the Dumbarton bridge watching SFO
arrivals): repeated **"Nearest plane is 30–90 km out — beyond eyeshot"**
toasts while an arrival was plainly in sight — and close in the debug list.

**Root cause.** The empty-sky-tap diagnosis picked its subject by angular
offset alone, blind to tier. In a moving car the compass error rotates the
sky model tens of degrees (car-body magnetism; sustained acceleration also
tilts the gravity estimate feeding camera elevation), so the close visible
plane projects far from the tap — sometimes behind the camera, where the
diagnosis assigns a synthetic 180° offset that loses to anything in front.
Near SFO the 50 km data bbox always holds a far, low, hidden-tier plane
within the 40° tap cone; that stranger won the angular contest, classified
`filtered-far`, and the toast printed *its* distance as "nearest" — false
both by sight and by the distance-sorted debug list.

**Fix, two layers (both free functions, `EmptySkyTapSubjectTests`):**

- **`chooseEmptySkyTapSubject` — the rescue.** If the angular-nearest plane
  classifies `filtered-far`, the subject switches to the angular-nearest
  *actionable* plane in the cone — airborne AND (visible-tier OR plausibly
  revealable) — which then classifies and routes normally (`filtered` /
  `off-frame` reveal, `on-screen` ripple). The `empty_sky_tap` analytics
  event gains a `rescued: true` flag on that path. Deliberately NOT
  rescued: a `grounded` primary (the parked-plane toast + Ground Stop
  easter egg must win) and the NYC couch case (nothing revealable in the
  cone → `filtered-far` stands, PR #142's protection intact).
- **`farTapToastSlantMeters` — the honesty guard.** The toast now only
  shows when NO airborne in-data plane anywhere is within plausible reveal
  reach, and it reports the **distance**-nearest slant (what "nearest"
  means to a reader), never the angular winner's. A gross heading error
  can defeat the rescue (the visible plane computes behind the camera,
  outside the cone) — but it can't defeat this guard, because the lie
  requires a close plane in data, which the guard sees regardless of
  angles. When the guard vetoes, the tap falls back to the plain
  NO AIRCRAFT HERE ripple.

**Adjacent fix (`ADSBManager`): starved-poll fast retry.** Both Noah's and
another Bay Area tester's driving sessions show taps seconds after
foregrounding hitting a completely EMPTY `observed` — after a background
trip every cached row is stale (dropped by `maxPositionAge` on annotate),
and a *failed* first fetch used to sleep out the full 10 s poll interval
before retrying (flaky bridge cellular made that window long). The poll
loop now retries in 2 s while failing AND data-starved; a healthy poll
keeps the 10 s cadence (`/v1/aircraft` has no rate limit).

**Confirmed against the field recording (same day).** The drive's own
analytics never reached PostHog (the phone's entire session is absent —
likely connectivity loss), but the on-device replay
(`replay-2026-07-19T221714Z`, Oakland, 3.85× zoom) captured six taps at a
visible plane: **all six recorded `filtered-far`** — SKW3789 (hidden,
~28 km, only 7–11° off the tap) and N20230 (10 km GA, beyond its
small-airframe reveal reach) — while the data simultaneously held
close/visible planes (SWA3087 at 5.6 km *visible tier*, N562AC/N52275 at
~1.5 km) that the sky model placed **74–153° away** from the tap: a
~75°+ real heading error under an OS-reported ±10° accuracy. Under the
fix, the rescue reveals N553TP (7 km, ~30° off, revealable) and the guard
vetoes every toast. The recording is bundled as the local-tier fixture
`local-fartoast-2026-07-19.jsonl` with a pinned regression
(`FarToastRegressionTests`): the old selection must keep reproducing
`filtered-far` on all six taps, and the fixed pipeline must never toast
while an actionable plane is in data (skips on CI, like
`FailureModeRegressionTests`).

## 2026-07-19 — Wrong-route fix: multi-leg leg picking + stale-filing corridor gate + on-device repair — branch `fix/route-leg-picking`

Field reports (Noah, SFO arrival path): UAL1375 carded "ONT → ORD" while
FR24 showed ONT → SFO; SWA1067 carded "MAF → DAL" while actually flying
BWI → SFO. Two distinct root causes in the adsb.lol route enrichment, one
shared symptom (a confidently wrong journey on the card):

- **Multi-leg filings were collapsed to first → last.** UAL1375 is filed
  `KONT-KSFO-KORD`; the parser's "multi-leg collapses to first → last" rule
  produced ONT → ORD — a pair nobody flies. Fix (backend
  `adsblolRoutes.ts`): a filing with 3+ codes now parses into one leg per
  consecutive pair (generalizing the 2026-07-11 A-B-A round-trip pick), and
  `enrich` picks the leg the plane is ON — corridor plausibility (near the
  leg's great-circle segment, tolerance `max(250 km, 15% of leg)` mid-leg /
  250 km past an endpoint) then track alignment (points at the leg's
  destination within 55°, beating the runner-up by 40°). One plausible leg +
  no track is accepted; ambiguity stays null (never fabricate a journey).
- **Stale filings served verbatim.** adsb.lol's route DB is keyed by
  callsign and can hold another day's routing (Southwest reuses flight
  numbers): SWA1067 was on file as `KMAF-KDAL`. Fix: the SAME corridor
  check now gates plain two-code routes per-plane — a plane 1,900 km off
  the filed corridor gets no route rather than a wrong one.
- **`GET /v1/routes/:callsign` gained optional `lat`/`lng`/`track`** so the
  position-less paths get the same picks: catch-time resolve passes the
  plane's live position + track; the Hangar backfill passes the catch's
  observer position (within slant range of the plane). Malformed params
  degrade to a position-less resolve (never a 400). Without a position a
  multi-leg filing resolves to null — the first→last collapse is dead
  everywhere. Backfill also went per-row (was per-callsign groups): two
  catches sharing a callsign can be different flights on different legs;
  deduped by callsign + ~11 km position bucket.
- **On-device repair for already-wrong rows** (`CatchBackfill.
  clearImplausibleRoutes`, runs in every `backfillAll` pass): a stored
  route whose corridor the OBSERVER was nowhere near (checked offline
  against bundled `airports.json` coords, server tolerance + slant-distance
  slack so a server-approved route can never flap) is cleared back into the
  fill-nil pool, where the position-aware lookup re-fills it correctly or
  honestly leaves it routeless. Frozen-moment carve-out #3, documented in
  the file header: these values were bad enrichment, not observations.
  Noah's two bad rows: SWA1067 clears and stays routeless (BWI → SFO was
  never on file); UAL1375 clears and stays routeless too (near SFO both
  legs are plausible and old rows recorded no plane track — honest null
  beats a guess).

Tests: backend 49 route tests green (new: UAL1375/SWA1067 fixture suites,
endpoint param passthrough/degradation); iOS full suite green (new: repair
+ corridor-geometry cases). One mid-run SwiftData `SIGTRAP` (notification
timer, no Tailspot frames) reproduced identical pre-existing crashes from
07-13/07-14 — sim flake, passed clean on re-run.

## 2026-07-13 — Catch-target plausibility (+ lone-plane catchable): stop bagging the wrong plane in dense sky — branch `fix/catch-target-plausibility`

Field mis-catch (Noah, NYC): a 12.9 km cruise A319 at ~70° elevation (nearly
overhead) was caught instead of the closer, lower plane he aimed at. Root
cause: catch-target selection ranked candidates by SCREEN-PIXEL distance to the
crosshair alone — zero preference for the closer / lower / larger / more-obvious
plane — so whichever labelable ADS-B plane projected nearest the reticle won,
which under a poor compass (his sessions log ±12–20°) is often not the plane the
eye is on. Three changes, an offline spike over all 44 replay sessions guiding
the design (`tools/target-selection/target_spike.py`):

- **Prominence-weighted single selection** (`LockOnEngine.catchCandidates` +
  `dominantAimTarget`): when several planes sit in the catch zone and ONE is far
  more visually prominent (crosshair-proximity × apparent size, proximity scaled
  by the logged compass σ), catch just it instead of multi-bagging the cluster.
  A comparable formation/approach pair still multi-catches. σ ties the weighting
  to compass quality, so a trusted compass reduces it to the old
  nearest-crosshair behavior — the corpus changed only ~1% of target-bearing
  ticks, always toward the closer/bigger plane.
- **Uncertain-aim flag** (`CatchSuspicion.uncertainAim` + `aimConfidence`): a
  CENTER (non-tapped) catch that's off-crosshair AND too small to resolve AND
  made under a poor compass is flagged — flag, never block (2026-07-04 doctrine)
  → one Keep/Discard question after the reveal, `catch_uncertain_aim` telemetry
  to tune the floor. An explicit tap is exempt (deliberate choice). Honest
  limit, pinned as a test: a resolvable-but-wrong jet near the compass-rotated
  center still reads high-confidence — selection + metadata own that case, not
  the flag.
- **Catch capture metadata** (`CatchCaptureDiagnostics` → additive
  `Catch.captureDiagnosticsJSON`): pose (heading/elevation/roll/zoom), compass
  accuracy, the caught plane's crosshair offset + size, tap-vs-center, and the
  OTHER in-zone candidates the selector passed over — so the next mis-catch is
  diagnosable from the row itself (this one needed reconstruction because replay
  recording wasn't running). Pure debugging; never gates or scores.

`TargetSelectionTests` pins the A319 geometry (bad compass → closer/bigger
plane; good compass → unchanged; the limitations as tests).

**Folded in from `fix/lone-plane-catchable` (#145, Portland field report) on
merge:** the same capture-mode block also needed a **lone-plane whole-frame
fallback** — when the tight central catch zone is empty but exactly ONE plane
is visible anywhere on frame, it stays catchable (`.single`), so a lone
off-centre / fast-moving plane that was never tapped isn't a dead shutter.
Two+ on frame still require aim or a tap (the dense-airspace spray exploit
stays closed). #145 closed as absorbed. Both edge cases now live in one
resolver; full suite green.

## 2026-07-13 — The compass warning made LOUD: broken-compass misID diagnosed at SFO — branch `fix/loud-compass-warning`

Field report (Noah, watching arrivals at SFO): **UAL195, a Boeing 777-222(ER)
on final (reg N225UA, MUC→SFO), was identified as a Cessna 172.** Pulled the
on-device replay (`replay-2026-07-13T214656Z`, 2:46 PM PDT, Noah at the SFO
terminals) and it's unambiguous — **the compass was 35–40° off true north** for
the whole session (`headingAccuracyDeg` 35–40; the reported heading snapped
**90°→339°** in one tick at 21:47:12 as it finally recalibrated, without Noah
rotating the phone — direct proof the earlier north was ~100°+ wrong). Standing
amid the terminal's steel/jet-bridges = severe magnetic interference. With north
that far out every projection is garbage: both tap-pins in the window landed on
distant *filtered* planes (a King Air at **46 km**, N824AK at **31 km**), never
the 777 — which was `onGround` the whole window (grounded → `.hidden`), so it was
never what got labeled. The "Cessna 172" happened a minute earlier on final,
same broken compass, same failure — a real distant GA plane in the 130-aircraft
feed garbage-projecting under the 777's apparent position.

**Ruled out** (so we fixed the right thing): the source data is correct
(adsb.lol reports N225UA as `t:B772`/heavy), there is **no C172 fallback** (a
typeless plane resolves to nil, never a Cessna), and this is **not** the
lone-plane capture rule. Root cause is purely the compass; no selection logic
can help when north itself is wrong.

**The gap:** the app already detects this (`compassBadThreshold = 25°`, debounced
4 s → `showCompassWarning`) but the warning was a **deliberately-quiet, advisory
corner capsule** — invisible when you're locked onto a landing 777, and it gated
nothing. The telemetry comment in the code already called it "the suspected
silent killer of 'label points the wrong way' first sessions." Caught red-handed.

**The fix (Noah's call — warn loudly, keep the shutter live; IDs/catches are NOT
gated):** `ContentView.cautionBadge` is now a **loud filled-amber banner** — a
pulsing warning glyph, the live `COMPASS OFF ±N°` readout, and a plain
`Labels may be wrong — tap to calibrate` line (dark-on-amber, amber glow so it
lifts off the live camera, slides in from the top). A **one-shot warning haptic**
fires the moment the compass latches bad (declarative `.sensoryFeedback` on the
top-center stack; recovery is silent) — a felt cue since you may be watching the
plane, not the HUD. Tap still opens `CompassCalibrationSheet`. New
`CompassWarningSnapshotTests` (visual pass, day-sky + dark backdrops); full suite
green. Distinct from `fix/lone-plane-catchable` — separate branch, separate
cause.

## 2026-07-12 — Tap-reveal plausibility bound: dense airspace stops being a catch-anything button — branch `fix/tap-reveal-plausibility`

Field report (Noah, on a couch in Manhattan, replay-2026-07-12T150351Z): with
**110 airborne planes** in the NYC data (EWR/LGA/JFK + GA), the ambient band
correctly hid ALL of them — but **tap-to-reveal has no distance bound**, so
all 11 empty taps revealed and force-locked planes 27–72 km out at 0.4–9.6°
elevation, through a wall, and a Piper Cherokee was caught at **75.8 km**
(the post-catch gates did their job: flagged suspect, Noah discarded). The
reveal was built for the Berkeley cases where the tapped plane is genuinely
visible (FDX1268, DAL972); in dense airspace "nearest in-data plane" is
always *something*, so explicit intent alone stopped meaning "I can see it".

- **`ObservedAircraft.isPlausiblyRevealable`** bounds the FILTERED reveal:
  reveal reach = the faint band (elevation curve × `faintBandFactor`, capped
  at 35 km) relaxed by **`revealBandFactor = 1.5`**, and strictly-below-
  horizon planes are never revealable (behind terrain by definition; the
  0–1° skyline gray zone stays revealable — ambient floor still 1°). No
  hysteresis term: reveal is a one-shot decision.
- The empty-tap classifier splits hidden-tier into **"filtered"** (within
  reach → reveals, unchanged) and **"filtered-far"** (beyond reach → an
  honest beyond-eyeshot toast with the distance, no reveal, no lock). The
  new reason flows through replay recordings + `empty_sky_tap` telemetry;
  `FailureMode`'s missedPlane scorer keys on "filtered", so implausible
  couch taps stop inflating the miss bench.
- **The confirmed-visible marginal cases the reveal exists for still pass**
  (pinned by `TapRevealPlausibilityTests`): FDX1268 10.9 km @ 3.6° (reach
  ~15.8 km), SKW5480 18 km @ 12.1°, N21866 5.8 km @ 5° small-airframe. The
  couch session's 11 reveals + the 75.8 km Cherokee are all refused, as is
  the below-horizon N383TA (6.4 km @ −0.45°). OFF-FRAME reveal is untouched
  (it already requires visible tier).
- **Indoors = no ambient labels** (second half of the report, Noah's call:
  "if the frame reads as not sky — don't show labels"). The band was also
  passing planes that ARE outdoor-visible from that location (river-corridor
  GA at 2–3 km, LGA finals at 8 km; 9 passed at a live check) — the
  geometric filter can't know about walls. `interactiveVisible(_:)` is now
  the one definition of the label set (render loop + metadata prefetch +
  signature, previously three copies): the ambient tier is suppressed while
  `pointedIndoors` (the existing 5 s-debounced SkyCheck streak behind the
  "Not many planes indoors." hint), the tap-revealed plane survives, and
  zone catchability/lock/taps consume the same gated set. The
  `first_plane_seen` activation latch skips while indoors.

## 2026-07-12 — Pre-v1 cleanup round: dead code, stale docs, repo organization — branches `chore/v1-backend-cleanup` · `chore/v1-ios-cleanup` · `chore/v1-docs-cleanup`

A three-PR housekeeping sweep ahead of the v1 launch, driven by a full-repo
dead-code/staleness audit. No behavior changes.

1. **Backend** (`chore/v1-backend-cleanup`): deleted the unreachable OpenSky
   provider (`POSITION_PROVIDER=opensky` — prod never sets it and nothing
   provisions its OAuth secrets since the 2026-06-21 cutover) + its test and
   fixture; dropped 10 unused drizzle type exports; `isRarity` un-exported;
   `@electric-sql/pglite` → devDependencies (the prod image was shipping a
   WASM Postgres); esbuild override + vite refresh — **backend `npm audit`
   now 0 vulnerabilities** (was 3 open Dependabot alerts); README provider
   docs match the real default (adsb.lol + airplanes.live composite).
2. **iOS** (`chore/v1-ios-cleanup`): the audit's headline is that the app
   target is clean — no orphaned files (ReferenceScreens/PublicScreens/
   LogCapture are live; FailureMode/ReplayRedaction are test-bench
   infrastructure). Removed the empty "Live/mock toggle" test MARK; extracted
   the triplicated `ReplayEvent` timestamp switch into one computed property
   (`ReplayAnalyzer`/`ReplayRedaction`/`FailureMode` now share it); fixed
   stale comments (Geo's "mock ADS-B source" attribution, two light-mode
   rationales outdated by the dark lock). 957 tests green.
3. **Docs/repo** (`chore/v1-docs-cleanup`): new `docs/archive/` holds the
   historical material (superpowers tree, shipped dated plans, review
   HTML artifacts, brainstorms, backend-handoff) with living-doc references
   updated; README rewritten to current reality (was "Friday POC, backend
   planned"); PLAN §8 backend row + §9 merged-status drift fixed (rows #4/#7/
   #12 "in review" → merged #124/#125/#131/#132/#135; pending-table dupes and
   the obsolete OpenSky-secret row retired); CLAUDE.md's `bin/log-tail`
   "no-op stub" claim corrected (it streams the device syslog via
   `idevicesyslog`; app-side `os_log` is the remaining gap) and its "visual
   confirmation dormant" line updated (it ships enabled; L2 enforcing, L4 in
   shadow); CONTRIBUTING's "Current state"/OpenSky-secret references fixed;
   spent one-off generators (`generate-icon-options.swift`,
   `generate-hangar-options.swift`) deleted; onnx eval-tool pin bumped to
   1.22.0 (clears the last 2 Dependabot alerts).

Also outside the tree: pruned 15 merged-PR worktrees + 20 merged local/remote
branches (each tip verified against its merged PR head first). Kept:
`fix/skywatcher-bugs` (unmerged 2026-06-28 content, likely superseded by
#100 — Noah's call) and `spike/card-art-mediums` (kept for the record).

## 2026-07-11 — GA-gate housekeeping drafts (PLAN §9 #8) — branch `docs/ga-housekeeping`

Research + drafting round, docs only (no app code). Four deliverables in
`docs/ga/`, every factual claim verified in source:

1. **`privacy-policy.md` + `terms.md`** — GA revisions of the already-hosted
   `tailspot.app/privacy.html` / `terms.html` (effective 2026-06-11), which
   turned out to be **stale in four material ways**: the PostHog SDK is now
   embedded with session replay (the hosted policy claims "no analytics SDKs
   embedded"); location is used continuously while open (bounding-box
   `/v1/aircraft` polls every ~10 s), not "only at the moment of a catch";
   Hangar restore (PR #125) makes catch records server-recoverable (photos
   stay unrecoverable); Apple geocoding + Planespotters image loads are
   undisclosed processors. Biggest code finding: **nothing in the app is
   `.postHogMask()`ed today** — the camera-preview mask was removed during the
   all-black-replay diagnosis (`ContentView` "EXPERIMENT" comment) and never
   re-added; the `PostHogSessionReplay.swift` header claiming the camera is
   masked is stale. Flagged as a pre-GA open item (re-add scoped mask or
   verify replays render the camera black), along with `maskAllImages=false`
   meaning displayed catch photos appear in replay screenshots.
2. **`licensing-review.md`** — Planespotters photo API terms (recovered via
   Wayback, 2026-06-18 snapshot; the live page Cloudflare-403s): compliant on
   6 of 7 requirements (no >24 h caching, original URLs, identifying UA,
   photographer credit, free feature) — the one gap is that the terms want the
   *thumbnail* linked back, and only the caption is tappable. **Verdict: keep,
   with the small tap-target fix.** adsb.lol (ODbL 1.0): fully compliant —
   Settings credit + the attributions page's ODbL statement. ICAO DOC 8643
   re-check stays open (~30 min, Noah).
3. **`appstore-listing.md`** — name/subtitle ("Tailspot: Catch Real Planes" /
   "Catch the planes overhead"), description in the app voice with an honest
   worldwide-coverage caveat, 98-char keywords, Games→Casual + Education, 4+,
   and an honest nutrition-label table (location IS collected — observer
   lat/lon uploads with catches; everything device-id-keyed marked Linked=Yes,
   which the committed `PrivacyInfo.xcprivacy` currently contradicts — small
   follow-up PR recommended). Region decided: **worldwide**. Full App Store
   Connect click-through checklist for Noah, incl. review notes explaining the
   app can't demo indoors.
4. **`screenshot-plan.md`** — six 6.7" shots (AR catch → mid-flap reveal →
   guess round → Sets grid → trophy case → leaderboard); capture all on the
   real iPhone (sim has no camera/GPS), frame 1179×2556 → 1290×2796
   composites; reveal/guess frames pulled from screen recordings; the
   guess-round shot is gated on game-layer PR3 landing; Hangar shots use
   Noah's real ~85-catch collection.

PLAN §9 #8 updated (drafts done; remaining = hosting, the mask decision, two
small code PRs, and Noah's App Store Connect steps); §6.6 region question
closed as worldwide.
## 2026-07-11 — Dynamic leaderboards PR3 — winner trophies — branch `feat/leaderboard-trophies`

The payoff half of dynamic leaderboards (PLAN §9 #12): winning a board now
mints trophies. Three additions to the roster, all **server-truth** — the
backend alone decides wins (UTC Monday crowning, shared crowns count each
sharer, no winner floor; L3–L5 of the locked design) and the app never infers
a win locally.

1. **The trophies.** **Top Flight** (visible) — win a weekly leaderboard
   (`weeklyWins >= 1`), laurel-wreathed-star hex. **Dynasty** (SECRET, masked
   `???` until earned, the Hot Streak treatment) — win 3 weekly boards,
   stacked-crowns hex; deliberately NOT prereq-chained behind Top Flight
   (`TrophyBoard` ignores prerequisites for secrets — always listed masked —
   so the chain would be a silent no-op; the 3-win threshold subsumes it).
   **Chart Topper** (visible) — ever hold #1 on the all-time board
   (`everToppedAllTime`), summit-flag hex. Icons follow the existing
   custom-`Shape` stroke style in `TrophyView.swift`; Top Flight composes a
   stroked wreath around a FILLED star (the CenturionIcon pattern — a stroked
   star collapses into a dot at badge size, caught in the snapshot pass).
2. **Server facts → trophy inputs.** `TrophyProgressInputs` gained
   `weeklyWins: Int` / `everToppedAllTime: Bool` as defaulted params (the
   zero-churn pattern). They're fed by the new `LeaderboardStandingCache` — a
   `TrophyEventStore`-shaped nonisolated UserDefaults wrapper owning the
   existing `tailspot.standing.weeklyWins` key (the Profile laurel's
   @AppStorage reads the same key, so laurel and trophies can never disagree)
   plus a new `everToppedAllTime` key. Writes happen ONLY in the screens'
   fetch completions (ProfileScreen `loadStanding`, LeaderboardScreen `load`)
   via `update(from: me)` — every leaderboard response that carries the
   additive fields updates the cache; the client/network layer stays
   side-effect free. `weeklyWins` mirrors the server as-is; the monotonic
   `everToppedAllTime` only latches true. Offline degradation falls out of
   the storage: cached values persist, fresh installs read 0/false → all
   three locked.
3. **Recap, not a toast storm.** `Trophies.rosterVersion` 2 → 3, so an
   existing device whose server facts already carry wins (e.g. Noah's
   historical crown backfill) reseeds silently and gets ONE trophy-case recap
   absorbing all pre-earned winner trophies. Live crossings still fire
   normally afterwards — and since the facts only ever change inside the
   Profile sheet (standing + leaderboard fetches live there), ContentView now
   re-diffs on Profile-sheet close (the existing Hangar-close pattern), so a
   Monday-crowning crossing celebrates as soon as the sheet dismisses.
4. **Tests + visual pass.** `TrophiesWinnerTests` (earn boundaries 0/1/3 wins
   + topper flag, inputs defaulting, hangar-alone-never-earns, cache
   mirror/latch semantics, Dynasty secrecy/board masking),
   `TrophyUnlockCenterTests` additions (version-bump reseed absorbs
   server-earned trophies into the recap without a flood; live crossings fire
   once each), and `renderWinnerTrophyStates` snapshots (locked/masked, first
   crown, all earned) reviewed as PNGs. Full suite green (967 tests); review
   doc `docs/reviews/2026-07-11-winner-trophies.html`.
## 2026-07-11 — Backend DB resilience: 1GB Postgres + transient-connection retry on every idempotent read — branch `db-retry-backoff`

Prod hotfix after a `tailspot-db` OOM (Sentry BROKEN-DARKNESS-5055-7 and its
query-split siblings -8…-D). The single `shared-cpu-1x:256MB` Postgres instance
was OOM-killed (`oom_killed=true`, 17:13 UTC); while it thrashed and restarted,
the API took `CONNECT_TIMEOUT tailspot-db.flycast:5432` bursts across every DB
route (leaderboard *and* metadata). Two-part fix:

1. **DB memory 256MB → 1GB** (`fly machine update … --vm-memory 1024`, applied
   live 2026-07-11). 256MB is Fly's floor for postgres-flex and OOMs under real
   load (300 `max_connections` on 256MB is a dangerous mismatch). This is the
   root-cause fix — nothing at the app layer can paper over a multi-second DB
   restart.
2. **`withDbRetry` now backs off, and wraps every idempotent store read.** The
   original `-3` retry fired all 3 attempts in <1 ms — zero time for a fresh
   connection to open, so an ECONNRESET/CONNECT_TIMEOUT still surfaced (Sentry
   -5/-7). It now waits a jittered exponential backoff (~50/100 ms) between
   attempts. And the leaderboard / catches / devices idempotent reads + `ON
   CONFLICT DO NOTHING` writes are wrapped like the metadata route already was —
   previously *only* metadata had retry, so the others 500'd on a single blip.
   The two non-idempotent writes (`createDevice`'s plain INSERT, `claimHandle`'s
   UPDATE) are deliberately left unwrapped — a retried lost-ack could
   double-apply. Backend-only; no iOS or wire-contract change. 325 tests green
   (added a backoff-schedule test + a `DrizzleCatchStore` retry regression).

## 2026-07-11 — Launch readiness — v1.0.0 — branch `feat/launch-readiness`

Closes every code-level gap from the GA audit (PLAN §9 #8; audit docs land
separately as PR #128). Noah approved launching to the App Store.

1. **Session-replay privacy (the launch-blocking item).** User catch photos
   now carry a scoped `.postHogMask()` at every render site — `RevealPhoto`
   (reveal + `SettledCatchCard` hero, incl. the Hangar detail),
   `CatchCardView`'s photo (`.postHogMask(url.isFileURL)` — card reveal,
   multi-catch, model-slot detail), and `FocusThumbnail` (Hangar rows) — so
   only the photo rect is redacted and the card/UI chrome still replays.
   Planespotters stock photos stay visible (public imagery, not user
   content). The **live camera view is excluded STRUCTURALLY, not by mask**:
   replay's screenshot capture (`drawHierarchy`) cannot read
   `AVCaptureVideoPreviewLayer`'s out-of-process surface, so camera frames
   never reach PostHog — and a `.postHogMask()` on the full-window
   `CameraPreview` is exactly the 2026-06 all-black-replay bug (PostHog
   redacts by drawing masked-view RECTS over the flat screenshot; a
   full-window rect blacks every frame, sheets included). That guarantee is
   now pinned by **`SessionReplayPrivacyTests`** (PreviewView must stay
   backed by `AVCaptureVideoPreviewLayer`); the stale "camera is masked"
   header comment in `PostHogSessionReplay.swift` and the EXPERIMENT
   comment in `ContentView` were rewritten to describe the real posture.
   `maskAllImages` stays false (masking is selective by design).
2. **Planespotters attribution fix** (licensing review): the photo
   THUMBNAIL itself now links to the photo's Planespotters page — new
   optional `SettledCatchCard.onPhotoTap`, passed by `CatchDetailView` only
   when the hero is Planespotters imagery; the tappable caption stays.
   UA bumped to `Tailspot/1.0 (+https://tailspot.app)`.
3. **PrivacyInfo.xcprivacy truthed up:** all declared data types flip to
   **Linked = true** (everything is keyed to the server device-id —
   pseudonymous is still "linked" in Apple's sense); the Photos/Videos
   declaration is REMOVED (photos never leave the device and replay now
   masks them — not "collected" per Apple's definition). Manifest header
   rewritten for the single-SDK-pipeline reality. Nutrition label is a
   manual App Store Connect step (Noah).
4. **Export compliance:** `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption =
   NO` in both Tailspot target configs (standard HTTPS only → exempt);
   verified in the built product's Info.plist.
5. **MARKETING_VERSION 0.5.0 → 1.0.0** (the App Store launch is the "major
   change worth flagging"); `CURRENT_PROJECT_VERSION` stays 1 (CI bumps).
6. **Real privacy policy + terms published to source** (`web/public/
   privacy.html`, `terms.html`) from the GA-audit drafts — kills the false
   "no analytics SDKs embedded" / "location only at the moment of a catch"
   claims; replay section reflects this round's masking (camera excluded,
   catch photos masked); effective date 2026-07-11, what-changed note up
   top per the policy's own §10. **Deploy is a separate Fly app**
   (`tailspot-www`, nginx static): `cd web && flyctl deploy --remote-only`
   — NOT deployed in this round; Noah's call.

Full `TailspotTests` green (958 pass, incl. all snapshot suites — the mask
modifier is inert under ImageRenderer, zero pixel drift) + device build
verified. App Store Connect steps that remain manual: nutrition label sync,
the TestFlight/App Store build itself.

## 2026-07-11 — Dynamic leaderboards PR2 — iOS board tabs + champion UI — branch `feat/leaderboard-tabs`

The iOS half of the dynamic-leaderboards feature (PLAN §9 #12), built against
the pinned backend-PR1 contract (`GET /v1/leaderboard?window=week|month|all`
adding `window`/`resetsAt`/`champions` + `me.weeklyWins`/`everToppedAllTime`)
with fixtures — the backend lands in parallel. Winner trophies (Top
Flight/Dynasty/Chart Topper) are deliberately NOT here — that's PR3, after
both sides land.

1. **Board tabs.** `LeaderboardScreen` grew a WEEK (default) / MONTH /
   ALL TIME segmented switcher — the `HangarSegmentedSwitcher` pattern
   (Liquid Glass capsule track, matched-geometry pill, 40 pt full-segment
   hits) restyled to the mono readout voice, sitting at the top of the List
   content (the screen keeps its stock-but-branded system nav — utility
   screen, per the Brand chrome rule). Per-window responses are cached in
   `@State` for the screen's appearance: flipping back to a tab shows its
   last board instantly while `.task(id: selectedWindow)` re-fetches and
   swaps data in silently (the ProfileScreen cached-standing pattern; no
   spinner churn), and a failed silent refresh keeps the stale board.
2. **FAIL-SOFT against the old backend.** The pre-windows backend never
   sends the `window` key → `LeaderboardResponse.supportsWindows` is false,
   the tabs hide entirely, and the screen renders today's all-time board
   unchanged (the old backend ignores the `window` query param). All new
   DTO fields are optional decodes, pinned by old-payload regression tests
   (the PR #65 pattern).
3. **Reset countdown.** "RESETS MONDAY · 2D 14H LEFT" (week) / "RESETS
   AUG 1" (month), mono caption under the switcher, computed by the pure
   `LeaderboardCountdown` helpers in the DEVICE's locale + timezone (a
   Monday-00:00-UTC reset honestly reads SUNDAY in California; never
   "UTC"). Recomputed per render — no live ticking timer. Unit tests cover
   day/hour floors, under-1H, past-due clamp, timezone weekday shift, and
   month/year wrap.
4. **Champion banner** (week tab only): gold-accented row above the podium —
   laurel glyphs, "LAST WEEK'S CHAMPION" eyebrow, "@handle · 840 PTS".
   Shared crowns render side by side ("@a & @b"), 3+ collapse to
   "@a, @b +1 more", a null handle displays as "anonymous spotter", and an
   empty champions array (the board reset with nobody on it) shows the
   quiet "NO CHAMPION CROWNED — The sky was quiet last week." line. Copy
   rules live in the pure `ChampionBanner` helper (`LeaderboardWindows.swift`).
5. **Your standing, per window.** The standing section header names the race
   ("YOUR STANDING · THIS WEEK" — the week tab's whole point is "you're #2
   THIS WEEK"); the handle-less local-points hint only renders where it's
   honest (all-time / old backend — local points are a lifetime number).
   Fresh empty windows say "No catches this week yet / The sky's wide open."
6. **Profile laurel (L6).** `ProfileScreen` shows a quiet gold
   "WEEKLY CHAMPION ×3" laurel row under the identity header once
   `me.weeklyWins ≥ 1` (no "×1" suffix for a single crown). Cached in
   `@AppStorage("tailspot.standing.weeklyWins")` so it renders offline;
   deliberately a flat non-glass row (a new glass surface would have to
   join the GlassEffectContainer — the hit-testing lesson — and a trophy
   accent doesn't need to refract). `loadStanding()` now requests
   `window: .all` explicitly so the headline stays lifetime points/rank.
7. **Client.** `TailspotAccountClient.leaderboard(window:limit:)` appends
   the `window` param (nil = no param); new wire types `LeaderboardWindow` /
   `LeaderboardChampion`; `MyStanding`/`LeaderboardResponse` extended with
   the optional fields + `resetsAtDate` (fractional + plain ISO-8601).
8. **Tests + visual pass.** `LeaderboardWindowTests` (decoding new/old/null
   payloads, fail-soft, countdown math, champion copy 1/2/3+/anon/none) +
   `LeaderboardWindowSnapshotTests` (window-hosted drawHierarchy renders of
   all three tabs, four banner variants, fail-soft board, Profile laurel
   ×1/×3 → `/private/tmp/tailspot_snaps/`, reviewed). Full suite green
   (955 tests); device build green.
## 2026-07-11 — Dynamic leaderboards PR1: backend windows + weekly champions — branch `feat/leaderboard-windows`

The backend half of dynamic leaderboards (PLAN §9 #12): `GET /v1/leaderboard`
grows a `window=week|month|all` param (absent/invalid → `all`, so old clients
are untouched — the new top-level fields are additive-only), and closed weeks
get frozen champions. Noah's locked design calls (L1–L6): **calendar** windows
(not rolling), **UTC** boundaries (Mon 00:00 / 1st 00:00 — no DST), **no winner
floor** (a 1-catch week still crowns), **shared crowns** on points ties (every
tied device gets a `weekly_champions` row and a win), **all three trophies**
(weekly-win count + ever-topped-all-time + last week's champions), **banner +
laurel** presentation (iOS PR2/PR3).

- **Response additions:** in-window `entries`/`me.rank`/`me.points`;
  `me.weeklyWins` + `me.everToppedAllTime` (lifetime, on every window);
  `resetsAt` (next boundary, null on all); `champions` (last CLOSED week's
  winner(s), week window only — empty array for a zero-catch week, null handle
  for an anonymous champion).
- **Decide-on-read, lazy + idempotent** (`CatchStore.ensureWeeksDecided`): the
  first week-window request after a Monday boundary crowns the previous week —
  one atomic `INSERT…SELECT` per week with `ON CONFLICT DO NOTHING` (concurrent
  double-decides are no-ops), backfilling every never-decided week since the
  earliest catch (zero-catch weeks skipped). Fast path when the last closed
  week is already decided = one point-read.
- **All-time topper ledger** (`alltime_toppers`): every code path that computes
  all-time #1 (`window=all` requests + week-decide) upserts the current #1;
  first sighting wins, the flag never unsets. Anonymous devices can top/win —
  they occupy real ranks.
- **Migration `0007_leaderboard-windows.sql`** (`weekly_champions` composite-PK
  week_start+device_id; `alltime_toppers`) — **generated, NOT applied to prod:
  manual `drizzle-kit migrate` (or psql apply + journal insert) required before
  the next backend deploy** (the standing backend-migration-drift trap).
- New pure UTC window math in `src/identity/windows.ts` (Monday re-basing,
  month lengths, year wraps — unit-tested). Windowing lives in the leaderboard
  aggregates' JOIN condition so the "≥1 catch" entry ticket becomes "≥1
  in-window catch" and `me` keeps a rank (0 pts) rather than vanishing.
- Tests: 311 green (13 new route tests in `test/leaderboardWindows.route.test.ts`,
  window-math units in `test/windows.test.ts`; existing leaderboard suite
  updated for the additive `me` fields). Biome + tsc clean.

iOS PR2 (window picker + champions banner) is being built against this exact
contract in parallel; PR3 (trophies) consumes `weeklyWins`/`everToppedAllTime`.

## 2026-07-10 — Polish sweep PR B — the taste calls — branch `polish/taste-calls`

Noah's seven verdicts on the UI-survey taste questions. Four built, three
recorded as deliberate keeps/rules:

1. **D1 — App locked to dark.** `preferredColorScheme(.dark)` on the root
   `RootView` in `TailspotApp.swift` — sets the window's style, so onboarding,
   the main app, sheets/fullScreenCovers, alerts/confirmationDialogs, and the
   share sheet all render dark regardless of the device setting. PR A's
   light-mode compensations (branded List chrome etc.) stay as
   belt-and-suspenders.
2. **D2 — Radius token scale.** New `Brand.Radius` (chip 6 / row 12 / card 16 /
   hero 26). **69 cornerRadius literals snapped** (44 value changes — 7→6, 8→12,
   10→12, 11→12, 14→16, 18→16, 20→16 — and 25 same-value re-routes). Judgment
   exceptions left literal: `CatchCardView`'s per-size dims table (12/14/16 —
   radius proportional to card size), the reveal ledger's `11 * scale`, tiny
   3–4 pt accents (rarity bars, `BadgeViews`, AR label chips, reveal flap — 6
   turns them into pills), and the AR HUD brackets. Capsules stayed capsules.
3. **D3 — One type rule.** `Brand.Font.display` (26 pt bold system) is now the
   single prose-head size; converted the nine freelancing heads (onboarding ×4
   incl. the 30 pt welcome, Hangar empty "Go outside." 28, rarity reference 26,
   compass sheet 24, `ModelDetailScreen` empty head 17, `PermissionRecoveryCard`
   title 18). Rule codified in `Brand.swift`: mono = readouts/data/labels,
   system = human prose, heads use `.display`. Mono readouts and the reveal
   card's established type untouched.
4. **D6 — Dry voice.** Indoor hint "Maybe try looking outside 😉" → **"Not many
   planes indoors."** (emoji-free, same clinical register as the grounded
   toast). Unclaimed handle is now an honest designed state: the Profile header
   shows a cyan mono **CLAIM YOUR HANDLE →** affordance (NavigationLink into
   Settings' SPOTTER section) + a quiet person-glyph avatar instead of
   "@spotter_42" with fake "SP" initials; Settings no longer prefills
   "spotter_42" as the field's value for unclaimed users (empty draft → the
   "handle" prompt shows). The leaderboard was already honest ("(you)" + claim
   hint); the share card carries no handle. TextField placeholders keep
   "spotter_42" as a format example — that usage is fine.
5. **D4 — Profile Liquid Glass STAYS** (Noah's explicit keep; the glass +
   radial-glow backdrop is the intended look).
6. **D5 — Duplicate-catch haptic STAYS** as is.
7. **D7 — Nav-chrome rule codified, no code:** custom chrome for game surfaces
   (Hangar/cards/reveals), stock-but-branded system nav for utility screens
   (Settings/Map/Leaderboard) — recorded in `Brand.swift`'s header + CLAUDE.md.

Snapshot harness grew unclaimed-Profile/Settings + empty-state renders
(`ProfileSettingsSnapshotTests`). Full `TailspotTests` green; before/after
visual pass over the snapshot corpus reviewed by eye (radii/type-size shifts
only; no layout breaks).

## 2026-07-10 — Hangar restore-from-server (PLAN §9 #7, issue #58) — branch `feat/hangar-restore`

The local-only Hangar's catastrophic-loss gap gets its restore path: catches
already upload to the backend for scoring, the Keychain device id (#55)
survives reinstall, so a fresh install can now pull the collection back.
**Catch-data only — photos were never uploaded and cannot come back**; the
prompt says so plainly. No schema change anywhere (no drizzle migration, no
SwiftData field).

- **Backend `GET /v1/catches`** (auth required — the bearer token both
  authenticates and scopes; there's no deviceId param to probe): the device's
  own catches, oldest-first, `limit`/`offset` paged (≤500/page; the biggest
  real device is <100), with `total` always the full count. Rows carry what
  the server actually stores — catchUuid, icao24, callsign, frozen scoring
  facts (typecode/rarity/points/firstOfType), the guess triple, caughtAt,
  observer lat/lon, aircraft altitude — plus two cheap LEFT joins:
  `registration` from `registry`, clean `manufacturer`/`model` from
  `typecodes`. New `CatchStore.listCatches`; 8 new route tests
  (`test/catchesList.route.test.ts`): 401s, own-rows-only isolation,
  pagination/ordering, null-heavy rows, param clamping, guess passthrough.
- **iOS restore flow** (`HangarRestore.swift` + `HangarRestorePromptView.swift`):
  once per launch, ContentView asks `HangarRestoreManager.checkIfNeeded` —
  local Hangar empty → wait (bounded, no self-register: racing a second
  `POST /v1/devices` is the #55/#76 duplicate-identity bug class) for the
  launch registration → probe `fetchCatches(limit: 1)` → server total > 0
  ⇒ a full-screen branded offer in the `TrophyUnlockView` chrome family:
  "WELCOME BACK / N CATCHES FOUND", the photo caveat, RESTORE / NOT NOW
  (declining stays quiet until next launch). Restore pages everything, maps
  rows → `Catch` (`HangarRestore.makeCatch`), saves, and shows "N CATCHES
  RESTORED"; failure gets a TRY AGAIN screen (re-runs are safe).
- **Idempotency:** keyed on the upload idempotency uuid — `Catch.serverUuid`
  == the server's `catchUuid` — compared case-folded (local UUIDs are
  uppercase, Postgres returns lowercase), deduped against the store AND
  within the batch, so re-running restore never duplicates.
- **No re-upload, no re-toast, one event:** restored rows are born
  `uploadedAt != nil` (the uploader's pending predicate can't see them; no
  per-catch telemetry). After the bulk insert the trophy ledger is
  **re-seeded** (`TrophyUnlockCenter.reseedAfterRestore` — the first-launch
  silent-seed pattern) *before* ContentView's diff task can observe the new
  rows, so trophies land in the trophy case without a celebration flood.
  Analytics is exactly one `hangar_restored` event (`count`, `server_total`).
- **Unknown-distance display:** the server never stored slant distance, so
  restored rows carry the 0 sentinel — new `CardPlane.distText(fromMeters:)`
  renders it as "—" instead of "0.0 km" (trophy math already treated 0 as
  never-far). Restored placeName/country/route/operator heal via the existing
  `CatchBackfill` passes on the next Hangar open, like any old row.
- Tests: 10 new Swift tests (`HangarRestoreTests` — wire decode incl. nulls,
  full + nil-field mapping, guessCorrect-nil rule, case-folded + intra-batch
  idempotency, re-run inserts nothing, not-pending-upload, reseed queues no
  celebrations) + `HangarRestoreSnapshotTests` (visual pass: offer N=1/62/500,
  restoring, done, failed). Full `TailspotTests` green (910 test cases);
  backend 290 green; Release device build clean. Visual pass fixed two
  things: the system `ProgressView` (renders as a placeholder under
  ImageRenderer, off-brand anyway) → a drawn cyan `RestoreSweep` arc, and a
  mono-font apostrophe artifact ("COULDN' T") → "RESTORE FAILED".
## 2026-07-10 — Polish sweep PR A — the mechanical ten — branch `polish/mechanical-sweep`

Ten objective UX/UI fixes from the full-app UI survey (taste-level changes are
a separate Noah-gated PR B):

1. **Stale copy ×3** (`PublicScreens.swift`): "Settings → Identity" — a section
   that no longer exists — rewritten to the real path, "Profile → Settings"
   (the handle claim lives in Settings' SPOTTER section, reached from the
   Profile hub).
2. **Leaderboard List branded**: was the only List without
   `.scrollContentBackground(.hidden)` + Brand background (system grouped
   chrome flipped white in light mode, washing the handles out). Also gave the
   error/empty/standing rows `Brand.Color.bgElevated` row backgrounds — same
   fix Settings got on 2026-07-08.
3. **AccentColor asset filled in**: the colorset was empty, so system-tinted
   controls (alert buttons, share sheet) rendered iOS blue; now brand cyan
   `0x00D4FF` (any + dark).
4. **`Color.primary` leak** (`SettingsScreen.swift`): legal-link labels were
   system-primary on the fixed-dark row — invisible in light mode — now
   `Brand.Color.textPrimary`.
5. **Accessibility labels** on `CatchDetailView`'s icon-only chrome pills:
   "Back" / "Delete catch" / "Share catch".
6. **44 pt hit targets**: the 36 pt chrome pills (`CatchDetailView`) and the
   Hangar child-bar back chevron keep their visual size; the tappable region
   grows via `contentShape(Rectangle().inset(by: -4))`.
7. **Dead code deleted**: `ComingSoonPill.swift` (ComingSoonPill +
   ComingSoonBanner, zero call sites).
8. **Re-typed hexes routed through Brand** (pure indirection, zero pixel
   drift — reveal snapshots byte-checked): new tokens `Brand.Color.ledgerGold`
   (0xFBBF24, was `RP.gold`'s literal) and `Brand.Color.duplicateRose`
   (0xE0556B, the reveal's ALREADY CAUGHT stamp); `Rarity.rare` now returns
   `Brand.Color.cyan` instead of a duplicate 0x00D4FF literal.
9. **Leaderboard section headers** restyled from the default system look to
   the app-wide mono ALL-CAPS style ("YOUR STANDING", SettingsScreen pattern).
10. **Reduce Motion coverage** (TrophyUnlockView template): the reveal's
    split-flap tumble becomes a straight fade to the identical settled frame
    (`FlapRow.reduceMotion`), bonus-round chips lose the scale pop,
    `MultiCatchReveal` keeps its cadence (haptic/chime ladder) but lands cards
    as plain fades, `Figure8Animation` renders a static path + steady dot, and
    the empty-sky `EmptyPulse` dot holds steady.

Also new for the visual pass: a DEBUG `LeaderboardScreen(_debugEntries:me:)`
seam + `renderLeaderboard` snapshot, and a reduce-motion settled-reveal case in
`RevealSnapshotTests`.

## 2026-07-10 — Trophy roster expansion + one-time trophy-case recap (game-layer PR4+PR6) — branch `feat/trophy-roster`

One PR delivering the plan's PR4 (roster) and PR6 (recap) together, since the
recap is the designed absorber for the roster change (plan §C4 / risk 6).

**Roster: +5 trophies** (`Trophies.swift`, per D6 sign-off — low-end kept):

- **Four Figures** (visible, 1,000 lifetime points) and **High Roller** (5,000,
  prereq-chained behind Four Figures). Progress reads a new
  `TrophyProgressInputs.totalPoints` — the OFFLINE approximation (Σ
  `resolvedRarity.basePoints`, same math as `ProfileStats`), which excludes
  server bonuses so it can only undercount: a points trophy earned offline is
  always honestly earned.
- **Called It** (visible, first correct route call) and **Clairvoyant** (10,
  chained). Guessing is route-only (PR3), so these read the frozen local
  verdicts (`Catch.guessCorrect == true`) with no kind filter.
- **Hot Streak** (secret): three correct calls IN A ROW — consecutive over
  *answered* rounds in `caughtAt` order. Plain catches and SKIPs (all guess
  fields nil) neither count nor break a streak; only a wrong answer resets.
  New inputs `correctGuesses` / `bestGuessStreak` follow the defaulted-param
  pattern (zero call-site churn). Three new hex icons: `coin` (poker chip),
  `crystal` (crystal ball), `bolt`.

**One-time trophy-case recap** (`TrophyRecapView`, new): a full-screen
celebratory sheet — RP reveal palette, gold accents, a count-up of the earned
total, and a staggered grid of the earned hexes (secrets included — earning
reveals them), one `TO THE SKIES` CTA. Reduce Motion renders the settled frame.
Mechanism: the ledger now carries a **`rosterVersion` stamp**
(`Trophies.rosterVersion = 2`); on the first `enqueueNewUnlocks` where the
stored stamp is behind, `TrophyUnlockCenter` **reseeds instead of diffing**
(silently acknowledging newly-added trophies the user already qualifies for —
no unlock-toast flood) and queues the recap with the full earned set. Zero
earned → stamp only, no recap (a fresh install never sees it). This replaces
the old one-shot `recapShown` boolean + small recap card from the 2026-06-20
redesign: a boolean can fire once ever; a version stamp fires once per roster
expansion. Simulated ✦ catches stay inert — they're never inserted, and
trophies/recap derive only from the `@Query` Hangar.

Tests: new `TrophyRosterExpansionTests` (threshold boundaries at 999/1,000 and
4,500/5,000, guess-count edges at 9/10, streak reset/ordering/gap semantics,
roster-version pin), `TrophyUnlockCenterTests` version-bump suite
(reseed-no-flood, stamp-silently-when-zero-earned, crossings-still-fire-after),
and `TrophyRecapSnapshotTests` (recap at 1/24/long-name states + the Hangar
trophy card list in mixed and fresh/masked states). Full suite green (919
cases). Snapshot lesson: >2,000 pt offscreen windows don't draw at all under
`drawHierarchy` — the card list snapshots render the extracted `TrophyCardRow`
column via ImageRenderer instead.

## 2026-07-10 — Guess round, redesigned IN-CARD on the reveal (game-layer PR3) — branch `feat/guess-round-ui`

Noah's 2026-07-10 direction reshaped the bonus round: **supersedes the separate
pre-reveal "own screen, guess blind" design** (the 2026-07-09 `GuessRoundView`
cover, itself descended from the 2026-06-29 economy mock). The round now plays
**on the reveal card itself** — "more like the catch card: reveal the airline +
make/model, then pop up an extra guessing opportunity for bonus points, and the
answer resolves as correct/incorrect on the card." One fluid surface, no cover
handoff. Four beats, all on `CatchRevealView`:

1. **Normal reveal first.** The card runs its existing settle exactly as today
   (split-flap make/model, tier line, ALT/SPD, count-up ledger) — never delayed.
   The ROUTE slot renders **masked** from the moment it fades in (a gold
   `BONUS ROUND · +10%` eyebrow + the cyan-mono `Where's it headed?` /
   `Where's it coming from?` prompt keyed off `RouteQuestion.endpoint`), so the
   real route is never spoiled before the guess.
2. **The round pops.** ~0.2 s after the reveal settles, the four airport chips
   spring in below the route section (staggered `easeOutBack` scale+fade;
   reduced-motion → a plain fade) with a quiet SKIP. The photo hero shrinks while
   the chips are up so the whole round + ledger clears the safe area, restoring to
   full height on collapse. The ledger shows base (+ FIRST OF TYPE) and the TOTAL
   settles to the **pre-bonus** value.
3. **Resolve in place.** Tapping a chip locks the set: correct → the chip flashes
   green + `.sensoryFeedback(.success)`; wrong → the chosen chip flashes red, the
   right chip highlights green, `.sensoryFeedback(.error)`. Simultaneously the
   masked panel **crossfades to the real route** (codes + city names, the normal
   layout). On a correct call a gold **`10% ROUTE BONUS +N`** row animates into
   the ledger and the TOTAL **counts up** to the new total (a second clock, `bt`,
   reusing the reveal's count-up mechanism). No penalty for wrong — no rub-it-in
   line; the route just settles.
4. **Settle.** After a beat the chips collapse; the standard settled card remains
   with the full route (+ bonus line if earned). SKIP / dismiss-mid-chips is a
   wrong-minus-flash: chips collapse, route reveals, no line, freeze nothing.

- **Threaded into the reveal, not a cover.** `CatchRevealView` gained
  `guess: GuessRoundQuestion?` + `onGuessShown` / `onGuessResolved(answeredValue:correct:)`.
  The whole `pendingGuess` / `pendingGuessReveal` / `GuessRevealPayload` cover
  machinery is **deleted**; `PendingReveal` carries the question + the fresh
  `Catch` row to freeze onto (+ an `isSimulated` flag). When the scheduler fires
  in `runCatch`, the reveal is presented **immediately with** the payload — no
  deferred present, no two-cover race. ContentView's `onGuessResolved` freezes the
  outcome onto the row (`guessKind`/`guessValue`/`guessCorrect` + `save()`) and
  fires `guess_round_shown` (chips-pop) / `_answered` / `_skipped` (kind always
  `route`); the ✦ Catch simulator keeps its `isSimulated` mute (no telemetry, no
  persistence). Eligibility/cadence unchanged — `GuessRoundPlanner` +
  `GuessScheduler` still decide; the standalone `GuessRoundView` is gone (its chip
  styling/logic moved into `CatchRevealView`; `GuessRoundQuestion` +
  `GuessRoundPlanner` live on in the renamed `GuessRound.swift`). Multi-catch,
  duplicate, and suspect-review sequencing are untouched (guess resolves before
  dismiss; the B-52's nil-dest catch never offers a round).
- **Card stays a pure function of its clocks** (`t`, count-up `bt`, chip
  stagger `gt`) + an immutable `GuessRender`, so any beat renders as a static
  frame. Tests: `GuessRoundSnapshotTests` rewritten to the three beats
  (chips-popped · correct-settled · wrong-settled → `/private/tmp/tailspot_snaps`,
  visual-pass reviewed); `GuessRoundPlannerTests` + `GuessSchedulerTests` +
  telemetry-builder tests unchanged; full `TailspotTests` green.
## 2026-07-09 — Card-art medium DECIDED: keep the current hero — docs only

The §6.3 question (open since 2026-06-18) is closed. Noah compared the
candidate mediums **on his own phone against his real catches** via a
throwaway "Card Art Lab" spike (local branch `spike/card-art-mediums`,
never merge): the production `CatchCardView` with the hero slot swapped
across CURRENT / generative livery-silhouette / treated own-photo /
real 3D models (FR24 glTF, converted 1.0→2.0 and pre-rendered via
three.js; the license map on the record: FR24 = GPL-2.0 prototype-only,
Sketchfab CC-BY = the shippable 3D path if ever revisited). Verdict:
**none beat the current look — keep the own-photo/placeholder hero, no
commissioning pipeline, no art spend.** PLAN §9 #5 retired; §6.3 marked
resolved. Card excitement keeps improving through the chrome/reveal
polish track (#6) instead. Decision materials: the decision-pack and
catches-×-mediums comparison artifacts (2026-07-09 session).

## 2026-07-09 — Catch card: flight number, plane-centered photo crop + focus backfill — branch `feat/catch-card-centering`

Field feedback (Noah, 2026-07-08): the catch photo doesn't center on the
plane ("especially for planes less close to the center of the frame"), and
he wanted the **flight number** on the card. Also re-opened N415YX (RPA4343):
the plane IS visible — my earlier "sub-floor speck" call was wrong; a
targeted detector pass finds it at 15 px / 0.54 conf, so it re-heals.

- **Flight number on `SettledCatchCard`**: the callsign (already carried on
  `CardPlane`, never shown) now renders right-aligned on the tier line
  (`● COMMON · AIR CANADA        ACA708`), truncating a long carrier before
  itself. The detail card previously surfaced the tail number only, in the
  fine-print footer.
- **Photo now centers on the plane.** Root cause: 82/85 catches had no
  `photoFocus`, so `FocusFill` center-cropped the tall photo and the plane
  landed at the frame edge. Two fixes: (1) **`CatchPhotoFocusRecovery`**
  (new) recovers focus from the cyan bracket already baked into each saved
  JPEG (nearest-neighbor downsample + strict brand-cyan centroid, span-gated
  against multi-catch) — the bracket IS the focus, so this is
  correct-by-construction and follows the offline heal; wired as a
  version-gated one-time pass in `CatchBackfill.backfillPhotoFocus`, run off
  the Hangar `.task` (bytes + pixels off the MainActor). (2) **`FocusFill`
  zoom-to-center**: the short/wide hero slot pins outer-band planes to the
  edge even with correct focus, so the crop now zooms in just enough
  (capped 1.6×) to bring an edge plane toward center — center-band planes
  are untouched.
- **N415YX re-healed** onto its detected plane (554,860) and pushed to the
  device; the on-device focus backfill then centers it.
- Verified with before/after `ImageRenderer` snapshots over four real
  catch photos (`FocusCenteringSnapshotTests`); new `FocusFill` zoom +
  `CatchPhotoFocusRecovery` orientation/centroid unit tests. Full
  `TailspotTests` green.
- **Follow-up (branch `feat/thumbnail-focus`):** the Hangar **list
  thumbnail** (`TailCard`) had the same defect — a plain aspect-fill
  `AsyncImage` center-cropping the tall photo. New `FocusThumbnail` crops
  toward `photoFocus` via the shared `FocusFill` (so the 76 px thumbnail
  and the big card frame the plane identically), decoding at thumbnail
  size via ImageIO (`kCGImageSourceThumbnailMaxPixelSize` +
  `…WithTransform` for upright pixels) off the MainActor with an
  `NSCache` — a scrolling list can't decode full 12 MP stills per row.
  `FocusedImage` split out so the crop renders synchronously for the
  snapshot harness. New loader (downsample + orientation) tests.

## 2026-07-09 — Guess-round UI: the pre-reveal bonus round (game-layer PR3) — branch `feat/guess-round-ui`

> **SUPERSEDED 2026-07-10 (same PR/branch) — the round moved IN-CARD.** The
> separate pre-reveal `GuessRoundView` cover described below was replaced by the
> in-card bonus round on `CatchRevealView` (see the 2026-07-10 entry above) per
> Noah's direction — "more like the catch card." The `pendingGuess` cover
> machinery, `GuessRoundView`, and the "guess blind before the reveal" flow are
> gone. The `GuessScheduler` / `GuessOptions` / `GuessRoundPlanner` /
> `CardPlane` / telemetry / freeze-on-answer pieces below survive; only the
> presentation changed. The bullets below are retained for history.

Third PR of the game-layer plan (`docs/plans/2026-07-09-001`, §9 #4). The data
layer landed in PR1 (#115, backend) + PR2 (#118, iOS `GuessScheduler` /
`GuessOptions` / `Catch` guess fields); this PR is the **player-facing round**
and the ContentView sequencing that hosts it. No data-layer logic changed.

> **Update 2026-07-09 (later, same PR) — route-guessing ONLY, type guessing
> cut (Noah's call).** Before merge Noah decided the client should ask **only**
> the route question. Removed from the client: `GuessOptions.typeQuestion` /
> `typeAvailable` / `TypeQuestion`; the scheduler's route-vs-type 50/50 pick +
> `typeAvailable` param (it's now a pure route cadence gate — fires route or
> nil); `GuessRoundPlanner`'s `typeAvailable`/`typecode`; the `CALL THE TYPE`
> screen; and **`MilitaryDesignators.swift` + its tests** (that distractor
> guard existed solely to keep *type* distractors commercial — reverting the
> ac14239 fix is correct now that type guessing is gone). The ledger label is
> **`10% ROUTE BONUS`** (Noah's pick over the plan's "ROUTE CALLED"). `GuessKind`
> keeps both cases and `ScoringBonuses.typeGuess` stays — they're the backend
> wire + scoring contract (`scoring-bonuses.json`, pinned by parity tests); the
> client simply never sends `kind:"type"`. **Backend untouched** — no migration,
> no rescore; the server still accepts `type` harmlessly. `Catch.guessKind`
> stays generic (only ever `"route"` now). The bullets below describing the
> type path / `MilitaryDesignators` are retained for history but no longer
> reflect the shipped client.

- **`GuessRoundView` (new)** — the reveal surface with the answer MASKED. Reuses
  `RevealPhoto` + the `RP` palette so the guess and the reveal read as one
  screen: photo hero, a cyan-mono prompt ("Where's it coming from?" /
  "Where's it headed?" keyed off the asked endpoint · "CALL THE TYPE"), 4 chips
  (OnboardingFlow's bgElevated + cyan-hairline styling; route chips read
  `HKG · Hong Kong`), and a quiet SKIP. **UNTIMED** — pacing protection is the
  scheduler's cadence, not a stress timer (decision D5). A correct tap gets a
  `.sensoryFeedback(.success)` beat; a wrong tap a `.error` buzz + a red MISS
  FLASH that also marks which chip was right; either way it hands to the reveal
  after a brief beat (a miss lingers ~1.15 s so the right answer registers). A
  wrong guess shows **no** rub-it-in line in the reveal — the flash was the
  answer. Purely presentational (no analytics/SwiftData in the view), so it
  snapshot-tests off-device.
- **The interleave seam (`ContentView.runCatch`)** — right before the reveal,
  a fresh **single** catch (never a duplicate — no points to bonus; never a
  multi-catch — `MultiCatchReveal` owns its path; suspect-aware) runs the
  scheduler. The eligibility translation is a pure, unit-tested
  `GuessRoundPlanner` so ContentView stays thin, and the scheduler's cadence
  counters advance **only** on catches that could host a round. When it fires
  AND an honest question builds, the reveal defers behind a `pendingGuess`
  full-screen cover; otherwise the reveal path is byte-for-byte unchanged. The
  guess→reveal handoff fires from the guess cover's **`onDismiss`** (two
  `fullScreenCover`s can't present at once — presenting the reveal synchronously
  would drop it); `captureInFlight` stays latched across the whole
  catch→guess→reveal chain, and the post-reveal suspect Keep/Discard step still
  fires after, unchanged.
- **Freeze-on-answer** — the outcome writes to the row like `serverUuid` (after
  it's born): correct/skip → `guessKind`/`guessValue`/`guessCorrect` (SKIP
  leaves all three nil), `modelContext.save()`, then the deferred upload
  (`CatchUploader`, already shipped in PR2) carries the guess *value* — never a
  verdict — for the server to re-verify.
- **Reveal ledger** — a gold **`ROUTE CALLED +N` / `TYPE CALLED +N`** line
  after FIRST OF TYPE, shown **only on a correct call**, with N via
  `ScoringBonuses.guessBonus` (pinned to `scoring-bonuses.json` by the parity
  test) and folded into the count-up TOTAL. `CardPlane` gained
  `guessKind`/`guessBonusPoints`, computed off the row like `isFirstOfType`
  (re-tiers on read). **Label flagged for Noah:** the plan specifies parallel
  "ROUTE/TYPE CALLED"; the older economy mock said "10% ROUTE BONUS" — defaulted
  to the plan, one-line swap in `CatchRevealView` if Noah prefers the mock.
- **Telemetry** — `guess_round_shown` / `_answered` (kind, correct, elapsed_ms —
  the per-device accuracy stream that watches for 100 %-correct cheat outliers)
  / `_skipped`, house pattern (pure builders + `@MainActor` fire wrappers).
- **Tests (13 new, full `TailspotTests` green):** `GuessRoundSnapshotTests`
  (route-question · type-question · reveal-with-guess-bonus PNGs to
  `/private/tmp/tailspot_snaps`, visual-pass reviewed), `GuessRoundPlannerTests`
  (8 — fresh-single gate, duplicate/multi exclusion, suspect flag, route/type
  availability), and 4 telemetry builder tests.
- **Distractor-quality fix — military types excluded (follow-up in this PR).**
  The observation below bit for real: an A321neo type round drew **Boeing
  EA-18 Growler** + **Tupolev Tu-22** because ~55 genuine military combat jets
  (fighters/bombers/attack/EW) are miscoded `.narrow`/`.wide`/`.ga` in the
  bundled `AircraftTypes.json` — the 2026-06-09 round deliberately left the
  military tail mislabeled as "low ROI," and the guess mechanic surfaced it.
  **Fix path chosen: a runtime guard, NOT a JSON/generator reclassification.**
  The generator (`generate-aircraft-types.py`) fetches LIVE ICAO DOC 8643 data
  and has no offline source snapshot, so a regen would mix upstream drift (PR1's
  documented reason for not running it); and reclassifying these to `.mil`
  moves their rarity `common → epic` (the military default), which feeds
  scoring and would need a `scoring_version` bump + prod re-score — out of scope
  for a distractor fix. Instead, a new **`MilitaryDesignators`** — a curated,
  EXACT-MATCH designator set (regex/keyword matching floods with false
  positives: Diamond DA-20 "Falcon", the aerobatic Sukhoi Su-26/29/31, the
  Tupolev Tu-134/154/204/334 airliners) — feeds an `effectiveClass` in
  `GuessOptions.typeQuestion` that collapses every military type to `.mil` for
  BOTH the answer and each candidate. A commercial question now offers only
  commercial distractors, and a military question only military ones — **zero
  scoring impact** (the JSON/rarity is untouched). When a deterministic regen
  eventually lands (source saved offline + rescore), these become truly `.mil`
  and the set is redundant but harmless (`isMilitary` short-circuits on
  `.type == .mil`). +3 tests (the pinned A321neo/737-800-never-military bug
  guard across 200 seeds, the military-draws-military symmetry, and the
  designator-set unit test); re-rendered `guess_type_question.png` verified
  clean (737-800 / A320neo / E175-E2 / Martin 2-0-2).

**Acceptance bar is the on-device pacing** of catch → guess → reveal — needs
Noah's field pass before merge; **no auto-merge**.

## 2026-07-09 — Bracket-snap follow-ups: full-res stills, orientation fix, off-frame drop + collection heal — branch `fix/bracket-snap-followups`

Field trigger: Noah's RPA4343 / ACA708 / DAL405 catches (2026-07-08, Central
Park) all had the bracket well off the plane — diagnosed as *the snapper never
shipped* (TestFlight builds 79/80 predate PR #106; zero `catch_photo_snap`
events ever). Fixing that surfaced more:

- **Latent 90° orientation bug in `CatchPhotoSnapper`** (would have field-fired
  on first ship): raw AVFoundation stills are sensor-landscape + EXIF
  orientation 6, and the snapper searched the raw `cgImage` while the composer
  draws in UIImage-oriented space. All search math now runs on
  `uprightCGImage`; pinned by tests.
- **Full-sensor stills** (`AVCapturePhotoOutput.maxPhotoDimensions` → ~12 MP,
  `.speed` quality prioritization to keep shutter lag down): the root reason
  RPA4343-class photos can't heal is that a distant plane is ~10 px in a
  1080-wide photo, under the detector's ~15–20 px floor; at 12 MP it's ~28 px.
  `CatchPhotoSnapper` became **resolution-adaptive**: fine native-res ring
  (distance gates scaled by width/1080) then, for wide photos, a coarse
  1080-equivalent pass (the exact eval-calibrated policy) + one native refine
  crop. Saved photos cap at 3072 long side (`CatchPhotoComposer.savedPhotoSize`)
  so the Hangar doesn't eat 12 MP decodes; bracket-less saves normalize through
  `normalizedWithoutBracket`.
- **Off-frame targets save bracket-free** (`catch_photo_snap` outcome
  `offframe`): a re-projected prediction outside the frame with no detection
  used to bake a clipped, pointing-at-nothing bracket (the ACA708 photo).
- **Collection heal (offline, one-off):** all 80 on-device catch photos ran
  through a full-frame detector sweep (`scratchpad heal_collection.py`, mask
  out the baked glyph, nearest-within-700px, composer-style redraw after
  inpaint). 11 healed + pushed back to the device (incl. ACA708 + DAL405);
  2 candidate heals **vetoed by cross-checking the SwiftData row's recorded
  slant** — the detector wanted gate/taxiing planes for targets ADS-B put at
  38–62 km (the known airport wrong-plane mode). 40 fallbacks are the
  sub-floor-speck class the 12 MP capture fixes going forward. Originals:
  `~/Desktop/tailspot-catch-backup-2026-07-08/`; review doc sent to Noah.

## 2026-07-09 — Onboarding re-do phase 2: calibration step + denied-permission recovery — branch `feat/onboarding-calibration-redo`

The design half of PLAN §9 #3 (phase 1 below instrumented it). **Compass
calibration is now the flow's final step** (4 of 4; design ref
`design/screens/onboarding.jsx` Variation A): figure-8 coaching
(`Figure8Animation`, back in onboarding for the first time since the handle
step displaced it), a live HDG/± readout off the flow's own
`LocationManager` (heading updates already start on grant), and a latch at
≤10° that flips the quiet "Skip · I'll do it later" button into a bright
"Start spotting" — the skip is deliberately subtle so the coaching gets a
chance. The handle claim moved from flow-end to the handle step's own
"Claim handle" CTA (409 still holds the user there; Back-then-forward skips
the re-claim via the confirmedKey check); `onboarding_completed` now fires
from the final step with a `calibrated` boolean — the evidence for whether
the step earns its place (watch it against later `compass_caution_shown`).
**Both first-run dead ends got recovery UI** (`PermissionRecoveryCard`,
standalone for snapshotability): an explicit camera denial used to render a
silent black void, a location denial a forever-"waiting" GPS; each now gets
a card naming what's off, why it matters, and an Open Settings deep-link.
Visual pass via `OnboardingSnapshotTests` (all four steps + SE height + all
three denial variants; `OnboardingFlow._snapshotScreen` flattens the
ScrollView that ImageRenderer can't see into); review doc with every screen
at `docs/reviews/2026-07-09-onboarding-redo.html`.

## 2026-07-09 — Activation funnel instrumented end-to-end — branch `feat/activation-funnel-telemetry`

Phase 1 of the onboarding re-do (PLAN §9 #3): before redesigning the leaky
first-run (~36 openers → 5 catchers/30d), make the leak measurable — the
funnel was blind between the SDK's "Application Opened" autocapture and
`first_plane_catch`. New `ActivationTelemetry` (CatchTelemetry's shape: pure
tested builders + thin fire wrappers): `onboarding_step_viewed`
(welcome/permissions/handle, onAppear + step change), `permission_outcome`
(camera from the `requestAccess` callback; location from the throwaway
manager's published `authorizationStatus`, one-shot), `onboarding_completed`
(claim result: success / offline_fallback — a 409 keeps the user on the step
and is already covered by `handle_claimed`), once-per-install milestones
`ar_first_frame` (first camera frame ever — latched UserDefaults, fired from
the frame-bridge tap) and `first_plane_seen` (first post-filter visible
label, from an `onReceive` on the observed list at ~1 Hz), plus the compass
triad `compass_caution_shown` (after the existing 4 s debounce) /
`compass_sheet_opened` / `compass_calibrated` (the sheet's false→true latch
transition only — arriving already-good doesn't count). The funnel now reads:
opened → step 0/1/2 → permissions granted? → completed → first frame → first
plane seen → first catch, with the compass events explaining the "saw a label
but it pointed wrong" gap. Phase 2 (the design pass — calibration step back
into the flow per `design/screens/onboarding.jsx` Variation A, camera-denied /
location-denied recovery UI, general craft) follows.

## 2026-07-09 — L4 detector soft-gate ships in shadow (anti-cheat PR3) — branch `feat/l4-detector-soft-gate`

The last anti-cheat lever (docs/anti-cheat-plan.md §5 L4), adapted to the
2026-07-04 post-catch confirm model: when the camera *should* have seen the
plane and didn't, the catch gets the `no_detection` suspicion — post-reveal
Keep/Discard, never a block. "Should have seen it" is the competence envelope:
daylight (`meanLuminance ≥ 0.12`, SkyCheck's color-trust dial) AND an expected
footprint ≥ 24 px in the captured still (`DetectorGate.expectedFootprintPx` —
wingspan/slant through the zoom-effective FOV; the model's measured floor is
~15–20 px). "Saw it" = the `CatchPhotoSnapper` full-res ring search over the
captured still (the strongest evidence the catch path has, reused from PR
#106 via the new `snapOutcome` API) OR a live preview `VisualFix` (fresh by
construction — expires after ~1 s of misses). Corroboration always wins;
night, specks, multi-catches, and missing signals are never judged (fail
open, same doctrine as SkyCheck/LocalSkyGate). Ships in SHADOW exactly like
L2 did: `catch_detector_gate` fires on every single-target catch (verdict +
envelope signals; `detector_verdict` also lands on `catch_performed`), and a
debug-overlay row toggles `[L4 SHADOW]` ↔ `[L4 ENFORCE]`
(`detectorGateEnforcing`, UserDefaults). Flip enforcement when the shadow
stream shows in-envelope no-detections are cheats rather than recall misses.
New pure `DetectorGate` + `DetectorGateTests`; suspicion precedence is now
occluded > no_detection > too_far > indoor.

## 2026-07-08 — Profile hub reorganized ("Direction A") — branch `feat/profile-standing-layout`

Follow-on to the same-day cleanup below, answering Noah's "what is this page
prioritizing?" Three questions drove it: medals-vs-trophies (one system, and
this screen's MEDALS tile was the only surface not calling them Trophies),
no clear information hierarchy, and a data-dishonest rarity strip (equal
segments regardless of counts — the old code comment admitted it).

Four divergent layouts were mocked in real SwiftUI (rendered via the
snapshot harness; review artifact 2026-07-08) — A "Standing" scoreboard,
B "Progression" quest log, C "Flight deck" instrument cluster, D "Boarding
pass". **Noah picked A**; D's boarding-pass concept moved to the backlog as
the share/invite artboard (PLAN §9 #10 "Spotter Pass").

The shipped layout, in priority order: identity + points/rank hero → ONE
quiet collection-stat strip (Catches · Unique · Rare+ · **Trophies**) → nav.
The four stat tiles and the rarity strip are gone (census detail lives in
the Hangar/references). Surfaces moved to iOS 26 Liquid Glass
(`.glassEffect`) tinted to `bgElevated` — untinted glass resolves too
bright over the fixed dark palette — over a backdrop with two faint radial
glows so the glass has something to refract. `ProfileStats` is unchanged;
only the view reorganized.

**Field-review round 2 (Noah, 2026-07-08):** the Map's rarity filter strip
no longer hyphen-wraps ("LEGENDAR-Y") — chips are lineLimit(1) + fixedSize
inside a horizontal ScrollView, so overflow scrolls instead of wrapping.
The profile gained the **BEST CATCH** card from the exploration's
Direction B (highest-rarity airframe, most recent on ties; taps through to
the catch detail via the Map screen's single-catch HangarRow pattern). The
**Sets quick card** was removed (the Hangar's default segment IS Sets — a
duplicate door), and the **Types reference** was cut entirely (link +
screen — the Sets segment teaches the type buckets in context). The Rarity
reference copy was sharpened to the current tiering: tiers = sky presence
plus a scarcity layer (military/vintage/vanishing airliners), and
unidentified planes default to Common. Its examples were already re-synced
to `AircraftTypes.json` in the cleanup round below.

**Share (same branch — iterated with Noah to deliberately minimal):** the
toolbar Share got the brand CTA treatment (cyan disc, dark glyph — the
page's one action) and is a DIRECT `ShareLink`: one tap → the system share
sheet with **"Join me on Tailspot:" + https://tailspot.app** — nothing
else. Messages renders the link as a rich preview from the site's OG tags.
The old `ShareCardSheet` preview detour is deleted, and so is the
in-between iteration: a rendered stat-card artboard (Direction-B language —
points/rank hero, NEXT UP tier ring, best catch, challenge copy + a
tailspot.app QR) was built, reviewed, and **cut as too much** — an invite
should be a text and a link (Noah). The artboard lives in git history and
the 2026-07-08 exploration artifact if the Spotter Pass work (PLAN §9 #10)
wants to resurrect it as the share object. New `profile_share_opened`
funnel event (simultaneous gesture — ShareLink exposes no tap callback;
"opened", not "completed"). The **invite trophy** stays coupled to Spotter
Pass: awarding it honestly needs joined-from-your-invite attribution.

## 2026-07-08 — Profile/Settings legacy-artifact cleanup for v1 — branch `polish/settings-v1-cleanup`

A pre-launch scrub of the Profile hub + Settings surface (PLAN §9 #6). Every
change removes something stale or false rather than adding surface:

- **Settings ABOUT told users the wrong data source** — "OpenSky Network",
  dead since the 2026-06-21 cutover. Now "Live aircraft data · adsb.lol",
  matching the attributions page; stale OpenSky/ODbL comments fixed too.
- **Fake affordances removed**: the hardcoded `PUBLIC` pill on the Profile
  header and onboarding's "Public profile / anyone can view your hangar"
  toggle (wrote `tailspot.profile.public`, which controlled nothing — the
  public hangar was cut in WP 1.7). Onboarding copy no longer promises a
  public hangar.
- **Notifications placeholder retired**: the Profile row + `NotificationsScreen`
  ("coming after launch") deleted — push is post-GA (#9); re-add with the real
  feature. `TrophiesScreen.swift` deleted too (orphaned wrapper, zero callsites
  since trophies moved into the Hangar).
- **Rarity reference re-synced to the 2026-07-01 economy**: example strings
  had A330/787/777 at uncommon (now common), C-130/C-17 at rare (now epic),
  A380 at epic (now rare), B-52 at epic (now legendary); footer copy now
  mentions the first-of-type bonus. Verified each example against
  `AircraftTypes.json` tiers.
- **Settings/Notifications were the last two screens on system list chrome**
  (white in light mode against the fixed dark Brand palette) — Settings now
  uses the SetsScreen brand treatment (`scrollContentBackground(.hidden)` +
  `bgPrimary` + `bgElevated` rows).
- New `ProfileSettingsSnapshotTests` visual-pass suite (UIWindow +
  `drawHierarchy`, since ImageRenderer renders List/NavigationStack blank).

Known-but-deferred: `SpotterHandle.defaultPlaceholder == "spotter_42"` is a
real user's claimed handle, but the string doubles as the "not claimed"
sentinel in `HandleSyncer`/`AnalyticsIdentity` — changing it silently flips
existing placeholder installs to "claimed", so it needs its own careful pass.

## 2026-07-08 — Asia-Pacific operator gaps (APJ545 / BTK6143) — branch `fix/asia-pacific-operator-gaps`

Field report: two 2026-07-03 catches (APJ545 — Peach Aviation, BTK6143 —
Batik Air) showed "Operator unknown". Root cause: no upstream source supplies
an operator (the backend metadata seam is intentionally null, the adsb.lol
feed carries none), so the ONLY operator source is the client's hardcoded
`Airlines.byICAO` callsign-prefix table — and its original seed was
US/Europe-heavy with no Asia-Pacific LCC coverage.

Fix, in two rounds the same day (Noah: "just compile a comprehensive list"):
first ~45 hand-added Asia-Pacific designators, then the durable version —
operator resolution is now TWO layers: the curated `byICAO` table survives
only as a display-name override ("FedEx Express" over the legal "Federal
Express"), and beneath it sits `airlines.json`, a bundled ~5,900-designator
snapshot of the VRS standing-data airline list (CC0), regenerated by
`tools/generate-airlines.py`. Coverage gaps are now dataset-refresh problems,
not code problems. A shape-invariant test (keys must be 3 uppercase letters —
lookup is `prefix(3)`) caught and removed an unreachable 4-char `"FDX2"`
entry. No migration needed: `CatchBackfill.backfillAll`'s offline pass retries
every `operatorName == nil` catch on Hangar open, so existing cards heal on
first open after update. Per-airframe operator truth behind the backend's
`operatorNameSeam` stays a later work package.

## 2026-07-07 — `first_plane_catch` activation event — branch `feat/first-catch-event`

The user's very first catch (the tap that takes the Hangar 0 → N) now fires a
first-class `first_plane_catch` event — the activation edge the ~36 openers →
5 catchers funnel (PLAN §9 #3) pivots on, without reconstructing "first" in
HogQL over `catch_performed`. Carries icao24/rarity/aircraft_type/slant_km in
the performed vocabulary. Fired at most once per install (UserDefaults latch;
a reinstall wipes Hangar + latch together, so the semantics stay "first catch
in this Hangar"). Detection = `fetchCount` of `Catch` snapshotted before the
insert loop in `runCatch`.

## 2026-07-06 — Catch-photo bracket snaps onto the detected plane — branch `photo-bracket-snap`

Field reports (2026-07-04 iPhone-15 tester + Noah's 2026-07-05 NYC/PHL batch):
the bracket baked into the catch photo often sits well off the plane. Root
causes: compass wobble in the geometric prediction, plus hand drift during
the ~0.2–0.6 s between the catch tap and the shutter (positions were
snapshotted at tap time). Validated offline first: the shipped YOLOX model
was run over all 79 real on-device catch photos (pulled via `devicectl`);
the shipped policy simulation snaps 14/42 bracketed photos (median
correction 150 px, max 404 px) with zero hallucinated snaps — full
annotated evidence in the session's snap-eval review doc.

- **`CatchPhotoSnapper` (new)**: after the shutter returns, runs the
  detector over the captured STILL — native-res 640 px crops (center +
  8-tile ring at ±480 px; never a downscaled wider crop, which erases
  near-floor planes and hallucinates giant boxes), gates conf ≥ 0.25 +
  box ≤ ⅓ crop + snap radius ≤ 700 px, and picks the detection NEAREST
  the prediction (airports: nearest beats most-confident). No hit → the
  geometric position ships as before (never worse than today).
- **Shutter-lag re-projection**: `runCatch` re-projects the target through
  the CURRENT pose once the photo exists (`refreshedScreenPosition`) so
  even the fallback bracket reflects where the phone points at exposure
  time, not at tap time.
- **`AirplaneDetector.detect(in: CGImage, …)`**: still-photo entry point
  refactored out of the pixel-buffer path (shared CIImage core).
- Snapped focus flows into `Catch.photoFocusX/Y`, so the reveal/share
  plane-anchored crop (#104) now anchors on the actual plane too.
- Single-target catches only (a multi-catch could snap two brackets onto
  one detection); multi keeps tap-time geometry. Telemetry:
  `catch_photo_snap` (outcome + correction_pt) to watch the snap rate and
  tune the confidence floor from the field.
- Known limitation (eval-verified, accepted): at an airport with background
  aircraft in view the nearest detection can be a parked plane.
- Tests: `CatchPhotoSnapperTests` pin the gates + nearest-wins choice and
  the ring geometry; full TailspotTests suite green.
- **2026-07-08 floor tuning from Noah's ground truth:** Noah hand-labeled
  all 65 non-snapping photos via a local click-to-label utility
  (`tools/visual-confirmation/labeler.py`; labels committed as
  `labels.json`). Analysis (`analyze_labels.py`): every reachable labeled
  plane down to conf 0.25 is real, the none/unsure photos yield zero
  candidates even at 0.20, and all 14 verified snaps are choice-stable at
  0.25 — so `confidenceFloor` dropped 0.45 → 0.25 (+5 correct snaps on
  the corpus, incl. the house-wall case and the July-5 E175). Also
  measured: the detector cannot see ~60% of the labeled specks at any
  threshold (model recall floor) — a future model upgrade, not a
  threshold problem.

## 2026-07-06 — Offline-banner debounce (field: North Shore Towers) — branch `fix/offline-banner-debounce`

Field report 2026-07-05 (JFK approach corridor, one-bar cellular): intermittent
"THE INTERNET CONNECTION APPEARS TO BE OFFLINE" flashes. Root cause: any single
failed 10 s poll set `lastError` immediately, while the 1 Hz re-annotation loop
was gliding fine on forward-extrapolated positions — the banner screamed about
a non-problem.

- `ADSBManager.refresh` now tolerates `fetchFailureGraceCount` (3) consecutive
  poll failures (~30 s at the 10 s cadence) before surfacing the error; a
  success resets the count. Cold-start-while-offline (`lastFetched == nil`)
  still surfaces the FIRST failure — an empty sky needs an explanation.
  Suppressed failures still log via `Log.adsb`.
- Tests: `ScriptedSource` fixture (ordered results) + grace-exhaustion and
  blip-reset cases; existing cold-start error tests unchanged and green.

Same field session, tracked not fixed here: (1) Recent list still shows ICAO
route codes — the PR #102 IATA translation is merged but the **prod backend
was never redeployed after it** (deploy = the fix; rows then self-heal via the
Hangar backfill); (2) dense-corridor precision — catches of not-actually-
visible planes / wrong plane under a JFK arrival stream — folded into the
PLAN §9 #2 residual (L4 detector soft-gate + disambiguation under density).

## 2026-07-05 — Share card = settled card + plane-anchored photo crop — branch `feat/share-settled-focus`

Field feedback on Direction B, same day: (1) the SHARE image still used the
old pre-B artboard; (2) the hero photo "cropped weirdly" — the aspect-fill
crop centered on the FRAME, so an off-center plane (they usually are; you
shoot upward) got pushed to the edge or out of the hero entirely.

- **Share artboard restyled**: `CatchShareCard` now wraps `SettledCatchCard`
  in minimal brand chrome (wordmark + tier up top, "CAUGHT ON TAILSPOT"
  below) — one card design across catch, Hangar, and share.
  `CatchShare.image(for:)` drops the separate photo param (the card loads
  its own local JPEG); both call sites (CardReveal, CatchDetailView) updated.
- **Plane-anchored crop**: `CatchPhotoComposer.compose` now also returns the
  bracket center as NORMALIZED photo coordinates (`Composed.normalizedFocus`,
  clamped 0…1); persisted as `Catch.photoFocusX/Y` (additive, lightweight
  migration) and carried through `CardPlane.photoFocus`. `RevealPhoto` gained
  a focus-anchored fill mode via the pure `FocusFill.layout` helper — scale
  identical to `.fill`, slid so the plane lands as close to the hero center
  as the image edges allow. nil focus (pre-field rows, Planespotters photos)
  → the old center crop.
- **Two side-fixes found by the snapshot pass**: RevealPhoto now clips both
  fill paths itself (ImageRenderer let the oversize fill bleed past the card
  in share renders), and non-file photo URLs render via AsyncImage —
  Planespotters heroes on photo-less catches had silently regressed to the
  sky placeholder in Direction B.
- Tests: `normalizedFocus` mapping/clamping, `FocusFill` center/offset/clamp/
  degenerate cases, compose smoke updated; `ShareCardSnapshotTests` renders a
  synthetic marker photo with/without focus + the new share artboard.

## 2026-07-05 — Detail screen becomes the settled reveal (Direction B) — branch `feat/detail-settled-card`

Noah picked Direction B from the design-directions doc ("mirroring the reveal"):
the catch detail screen now frames the reveal card AT REST instead of stacking
grey panels.

- **New `SettledCatchCard`** — the reveal's layout settled at t=1, built from the
  SAME atoms the reveal animates (RP palette, `FlapRow`, `statCell`/`ledgerRow`,
  `RevealPhoto`, `wrapName` — all promoted from `private` to internal), so the
  catch moment and the Hangar cannot drift apart. Photo hero, static split-flap
  name, tier line (dot + tier + carrier), ALT/SPD + full-width ROUTE (IATA display
  codes), and the score ledger — with a re-derived **FIRST OF TYPE +50%** line when
  this catch was historically first of its typecode (computed from the Hangar, no
  stored flag — same philosophy as `resolvedRarity`).
- **`CatchDetailView` collapses to card + fine print**: one quiet block with
  REG / ICAO / TYPE over a rule and CAUGHT date · time · place. The EARNED / ROUTE /
  FIRST CAUGHT / AIRFRAME box stack is deleted — each fact appears exactly once
  (the doc's critique #2/#3). Share sheet unchanged (still the share-card image).
- Visual pass via new `SettledCardSnapshotTests` (route/no-route, first-of-type,
  long wrapped name, tier extremes, all-nil); full `TailspotTests` green.

## 2026-07-05 — IATA route codes + detail-view ROUTE panel + degenerate-route fix — branch `feat/detail-reveal-language`

Three field reports from Noah's Haneda session, one round:

- **"Use the common airport identifiers" — IATA end-to-end.** The standing-data
  `_airports[]` rows carry 3-letter IATA codes; `parseRoute` now emits
  `originIata`/`destIata` (uppercased) alongside the ICAO pair → `/v1/aircraft` +
  `/v1/routes` wire (additive) → `Aircraft`/`BackendAircraft.Route` → new
  `Catch.originIata`/`destIata` (additive migration). ALL route display goes through
  `Catch.displayOrigin`/`displayDest` (IATA preferred, ICAO fallback) — reveal, Recent
  card, and the new detail panel show **HND → SFO**, not RJTT → KSFO. The backfill
  gains a **translation pass**: rows with a full ICAO route but no IATA re-qualify,
  and IATA/names fill ONLY when the lookup's ICAO pair matches the stored one (never
  re-routing an as-flown journey to today's filing).
- **"KLGA → KLGA" degenerate routes.** Out-and-back filings ("KLGA-KTEB-KLGA")
  collapsed first → last to the same airport. `parseRoute` now rejects origin == dest
  (which leg was flown is unknowable), and `CatchBackfill.clearDegenerateRoutes`
  repairs already-stored ones on Hangar open (cleared rows re-enter the fill pool,
  where the fixed lookup answers null).
- **"It still looks the same" — the detail view.** The Recent-card redesign (#96)
  restyled the LIST row; the tap-through `CatchDetailView` was untouched and had no
  route display at all. New **ROUTE panel** in the reveal's routeCell vocabulary
  (mono display codes, rarity-tinted arrow, city subline) between EARNED and FIRST
  CAUGHT.

Backend 241 tests green (degenerate + IATA parse pins); `TailspotTests` green
(IATA fill/translate/mismatch-guard, degenerate repair, display-preference tests).

## 2026-07-05 — Leaderboard: one catch is the entry ticket + stranded-handle cleanup — branch `fix/leaderboard-zero-catch`

Fallout from the "why 23 handles for ~13 testers" reconciliation: onboarding's
suggestion chips mint a handle for every drive-by install, and those 0-point rows
padded the public leaderboard.

- **`leaderboard()` now requires ≥1 catch** (`HAVING count(catches.id) > 0`) — a
  claimed handle alone no longer appears on the public board. `myStanding` is
  unchanged (it already returned null for catch-less devices). Route test added.
- **Data op (prod):** nulled the 4 stranded day-one duplicate handles — spotter_42,
  contrail_cam, blue_hour, approach_287 (all registered 2026-06-16, zero catches,
  zero analytics; pre-#55 keychain-loss orphans of testers who re-claimed under
  their current names). Frees the names for re-claim; the matching stale PostHog
  handle on approach_287's person was `$unset`.

## 2026-07-04 — Route lookups go direct to standing data (prod enrichment was silently dead) — branch `fix/route-lookup-standing-data`

Deploy-time discovery while verifying `GET /v1/routes` (the backfill endpoint): **every
adsb.lol route GET from Fly was timing out** — the `api.adsb.lol` hop takes ~6 s just to
serve its 302 from sjc (IPv6 addresses stall before the v4 fallback), past the 4 s lookup
timeout. All prod route enrichment had been silently failing (the AbortError spam in the
logs), meaning live catches were getting routes only from earlier cache warm-ups, if ever.

Fix: `getRoute` now fetches adsb.lol's **standing-data host directly** at the same URL the
(deprecated-marked) API redirects to — `vrs-standing-data.adsb.lol/routes/<CS[0:2]>/<CS>.json`,
~100 ms from Fly, same JSON shape — with the API URL kept as a transport-error-only
fallback (a standing-data 404 is the authoritative "no route"). New tests pin the primary
URL, the fallback ordering, and 404-doesn't-fall-back; 239 backend tests green.

## 2026-07-04 — Analytics: handle self-heal for pinned-id devices — branch `fix/handle-selfheal-pinned-id`

Root-caused why several claimed handles (eagle_eye, skywatcher, …) never appeared on
their PostHog persons despite the launch self-heal: **posthog-ios's `identify()` is a
silent no-op when the SDK is already identified under a different distinct_id — and
the handle `$set` riding along is dropped with it** (verified in the SDK source: the
different-id branch requires "not yet identified"; same-id re-identify becomes a
`$set`). Devices pinned to a pre-#76 throwaway local id hit this on every launch, so
neither the claim-time identify nor the self-heal could ever land their handle.

- **`AnalyticsIdentity.identifyRoute`** — new pure routing decision (unit-tested):
  first identify / same-id re-identify → `identify()`; pinned to a different id →
  fall back to a `$set` of the handle on the *current* (pinned) person — the
  2026-06-26/27 server-side merges made that the same person as the server-id one;
  pinned with no handle → drop (logged). `PostHogAnalyticsSink.identify` now routes
  through it, so ALL identify call sites (launch self-heal, registration, handle
  claim/change in Settings) are covered.
- **One-time backfill (data op, not code):** `$set` handle via the capture API for
  the 4 affected persons with verified distinct_id↔person mappings — eagle_eye,
  skywatcher, grant, approach_287. The remaining 3 backend handles missing from
  PostHog (spotter_42, contrail_cam, blue_hour — all registered day-one 2026-06-16)
  have **zero analytics events ever**; no person exists to backfill, and their
  unpinned SDKs will identify correctly on their next launch with a current build.
- Diagnosis artifact: the three "UUID persons" Noah flagged were eagle_eye,
  skywatcher, and planespotters — the last was already healed (its SDK id matches
  the server id; its launch `$set` landed 2026-07-03).
## 2026-07-04 — Route backfill: old catches gain origin → destination — branch `feat/route-backfill`

Noah's ask after the Recent-card redesign: "backfill the old cards to the new design."
The design applies everywhere already — what old catches lack is route DATA (capture
started 2026-06-29, and only for flights the feed had routes for). Both halves:

- **Backend `GET /v1/routes/:callsign`** — per-callsign route lookup for the heal.
  `AdsbLolRouteService` gains an awaitable `resolve` (RouteResolver seam) over the SAME
  cache the position-path enricher fills; anonymous, per-IP rate-limited (120/min),
  `route: null` is a normal 200, upstream failure → 502 (client retries a later pass).
  Registered only when an adsb.lol-backed resolver exists; tests inject a fake.
- **iOS `CatchBackfill`** — new route pass in `backfillAll` (Hangar-open heal): once
  per DISTINCT callsign, fill origin/dest (+ names) onto catches where BOTH codes are
  nil. **Route joins operatorName as a documented best-effort exception to the
  frozen-moment rule** — the lookup answers with the route *currently on file*, which
  for scheduled callsigns is almost always the flown pair. A one-sided as-observed
  route is moment-data and is never touched; a half answer from the lookup fills
  nothing. CLAUDE.md + the `runCatch` comment updated accordingly.
- Backend 238 tests (8 new) + `TailspotTests` green (4 new `CatchBackfill` route tests).

## 2026-07-04 — Backend: airplanes.live fallback feed — branch `backend/airplanes-live-fallback`

Cheap transport-failure insurance for the position feed (from the same coverage audit
as the 10 s polling round). airplanes.live speaks the identical readsb `/v2/point` API
as adsb.lol, and live sampling (2026-07-03) showed it equal-or-superset everywhere
tested (Singapore 14 vs 9, all 9 shared; Berkeley ~even; Bali 0=0 — the Lombok gap is
a *shared* receiver desert no aggregator fixes).

- **`AirplanesLiveProvider`** — the adsb.lol client pointed at `api.airplanes.live`
  (thin subclass, same normalizer).
- **`FallbackProvider`** — new default (`adsblol+airplaneslive`): serves adsb.lol; on
  a THROW serves airplanes.live. Deliberately narrow: empty-but-successful responses
  do NOT fall back (zero planes is a legitimate answer), results are never merged
  (duplicate icao24s with conflicting positions), and every engagement is logged via
  `onFallback` → `app.log.warn` — no silent failover (the 2026-06-21 cutover lesson).
- `POSITION_PROVIDER=adsblol|airplaneslive|opensky` still selects a single feed; the
  route enricher gate now matches `name.startsWith("adsblol")` so the composite keeps
  route enrichment.
- Tests: fallback semantics (5), airplanes.live URL/name/error identity (2), selector
  (2). 230 backend tests green. **Not yet deployed to prod** — deploy is Noah's call.
## 2026-07-04 — 10 s polling + OpenSky-era dead code removed — branch `ios/poll-cleanup`

Fell out of a coverage/accuracy Q&A: an audit of the actual rate-limit situation showed
the app's 20 s poll + 429 backoff were guarding against an API that no longer exists.

- **Poll interval 20 s → 10 s.** `/v1/aircraft` has **no rate limit** (the backend's
  token buckets cover register/handle/catch/suggest only); the real upstream protection
  is the tile cache (10 s TTL, single-flight), so 10 s is the fastest cadence that can
  see fresh data — faster only re-reads the cache.
- **429 backoff machinery removed** (`maxBackoffInterval`, `currentInterval`,
  `ADSBSourceError.rateLimited`, `lastErrorIsTransient`, the reAnnotate staleness
  widening): the backend never returns 429 on the aircraft route, so all of it was
  dead. Errors now surface uniformly via `lastError`; the empty-sky pill lost its
  "transient" softening (nothing produces a transient error anymore).
- **OpenSky positional-array decoder deleted** (`Aircraft: Decodable`,
  `FailableDecodable`, `AircraftDecodingTests`): production decodes only the backend's
  keyed DTOs; the array decoder was exercised by its own tests and nothing else. Its
  baro-first field order misleadingly suggested barometric altitude was in play —
  the pipeline prefers GEOMETRIC (`alt_geom`) end-to-end (backend normalizer), now
  documented on `Aircraft.altitudeMeters`.
- Dead `refreshNow()` (mock-toggle leftover) removed; stale comments (maxPositionAge
  rationale, backend-client header, replay-format note) rewritten; CLAUDE.md + PLAN §8
  updated to match.

## 2026-07-04 — North-star baseline + L2 sky-gate calibration → ENFORCE — branch `feat/l2-gate-enforce`

GA-push items #1 and #2 (Bet A close-out).

**#1 North-star baseline (PostHog, no code):** new pinned dashboard **"North star — Real
catch (Bet A)"** (id 1797334) with three insights: weekly catch-confirmation-rate
(`(catch_performed − catch_deleted)/catch_performed`), raw attempt/delete volumes +
unique catchers, and per-gate blocks-vs-overrides (indoor, size, L2 would-block, L2
override). **Baseline ≈ 97.7% kept** — 133 `catch_performed` / 3 `catch_deleted` since
the telemetry shipped (2026-06-26); all 3 deletes from one tester. The attempt-inclusive
framing (un-overridden gate blocks counted as failed attempts) reads ~75%; kept out of
the headline because a working anti-cheat block is not a distrusted ID.

**#2 L2 localized sky gate — calibrated from shadow telemetry, enforcement flipped ON:**

- **Shadow data (74 `catch_local_gate` events, 9 users, 06-28 → 07-03) confirmed the
  texture dial transfers on-device:** sky verdicts max at `patch_texture` 0.0116, first
  would-blocks at 0.0153 — `texSmooth = 0.014` sits in the gap, unchanged. The would-block
  population clusters exactly where L2 was built to fire (the NYC-canyon session, foliage
  at 0.08–0.15).
- **Two real false-block classes surfaced, both guarded:** (1) **night catches self-block**
  — the bracket centers the plane, so its own lights (bright dots on black) read as
  texture at `patch_lum < 0.12`; new night guard fails open (`uncertain`) when the patch
  is near-dark. (2) **Golden-hour skies read 0.045–0.06 warm** — `warmThreshold` 0.04 →
  0.07, the same fix the whole-frame `SkyCheck` gate took in the 2026-07-01 field
  recalibration. Both mirrored in the offline reference scorer (`score_local_gate.py`).
- **`localGateEnforcing` default OFF → ON** (`VisualConfirmationPipeline`; UserDefaults
  override preserved, debug-overlay SHADOW↔ENFORCE toggle unchanged). A block always
  offers one-tap "Catch anyway"; `catch_occluded_override` (already on the north-star
  dashboard) is the live false-block signal. Visual confirmation could not serve as
  ground truth — `visual_fix_active` was false on every shadow-joined catch (distant
  specks, the model's size cliff) — which is why **L4 (detector soft-gate) stays next**
  as the mirror-glass backstop.
- New `LocalSkyGateTests`: golden-hour-not-warm (0.055 allows / 0.08 blocks) + night
  textured fails open.

**Post-catch confirm — same-day field pivot (airport test, Noah).** The enforcement
model reversed within hours of the flip: a pre-catch block interrupts a moving target,
and its "Catch anyway" re-runs seconds later against stale aim — the **JA10VA case**
(aimed at a just-departed plane not yet in the feed; the override caught the only
in-data candidate in the cone, an invisible plane **62.6 km** out in haze, ~2′ — below
the size floor). New model, all three gates:

- **Gates raise suspicion, never block.** Catch + reveal proceed instantly; the
  pre-catch nudge / "Catch anyway" apparatus is deleted (`CatchBlock`, `blockCatch`,
  the nudge overlay + state, the `catch_*_override` events + fire wrappers).
- **`Catch.suspectReason`** (additive optional: `occluded` / `too_far` / `indoor`;
  `CatchSuspicion` with occluded > too_far > indoor precedence). While set, the row is
  **quarantined from upload** (`CatchUploader.pendingPredicate`, now static + pinned by
  a test) — a doubted catch never touches the leaderboard unanswered.
- **One Keep/Discard question after the reveal** (never on top of it): reason-specific
  copy ("That one was 63 km out — could you really see it?"). Keep → clears the flag,
  uploads on the next scene-activation sweep (`catch_suspect_kept`). Discard → deletes
  row + photo (`catch_suspect_discarded` + `catch_deleted`, so the north-star headline
  absorbs it). Unanswered → stays local + quarantined.
- New events: `catch_suspected` / `catch_suspect_kept` / `catch_suspect_discarded` —
  the **earned** confirm/deny signal for catch-confirmation-rate. The gate-positive
  streams (`catch_blocked_*`, `catch_local_gate`) keep their names for dashboard
  continuity but now mean "suspicion raised".
- Data-latency follow-up noted: just-departed planes lag the feed (the actual JA10VA
  root cause) — no client gate can fix that; tracked as a backend freshness question.

## 2026-07-04 — GA-push re-prioritization of PLAN §9 (docs only)

Re-ranked the canonical backlog for a concerted push toward GA launch, strictly by the
STRATEGY.md bet sequence (supersedes the 2026-06-24 ordering). Shape of the call:

- **Bet A is closed out, not re-litigated:** the engine work shipped (telemetry, replay
  loop, visual confirmation, anti-cheat L1/L3). What remains is #1 *reading* the
  north-star (catch-confirmation-rate has never been computed from the shipped events)
  and #2 flipping L2 from shadow to enforcing off its accumulated telemetry.
- **The push's bulk goes to Bet B:** #3 onboarding re-do (the measured ~36→5 activation
  leak, now unblocked by the shipped economy; compass-calibration UX folded in), #4
  game-layer completion (route-guess bonus + the deferred Decision 3 trophy/medal
  rework + guess-the-type), #5 card-art medium decision → cards build, #6 polish sweep.
- **Two GA-scale enablers promoted from "not urgent":** #7 Hangar restore/sync (the
  local-only Hangar is a catastrophic-loss risk at GA scale) and #8 GA-gate
  housekeeping (ICAO terms re-check, privacy policy/ToS, App Store assets, region call).
- **#9 push alerts recommended post-GA** (retention lever needs an installed base);
  #10 sharing/reticle-color polish stays the tail.

Also flagged: a TestFlight build cut is due (economy/reveal/iPhone-only/airport names
are on `main` but not on testers' phones) — Noah's call. No code changes this round.

## 2026-07-04 — Recent card speaks the reveal's design language — branch `feat/recent-card-reveal-language`

Noah's follow-on to the reveal (airport field session): the Hangar **Recent** card
(`TailCard` rich variant) now matches `CatchRevealView`'s vocabulary. Display-only —
no model/schema/telemetry change; the Sets compact variant is untouched.

- **Make/model promoted to the hero line** (primary ink, semibold — the card's echo of
  the reveal's split-flap name; was mid-grey secondary).
- **Route surfaces on the card for the first time**: mono ICAO codes with the
  rarity-tinted `→` (the reveal's `routeCell` pattern) + a short date. One-sided routes
  render one code, never a dangling arrow; no-route rows keep the quiet
  `date · location` line. Rarity tint now carries two meanings (points + route arrow) —
  still the two-hue discipline (cyan callsign; rarity tint).
- Visual pass via new `TailCardSnapshotTests` (ImageRenderer, RevealSnapshotTests
  pattern) over routes/one-sided/none, long names, hex-fallback callsign, all-missing,
  and the Sets regression. Before/after review doc:
  `docs/reviews/2026-07-04-recent-card-reveal-language.html`.

## 2026-07-01 — Airport city names + economy rolled out to prod — branch `feat/route-airport-names` (PR #89) + ops

**Airport city names (PR #89):** real catches now get the reveal's city subline. adsb.lol's
routeset response already carries per-airport detail (`_airports`); the backend now reads the
origin/dest city (municipality, falling back to the airport name) and threads
`originName`/`destName` through `AircraftRoute` → `/v1/aircraft` → iOS `Aircraft` → frozen on
the `Catch`. Additive/optional throughout. Route enrichment is **opportunistic** — it surfaces
on later polls once the routeset cache warms, and only for flights adsb.lol has route data for.

**Economy rolled out to prod — the live leaderboard now reflects the re-balance** (runbook:
`docs/runbooks/2026-07-01-economy-leaderboard-rollout.md`):

- Migration `0005` (`first_of_type`) applied (`0004` was already live); drizzle journal at 6.
- Backend deployed to Fly (v10): points `10/20/50/100/500`, `CURRENT_SCORING_VERSION` 2,
  server-authoritative first-of-type, route + airport-name passthrough.
- Regenerated `AircraftTypes.json` (2,612 types) re-ingested into prod `typecodes`
  (A380→rare, C-17→epic, B-52→legendary; dist 2181 common / 315 uncommon / 35 rare / 46 epic / 35 legendary).
- All 219 catches rescored (dry-run reviewed first): total **5310 → 3100** — board-wide
  compression from the flatter ladder + tier moves (epic→rare ×3 −1350, uncommon→common ×30,
  rare 100→50). Leaderboard: noah 1100 (68), skywatcher 770 (57), jdurovsik 620 (44).

iOS reaches testers via the next TestFlight (Noah's call). Pre-`0005` catches keep
`first_of_type=false`, so the rescore did not retroactively grant the +50% (correct — going-forward).

## 2026-07-01 — Reveal field-polish + indoor-gate tuning — branch `feat/collection-economy-reveal`

On-device review of the reveal drove a polish pass (verified by rendering the real view to PNG via a new `RevealSnapshotTests` harness, not by eyeballing a green build):

- **Legibility:** every metric now scales off the card width (~1.2× on a phone) — the prototype's 300pt-card literals read small/cramped on-device; width cap 360 → 420, section spacing opened up.
- **Long names wrap** across split-flap lines at a legible cell size instead of shrinking to dust (settle flows continuously across the lines).
- **Data block restructure** (per Noah's mock): ALT/SPD as a two-column row with a tinted unit suffix, then a full-width ROUTE row — big ICAO codes, tinted arrow, human-readable city names underneath. No-route catches show DIST on its own row (fixes an ALT/SPD/DIST column collision); one-sided routes show just the known endpoint (no dangling `→ —`). `Catch` gains additive `originName`/`destName`; `CardPlane` carries the four route fields.
- **Tap routing:** the dismiss gesture was on the container enclosing the CTA and swallowed "View in Hangar" — reworked to a layered hit-test (card taps fall through to a dismiss catcher; the button captures its own tap).
- **CTA overlap:** a tall (wrapped-name) card's bottom ran through the "tap to continue / View in Hangar" strip. Card + CTA now share one VStack so the CTA is always a reserved strip below the card — can't overlap at any card height.

**Indoor "look outside" gate — tuned back** (field report: over-eager): the ambient banner now needs ~5 s sustained not-sky (was 3), and `SkyCheck.warmThreshold` 0.04 → 0.07 so mildly-warm outdoor scenes (horizon, warm buildings, hazy/golden sky) stop false-tripping `.notSky` while clear interiors (~0.13+) still block. Only makes blocking rarer. Full corpus re-validation (`tools/authenticity-gate`) is a follow-up.

`TailspotTests` green throughout.

## 2026-06-30 — Catch-reveal shipped: split-flap + photo + score ledger (Bet B #7, Phase 2 core) — branch `feat/collection-economy-reveal`

The agreed Decision-2 reveal replaces the v0 holo-flip card for single catches. `CatchRevealView` renders the design we mocked in `RevealV3` / `docs/plans/2026-06-29-001`: a **photo hero** (the real catch photo, else a stylized sky placeholder), the make/model in a **split-flap** display that settles char-by-char, a tier line, an **ALT · SPD · ROUTE** data row, and a **score ledger that counts up** from the rarity base — adding a gold **FIRST OF TYPE** line when it's a new type for you. Every beat is a function of one normalized clock `t` through `ss()` smoothsteps (ported verbatim from the prototype); `TimelineView(.animation)` drives `t` live instead of hand-rendered frames. **Cadence + intensity scale by tier** — common settles quickly and quietly (~1.7 s); legendary takes ~3.2 s with a tinted radial bloom.

- **`CatchRevealView.swift`** (new) — the reveal; tap to skip-then-dismiss, "View in Hangar" CTA once settled, success haptic on settle.
- **`CardPlane`** gains `routeText` + `isFirstOfType` (display-only — the backend stays authoritative for the awarded bonus); `cardPlane(from:)` formats the route from the frozen origin/dest ICAO and derives first-of-type from the Hangar.
- **Debug `✦ Catch`** button (wrench panel, DEBUG-only) fabricates a non-persisted catch per tier and fires the reveal — cycles C-17 (epic) → Cessna 172 (common) → A220 (uncommon) → 747-400 (rare) → B-52 (legendary), so the reveal/economy is testable without a real plane. Doesn't touch the Hangar.
- `MultiCatchReveal` (N≥2) unchanged for now; the old `CardReveal` survives only behind its own previews.

The **route-guess +10% bonus round** (the pre-reveal "where's it going?" step, wishlist #9) is the remaining Phase 2 piece — the ledger already reserves its line. `TailspotTests` green; deployed to device.

## 2026-06-29 — Collection economy re-balance + route data (Bet B #4/#6/#7, Phase 1) — branch `feat/collection-economy-reveal`

Phase 1 of the Collection-economy redesign (design walk-through in `docs/plans/2026-06-28-002…004`; plan `2026-06-29-002`). 7 implementation units, all green on iOS + backend, committed. **Decision 3 — the trophy/medal rework + the full guess-the-type mechanic — is deferred.** The leaderboard-moving prod re-score is gated on Noah.

- **Re-tier (U1 + military pass):** rewrote `tools/generate-aircraft-types.py` to a 2025-26 fleet-grounded tier list — **all military is now epic-or-legendary** (transports/tankers/patrol/trainers + helis incl. Apache/Black Hawk/Osprey at epic; combat jets — fighters, A-10, MiG/Su/Rafale/Typhoon/Tornado — plus bombers, AWACS/command, recon & icons at legendary; nothing military below epic), vanishing airliners + rare narrowbodies (A318·737-200 epic, 727 legendary, A340·717·MD-80·Fokker·BAe146 rare), a warbird/vintage layer, workhorse widebodies → common, A380 → rare, plus pin corrections (727/717/MD-80/90/MD-11/E-4/P-51). Regenerated `AircraftTypes.json` (rarity reassignments only — no name/dim drift).
- **Re-balance (U2):** points `10/25/100/500/2000` → **`10/20/50/100/500`** (flatter — Common→Epic 10× not 50×; Legendary still towers). The generator writes `scoring-points.json` as the single source; iOS `Rarity.basePoints` and backend `POINTS` are each pinned to it by a parity test (`ScoringPointsParityTests` + `points.parity.test.ts`), so the profile-vs-leaderboard drift class can't recur. `CURRENT_SCORING_VERSION` → 2.
- **Consolidation (U3, U4):** the no-typecode rarity fallback resolves to a flat `.common` — the string classifier no longer carries a divergent rarity ladder (TYPE only); `CardSetEntry.rarity` derives from the table for typecoded entries (drift-proof).
- **First-of-type (U5):** a device's first-ever catch of a typecode earns +50% of base, server-authoritative (frozen `first_of_type` flag, migration `0005`), echoed as `firstOfType` in the catch response.
- **Route (U6, U7):** adsb.lol route via the `routeset` endpoint → additive `route?:{originIcao,destIcao}` on `/v1/aircraft` (resilient, non-blocking, cached); iOS decodes it and freezes `originIcao`/`destIcao` on the `Catch`.

**Gated on Noah, in order:** apply migrations `0004`+`0005` to prod → re-ingest the regenerated `AircraftTypes.json` into `typecodes` (so prod tiers match) → deploy backend to Fly → `npm run rescore -- --dry-run` (review the leaderboard delta) → `rescore`. iOS reaches testers via the next TestFlight build. Phase 2 (the reveal + the route-guess bonus round) is next.

## 2026-06-27 — Fix Profile panel open/close freeze — branch `fix/profile-open-close-freeze`

The Profile sheet froze for a beat on both open and close ("frozen, then jumps").
Root cause was a synchronous main-thread block while building `ProfileScreen`, not
anything in the AR/camera/replay path: `stats` and `inputs` were **computed
properties** (`{ ProfileStats(catches:) }` / `{ Trophies.inputs(from:) }`) that
re-ran on every access, and the body accessed them many times over — `statsRow`
filtered the whole trophy roster, re-deriving `inputs` across all catches once *per
trophy*, and `rarityStrip` read `stats` inside two per-tier loops. On a 50–200 catch
Hangar that was thousands of `resolvedRarity` + `Calendar` passes each time the sheet
built or tore down.

- **`ProfileScreen`** now computes `stats` and `inputs` **once** at the top of `body`
  and threads them into `identityHeader` / `statsRow` / `rarityStrip` (converted from
  computed-property sections to functions taking the precomputed values). Behaviour is
  identical — same numbers, one O(n) pass instead of O(n × roster). No data/schema
  change. Field-confirmed snappy on device.

`TailspotTests` green.

## 2026-06-27 — Analytics consolidated onto the PostHog SDK (one pipeline, one identity) — branch `fix/analytics-sdk-consolidation`

Killed the dual analytics pipeline that fragmented one device into multiple
PostHog persons. The app had been running TWO pipelines: a hand-rolled SDK-free
REST pipeline (`Analytics.swift`, `$lib=tailspot-ios`) for product events, AND
the PostHog SDK (`$lib=posthog-ios`) for session replay — each with its OWN
identity. The REST path minted a *local* device id and let registration swap it
to the server id with nothing aliasing the two, while the SDK's call-once
`identify()` could pin to that pre-registration local id. Result: `app_opened` /
`handle_claimed` / `leaderboard_viewed` landed on a server-id person while
session replay + the handle landed on a *separate* local-id person (e.g. one
device = a `mach_6415` person + an unnamed `e28e8d13…` person).

- **`Analytics.swift` is now a thin facade over `PostHogSDK.shared`** behind an
  `AnalyticsSink` seam (tests inject a recording fake). The REST queue /
  transport / batch encoder / `distinctId` are gone. Same `capture(_:_:)` call
  shape and event names, so funnels are unaffected (events just move from
  `$lib=tailspot-ios` to `posthog-ios`).
- **One identity, never swapped.** The SDK owns the anonymous distinct_id from
  first launch; `TailspotAccountClient.ensureRegistered` calls
  `Analytics.identify(serverDeviceId)` once, so PostHog natively aliases the
  prior anonymous activity into the server-id person. `DeviceID` stays the
  backend device id (the value we identify to); its local-minting `current()`
  now has **zero production callers** — the app never invents a local id.
- **Handle-claim de-duped.** The old two-event dance (`handle_claimed` REST +
  `handle claimed` SDK to `$set` the handle) is now one
  `Analytics.identify(id, handle:)` + one `handle_claimed` event.
- `PostHogSessionReplay.start()` (SDK + replay config) is unchanged; it just
  routes its launch self-heal identify through `Analytics.identify`.
- Tests: `AnalyticsTests` rewritten for the facade; `AnalyticsIdentity` /
  `DeviceID` / `CatchTelemetry` suites unchanged. Full `TailspotTests` green.

Already-split persons are **not** fixed by the code (the SDK's call-once
identify won't move a live identity) — those are cleaned up separately via
`$merge_dangerously` (see PLAN §9).

The custom **`app_opened` event was dropped** in favor of the SDK's lifecycle
`Application Opened` (kept ON for session-replay flush; carries `$app_version` /
`$app_build` automatically), so there's now exactly one app-open event instead
of two. Five saved insights were repointed `app_opened → Application Opened`:
*Daily active users*, *Weekly user retention*, *User lifecycle (growth
accounting)*, *Key engagement events*, and *App opens by version* (its breakdown
moved from our `app_version` prop to the SDK's `$app_version`).

## 2026-06-27 — Leaderboard under-scoring fix + re-scoring foundation — PRs #79, #81

Triage of a real bug — `@noah`'s profile showed **2715** points, the leaderboard
**940** — that turned into the foundation for the #4 / #10 scoring rework. Shipped
to `main` and the backfill applied to prod the same day.

- **Root cause (prod-confirmed):** the backend freezes `catches.points` at upload
  (`resolveRarity`: `icao24 → registry → typecode → typecodes → rarity`). The
  registry was FAA **US-tails-only** when most catches were uploaded, so every
  *foreign* airliner resolved to unknown → the **10-pt floor** and stayed frozen
  there (21 of `@noah`'s 67 catches, including **three A380s**). The iOS profile
  recomputes rarity *live* from the bundled `AircraftTypes.json`, so it already
  showed the right number. Re-resolving against today's (now-grown) registry:
  **940 → ~2755 ≈ the profile's 2715** — the profile was right; the board
  under-counted. Not a device split (one device) and not the board re-tiering
  itself (its frozen sum == its live recompute).
- **Fix — points are a re-derivable PROJECTION, not a frozen fact (option A):**
  - `catches.scoring_version` column (migration `0004_useful_chimera`) stamps the
    scoring regime; `CURRENT_SCORING_VERSION` in `catches/points.ts` (bump on any
    scoring-logic change).
  - ONE canonical scorer `CatchStore.scoreCatch` — upload AND re-score both call
    it, so they can never drift. The upload route stops resolving + scoring inline.
  - Idempotent, dry-runnable `rescoreCatches` (`catches/rescore.ts`,
    `npm run rescore -- [--all] [--dry-run]`): re-scores the *stale* set (rarity
    still null OR `scoring_version < CURRENT`), one resolve per airframe, in a
    single transaction, printing a before→after delta + rarity transitions so a
    public-board move is reviewable before it lands. 6 new tests.
  - **iOS:** the Profile headline now reads the server's authoritative standing
    (`/v1/leaderboard` `me` → total points **and** the previously-placeholder
    global rank), falling back to the local Hangar total when offline — so profile
    and leaderboard agree by construction.
- **Applied to prod (2026-06-27):** migration `0004` applied manually (+ repaired a
  pre-existing journal drift — `0003` had never been recorded in
  `drizzle.__drizzle_migrations`; the journal now lists all 5). Backend deployed,
  then `rescore` corrected **24 of 29 stale catches** board-wide: **`@noah` 940 →
  2755** (now == his profile), the 3 A380s → epic, other testers' foreign widebodies
  fixed; up-only, nobody lost points; 5 unresolvable airframes stay at 10.
- **Follow-up (PR #81):** the `rescore` CLI lingered after printing (the pg pool kept
  the event loop alive); added `closeDb()` so the one-shot script exits cleanly. The
  iOS profile change is on `main` but reaches testers only on the next TestFlight build.

Backend: typecheck + 28 tests + lint green. `TailspotTests` green.

## 2026-06-26 — Sync the claimed handle to the canonical person on launch — branch `fix/posthog-handle-launch-sync`

Follow-up to #76. That fix re-aligned the person *id* on launch but not the
`handle` person property — which is only `$set` at claim time (OnboardingFlow /
SettingsScreen). So a canonical person missing the handle (claimed on a
since-merged anonymous profile, or an older build) never re-acquired it just by
reopening the app.

- **`PostHogSessionReplay.start()`** now passes the on-device handle into the launch
  `identify(_:userProperties:)` for a returning, claimed-handle user, so the handle
  re-attaches to the canonical person every run. posthog-ios (3.60.1) `$set`s the
  property even when the distinct_id is unchanged and **dedupes an identical repeat**,
  so this is idempotent self-heal, not event spam. New pure
  `AnalyticsIdentity.launchUserProperties(handle:placeholder:)` (same claimed-handle
  gate as `launchIdentity`) + 3 tests.

`TailspotTests` green.

## 2026-06-26 — Analytics integrity: identity dedup + aircraft detail on `catch_uploaded` — PRs #75, #76

Two analytics-quality fixes plus a one-time PostHog data cleanup. The PRs touch
disjoint files (#76 deliberately left `Analytics.swift` to #75), so they landed
independently.

- **Aircraft detail on `catch_uploaded` (PR #75).** The event sent only
  `rarity`/`points`/`duplicate`, so PostHog couldn't say *which* plane was caught.
  Added `icao24`, `registration` (tail), `typecode`, `manufacturer`, `model`,
  `operator_name`, `aircraft_type`, `category`, `callsign`, `place_name` — built in
  the existing pure `CatchTelemetry.uploadedProperties(...)` (off-MainActor, unit-
  tested) rather than inlined at the callsite. Nil/blank fields omitted (trimmed,
  blank-is-absent); no coordinates or user PII; rarity still prefers the server value.
  4 new tests.
- **Pre-identification identity split (PR #76).** Root cause: on a fresh install the
  PostHog SDK `identify()`'d with a throwaway *local* UUID before the server device-id
  existed, then `ensureRegistered()` overwrote the device-id with the server's — so SDK
  events (handle) and REST events (`catch_uploaded`) split across two person profiles.
  Fix: identify only once the server id exists (`DeviceID.currentIfPresent()`, never
  mints), identify right after a handle is claimed, and fire `app_opened` after
  registration. New pure `AnalyticsIdentity` decision helpers (`launchIdentity` /
  `isClaimedHandle`) + tests. Prevents all future fragmentation.
- **One-time dedup (data, not code).** Merged 6 high-confidence pre-identification
  duplicate person pairs in PostHog via `$merge_dangerously` (incl. the reported
  `purple_hour`/anonymous pair) — each verified against production by distinct_id↔person
  mapping + same-second app-open device coincidence before writing. 11 lower-confidence
  pairs (mostly iCloud Private Relay / Cupertino, no coincidence proof) left for manual
  review.

`TailspotTests` green in CI on both PRs.

## 2026-06-26 — Clear two Xcode Cloud build warnings — branch `fix/build-warnings`

Surfaced by the first Xcode Cloud (TestFlight) build after the portrait + visual-
confirmation rounds:

- **Dropped `UIRequiresFullScreen` from `Info.plist`.** Added in the portrait-lock
  round as the (then-)required companion for a portrait-only universal app; Apple
  deprecated it in iOS 26 and ignores it (deployment floor is 26.2), so it only
  emitted a warning. The portrait lock is unaffected — `UISupportedInterfaceOrientations`
  is what actually pins the UI.
- **Marked `extension SkyFeatures` (frame extraction) `nonisolated`.** Under
  `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` the extension was implicitly MainActor-
  isolated, so calling `SkyFeatures.extract` from the nonisolated camera-queue path
  (`VisualConfirmationPipeline.ingestFrame`) warned about a cross-actor call. `extract`
  is pure pixel math — `nonisolated` is correct. (The CLAUDE.md "extensions don't
  inherit isolation" trap, in the wild.)

No behavior change; `TailspotTests` green, Release device build clean.

## 2026-06-26 — Visual confirmation go-live — branch `feat/visual-confirmation-golive`

Turned on the on-device airplane detector (YOLOX) that snaps the AR aiming
reticle onto the real plane in the camera, correcting compass wobble. It was
fully built and running in DEBUG; this ships it to testers. **Ship-and-learn,
not gate-and-wait** (Noah's call) — same posture as the authenticity gate.

- **Flipped the Release default ON.** `VisualConfirmationPipeline.defaultEnabled`
  was `#if DEBUG true #else false`; now unconditionally `true`. The debug overlay
  can still toggle it off on a dev build; production has no user-facing toggle.
- **Catch-time telemetry** so the rollout is measurable, not vibes: `catch_performed`
  now carries `visual_confirm_enabled`, `visual_fix_active`, and `visual_fix_confidence`
  — i.e. of catches, how often the detector was actually locked on, and how
  confidently. This is the wild "is it helping?" signal (parallel to the gate's
  `catch_gate_override`).
- **YOLOX Apache-2.0 attribution** added to the Attributions page
  (`web/public/attributions.html` + `docs/legal/attributions.md`); also dropped the
  now-stale OpenSky entry (removed in the 2026-06-21 cutover). **The web deploy is
  a separate Fly step — Noah's call.**
- **Why it's safe to just flip:** worst case the detector finds nothing and the
  bracket falls back to the geometric prediction — it never blocks or alters a
  catch. Evidence: ran the shipped model on the curated test set + real field
  crops — reliable (0.76–0.94) on planes large-in-frame, no-ops on distant specks
  (the documented size cliff). The native-res crop around the predicted spot is the
  mitigation that keeps closer planes in the model's reliable range.

Full `TailspotTests` green; Release device build clean. Rides the next TestFlight
build alongside Bet A + the portrait lock.

## 2026-06-26 — Lock the app to portrait only — branch `feat/portrait-only`

Small, surgical change bundled into the next TestFlight build. `Info.plist`
`UISupportedInterfaceOrientations` (and `~ipad`) are now **Portrait only**, plus
`UIRequiresFullScreen = YES`. No upside-down: the identify engine assumes an
upright portrait hold (`LocationManager.headingOrientation = .portrait`; camera
elevation = `90° − pitch`), so landscape/upside-down would break heading + elevation.

- **Why the plist, not code:** locking the supported-orientation set is the robust,
  app-wide way to stop iOS rotating the UI — no per-view orientation handling needed.
  A source grep found **no** orientation-adaptive UI code to remove (the only
  `landscape` hit is `CameraPreview.swift`'s note about the *sensor's* native buffer
  orientation, which is unrelated to UI rotation and untouched).
- **`UIRequiresFullScreen`:** required on this universal target (`TARGETED_DEVICE_FAMILY
  = "1,2"`) — an app that doesn't support all interface orientations must opt out of
  iPad multitasking or App Store validation rejects the build.
- Resolves PLAN §9 #16 (was "Deferred") as **not doing landscape** — now enforced,
  not just de-facto. Full `TailspotTests` green; Release device build clean.

## 2026-06-25 — Bet A pivot: all eggs into the indoor gate — branch `feat/bet-a-real-catch-trust`

Product calls from Noah after reviewing the rendered screens:

- **Scrapped the "is this right?" confirm/deny affordance** — removed the reveal
  prompt, the `catch_confirmed`/`catch_denied` events, and the `Catch.confirmed`
  field. Kept the passive `catch_performed`/`catch_deleted` events (a delete is
  itself a "didn't trust it" signal).
- **The gate now ships enforcing by default** — no shadow mode, no dev toggle.
  `performCatch` split into a gate check + `runCatch`; a `.notSky` verdict blocks
  with the nudge and a one-tap **"Catch anyway"** escape (fires
  `catch_gate_override`, the calibration signal). Removed the debug "Indoor block"
  row and the `outdoor_gate_shadow` event / `enforced` flag.
- **No user-facing beta toggles** (visual confirmation stays dev-only).
- **Tuned the gate thresholds against a 48-image labeled set** (24 plane/sky +
  24 interior; `tools/authenticity-gate/{tune.py,CALIBRATION.md}`). The old
  thresholds blocked only ~12% of interiors; the new fail-open knee
  (`edgeBusy 0.08`, `varianceBusy 0.0275`, `warmThreshold 0.02`) passes ~96% of
  plane/sky frames and blocks ~63% of interiors. Heuristic ceiling ~85% balanced
  on the set; a learned indoor/outdoor classifier is the path beyond that.
- **Proactive indoor hint.** The gate signal runs every camera frame, so a
  sustained not-sky read now surfaces an ambient "Maybe try looking outside 😉"
  banner (debounced ~3s, auto-clears on sky) — warning before a catch is
  attempted, complementing the catch-time block.
- **Field-test recalibration → block on warm light alone.** First on-device test:
  pointed at a plain warm-lit ceiling, no warning fired. The ceiling read
  `edge 0.02` — as *smooth as the sky* — so the "busy AND warm" rule never
  triggered (a featureless ceiling has no clutter to detect; structure can't
  separate it from sky). Only its warm light distinguishes the two. Recalibrated
  the rule to **block on warmth alone** (drop the busy requirement):
  `warmThreshold 0.04`, `lumTrust 0.12`. Now ~92% of plane/sky frames pass and
  ~67% of interiors block, including smooth/blank warm ceilings. Cost: warm/golden
  skies can false-block (recoverable via "Catch anyway"); **cool-lit interiors
  still slip through** — added a backlog item (PLAN §9 #11) for a learned
  indoor/outdoor classifier as the real fix, gated on the real-user override rate.
  New regression test `smoothWarmCeilingIsNotSky` pins the field case.

Decision: ship it enforcing and learn from real users (the override rate) rather
than gate the rollout on a formal field test. Full `TailspotTests` suite green;
Release device build clean. **Shipped to `main` 2026-06-25 via PR #70** (rebased
onto the emitter-category work from PRs #69/#71); TestFlight build remains Noah's
call.

## 2026-06-24 — Bet A: make the catch real (telemetry + v1 authenticity gate) — branch `feat/bet-a-real-catch-trust`

Executed the Bet A plan (`docs/plans/2026-06-24-001-feat-bet-a-real-catch-trust-plan.md`).
Research reframed the track: the regression bench (#2) and the visual-confirmation
pipeline (#3) were already built, so the round focused on the genuinely-new work —
catch-confirmation telemetry and the v1 "are you outdoors?" gate. Continued and
shipped 2026-06-25 (see the entry above; PR #70).

- **Catch-confirmation telemetry (U1–U2).** `catch_performed` (+ `is_duplicate`)
  and `catch_deleted` events, plus a subtle reveal-moment "is this right?"
  confirm/deny → `catch_confirmed` / `catch_denied` and an additive
  `Catch.confirmed` flag. The north-star (catch-confirmation-rate) is now a real
  PostHog funnel — it previously had no delete/mis-ID signal. Pure `CatchTelemetry`
  helper. Single-catch confirm only (multi-catch deferred).
- **v1 authenticity gate (U4–U7) — the indoor-catch fix.** New `SkyCheck` answers
  "pointed at open sky?" from frame structure + colour (night-aware — never
  brightness, so a dark night sky still reads as sky); the camera is decisive and
  **fails open** (only a confident warm-lit-interior `notSky` blocks; GPS accuracy
  is logged but never blocks on its own). Ships **shadow-mode first**
  (`outdoor_gate_shadow`, never blocks); enforcement (`catch_blocked_outdoors` + a
  friendly "head outside" nudge) is flag-gated, default **off** until validated. A
  debug-overlay "Sky gate" row flips shadow↔enforce on device. Offline validator +
  field protocol in `tools/authenticity-gate/`.
- **Visual confirmation (U8).** Kept dev-only (debug-overlay toggle) for now —
  no user-facing Settings toggle until the field gate validates it.
- **Privacy (U3).** Manifest finalized; new events ride the existing Product
  Interaction declaration (no new data type). ASC nutrition-label sync is Noah's
  manual step.
- **#2 documented shipped.** `os_log` capture is session-scoped via `LogCapture`
  (from `OSLogStore` at recording-stop); decided **not** to add an always-on log.
- **Model licensing (U10).** Bundled detector is stock YOLOX-S COCO (Apache-2.0,
  via `pixeltable-yolox`) — permissive, no AGPL issue; provenance + Apache-2.0
  compliance checklist recorded in `tools/visual-confirmation/MODEL-LICENSE.md`.
- **Remaining (Noah, on device):** run the two field gates (visual-confirmation
  ≥2× error reduction; authenticity-gate false-block check) then flip the Release
  defaults; bundle the YOLOX `LICENSE`/NOTICE + Attributions-page credit.

## 2026-06-24 — Onboarding: suggested handles are always free (PR #67)

First-run bug: the handle step offered the same four HARDCODED chips
(`spotter_42`, `blue_hour`, `approach_287`, `contrail_cam`) to every user. But
handles are case-insensitively unique on the backend, so the first person to tap
each chip claimed it and everyone after got a 409 "already taken" — the
suggestions were never available. (The in-code comment even still claimed
"handles aren't unique yet — no backend.")

Fixed on both sides (Noah's call: do both):

- **Backend — verified-free suggestions.** New
  `GET /v1/handles/suggestions?count=N` (anonymous, per-IP rate limited 30/min)
  generates aviation-themed candidates (`contrail_4821`) from a word bank
  (`identity/handleSuggester.ts`), filters them against the devices table via a
  new `IdentityStore.takenHandles`, and returns up to N (default 4, max 10) names
  free at query time. A claim can still race another device — handled by the
  existing 409 path — so this is freshness, not a reservation. No schema change
  (reads `devices.handle`), so **no Drizzle migration**.
- **Client — randomized fallback + fetch.** `OnboardingFlow` seeds the chips from
  a local randomized generator (`HandleSuggestions.swift`, mirrors the backend
  word bank) so they're never the old deterministic set even offline / before the
  backend is deployed, then replaces them with the backend's verified-free set
  when the handle step appears. A claim that comes back taken refreshes the chips.
  `TailspotAccountClient.suggestHandles` is the new client call.
- **Tests:** backend +7 (`handleSuggester` generator + `handles.route` contract,
  incl. "never suggests an already-claimed handle" and the 429 cap); iOS +6
  (`HandleSuggestionsTests` generator incl. seeded-determinism + "never the old
  set", and two `SuggestHandlesResponse` decode cases). Backend suite + full iOS
  `TailspotTests` green.
- **Deploy status:** backend **deployed to Fly.io 2026-06-24** (`tailspot-api`,
  rolling, zero-downtime) — `GET /v1/handles/suggestions` is live on
  `api.tailspot.app` and verified returning DB-checked-free names. The iOS half
  (the verified-free fetch + the randomized fallback) is merged to `main` but
  reaches testers only in the **next TestFlight build** (Noah's call); until then
  installed builds keep the old hardcoded chips, and any build degrades gracefully
  if the endpoint is ever unreachable (404 → local randomized set).

## 2026-06-24 — Foreign-aircraft metadata: kill "Unknown aircraft" (PR #65)

Field report: a caught Singapore Airlines A350 (SIA248 / `9V-SMH`) showed as
**"Unknown aircraft"** with a GA badge and +10 pts — even though the airline
("Singapore Airlines") resolved. Structural, not a one-off: in Bali / SE Asia
nearly all overhead traffic is foreign-registered, so almost every catch hit it.

- **Root cause:** the airline name resolves on-device from the callsign
  (`Airlines.swift`), but make/model came only from the backend
  `GET /v1/metadata`, which is **FAA-registry-only** and 404s for any non-US
  hex. Meanwhile adsb.lol already sends the ICAO typecode (`t`) and registration
  (`r`) in the same feed the backend polls — and the pipeline was dropping them.
- **Phase 1 — forward pass-through:** backend reads `t`/`r` → optional
  `typecode`/`registration` on `NormalizedAircraft` → `/v1/aircraft` → iOS
  `Aircraft`/`BackendAircraft` → `Catch` at catch time, feed preferred over the
  metadata endpoint (`Catch.preferredAirframeField`). The card/type/tier already
  re-derive from the stored typecode, so a foreign catch now shows the real
  model + WIDE + correct rarity at catch time. No SwiftData migration.
- **Phase 2 — heal existing catches:** gave `/v1/metadata` a global
  hex→(reg, typecode) source so existing "Unknown" Hangar catches self-correct
  on open (via the already-shipped `CatchBackfill`). Two non-destructive sources,
  both via a new `upsertRegistryFillMissing` (`coalesce(existing, incoming)` —
  never clobbers FAA's richer US data): a bulk **ADSB Exchange `basic-ac-db`**
  import (`ingest/mictronics.ts`, 615,656 airframes loaded to prod) + an
  opportunistic feed-enrich (`ingest/feedEnrich.ts`) that caches type/reg from
  each fresh position snapshot via a new `TileCache.onFreshSnapshot` hook. No
  Drizzle migration (the `registry.source` column was already a seam).
- **Backward-compatible for users on older app builds:** the wire is additive
  (the shipped `Decodable` ignores the new keys — pinned by a regression test),
  `/v1/metadata` shape unchanged (foreign hexes just return 200 instead of 404),
  no fields removed/retyped. Old builds even *gain* the heal via their existing
  `CatchBackfill`.
- **Shipped to prod:** PR #65 (CI green) merged; backend deployed to Fly.io
  (release v6, clean rolling deploy, health verified); forward fix + heal both
  verified live (incl. the exact reported airframe `9V-SMH` → "Airbus A350-900").
  Backend 182 tests; iOS `TailspotTests` green. Plan:
  `docs/plans/2026-06-23-001-fix-foreign-aircraft-metadata-plan.md`.
- **Remaining:** an iOS TestFlight build activates the catch-*time* fix for new
  catches (the heal for existing catches is already live for all users, no app
  update needed).

## 2026-06-21 — ADS-B source cutover: mock + OpenSky removed (PR #57)

Triggered by a field session in Bali where a real Citilink flight (CTV9661)
"failed to capture" and was identified as a "United Airlines B737" that doesn't
exist.

- **Root cause** (on-device replay `2026-06-21T02:14:32Z` + os_log): the app was
  in **MOCK** mode. A single tap on the debug source-row flipped Tailspot-API →
  MOCK, and once the wrench overlay was closed there was no indication you were
  seeing synthetic planes. The "United 737" was the `MockADSBSource`
  `UAL248`/`a3b15e` fixture verbatim (`BOEING 737-800 / United Airlines`). The
  fake catch saved to the Hangar **and queued for upload to the real backend**
  (`CatchUploader` had no mock guard). On the live source the real CTV9661 was
  correctly ingested (`shown=1`) but sat at bearing ~222–256° while the phone
  pointed heading 76° — off-screen behind the user.
- **Fix (per Noah: remove both, don't patch around them):**
  - **Mock source removed** — deleted `MockADSBSource.swift`, the `useMock`
    toggle, and the source-cycle UI. The replay harness covers offline testing.
  - **OpenSky removed** — deleted `OpenSkyClient.swift` and the silent
    backend→OpenSky failover (it hid backend problems mid-session). The shared
    error enum moved to `ADSBSourceError` in `ADSBSource.swift`. `ADSBManager`
    now has a single injectable `source` (`init(source:)`), no `useBackend`.
    `CatchBackfill` uses the backend client for metadata.
  - **Credential apparatus removed** — no `OPENSKY_*` in `Tailspot.xcconfig`,
    `Info.plist`, the secrets template, or `ci_post_clone.sh`. The shipped binary
    carries no extractable API secret beyond the optional PostHog key, ending the
    credential-leak surface (two prior leaks were both OpenSky).
- If the backend is unreachable, the app surfaces an error / empty sky instead of
  degrading to a sparser source — the intended trade for debugging clarity.
- Tests: full iOS suite green; removed the obsolete mock-integration test + the
  backend-toggle suite; swapped `OpenSkyClient.ClientError` → `ADSBSourceError`.
- **Follow-ups at the time:** delete the fake "United 737" catch from the Hangar
  (predates the `isMock` tag, untagged; may have hit the backend — check icao
  `a3b15e`); retire the OpenSky console credential once a cutover build reaches
  testers.

## 2026-06-21 — Trophies / achievements overhaul shipped (PR #56)

The Trophies tab rebuilt around a real **unlock moment**: `TrophyUnlockView` is a
full-screen "NEW TROPHY" celebration (cyan hex, glow + rotating ray-burst,
haptic, Reduce-Motion + VoiceOver paths) driven by `TrophyUnlockCenter` +
`UserDefaultsTrophyLedger` — the ledger records which awards have been *shown*,
so a newly-earned one is detected as a transition and fired exactly once
(commit-on-shown, seeds silently on first run so existing testers aren't flooded,
one-time "trophy case" recap on update). Fires `trophy_unlocked` /
`trophy_recap_shown` via the PostHog REST pipeline (`Analytics.swift`). The
roster is now **binary** — every achievement earned-or-not, no bronze→platinum
metals, no medals/badges split, no stat header; earned hexes render in a distinct
**cyan**. Count families split into **milestone chains** that reveal progressively
via `Achievement.prerequisite` (Centurion appears only after Catcher); two
unearned states — **visible** (real name + a quiet `62/100`) and **secret** (a
locked `???`). ~56 achievements incl. a reverse-geocoded `Catch.country` trophy
(Mr. Worldwide); 31 custom hex icons reviewable in a DEBUG `⚑ Icons` gallery.
Pure `Trophies.swift` + `TrophyBoard` filtering are unit-tested. **Deferred:**
scoring/points/rareness + medal-system rework (PLAN §9); Constellation/Quintet
stay secret-dormant until multi-catch; the catch-a-kind heuristic matcher wants
real-world tuning as catches land.

## 2026-06-17 — post-0.5.0: PostHog session replay fixed + decode fix shipped

**Post-0.5.0 maintenance release (same `MARKETING_VERSION` 0.5.0, build
auto-bumps — nothing user-visible).** Shipped on `main` via three PRs: #39
(visual-confirm decode fix), #41 (PostHog session replay, now working), #42
(manual-ship docs). Highlights of this session:

- **PostHog product events were never broken** — they flow via the SDK-free
  REST pipeline (`Analytics.swift`); "missing" events were just the Replay/
  Activity views filtering test-account devices. Confirmed live via the PostHog
  MCP.
- **Session replay now works** (`PostHogSessionReplay.swift`). Three fixes
  found by field-testing against live PostHog data: (a) **screenshot mode**, not
  wireframe — SwiftUI on iOS 26 renders blank in wireframe (posthog-ios#408);
  (b) the full-screen `.postHogMask()` on the root `CameraPreview` was blacking
  the WHOLE window (every other screen is a sheet over it) — removed, since the
  camera is a GPU surface screenshot mode can't read and renders black on its
  own; (c) `flushAt = 1` + `captureApplicationLifecycleEvents = true` fixed
  ~1-in-7 capture (short sessions never hit a flush trigger). Text unmasked
  (`maskAllTextInputs = false`) since Tailspot's text is non-sensitive game
  data; `config.debug` is DEBUG-only. **Diagnosis lesson:** prefer querying
  live PostHog (MCP) + an on-device experiment over chaining inference from
  forum posts — the "SDK bug" theory was wrong; it was our own mask + flush.
- **Decode fix (#39)** is dormant in Release (visual confirmation is
  `#if DEBUG` + off by default), so it changes nothing for testers — it's
  there for Noah's own dev builds and the visual-confirmation field re-record.

**0.5.0 is the release — backend becomes the default ADS-B source and the
Hangar is fully redesigned.** Shipped via PR #32 (the release PR — it grew
from "Sets redesign" to carry the whole 0.5.0: `feat/backend-default-failover`
was merged into it so `main` transitions `0.2.2 → 0.5.0` in one Xcode Cloud
build, no intermediate half-state to TestFlight). `MARKETING_VERSION` 0.5.0.

1. **Backend default-on with auto-failover (was `feat/backend-default-failover`).**
   `ADSBManager` now uses the Tailspot backend (`api.tailspot.app`, adsb.lol +
   MLAT) as the live source, auto-failing-over to OpenSky on backend trouble.
   Precision elevation-aware visibility (kills the MLAT firehose), podium color
   tokens. **The OpenSky secret was deliberately NOT rotated** — it's kept as
   the failover rung, so no existing tester is broken. Rotation is a future
   coordinated event (warn testers first), to happen only once adsb.lol is
   fully field-proven and OpenSky is dropped from the prod ladder. *(Superseded
   2026-06-21: OpenSky removed entirely.)*

2. **Hangar redesign (the bulk of PR #32), one card language across three tabs:**
   - **Sets** — completion-driven make/model families, ordered by % complete,
     cyan `CompletionRing` + "X of N variants"; tap a family → list of its
     models (count + most-recent) → tail cards → `CatchDetailView`. MECE
     coverage (GA props, Comac, Citation variants, …).
   - **Recent** — a chronological feed of the shared `TailCard` (photo · cyan
     callsign · airline · date · location). Tail lists lead with the **flight
     callsign**, not the N-registration; "Unknown operator" resolves/backfills
     from the callsign's ICAO prefix (`Airlines.swift`, offline).
   - **Trophies** — awards split into **MEDALS** (leveled, bronze→platinum,
     progress bar to next tier — goal-framed "→ SILVER 17/30", never "LOCKED")
     and **BADGES** (1-of-1 feats, earned/locked, no tier). 19 awards (6 new:
     Single Aisle, Frequent Flyer, Globetrotter, Set Master, Rare Hunter,
     Regular). Two-stat header ("N/14 MEDALS · M/5 BADGES").
   - Shell: segments switch via a **paged `TabView`** (kept alive, smooth);
     `TrophyView` caches each hex via `.drawingGroup()` (no blur shadow) — the
     fix for the trophies-tab compositing lag.

**Process learnings (now conventions):** (a) NEVER rebase an already-pushed
branch — merge main into the branch instead (squash-merge makes branch
history cosmetic). (b) **When iterating across branches, `git checkout` the
PR branch BEFORE editing** — editing on the throwaway `integration` branch
stranded commits off PR #32 repeatedly this session; recover via cherry-pick
or by re-pointing the tree to `integration` (the proven combination). (c)
Tests must not touch process-global state outside a single `.serialized`
owner suite (CI clones race). (d) Keychain APIs don't work in CI sim clones.
(e) Cross-file SwiftUI SourceKit errors ("Cannot find 'Catch'/'Brand'") are
cascade noise — `xcodebuild test` is the real check.

## 2026-06-11 — backend deployed + leaderboard live + field-driven visibility fix

**The backend is DEPLOYED and the social layer is live.** Two days of program
execution: `https://api.tailspot.app` (Fly.io `tailspot-api`, sjc; Postgres
`tailspot-db`; runbook `docs/backend-handoff.md` — every command verified on
the real deploy) serves positions (adsb.lol, MLAT incl.), merged metadata
(313,523 FAA tails + DOC 8643 + the WP 1.4b typecode map: 71% of US tails
resolve `source:"merged"` with clean names + rarity), anonymous identity,
catch ingestion, and the leaderboard. PRs #12–#19 landed; highlights:

1. **WP 1.7 leaderboard live (PR #16).** `TailspotAccountClient` (device
   token in Keychain — `AfterFirstUnlockThisDeviceOnly`, security-reviewed),
   handle claim wired to onboarding + Settings (409 → inline "taken"),
   `CatchUploader` backfills existing catches (`aircraft: null` → server
   verdict "unverifiable" — contract relaxed for this), real
   `LeaderboardScreen`. PublicHangarScreen REMOVED; NotificationsScreen
   reduced to one honest line (fake toggles deleted).

2. **Field-driven visibility fix (PR #17), the day's best story:** Noah
   photographed a contrail plane at Sea Ranch that never got a label.
   Replay analysis identified it as ANA179 (12.1 km cruise, slant 19.2 km,
   elevation 39.1°, bearing matching his camera within ~5°) — delivered by
   the backend, hidden by the 13 km visibility plateau. The curve gained a
   contrail segment (13 km @ 30° → 25 km @ 45°+, low-elevation half
   untouched); the photo+replay is the documented field datum in
   `ObservedAircraft.maxVisibleDistance` and `VisibilityContrailTests`.

3. **Visual confirmation camera half BUILT (PR #13, OPEN — held for Noah's
   device eyeball):** frame tap in CameraPreview (8 fps, portrait-rotated),
   `AirplaneDetector` (direct MLModel on a 640 px native-res crop around
   the predicted position), `VisualFixTracker` association, bracket
   snapping for the locked plane, 1 Hz ground-truth crop JPEGs to
   `Documents/replays/frames/` while recording. Feature-flagged: Debug ON,
   Release OFF until the field go/no-go. The combined build (this + all of
   main) is installed on Noah's phone.

4. **Observability (PR #19):** `Analytics.swift` — PostHog via plain REST
   `/batch/` (NO SDK per the no-deps rule), distinct_id = the account
   deviceId, no-op without `POSTHOG_API_KEY` (xcconfig→Info.plist, same
   flow as OpenSky creds). MetricKit subscriber logs + captures crash/hang
   headlines. AR-session events deferred until PR #13 merges (ContentView
   ownership). **Noah activation step:** create PostHog project "Tailspot",
   put `POSTHOG_API_KEY = phc_…` in `Tailspot.secrets.xcconfig`.

5. **Rarity divergences fixed (PR #18):** HUD tier now typecode-first via
   `resolveAROverlayRarity` (mirrors `Catch.resolvedRarity`); 24 of 47
   Sets-catalog entries were stale and got re-tiered, with an exhaustive
   consistency test pinning every entry to `AircraftTypes.json`.

6. **Also:** debug panel redesigned (PR #12: one OPENSKY→TAILSPOT→MOCK
   cycling source row, sections, artifacts deleted, collapsible aircraft
   list); ops runbook (PR #14); legal drafts (PR #15, OPEN — Noah must
   read; flags an OpenSky-as-fallback compliance loose end: recommendation
   is dropping OpenSky from the prod ladder after adsb.lol is field-proven).

**Process learnings (now conventions):** (a) NEVER rebase an already-pushed
branch — force-push is permission-blocked; merge main into the branch
instead (squash-merge makes branch history cosmetic). (b) Tests must not
touch process-global state (standard UserDefaults, statics) outside a
single `.serialized` owner suite — Swift Testing runs suites in parallel
and CI clones race where local runs pass. (c) Keychain APIs don't work in
CI simulator clones — probe availability and skip. (d) Don't run two
disk-heavy jobs (xcodebuild + model downloads) concurrently.

**Tests: iOS 379+ on `main`, backend 164+, all green.**

## 2026-06-10 — production v1 program: backend complete, IP scrub shipped, visual-confirmation spike

**The production v1 program (spec: `docs/superpowers/specs/2026-06-10-production-v1-program-design.md`)
went from approved to substantially executed in one day. Six PRs merged to
`main`; orchestration ran as Fable 5 designing/reviewing with Opus/Sonnet/Haiku
agents executing work packages in parallel worktrees.**

1. **Backend (Track 1) — server side COMPLETE, WP 1.1–1.5 merged.** `backend/`
   is Node 22 + TypeScript + Fastify + Drizzle, 152 hermetic tests (PGlite —
   in-process WASM Postgres, no Docker), own CI job (`backend-tests.yml`,
   path-filtered). Serves: `GET /v1/aircraft` (adsb.lol primary / OpenSky
   fallback behind a `PositionProvider` seam; 0.25° tile cache w/ single-flight
   + last-good fallback — note the review fix: the FETCH uses the expanded tile
   bounds, never the raw bbox); `GET /v1/metadata/{icao24}` (FAA registry +
   DOC 8643 merge, store-injection pattern); `POST /v1/devices` + handle claim
   + `POST /v1/catches` (server-resolved points, per-device idempotency,
   instrumented-never-enforced `validateCatch`) + `GET /v1/leaderboard`.
   Security review (Fable) fixed two real findings pre-merge: catchUuid
   idempotency was globally scoped (now composite `(device_id, catch_uuid)`,
   migration 0002) and `trustProxy` was unset (per-IP rate limit would have
   429'd globally behind Fly's proxy). NOT deployed yet — needs Noah's Fly.io
   account + hostname; WP 1.9 runbook still to write.

2. **IP scrub (Track 3) SHIPPED.** All Pokémon trademark references removed
   pre-beta: "POKÉDEX ENTRY"→"LOGBOOK ENTRY", "POKÉDEX-STYLE"→"SPOTTER SETS",
   `PokeCardView`→`CatchCardView` (file renamed), `PokePlane`→`CardPlane`,
   `PokeSet*`→`CardSet*`. 321 tests stayed green; zero `poke` grep hits.

3. **Visual confirmation (Track 2 Stage 2a) — pre-camera stack done on branch
   `feat/visual-confirmation-spike`** (NOT merged): YOLOX-Small COCO → CoreML
   INT8 (9.2 MB, Apache-2.0-clean via the Pixeltable fork; conversion pipeline
   + REPORT.md under `tools/visual-confirmation/`), Swift decode+NMS port
   (`AirplaneDetectionDecoder`, 18 tests), and `VisualFixTracker` (gated
   association + EMA-smoothed offset, 11 tests; branch suite = 350). KEY
   FINDING: COCO-pretrained detection dies under ~15–20 px, so the design
   (SWIFT-DESIGN.md) detects in a **640 px native-resolution crop centered on
   the ADS-B-predicted position** — recovering the ~6× apparent size lost to
   full-frame downscale. Remaining: camera frame tap, MLModel crop pipeline,
   bracket wiring, replay fields + 1 Hz crop JPEGs, then Noah's field session
   for the go/no-go.

4. **Process findings (need Noah):** (a) **`main` has NO branch protection** —
   no classic protection, no rulesets — despite CONTRIBUTING.md documenting an
   enforced Unit-tests gate from 2026-06-09. Restoring it is a repo-settings
   change the permission classifier blocks Claude from making; same for
   enabling repo auto-merge. (b) One merge (PR #7) went in while its
   final-commit checks were still registering (local verify was green; post-
   merge CI confirmed green). (c) A disk-full incident killed two agents
   mid-task (recovered, no loss); macOS later reclaimed purgeable space —
   118 GB free now.

5. **Pre-cutover requirement discovered in review (WP 1.4b, tracked):** the
   FAA ingest yields NO ICAO typecode (MASTER.txt doesn't carry it), so
   production metadata would serve raw ALL-CAPS names — a regression vs the
   bundled-FAA path (iOS naming keys on typecode). An MFR-MDL-code → ICAO
   designator enrichment must land before the WP 1.8 cutover.

**Tests: iOS 321 on `main` (350 on the spike branch); backend 152.**

## Current state (as of session ending 2026-06-11 [WP 1.7: leaderboard live, account client, catch upload pipeline — PR #16 open])

**WP 1.7 is complete on branch `feat/leaderboard-live` (PR #16, awaiting
security review + merge). Prior agent crashes left uncommitted work in the
worktree; this session verified, committed, and extended it.**

1. **Backend Part 1 (verified + committed):** `POST /v1/catches` now accepts
   `aircraft: null` for pre-WP-1.7 iOS catches that never recorded the
   aircraft position. Migration `0003_sticky_spyke.sql` drops `NOT NULL` from
   `aircraft_lat/lon/altitude_meters`. Verdict is `"unverifiable"` but catch
   is scored normally from icao24. `Catch.swift` gains optional `serverUuid` +
   `uploadedAt` (additive, lightweight migration). **164 backend tests green.**

2. **iOS Part 2 — `TailspotAccountClient.swift`:** `nonisolated struct`
   mirroring `TailspotBackendClient` conventions. `ensureRegistered()` →
   `POST /v1/devices`, token to **Keychain** via `KeychainStore`
   (`kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`),
   deviceId to UserDefaults. `claimHandle()` → `PUT /v1/devices/me/handle`,
   409 → typed `AccountError.handleTaken`. `uploadCatch()` → `POST /v1/catches`
   with `aircraft: null`. `leaderboard()` → `GET /v1/leaderboard`, bearer when
   available. Base URL injectable for tests.

3. **iOS Part 3 — `CatchUploader.swift`:** `@MainActor` class,
   `uploadPending(context:)` fetches `uploadedAt == nil` rows, assigns
   `serverUuid` lazily (once set, never regenerated — same UUID retries
   for server-side dedup), uploads sequentially; failure leaves row pending.
   `TailspotApp` hooks `scenePhase → .active` to fire it on every foreground
   transition. Per-catch immediate upload is a PLAN §9 follow-up.

4. **iOS Part 4 — UI:** `LeaderboardScreen` → live data (loading / error /
   empty states, pull-to-refresh, podium for top 3, highlighted "me" row
   works handle-less with a "claim a handle" hint), `ComingSoonBanner` removed.
   `PublicHangarScreen` + its `NavigationLink` removed (backend not ready).
   `NotificationsScreen` → one honest "coming after launch" info section; 9
   fake `@AppStorage` toggles removed. Onboarding step 3 and Settings handle
   field both call `claimHandle` on the backend; 409 → inline "taken" error;
   non-fatal network failures persist locally and continue.

5. **iOS Part 5 — tests:** 28 new Swift Testing tests. `KeychainStoreTests`
   (save/load/overwrite/delete/multi-account isolation). DTO decode fixtures
   for `UploadCatchResponse` (fresh + duplicate), `LeaderboardEntry`,
   `LeaderboardResponse` (with/without me, empty), `UploadCatchRequest`
   encoding (aircraft key present as JSON null). `CatchUploaderTests` via
   injected `FakeUploadClient` (success/failure/duplicate/partial/registration-
   abort/uuid-stability). `CatchMigrationAdditivityTests` (new fields nil by
   default, round-trip persists). **349 iOS tests, 0 failures** (was 321).
   **164 backend tests, 0 failures** (unchanged).

**Security review required before merge (noted in PR #16):** verify
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` is correct for an
anonymous per-device credential (it is: survives restarts, doesn't migrate
to new devices via iCloud Keychain backup), and that bearer tokens only
travel over HTTPS (the default base URL is `https://api.tailspot.app`).

**Known gap carried from prior agent work:** `SettingsScreen.saveHandle()`
is called on `onSubmit` (Return key). A "Save" button or debounce would be
friendlier UX — this is a PLAN §9 polish item.

**`MARKETING_VERSION` stays 0.2.2** (no new user-visible surface shipped to
TestFlight yet — this PR targets review + merge, then a TestFlight build).

**Next up:** WP 1.4b FAA typecode enrichment (pre-cutover requirement —
see PLAN §9), then WP 1.8 cutover + OpenSky secret rotation (warn testers
first), WP 1.9 Fly.io deploy runbook (needs Noah's account/hostname).
Camera half of the visual-confirmation spike (`feat/visual-confirmation-spike`)
is parked until the cutover sequence completes.

## 2026-06-09 — activity-based rarity tiering + bizjet/regional type fix

**Re-tiered rarity by sky presence instead of curated spotter-interest, and
finished moving rarity onto the typecode-driven path (the last derived property
still using OpenSky free-text).** Driven by a user observation: a 737 MAX was
`uncommon` purely for being new (it's one of the most-seen jets), while a Phenom
300 was `common` despite being a rarely-airborne bizjet. The fix tiers by "how
many of a type are airborne at any given moment" — using global presence, not
local hub frequency, so a 747 stays special even under SFO/OAK. Spec +
implementation plan: `docs/superpowers/specs/2026-06-08-activity-rarity-design.md`,
`docs/superpowers/plans/2026-06-08-activity-rarity.md`.

1. **Typecode-driven rarity (Approach B).** `tools/generate-aircraft-types.py`
   gained `RARITY_OVERRIDES` + `aircraft_rarity()` and emits a per-typecode
   `rarity` in `AircraftTypes.json` (category default keyed on DOC 8643
   description/engine/WTC, plus a curated override table). `AircraftNaming.rarity(
   forTypecode:)` reads it, mirroring `aircraftType(forTypecode:)`. The regen diff
   is rarity-only (2612 insertions, 0 deletions — the naming audit's make/model are
   untouched). Distribution: common 2235, uncommon 340, rare 27, epic 8,
   legendary 2.

2. **`Catch.resolvedRarity` now derives live and DROPS the stored snapshot** —
   typecode → re-tiered string classifier, ignoring the stored `rarity` string.
   This is the **deliberate exception to the frozen-moment rule** (`resolvedType`
   still keeps its stored middle step): rarity floats with the table so re-tiering
   **corrects prior catches on read**, no migration. The stored `rarity` is kept
   only as an as-caught audit value. Verified every caught-data display site reads
   `resolvedRarity` (via `HangarRow.rarity` → `mostRecent.resolvedRarity` and
   `PokePlane(catchRecord:)` → `c.resolvedRarity`), so the Hangar/detail/card/
   reveal/points surfaces all show the new tier — not the stale stored one.

3. **Tier moves (user-visible):** 737 MAX `uncommon→common`; light/mid bizjets
   (Phenom, Citation, Learjet, Challenger, Falcon) `common→uncommon`; workhorse
   widebodies (A330, 767, 787, 777, A350) → `uncommon` (a step below the
   narrowbody wall, but far from rare); scarce widebodies (747, A340, MD-11) +
   heavy bizjets (G650, Global) → `rare`; super-heavy/strategic (A380, 747-8,
   B-52, C-5) → `epic`; icons (Air Force One, SR-71, B-2, U-2) → `legendary`.
   Rotorcraft → `uncommon`. The string `AircraftClassifier` was re-tiered to match
   and is now only the no-typecode fallback. Explainer (`RarityReferenceScreen`)
   reworded: "Ranked by how much each type actually flies."

4. **Bizjet + regional type-classification fix (2026-06-09 follow-on).** Root
   cause found via systematic debugging: `aircraft_type()`'s jet-fallback
   (`Jet+WTC M → narrow`, `Jet+WTC L → ga`) has no signal for non-airliner jets,
   so the whole tail relied on the hand-maintained `BIZ`/`MIL` exact-match sets —
   and ~50 bizjets + ~12 regional jets were missing, landing in narrow/ga at
   `common`. Expanded `BIZ` (Gulfstream G300–G800, Global 5000/7500/Express,
   Citation VII/Bravo/1SP/2SP, Falcon 10/20/50/6X, Learjet 23–28/70, Embraer
   Legacy/Praetor, Hawker 125/4000, Beechjet 400, HondaJet, Cirrus Vision,
   Eclipse 500, + classic JetStar/Sabreliner/Westwind/Corvette/Hansa/Jet
   Commander) and added a `REGIONAL` exact-match set (BAe 146, Avro RJ, Fokker
   70/100/F28, Dornier 328JET, An-148/158). Each verified against its DOC 8643
   `ModelFullName`. **Correct side effect:** the newly-`biz` airframes pick up the
   biz default rarity → `uncommon` (were wrongly `common`); flagship ULR
   Gulfstreams G600/G700/G800 overridden → `rare`. Eclipse 500 VLJ reclassified
   `ga→biz`. Distribution: narrow 223→176, biz 39→86, regional 40→52. Display
   path already correct (`HangarRow.aircraftType` → `resolvedType` → typecode).
   **The ~110 military jets (F-16/F-35/MiG/Su/etc.) were deliberately left
   mislabeled** — MLAT-excluded on OpenSky free tier so they almost never surface
   in-app; fixing them is low-ROI and would need a make/model heuristic (PLAN §9).

5. **Two known rarity divergences (parked, not bugs):** (a) `ContentView` line
   ~1735's live AR-overlay tier uses `AircraftClassifier.classify(...)` directly
   (string path), bypassing the typecode even when known — small divergence now
   that the string rules match the table, but the pre-catch HUD tier can differ
   from the post-catch tier for an airframe where string≠typecode. (b)
   `SetsScreen`'s `entry.rarity` is static set-catalog metadata (`Sets.swift`),
   NOT re-tiered to the activity model — the Sets browser may show a slot's old
   curated tier. Both are PLAN.md §9 follow-ups.

**Tests: 314 → 321, 0 failures** (verified green on iPhone 17 sim). New
`RarityResolutionTests` (typecode→tier for every bucket + a re-rank-on-read proof:
a Catch with a stale `.uncommon` snapshot but typecode `B38M` resolves to
`.common`) and `bizjetRarityAfterTypeFix`; new `mistypedBizjets_nowBiz` /
`mistypedRegionals_nowRegional` type suites. `GameSystemTests` / `CatchTests` /
`TrophiesTests` assertions updated for the new tiers (787/A350 rare→uncommon, MAX
uncommon→common; an `explicitRarity*` test rewritten to document that explicit
rarity is now stored-but-not-resolved).

**`MARKETING_VERSION` stays 0.2.2** (build-only bump). Per the version-bump
preference, this re-tier is a tuning of an existing system, not a new surface, so
it ships as a routine build for faster TestFlight approval. **Release note for
testers: existing catches get re-categorized — both point totals AND type
grouping.** Tiers shift (a MAX drops 25→10; a Phenom rises 10→25; a 787 drops
100→25), and the bizjet/regional type fix moves aircraft between Hangar sections
(a Citation jumps NARROW→BIZ; a BAe 146 → REGIONAL) and shifts type-keyed counts.
All expected, not a bug. Bump to 0.3.0 instead if you want testers to notice in
the version string.

## 2026-06-08 — field-fix ship: naming audit + visibility hysteresis (v0.2.2)

**Release-coordination round: bundled two field-driven fix streams that had been
sitting unshipped onto `main`, bumped to `MARKETING_VERSION` 0.2.2, and pushed for
TestFlight + `bin/deploy` to Noah's iPhone.** Both are tunings of existing
chokepoints — no new architecture. This session ran as the integrator across
several parallel work sessions: each session committed its own work (the
hysteresis stream landed on `fix/visibility-hysteresis-roll-readout`, the naming
audit was already on `main` from a prior commit), and this round merged, version-
bumped, doc-updated, and shipped once the working tree was clean.

1. **Aircraft-naming audit (was "in flight" last round, now shipped).** Commit
   `4430c39` fixes 57 DOC 8643 name mis-picks — military / foreign-licensee /
   converter / doubled strings → the recognizable civil name (e.g. H25B → Hawker
   800XP, GA6C → Gulfstream G600), each grounded in a real DOC 8643 / FAA row via
   the generator's `OVERRIDES` table. Files: `tools/generate-aircraft-types.py`,
   `AircraftTypes.json`, `AircraftNamingTests`, `GameSystemTests`. Known
   type-classification follow-up — several bizjets still typed `narrow`/`ga` — stays
   parked in PLAN.md §9 (couple it to the activity-rarity work; it changes rarity).

2. **Visibility hysteresis (AR bracket de-flicker).** A Schmitt trigger on the
   visibility distance cap: a plane already shown last frame keeps a wider cap so it
   doesn't blink off when it hovers right at the boundary (and drop the lock). New
   `ObservedAircraft.visibilityHysteresisFactor = 1.2` (~20% outer band) +
   `wasShownLastFrame` flag, applied via the shared `nonisolated
   applyVisibilityHysteresis(_:previouslyShown:)` helper. Threaded through BOTH the
   live path (`ADSBManager.reAnnotate`, carried in private `shownIcaos`) and the
   offline `ReplayAnalyzer` (carried across ticks) so the two can't drift — same
   "one chokepoint, both paths" discipline as the pinhole round. Field report
   2026-06-08: ASA733 oscillated False→True→False across consecutive ticks at the
   ~9 km cap (±0.1–1.1 km swing); the 1.2 band absorbs it while still dropping
   planes that genuinely recede. New plane must clear the *inner* cap to appear.

3. **Gravity-roll debug readout (`ContentView`).** A debug-overlay readout of the
   gravity-derived roll (behind the debug wrench), to eyeball the pinhole camera
   basis in the field. Debug-only; no production-surface change.

**Tests: 307 → 314, 0 failures** (verified green on iPhone 17 sim before push). New
`VisibilityHysteresisTests` (5: appear/stay/drop state machine end-to-end + helper
stamps `wasShownLastFrame` from the prior shown set).

**`MARKETING_VERSION` 0.2.1 → 0.2.2** (user-visible: recognizable aircraft names +
AR labels stop blinking at the distance edge).

## 2026-06-08 — 3D pinhole projection for AR label placement (v0.2.1)

**3D pinhole projection landed; device-verified by Noah; on `main` as
`MARKETING_VERSION` 0.2.1.** Replaces the separable tan projection in
`Geo.screenPosition` — which treated screen-x (from bearing delta) and screen-y
(from elevation delta) as independent — with a proper pinhole camera that couples
azimuth and elevation and honors device **roll**. This fixes the documented
systematic label offset (the "~1/cos(camElev) horizontal exaggeration", ~25% at
40° camera elevation) that was PLAN §9 #3's "cheaper partial step". The random
component (compass wobble) is untouched — that's the later Vision/ML half of #3.
Spec: `docs/superpowers/specs/2026-06-08-3d-pinhole-projection-design.md`.

Architecture principle: **all AR placement funnels through one chokepoint
(`Geo.screenPosition`), so the fix reaches the live overlay, lock-on, tap-to-ID,
multi-catch capture detection, and offline `ReplayAnalyzer` at once.** The camera
orientation is derived from the **gravity vector + heading** (consistent with the
gravity-based `cameraElevationDeg`; never the gimbal-flaky Euler roll).

1. **Pinhole core (`Geo.swift`).** New `Geo.CameraBasis` (forward/right/up world
   ENU unit vectors via `SIMD3<Double>`), two builders — `cameraBasis(headingDeg:
   cameraElevationDeg:rollDeg:)` and `cameraBasis(gravityX:Y:Z:headingDeg:)` (derives
   camEl + roll from gravity, delegates) — plus `rollDeg(gravity:)` and the pinhole
   `screenPosition(...basis...)`. The old scalar `screenPosition(...phoneHeadingDeg:
   cameraElevationDeg:rollDeg:...)` now builds a basis and delegates, so it gains the
   coupling fix + a `rollDeg` param while the existing `GeoTests`/`ClosestTargetTests`
   invariant net stays green unchanged (the regression proof that the common case
   didn't move). Builds for arm64 device.

2. **Roll threaded through every consumer.** `ObservedAircraft.screenPosition`
   gains a `CameraBasis` overload (built once per frame, then 3 dot products per
   plane); `closestTargetIcao24`/`icaosInZone` take `rollDeg` and build the basis
   once so lock-zone geometry matches label placement; `ContentView` builds the
   basis from the live gravity vector each frame and forwards roll to `handleTap`;
   `ReplayAnalyzer` derives roll from the recorded gravity vector when present, else
   falls back to roll = 0.

3. **Replay format additions (additive/optional, the `zoomFactor` pattern).**
   `SensorSnapshot` gains `gravityX/Y/Z: Double?` (lets future recordings
   reconstruct the exact live basis); `TapPin` gains `x/y: Double?` (pixel-exact
   tap ground truth for projection + the future visual-confirmation work).
   Synthesized `Codable` omits nil, so pre-existing recordings decode unchanged.
   `recordReplayTick` records gravity; `recordTapPin(tapPoint:)` records the tap.

4. **Verification.** Correctness is proved by analytic unit tests (basis-builder
   absolute correctness vs known poses; self-checking coupling identities —
   level-x == old separable x, level-y == old-y/cos(dB); the 302.16px
   horizontal-compression anchor; gravity-roll sign). No strong *offline* ground
   truth exists (committed `replays/*.jsonl` have no tap-pins), so the on-device
   eyeball was the acceptance gate — **passed** (roll glues correctly, overhead +
   corner planes sane). Future pin-protocol recordings now carry gravity + tap-xy
   for pixel-exact replay validation.

**Tests: 287 → 307, 0 failures.** New `CameraBasisTests` (16) + integration tests
in `ReplayAnalyzerTests` (roll plumbing) and `ReplayRecorderTests` (gravity +
tap-location round-trip, nil back-compat).

**`MARKETING_VERSION` 0.2.0 → 0.2.1** (user-visible AR accuracy: labels track the
real plane far better at elevation and under roll).

## 2026-06-07 — Aircraft-identity overhaul: classification, FAA fallback (v0.2.0)

**Shipping as TestFlight v0.2.0.** Built on the 2026-06-06 naming/catch-detail
work (ICAO DOC 8643 table, `AircraftNaming`, Catch schema +5 fields, `CatchDetailView`
AIRFRAME panel + delete). Field testing and a full data audit exposed a second
layer of problems: the DOC 8643 table had messy manufacturer strings, `AircraftType`
classification was broken for rotorcraft and GA, OpenSky 404s for US aircraft
left entire class of airframes unresolved, and the replay recorder was silently
recording only the filtered-visible subset (defeating the ReplayAnalyzer when
visibility filtered everything out). All fixed. Architecture principle established:
**every derived property (canonical name + aircraft type) resolves from the ICAO
typecode through authoritative reference data — DOC 8643 for names, DOC 8643
description/engine/wake for type — never from OpenSky's free-text fields; a
collection-wide background backfill (`CatchBackfill`) ensures old catches carry
a typecode.** Key files: `AircraftNaming.swift`, `CatchBackfill.swift`,
`IcaoRegistry.swift`, `FAARegistry.swift`, `ReverseGeocode.swift`; bundled
resources `AircraftTypes.json`, `faa-aircraft.bin`, `faa-models.json`; generators
`tools/generate-aircraft-types.py`, `tools/generate-faa-registry.py`; reference
data `tools/data/faa_aircraft_characteristics.xlsx`.

1. **Canonical-manufacturer normalization + FAA cross-check in the generator.**
   `tools/generate-aircraft-types.py` now normalizes messy OpenSky/DOC 8643 make
   strings to clean brand names ("Gulfstream Aerospace"→"Gulfstream",
   "Canadair"→"Bombardier"), strips doubled-brand model prefixes, and cross-checks
   ~5 military/conversion mis-picks against the committed FAA Aircraft
   Characteristics Database (`tools/data/faa_aircraft_characteristics.xlsx`). FAA
   wingspan/length data carried into ~92 entries as bonus metadata. `OVERRIDES`
   table extended accordingly; regeneration is idempotent.

2. **Airbus engine-variant collapse + Boeing 737 MAX short-codes in
   `AircraftNaming.cleanedModel`.** Engine-suffix variants collapse to family
   names ("A380-842"→"A380-800", "A321-271NX"→"A321neo"). Bare OpenSky model
   strings "737-8" / "737-9" (no typecode, no suffix) collapse to "737 MAX 8" /
   "737 MAX 9" — converging the no-typecode catch path with the typecode path.
   "737-800" NG stays distinct. Convergence pinned by parameterized tests in
   `AircraftNamingTests`.

3. **`AircraftType` classified from the typecode via DOC 8643 authoritative data.**
   `AircraftTypes.json` now carries a `type` field per entry (derived from
   DOC 8643 description + engine + wake categories). `Catch.resolvedType` reads it
   via `IcaoRegistry`. This fixes the core misclassification: helicopters (R44,
   EC35) and light GA (Cessna 172) were landing in `narrow` because the string
   classifier had no rotorcraft awareness and defaulted unknowns to `narrow`. New
   default is `.ga`; the string classifier (no-typecode fallback only) gained
   helicopter awareness. Type distribution across 2,612 entries: ga 2227,
   narrow 223, wide 61, regional 40, biz 39, mil 22. `AircraftTypeResolutionTests`
   pins every type bucket with representative icao24s.

4. **Collection-wide typecode backfill (`CatchBackfill.swift`).** On Hangar open,
   `CatchBackfill.backfillIfNeeded(in:)` fetches a typecode for every catch
   missing one (one OpenSky call per icao24, cached, fill-only-if-nil, runs in a
   background Task). Ensures the entire collection resolves through the clean table,
   not just newly caught planes. `CatchBackfillTests` covers the fill/skip
   semantics and the 404-fallback path.

5. **Sets model list sorts alphabetically** (was tail-count descending). Unknown
   bucket still forced to last. Fixes the jarring reorder on each catch.

6. **Replay recorder fix.** `ReplayRecorder.recordReplayTick` was silently recording
   only the visibility-filtered subset (`adsb.observed` post-filter), so when the
   filter rejected everything (a contrail cruising past the distance cap) the JSONL
   tick carried zero aircraft — defeating the ReplayAnalyzer's purpose. Now records
   the full annotated set before filtering. Found while diagnosing a contrail that
   was filtered as "no aircraft in range" and produced an empty replay.

7. **FAA-registry fallback for US aircraft OpenSky 404s (`IcaoRegistry.swift`,
   `FAARegistry.swift`).** US icao24↔N-number is a deterministic bit-level
   encoding; a bundled FAA snapshot (313,376 US aircraft, ~3.5 MB, binary-searched
   via `faa-aircraft.bin` + model table `faa-models.json`, generated by
   `tools/generate-faa-registry.py` from the public FAA Civil Aircraft Registry)
   supplies make/model/type when OpenSky has no record. Verified: Cirrus SR20
   (a9eefa), Embraer E175 (a8d71c), Pilatus PC-12 (a00965) recover; foreign tails
   (Korean 71c575) correctly stay unknown. Community aggregators (hexdb.io, adsbdb)
   404 the same airframes — shared OpenSky lineage, so they don't help. FAA fallback
   is wired into `CatchBackfill` as the OpenSky-404 path. `FAARegistryTests` and
   `IcaoRegistryTests` pin the round-trip encoding + lookup.

8. **ADS-B metadata sources research doc.** `docs/superpowers/research/2026-06-07-adsb-metadata-sources.md`
   documents when/how to move off OpenSky for metadata. Key findings: the baked
   single credential makes the 4,000/day quota a global bucket (exhausts at ~4
   simultaneous spotters); OpenSky terms are research-only (commercial use
   prohibited); adsb.lol (ODbL) is the one MLAT source whose license permits a
   distributed app; the planned backend is the keystone next step (fixes credential
   exhaustion + MLAT licensing + stale bundle at once). **NOT being built now —
   deferred to the backend round.** See the research doc for provider comparison
   table and decision matrix.

**Tests: 244 → 287, 0 failures.** New suites: `AircraftNamingTests` (extended),
`AircraftTypeResolutionTests`, `CatchBackfillTests`, `IcaoRegistryTests`,
`FAARegistryTests`, `ReverseGeocodeTests` (extended).

**`MARKETING_VERSION` 0.1.4 → 0.2.0** (major user-visible surface: standardized
aircraft identity + authoritative classification + catch-detail overhaul).

## 2026-06-06 — Naming standardization + catch detail upgrades (v0.1.4)

**Shipping as TestFlight v0.1.4.** Four user-reported problems drove
this round: (1) aircraft names were inconsistent — OpenSky raw strings
like "THE BOEING COMPANY" and customer-code variants like "737-8H4"
made sets look wrong and section headers untrustworthy; (2) Hangar sets
grouped by airline ended up with duplicates because the same type
appeared under multiple raw name variants; (3) the Unknown bucket sorted
to the **top** of the grouped list rather than the bottom; (4) the
Catch detail was missing useful information — ALT/SPD always blank, no
location name, no registration or ICAO typecode, and no way to delete a
row. Full spec: `docs/superpowers/specs/2026-06-06-plane-naming-catch-detail-design.md`.

1. **ICAO DOC 8643 table + generator.** `tools/generate-aircraft-types.py`
   fetches the official ICAO designator endpoint
   (`https://doc8643.icao.int/external/aircrafttypes`, 7,260 rows),
   reduces to one canonical (make, model) per designator (2,612 entries),
   and writes `ios/Tailspot/Tailspot/AircraftTypes.json` as a bundled
   resource. Reduction rules: most-frequent manufacturer per designator,
   shortest model string, title-case polish + Airbus hyphen fix. ~50
   human-reviewed `OVERRIDES` correct the handful of cases where
   "shortest name" picks a military designation (e.g., E145 → "C-99"
   without an override). **Full table, no corridor subset** — Noah
   explicitly chose full ICAO coverage over a US/EU cut-down. Licensing:
   factual aeronautical data; ICAO's pre-release terms pass; FAA JO
   7360.1 is the noted public-domain fallback if ICAO terms ever become
   an issue. Regeneration workflow documented in the script docstring;
   `--input` flag allows clean diffs against a saved source file.

2. **`AircraftNaming` — read-time canonical resolution.**
   `AircraftNaming.canonical(typecode:manufacturer:model:) -> CanonicalName`
   is the single entry point: typecode lookup in the bundled table wins
   outright; fallback applies string-cleanup rules (Boeing customer-code
   collapse `737-8H4` → `737-800`, idempotent on already-clean strings;
   make title-casing with aviation-specific exceptions; make-in-model
   dedupe). Architecture: raw OpenSky strings remain stored in SwiftData
   — canonicalization is read-time and pure, so classifier rule
   improvements apply retroactively to every existing catch without a
   migration. `AircraftNamingTests` sweeps the entire 2,612-entry bundled
   table for structural integrity plus the Boeing customer-code fallback
   suite (13 parameterized argument sets → 13 case executions).

3. **Sets + grouping fixes.** `HangarGrouping.key(.aircraftType)` now
   keys on the canonical `displayName` rather than the raw OpenSky model
   string — customer-code variants collapse across airlines, so UA and
   AA 737-800s share a section. `modelGroups` uses a sort key that pins
   the Unknown bucket to last position (was first). `PokeSets.matches`
   changed from intersection to UNION (raw OR canonical) — set membership
   only gains from canonicalization. `SetDetailView` and
   `ModelSlotDetailView` dropped their inline re-casing hacks (now
   redundant).

4. **`Catch` schema +5 optional fields** (lightweight migration):
   `registration`, `typecode`, `altitudeMeters`, `velocityMps`,
   `placeName`. All optional with nil defaults so existing rows migrate
   without disruption. `performCatch` populates them at save time
   (metadata.registration + metadata.typecodeIcao from `AircraftMetadata`;
   altitude + velocity from `ObservedAircraft`; placeName via a
   post-save fire-and-forget reverse-geocode).

5. **`ReverseGeocode` (new file).** `MKReverseGeocodingRequest` is the
   implementation — `CLGeocoder` is `API_DEPRECATED` at iOS 26 in the
   SDK headers, forcing the switch. **Gotcha:** `MKAddressRepresentations`
   (the MapKit successor's address model) has NO `administrativeArea`
   field, unlike `CLPlacemark`. The has-city path uses Apple's
   `cityWithContext` property (locale-aware, e.g., "Berkeley, CA" or
   "Toulouse, Occitanie") rather than assembling city + state manually.
   `ReverseGeocodeTests` verifies every placemark shape (city-only,
   country-only, city + country, nil result).

6. **`CatchDetailView` upgrades.** New place line (geocoded name if
   present, fallback to lat/lon coords). New AIRFRAME panel (REG / ICAO /
   TYPE). Red trash delete pill → confirmation alert → deletes the
   SwiftData row AND its photo file. **Backfill on open:** `CatchDetailView`
   may fill nil-only airframe fields (registration, typecode, manufacturer,
   model, placeName, operatorName) by re-fetching metadata — never
   overwrites a stored value, never touches moment-data. See "Hangar
   collection" section for the amended read-only-snapshot invariant.
   `ModelSlotDetailView` tail rows now prefer registration over hex ICAO
   when available. `HangarRecentView.performDelete` gained an
   orphaned-JPEG cleanup that the row-delete path was previously missing.

7. **`PokePlane` fixes.** Shared `altText(fromMeters:)` / `speedText(fromMps:)`
   helpers centralize unit formatting. `PokePlane.init(catchRecord:)`
   reads persisted `altitudeMeters` / `velocityMps` from the Catch row
   (previously always nil because the fields didn't exist yet — this was
   the "ALT/SPD always blank" bug). Canonical model names feed the PokeCard
   hero so cards now show "Boeing 737-800" instead of "737-8H4 (CFMI)".

**Tests: 213 → 244** (256 case executions). 30 net-new named tests:
`AircraftNamingTests` + `ReverseGeocodeTests` (new suites) + extensions
to `CatchTests`, `HangarGroupingTests`, `ADSBManagerTests`.

**`MARKETING_VERSION` 0.1.3 → 0.1.4.**

**Pending at session end:** device deploy + Noah's field-verification
checklist (canonical names on-screen, place names in catch detail, delete
flow) + merge to main. Device was unavailable for re-pair during this
session; the feature branch `feature/naming-catch-detail` is fully
tested (244/244 pass) and ready to merge when Noah re-pairs.

## 2026-06-06 — AR tracking overhaul: recall, elevation, ground-truth visibility (v0.1.3)

**Shipping as TestFlight v0.1.3.** The arc of this multi-day round: Noah
reported planes "identifying / locking on less reliably" + "labels far
off." Systematic diagnosis (git archaeology + offline replay analysis +
field recordings) found and fixed four distinct problems:

1. **Recall regression — the 2026-05-26 visibility triple-tightening.**
   20 km cap + 3° floor + 60 s freshness deleted ~73% of historically-
   visible planes (replayed against a real session). The 60 s freshness
   also interacted with 429 backoff (poll gap up to 120 s) to age out
   EVERY plane at once — the "no planes at all, restart fixes it"
   mechanism. Freshness now 150 s and **backoff-aware** (allowance grows
   by how overdue polling is; see `reAnnotate`'s `effectiveMaxAge`).

2. **Camera-elevation gimbal lock.** `90 − CMAttitude.pitch` breaks at
   the upright-portrait pose: pitch is Euler-bounded at ±90°, so tilting
   the camera below the horizon made pitch *reflect* (roll flips ±180°)
   and elevation went the wrong way — labels slid DOWN as you tilted
   down. Confirmed in a field replay (pitch peaked ~89° and bounced).
   Fixed: `cameraElevationDeg = asin(gravity.z)` — continuous through
   the horizon, roll-invariant, singularity-free. `MotionManagerTests`
   pins anchor poses + through-horizon monotonicity.

3. **Precision — ghost labels.** Solved by **the pin protocol**, the
   methodology discovery of this round: while recording a replay, the
   user tap-pins each plane they can ACTUALLY see; pins land in the
   JSONL with callsigns, so every recording becomes labeled ground
   truth. 4 sessions / 21 labeled planes produced a decisive split:
   every confirmed sighting was an airliner ≤ 8.3 km; ghosts included
   an 11 km/17.4° 737 in daylight and a 4.8 km/8° Cessna. Naked-eye
   spotting is a single-digit-km activity. The filter is now:
   - `maxVisibleDistance(forElevationDeg:)` — 4.5 km at the 1° floor
     ramping to a 13 km plateau at 30° (plateau kept for near-overhead
     cruise/contrail traffic, which no ghost observation contradicts);
   - `Aircraft.isLikelySmallAirframe` (US registration callsign pattern
     `N`+digit) **halves the cap** — GA airframes subtend ~⅓ of an
     airliner at the same distance. Separates all 21 ground-truth
     planes correctly; `ADSBManagerTests` pins every confirmed sighting
     and ghost class as regression tests. Don't re-tune without new
     pin-protocol data.

4. **`VisibilityDiagnostic` funnel + TEMP on-screen readout.** Per-tick
   counts (`fetched → onGround → stale → lowElev → far → shown`) via
   os_log + an always-visible readout strip in ContentView showing
   `air N · shown M · el E° · …` plus `ANON` / API-limit flags.
   **Deliberately ships in 0.1.3** (Release has no debug wrench;
   testers become sensors and can report the numbers). Remove after
   the TestFlight round validates the re-tune.

Also: `AspectFillTransform` marked `nonisolated` (cleared the four
Swift 6 MainActor warnings from Build 21 — would be hard errors under
Swift 6 language mode); mock templates retuned so couch-testing shows
4 visible planes + 1 deliberately-filtered far one.

**Known limitation (next round's work):** horizontal label offset.
Field-quantified: urban compass wobbles ±20° within seconds (one 165°
jump in 1 s) while CL claims ±10°, and the separable (dB,dE) projection
exaggerates horizontal offsets by ~1/cos(camElev) at high pitch (~25%
at 40°). The fix ladder: CV bracket-snap (PLAN §9 Pending #3, the real
answer) and/or proper 3D rotation projection in `Geo.screenPosition`.

**Tests: 213 pass.** `MARKETING_VERSION` 0.1.2 → 0.1.3. The replay
pull command (`xcrun devicectl device copy from … Documents/replays`)
plus offline python analysis of the JSONL was the workhorse instrument
all round — see Replay recorder section.

## 2026-05-29 — Typography + onboarding shipped (v0.1.2)

**Shipping as TestFlight v0.1.2.** Second feature drop today. The
2026-05-27 "first-tester feedback" work that had been sitting in a
local stash on Noah's machine now lands on main. Four UX fixes:

1. **"Reticles" copy dropped.** Two user-visible strings used the
   word (OnboardingFlow permissions step + HangarView empty state).
   Replaced with plainer language ("labels match the plane in view",
   "aim at a plane, then tap to catch it").

2. **Aviation typography — SF Pro + B612 Mono.** SF Pro stays for
   body/UI text (iOS-native); monospace swaps from SF Mono to
   **B612 Mono** (Airbus's open-source cockpit MFD font, SIL OFL 1.1).
   This is where the aviation feel hits hardest — callsigns, ICAO
   codes, headings, badge labels, wordmark. Files at
   `ios/Tailspot/Tailspot/B612Mono-{Regular,Bold,Italic,BoldItalic}.ttf`
   (~530KB total), registered in Info.plist via `UIAppFonts`. All
   137 ad-hoc `.system(... design: .monospaced)` callsites swept to
   `Brand.Font.mono(size:weight:italic:)` (new helper). B612 Mono
   ships in Regular + Bold only; SwiftUI weight requests map
   regular/medium → Regular, semibold/bold/heavy/black → Bold.
   `Brand.Font.wordmark` / `hudCallsign` / `hudData` retained as
   thin aliases over the helper. Process note: the perl sweep
   initially used `[^,]+?` which over-matched across `.system(...)`
   boundaries (regex spanned past `)` and ate `design: .monospaced`
   from a sibling callsite); reverted and re-ran with `[^,)]+?`.
   Document the safer form if doing any similar sweep again.

3. **Permission prompts moved into onboarding step 2.** Previously
   iOS surfaced the camera + location alerts at the end of
   onboarding when ContentView mounted — testers found the gap
   confusing. Now `OnboardingFlow.advance()` triggers
   `requestSystemPermissions()` when leaving the Permissions step,
   firing `AVCaptureDevice.requestAccess(for: .video)` plus
   `LocationManager.requestPermissionAndStart()` via a transient
   `@StateObject` LocationManager. CMMotion needs no prompt and
   stays informational on the row. ContentView still creates its
   own LocationManager later; iOS just doesn't re-prompt because
   auth state is already decided.

4. **Figure-8 calibration step removed from onboarding.** Awkward
   and rarely needed at launch. `totalSteps` dropped to 3 (Welcome
   → Permissions → Handle). The compass-warning badge in the AR
   view still opens `CompassCalibrationSheet` (with the figure-8
   animation) when accuracy genuinely degrades — same in-app
   trigger, just no upfront prompt. `Figure8Animation` struct
   retained for the sheet.

**Tests:** 176 still pass (no behavioral tests touched — the sweep
changed presentation only). Font loading is exercised by the host-
app build that runs before the test suite, so a missing or
unregistered .ttf would break the build.

**External TestFlight remains approved** (since 2026-05-26 Build 18).
v0.1.2 builds auto-approve for external testers via App Store
Connect → TestFlight → External Testing.

**MARKETING_VERSION bumped 0.1.1 → 0.1.2.** CFBundleVersion stays
at 1 locally; Xcode Cloud's `ci_pre_xcodebuild.sh` rewrites per
archive.

**Open follow-ups specific to this round:**
- Field-test the new typography on device. The B612 Mono swap is
  unmissable but its weight mapping (collapses 4 SwiftUI weights
  into 2 physical faces) may look slightly heavier than SF Mono
  did at small sizes. Calibrate if needed.
- The semantic-size patterns (`.system(.body, design: .monospaced)`
  etc.) were converted to fixed sizes (17 / 12 / 11). This loses
  Dynamic Type scaling for those few callsites. Acceptable for v0
  but worth a `Brand.Font.mono(_:weight:)` TextStyle overload if
  Dynamic Type matters later.
- `design/font-explorer.html` — side-by-side font preview built
  during the typography decision. Reference material; remove if
  it gets stale.

## 2026-05-29 — Catch-photo bracket overlay + bigger reticles (v0.1.1)

**Shipped as TestFlight v0.1.1.** First post-v0 feature drop. Two
landings on main this session, both user-visible to testers.

1. **Catch photos now show which plane you caught.** New
   `CatchPhotoComposer` (pure CG/UIKit, no SwiftUI) decodes the
   captured JPEG, runs the screen→photo pixel transform assuming
   `.resizeAspectFill` (which `CameraPreview` uses), and re-renders
   with the cyan corner-bracket box drawn at the plane's on-screen
   position at capture time. Multi-catch saves one bracket per
   plane on each plane's own photo file.

   The path is: ContentView projects every visible plane to screen
   once per TimelineView frame (`onScreenProjected: [(icao, pos)]`),
   stashes the icao→position map, and threads `screenSize` +
   `positions` through `captureBar` → `captureButton` →
   `performCatch`. At save time the loop looks up `positions[icao]`,
   builds a `CatchPhotoComposer.BracketOverlay`, and calls
   `compose(jpegData:overlay:)`. Fall-through: if compose returns
   nil (bad JPEG, zero-area screen) OR positions misses the icao
   (the plane was on-screen when the button rendered but not in
   the dict at fire time), we save the raw JPEG. No catch is lost.

   `AspectFillTransform` factored out as its own struct so the
   coordinate math is unit-testable without touching UIImage.
   Tests cover same-aspect, wide-photo crops-sides, tall-photo
   crops-top, iPhone 12MP sanity, the compose smoke path, and
   invalid-input fall-throughs (176 tests total — added 7).

2. **Bigger lock-on reticles** for alignment forgiveness. The 56pt
   pinned bracket read tight in field testing: small sensor noise
   or HFOV mis-cal pushed the plane just outside the box. New
   sizes — pinned 140, ambient 96, empty-sky center 200, photo
   overlay 140 (matches pinned so saved photos show the same
   framing). Arm length stays `max(8, boxSize * 0.22)`, so arms
   scale proportionally.

**Tests:** 176 pass (169 baseline + 7 for CatchPhotoComposer).
Reticle bumps don't touch tests — they're presentation constants.

**Doc-staleness hook now guards on main.** `bin/doc-staleness-check`
used to false-fire on feature branches (its check is HEAD-vs-
`origin/main`, which is always ahead on a feature branch even when
that branch is fully pushed to its own remote). Added a one-line
guard: `[ "$current_branch" = "main" ] || exit 0`. Feature-branch
sessions no longer get blocked by the Stop hook — doc updates
land with the merge into main, where the hook still fires.

**MARKETING_VERSION bumped 0.1.0 → 0.1.1** (two configs in
`project.pbxproj`). `CURRENT_PROJECT_VERSION` stays at 1 locally;
Xcode Cloud's `ci_pre_xcodebuild.sh` rewrites it to
`CI_BUILD_NUMBER` per archive.

**Open follow-ups specific to this round:**
- Field-test the new 140pt pinned reticle. If still too tight,
  bump further; if too loose, dial back. The photo-overlay constant
  in `CatchPhotoComposer.bracketScreenBoxSize` must stay in lockstep
  with the live `LockBrackets` size in `ContentView` so saved photos
  match what testers saw.
- The bracket's center is the *predicted* screen position (from
  ADS-B + extrapolation + projection). Eventually the long-term
  fix for "box should land on the actual plane" is CV detection
  (PLAN §9 #3 Vision + COCO airplane class) — let the bracket
  snap to the detected airplane bbox rather than the prediction.
  Until that lands, the bigger box is the cheap forgiveness.

## 2026-05-26 — TestFlight v0 prep (v0.1.0)

**TestFlight v0 prep — landed 2026-05-26.** Everything required to
build, sign, and upload a TestFlight build is in place. See
`docs/testflight-handoff.md` for the step-by-step. Highlights:

- **Credentials baked via xcconfig + Info.plist.** Tailspot.xcconfig
  (committed) `#include?`s Tailspot.secrets.xcconfig (gitignored,
  holds real OpenSky values). Build-time substitution flows into
  Info.plist keys `OpenSkyClientID` / `OpenSkyClientSecret`. New
  resolution order in `OpenSkyClient.init`: explicit creds → env
  vars → `Bundle.main.infoDictionary` → nil/anonymous. Env-var path
  preserves Noah's existing dev loop; the bundle path is the only
  one that survives TestFlight / home-screen / `devicectl` launches.
  **Security accepted:** the values are in the shipped binary,
  extractable from any `.ipa`. v0 risk for 1-2 trusted testers;
  backend proxy is the path for wider distribution (PLAN.md §1).
- **Manual `Info.plist`** at `ios/Tailspot/Info.plist` replaces the
  previously-auto-generated one. Adds `ITSAppUsesNonExemptEncryption=false`
  and the custom OpenSky keys. The Tailspot target switched from
  `GENERATE_INFOPLIST_FILE=YES` + `INFOPLIST_KEY_*` build settings to
  `INFOPLIST_FILE=Info.plist`. The Info.plist sits at the project
  root (outside the synchronized `Tailspot/` folder) so it's not
  bundled as a duplicate resource.
- **Privacy manifest** at `ios/Tailspot/Tailspot/PrivacyInfo.xcprivacy`.
  Declares UserDefaults (`CA92.1`) + FileTimestamp (`0A2A.1`)
  required-reason API usage, and the two data categories we collect
  (precise location + photos — app-functionality only, not linked
  to identity, not tracking). Update when the backend ships.
- **Version + build number scheme.** `MARKETING_VERSION=0.1.0`,
  `CURRENT_PROJECT_VERSION=1`. Bump `CURRENT_PROJECT_VERSION` on
  every TestFlight upload (App Store Connect requires monotonic
  per marketing version); bump `MARKETING_VERSION` on meaningful
  feature drops.
- **App icon.** Programmatically generated 1024×1024 PNGs (3
  luminosity variants — light / dark / tinted) via
  `tools/generate-app-icon.swift`. Cyan→navy gradient + HangarGlyph,
  consistent with brand tokens. Re-run the script to regenerate,
  or replace the PNGs directly in `AppIcon.appiconset/`.
- **xcconfig precedence trick.** `Tailspot.xcconfig` defines
  `OPENSKY_CLIENT_ID =` (empty) as default, then `#include?`s the
  optional secrets file. Last-wins is xcconfig precedence — when
  the secrets file is present its assignments override the empty
  defaults; when missing, the empty defaults stand and Info.plist
  resolves to empty strings (anonymous mode). The `?` on
  `#include?` makes missing-file a no-error condition.

**Tests:** 169 still pass. The credential change is additive (env-var
fallback preserves existing tests that don't touch OpenSky live calls).

**Open follow-ups specific to TestFlight:**
- App Store Connect record creation, signing, Archive + Upload all
  live in Apple UIs — see `docs/testflight-handoff.md`.
- Privacy policy URL needed if/when adding external testers (>10
  beyond your team). Internal testers are sufficient for v0.

**Xcode Cloud (added 2026-05-26):** Apple's CI runs two scripts
checked into `ios/Tailspot/ci_scripts/`:

- `ci_post_clone.sh` materializes `Tailspot.secrets.xcconfig` from
  workflow env vars (`OPENSKY_CLIENT_ID` / `_SECRET`, both marked
  secret in the workflow's Environment Variables). When env vars
  are absent the script no-ops; build runs anonymous.
- `ci_pre_xcodebuild.sh` seds `CURRENT_PROJECT_VERSION` in
  `project.pbxproj` to match Apple's `CI_BUILD_NUMBER` before
  archive. Without this every CI archive shipped with
  `CFBundleVersion=1` and App Store Connect silently dropped
  subsequent uploads as duplicates — Xcode Cloud reported "build
  succeeded" while TestFlight stayed pinned to Build 1 forever.
  Local builds keep the committed value (1); only Xcode Cloud
  rewrites.

**Xcode Cloud setup gotchas that ate hours this session:**
1. Workflow's "Project or Workspace" field defaults to repo root;
   our project is at `ios/Tailspot/Tailspot.xcodeproj` — must be set
   explicitly or builds fail with the misleading "scheme Tailspot
   does not exist" error.
2. Workflow needs a TestFlight distribution **Post-Action**
   ("TestFlight Internal Testing"), separate from the Archive
   action. Without it, the archive succeeds but never reaches
   TestFlight.
3. Don't put trailing whitespace/newlines in env-var values; App
   Store Connect's UI rejects with "invalid value due to invalid
   value" without saying which character offended.

**Post-TestFlight polish landed same day (2026-05-26):**
- App icon swapped from the generated HangarGlyph-on-gradient to
  the B-lockon concept (cyan AR corner brackets framing a white
  airplane symbol on a navy gradient — references the AR mechanic).
  Generator: `tools/generate-icon-options.swift`. Picked variant's
  three PNGs (light/dark/tinted) committed in `AppIcon.appiconset/`;
  `tools/icon-options/` is gitignored.
- `ComingSoonPill` + `ComingSoonBanner` components (`ComingSoonPill.swift`).
  Applied to Leaderboard, Public Hangar, and Notifications screens
  with amber `hammer.fill` glyph so testers know these are mocks
  pending backend.
- Debug wrench toggle in `ContentView` wrapped in `#if DEBUG`.
  TestFlight (Release) builds show no wrench; local Xcode dev
  (Debug) keeps it.
- 8 Swift 6 prep warnings cleared (Log isolation, PhotoCaptureDelegate
  nonisolated, HangarGrouping no longer claims nonisolated when it
  touches `@MainActor Catch` state, MultiCatchReveal @ViewBuilder
  drop, Trophies closure @Sendable).
- Hangar glyph swapped to SF Symbol `airplane.path.dotted` (plane
  with dashed trail). Replaces the hand-drawn peaked-pentagon Shape
  in `HangarGlyph.swift`. Callers unchanged — same `HangarGlyph(tint:)`
  API, `lineWidth` retained as unused param for source compat.
- Settings → bottom of page renders `Tailspot 0.1.0 (build N) · tap
  to copy`. Tap copies the version line to the clipboard with a
  soft haptic; testers paste it verbatim into bug reports.
