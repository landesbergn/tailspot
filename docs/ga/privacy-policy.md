# Privacy Policy — Tailspot (GA draft)

> **Draft status.** This was the GA-gate revision of the policy hosted at
> `https://tailspot.app/privacy.html` (source in `web/public/privacy.html`).
> The five changes listed below have all been ported: the hosted policy, now
> effective December 27, 2026, carries them. The hosted page is the published
> text. It has also gained two things this draft does not repeat: server
> request logs (December 13, 2026) and cookieless visit counting on the website
> (November 1, 2026).
>
> **Update 2026-12-26:** this draft was re-checked against the code. It also
> describes the push notification token, Challenges data, Sentry error reports
> from our server, and the handle stored on the PostHog profile; the hosted
> policy gained all four the same day, with a new effective date and a note at
> the top. What changed since the June 11 policy:
>
> 1. **PostHog is now an embedded SDK with session replay** (screen recordings of
>    the app's UI). The June 11 policy said "No third-party tracking or analytics
>    SDKs are embedded in the app" — no longer true since the 2026-06-27 SDK
>    cutover.
> 2. **Location is used continuously while the app is open** (to fetch nearby
>    aircraft), not "only at the moment you make a catch."
> 3. **Hangar restore** (PR #125): catch records are now restorable from the
>    server after a reinstall — "deleting the app deletes this data permanently;
>    we cannot recover it" is now only true of photos.
> 4. New minor processors: Apple (reverse geocoding of catch coordinates) and
>    Planespotters.net (photo loads).
> 5. **Card backs** (2026-10-25): turning a catch card over loads a summary from
>    Wikipedia, and the card back may load a Wikimedia Commons image of the
>    aircraft type when Planespotters has no photo (on a Hangar catch's detail
>    screen this image can load as soon as the screen opens). Both are new third
>    parties the phone talks to (§4).

---

**Operator:** Noah Landesberg (sole developer)
**Contact:** privacy@tailspot.app
**Effective date:** _[set on publish]_

Tailspot is a free plane-spotting game. This policy explains what information the
app collects, why, and what happens to it. It is written to be read, not lawyered
around.

## 1. What Tailspot collects — and what it does not

### What the app collects

| What | Why | Where it goes |
|---|---|---|
| **Anonymous device ID** | Ties your catches and leaderboard score to your device without an account or email. Minted by our server on first launch; stored in your device's Keychain so it survives reinstalls. Never tied to your name. | Our backend (api.tailspot.app, hosted on Fly.io in the US). Also used as your anonymous analytics ID. |
| **Public handle** (optional) | If you claim one, it appears next to your score on the leaderboard and in any challenge you join. Optional, except that joining a challenge needs one. | Our backend. Also stored on your anonymous analytics profile (see §3). |
| **Catch records** | Each catch stores: the aircraft's ICAO 24-bit address (a public radio identifier), callsign, timestamp, your GPS coordinates at the moment of the catch, the direction and tilt your phone was pointing (with the compass's accuracy), the aircraft's broadcast position at that moment, whether the app flagged the aircraft as notable, and — if you played the bonus round — the answer you picked. | Our backend, for catch validation, the leaderboard, and so we can restore your collection if you reinstall (see §5). |
| **Challenges** (optional) | If you create or join a challenge, we store the challenge (its name, invite code, start and end), who created it, who joined or left and when, and the standings. Other participants see your handle, your points, and a list of the aircraft you caught during the challenge with their times — never where you were. | Our backend. |
| **Push notification token** (optional) | If you allow notifications, the app sends our server the token Apple issues for your device, along with the app build number, so we can send you challenge and streak notifications. | Our backend; notifications are delivered through Apple's push service. |
| **Your approximate area, while the app is open** | The app asks our server "what aircraft are near this bounding box?" every ~10 seconds so the sky view stays live. The box is derived from your location. It is used to answer the query, not to build a movement history. | Our backend. |
| **Usage analytics + session replay** | Anonymous product events (e.g. "app opened", "catch uploaded" — with the aircraft's identity and a coarse place name, never your coordinates) and **recordings of the app's screens** as you use them, so we can find and fix problems. Your catch photos and the live camera view are masked out of these recordings. See §3. | PostHog (our analytics processor), keyed to the anonymous device ID. |
| **Crash and performance data** | Crash type and code location, hang duration and location, app-exit counts, launch time, peak memory (Apple's on-device MetricKit, summarized; no file paths or personal data). | PostHog. |
| **Server error reports** | When our server hits an error, a report of what failed and the request that triggered it is sent for debugging. Sign-in tokens and your catch coordinates are stripped out first, and the reports are set up not to include your IP address. | Sentry (our error-monitoring processor). |

### What the app does NOT collect

- No account, email address, or real name — ever.
- **Your camera's live view is never uploaded.** Identification is geometric
  (GPS + compass + public flight data), not image recognition in the cloud.
  The photo snapped when you catch a plane stays on your device, and both the
  live camera view and your catch photos are masked out of session-replay
  recordings (see §3).
- No background location. The app uses location only while it's open
  ("While Using the App" permission) and does not build a location history.
- No advertising identifiers (IDFA), no ad networks, no data brokers.

## 2. How we use your data

| Data | Used for | NOT used for |
|---|---|---|
| Device ID + catches | Your collection, catch validation (were you really under that plane?), leaderboard score, reinstall restore. | Advertising, profiling, sale to anyone. |
| GPS catch coordinates | Catch validation (compared against public flight tracks), looking up the place name for your collection card (through Apple, see §4), and restoring your collection if you reinstall. | Public display, advertising, location history, or sharing with third parties beyond the providers in §4. |
| Approximate area while open | Fetching the aircraft near you. | Anything else. |
| Public handle | Your name on the leaderboard and in challenges, and labelling our analytics (see §3). | Advertising, sale to anyone. |
| Analytics + replay | Understanding usage, fixing bugs. | Advertising or tracking across apps. |

## 3. Analytics, session replay, and diagnostics

The app embeds the **PostHog SDK** (posthog.com), our analytics processor.
It collects, keyed to the anonymous device ID:

- **Product events** — things like "app opened," "catch uploaded," "trophy
  unlocked." Catch events include the aircraft's identity (a public fact) and a
  coarse place name like "Berkeley, US" — never your GPS coordinates. If you
  have claimed a handle, it is stored on your anonymous analytics profile.
- **Session replay** — periodic screenshots of the app's interface while you use
  it, replayed as a recording. This shows what any user of the app sees: aircraft
  labels, your collection, your handle. **The live camera view is excluded from
  recordings, and your catch photos are masked** — screens that display one of
  your photos show a blank box in its place. The map of where you caught planes
  is masked too. We use replays to find broken flows; they are visible only to
  the developer and PostHog as processor.
- **Diagnostics** — crash type and code location (the exception, and where in
  the app's code it happened), hang duration and location, app-exit counts,
  launch time, and memory summaries from Apple's on-device MetricKit.

Separately, **Apple's own opt-in crash reporting** (part of iOS, governed by
Apple's privacy policy) may reach us via App Store Connect if you've opted in on
your device.

## 4. Data sharing

We do not sell your data. Full stop.

Data is shared only with processors, solely to operate the app:

- **Fly.io** — backend hosting (US).
- **PostHog** — analytics and session replay (see §3).
- **Sentry** — error reports from our server (see §1). The app itself does not
  embed Sentry.
- **Apple** — (a) opt-in crash reporting; (b) when you catch a plane, the catch
  coordinates are sent to Apple's geocoding service to turn them into a place
  name ("Oakland, US") for your collection card; (c) if you allow
  notifications, Apple's push service delivers them to your device.
- **Planespotters.net** — when your collection shows a stock photo of an
  aircraft, the image loads directly from Planespotters' servers, which
  necessarily see your IP address (like any image on any website). The request
  identifies the aircraft, not you. The back of a catch card also loads the
  photo of that exact aircraft from Planespotters when one exists.
- **Wikipedia and Wikimedia Commons** (Wikimedia Foundation) — when you turn a
  catch card over, the app fetches a short summary of the aircraft type from
  Wikipedia. The back of the card may also load a photo of the type from
  Wikimedia Commons; on a catch's detail screen in your collection that photo
  can load when the screen opens, before the card is turned. These
  requests go directly from your phone to Wikimedia's servers, which see your IP
  address. They name the aircraft type (e.g. "Boeing 737"), not you, and carry
  no account or device identifier. The facts shown under SPECS ship inside the
  app (from Wikidata) and need no request.

## 5. Data retention, restore, and deletion

**On your device:** your catch collection and all catch photos live in the app's
local database. **Photos exist only on your phone** — they are never uploaded,
and deleting the app deletes them permanently; we cannot recover them.

**On our server:** your device ID, optional handle, catch records, challenge
records, and push notification token (if any) are retained while your device
is active. Because catch records are on the server,
reinstalling the app on the same device can **restore your collection** (cards
and scores — not photos).

**Deletion:** email privacy@tailspot.app with subject "Data deletion request."
We will delete your device ID, handle, and all associated catch records within
30 days and confirm by reply. There is currently no in-app deletion flow for
backend data; we plan to add one. Analytics deletion requests are forwarded to
PostHog for the same device ID.

## 6. GDPR / EEA residents

You have the rights of **access**, **erasure**, **portability** (your catch
records in machine-readable form), and **objection** (your catches then stay
on-device only). Email privacy@tailspot.app; we respond within 30 days. Legal
basis: legitimate interest (operating a game whose core mechanic records
catches; understanding and fixing the app) and, for the handle, contract
performance.

## 7. CCPA (California residents)

We do not sell personal information. California residents may request access or
deletion via privacy@tailspot.app.

## 8. Children

Tailspot is rated 4+ and suitable for all ages. No account or email is required,
so no age verification is performed. If you believe a child under 13 submitted
data (e.g., a handle), contact us and we will delete it promptly.

## 9. Security

All transmission is HTTPS. The backend holds anonymous device IDs and catch
records — no passwords, payment data, or government identifiers, because we
never collect any. No system is perfectly secure; we take reasonable precautions.

## 10. Changes

Material changes get a new effective date and a note at the top of this
document; significant ones get an in-app or App Store notice.

## 11. Contact

Noah Landesberg — privacy@tailspot.app

---

## Appendix (not for publication): claims verified against source, and open items

Every claim above was verified in the repo on 2026-07-11. **Update
2026-12-26:** the list was re-checked and the references below corrected.

- Catches/photos local SwiftData; photos never uploaded — `Catch.swift`,
  `CatchPhotoStore` usage, PR #125 body.
- Upload payload = catchUuid, icao24, callsign, caughtAt, **observer** (lat,
  lon, headingDeg, elevationDeg, headingAccuracyDeg — the pose is sent when the
  catch recorded it, explicit null otherwise), **aircraft** (the plane's ADS-B
  fix: lat, lon, altitude, fix time, optional track and vertical rate), the
  guess (kind and value) and `notableClaim` — `UploadCatchRequest` in
  `TailspotAccountClient.swift`; built in `CatchUploader.swift`
  (`CatchUploadPose.from(diagnosticsJSON:)` and the `client.uploadCatch` call).
- Registration sends an **empty body** (`POST /v1/devices`, `{}`) — no device
  model/OS fingerprint — `ensureRegistered()` in `TailspotAccountClient.swift`
  (~588-593). Device ID in Keychain — `DeviceID.swift`.
- ~10 s bounding-box aircraft polls — `aircraftInBbox` in
  `TailspotBackendClient.swift`; `pollInterval = 10` and `pollTask` in
  `ADSBManager.swift`.
- PostHog SDK, screenshot-mode replay, `maskAllTextInputs = false`,
  `maskAllImages = false`, `flushAt = 10` with a 30 s flush timer —
  `PostHogSessionReplay.swift`.
- Replay masking — user catch photos carry `.catchPhotoReplayMask()` and the
  catch map carries `.locationReplayMask()` (`CatchPhotoReplayMask.swift`,
  `MapScreen.swift`); the camera preview has no mask and records
  black because screenshot capture cannot read the video layer
  (`PostHogSessionReplay.swift` privacy note, `ContentView.swift` ~387,
  pinned by `SessionReplayPrivacyTests`).
- Handle sent to PostHog as the `handle` person property —
  `Analytics.swift` (`identify(_:userProperties:)` / `$set`).
- Push token — `PushTokenClient.swift` posts token, environment and build to
  `POST /v1/devices/push-token`; the app only asks iOS for a token once
  notifications are authorized (`PushRegistration` in `AppDelegate.swift`);
  stored as `apns_token` on the device row (`backend/src/db/schema.ts`).
- Challenges — `challenges`, `challenge_participants`, `challenge_results`
  tables (`backend/src/db/schema.ts`); what participants see —
  `ChallengeStanding` and `ChallengeCatchLogEntry` in `ChallengeModels.swift`
  (handle, points, aircraft, rarity, time; no coordinates).
- Sentry on the backend only — `backend/src/instrument.ts`
  (`sendDefaultPii: false`; `scrubEvent` redacts the `Authorization` header,
  the `observer` block and SQL parameters). No Sentry SDK in the iOS app.
- Catch telemetry sends coarse `place_name`, no coordinates —
  `CatchTelemetry.swift` (header comment + `uploadedProperties`).
- MetricKit → PostHog — `MetricsSubscriber.swift`, `PrivacyInfo.xcprivacy`.
- Reverse geocoding via Apple — `ReverseGeocode.swift` (CLGeocoder family).
- Planespotters fetch by icao24, in-session cache only — `PlanespottersClient.swift`.
- Wikipedia summary by article title, in-session cache, identifying User-Agent,
  fetched only when a card is turned over — `WikipediaSummaryClient.swift`;
  Commons photo URLs + Wikidata specs bundled at build time — `TypeInfo.json`
  (generated by `tools/generate-type-info.py`). The detail screen lays the
  card back out (hidden) on open, so its photo can load before a turn-over —
  `CardFlip.swift` / `CatchDetailView.swift`; the reveal looks nothing up until
  the first turn-over (`CardBackLoadPlan`, `CatchRevealView.swift`).
- Hangar restore — PR #125 (`GET /v1/catches`, token-scoped).

**Open item — camera masking in session replay: resolved.** On 2026-07-11
this appendix recorded that the `.postHogMask()` on the camera preview had been
removed during the all-black-replay diagnosis, that no view in the app was
masked, and that catch-photo masking was undecided.

**Update 2026-12-26:** both questions are settled in code. The camera preview
deliberately has no mask (a full-window mask blacks out every replay frame);
it records black because screenshot capture cannot read
`AVCaptureVideoPreviewLayer`, and `SessionReplayPrivacyTests` pins that. User
catch photos are masked at every on-screen render site, and the catch map is
masked as the user's location (`CatchPhotoReplayMask.swift`, `MapScreen.swift`). `maskAllImages` stays `false` because images
are masked selectively. The policy text above and the hosted policy both say
so.
