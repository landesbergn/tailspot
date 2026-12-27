# Privacy Policy

<!-- Markdown copy of the published page, web/public/privacy.html. Keep the two
in step: change the page and this file together. The REVIEW notes below are
internal and are not on the published page. -->

**Operator:** Noah Landesberg (sole developer)
**Contact:** privacy@tailspot.app
**Effective date:** December 27, 2026

Tailspot is a free plane-spotting game. This policy explains what information the app collects, why, and what happens to it. It is written to be read, not lawyered around.

**What changed on December 27, 2026**: this policy now covers things the app and server already did: challenges and the notification token (§1), the direction your phone was pointing as part of a catch record (§1), your handle as a label on analytics (§3), and two more processors, Apple's push notification service and Sentry, which monitors our server for errors (§4). It also says that deleting a single catch in the app deletes it from our server (§5). It corrects the table in §2: catch coordinates are also used for the place-name lookup and for restoring your collection, and your handle is also used in challenges and analytics.

**What changed on December 13, 2026**: our server's request logs now record the IP address and app or browser name of each request, for security and abuse prevention. These logs are deleted after about three days (see §5).

**What changed on November 1, 2026**: this website (tailspot.app) now counts visits with PostHog, in a mode that sets no cookies and stores nothing in your browser (see §3). The app is unchanged.

**What changed on October 25, 2026**: catch cards can now be turned over to show more about the aircraft type. Doing so fetches a short summary from Wikipedia, and the back of the card may load a photo of the type from Wikimedia Commons. Wikimedia is a new third party the app talks to (see §4).

**What changed on July 11, 2026** (from the June 11, 2026 policy): (1) the app now embeds the PostHog analytics SDK, including session replay — recordings of the app's screens; your catch photos and the live camera view are masked out of those recordings (see §3); (2) we now describe location use accurately: the app uses your location continuously while it is open, to fetch nearby aircraft — not only at the moment of a catch; (3) catch records are now stored on our server and can be restored after a reinstall (photos cannot — see §5); (4) two minor processors added: Apple (turning catch coordinates into a place name) and Planespotters.net (loading stock aircraft photos).

---

## 1. What Tailspot collects — and what it does not

### What the app collects

| What | Why | Where it goes |
|---|---|---|
| **Anonymous device ID** | Ties your catches and leaderboard score to your device without an account or email. Minted by our server on first launch; stored in your device's Keychain so it survives reinstalls. Never tied to your name. | Our backend (api.tailspot.app, hosted on Fly.io in the US). Also used as your anonymous analytics ID. |
| **Public handle** (optional) | If you claim one, it appears next to your score on the leaderboard and in any challenge you join. Optional, except that joining a challenge needs one. | Our backend, and PostHog as a label on your analytics (see §3). |
| **Catch records** | Each catch stores: the aircraft's ICAO 24-bit address (a public radio identifier), callsign, timestamp, your GPS coordinates and the direction your phone was pointing (compass heading and tilt) at the moment of the catch, and — if you played the bonus round — the answer you picked. | Our backend, for catch validation, the leaderboard, and so we can restore your collection if you reinstall (see §5). |
| **Challenges** (optional) | If you create or join a challenge: the name typed for the challenge, who joined, and each participant's standing. Other participants in the same challenge can see your handle, your standing, and a list of the catches you made during it (aircraft, points and time — never your coordinates). | Our backend. |
| **Notification token** (only if you allow notifications) | An address Apple gives the app so our server can send it a notification, for example when someone passes you in a challenge. | Our backend, and Apple when a notification is sent (see §4). |
| **Your approximate area, while the app is open** | The app asks our server "what aircraft are near this bounding box?" every ~10 seconds so the sky view stays live. The box is derived from your location. It is used to answer the query, not to build a movement history. | Our backend. |
| **Server request logs** | Each request to our server is logged with its time, the address requested, your IP address, and the app or browser name your device sends, for security, abuse prevention, and fixing problems. Location values are blanked out first. Kept for about three days (see §5). | Our backend's logs at Fly.io. |
| **Usage analytics + session replay** | Anonymous product events (e.g. "app opened", "catch uploaded" — with the aircraft's identity and a coarse place name, never your coordinates) and **recordings of the app's screens** as you use them, so we can find and fix problems. Your catch photos and the live camera view are masked out of these recordings. See §3. | PostHog (our analytics processor), keyed to the anonymous device ID. |
| **Crash and performance data** | Crash type and code location, hang duration and location, app-exit counts, launch time, peak memory (Apple's on-device MetricKit, summarized; no file paths or personal data). | PostHog. |

### What the app does NOT collect

- No account, email address, or real name — ever.
- **Your camera's live view is never uploaded.** Identification is geometric (GPS + compass + public flight data), not image recognition in the cloud. The photo snapped when you catch a plane stays on your device, and both the live camera view and your catch photos are masked out of session-replay recordings (see §3).
- No background location. The app uses location only while it's open ("While Using the App" permission) and does not build a location history.
- No advertising identifiers (IDFA), no ad networks, no data brokers.

---

## 2. How we use your data

| Data | Used for | NOT used for |
|---|---|---|
| Device ID + catches | Your collection, catch validation (were you really under that plane?), leaderboard score, reinstall restore. | Advertising, profiling, sale to anyone. |
| GPS catch coordinates | Catch validation (compared against public flight tracks), looking up the place name for your collection card (through Apple, see §4), and restoring your collection if you reinstall. | Public display, advertising, location history, or sharing with third parties beyond the providers in §4. |
| Approximate area while open | Fetching the aircraft near you. | Anything else. |
| Public handle | Your name on the leaderboard and in challenges, and labelling our analytics (see §3). | Advertising, sale to anyone. |
| Analytics + replay | Understanding usage, fixing bugs. | Advertising or tracking across apps. |

---

## 3. Analytics, session replay, and diagnostics

The app embeds the **PostHog SDK** (posthog.com), our analytics processor. It collects, keyed to the anonymous device ID (and labelled with your handle, if you claimed one):

- **Product events** — things like "app opened," "catch uploaded," "trophy unlocked." Catch events include the aircraft's identity (a public fact) and a coarse place name like "Berkeley, US" — never your GPS coordinates.
- **Session replay** — periodic screenshots of the app's interface while you use it, replayed as a recording. This shows what any user of the app sees: aircraft labels, your collection, your handle. **The live camera view is excluded from recordings, and your catch photos are masked** — screens that display one of your photos show a blank box in its place. We use replays to find broken flows; they are visible only to the developer and PostHog as processor.
- **Diagnostics** — crash type and code location (the exception, and where in the app's code it happened), hang duration and location, app-exit counts, launch time, and memory summaries from Apple's on-device MetricKit.

### This website

tailspot.app uses PostHog too, to count visits. It records which pages you view, the links and buttons you click (for example the App Store badge), the referring site, and your browser, device type, and approximate location (country and city, derived from your IP address). It runs in **cookieless mode**: it sets no cookies and stores nothing in your browser. PostHog tells repeat visits apart with a hash of your IP address and browser that changes every day, so visits on different days are not linked to each other or to the app. The website does not record session replays.

Separately, **Apple's own opt-in crash reporting** (part of iOS, governed by Apple's privacy policy) may reach us via App Store Connect if you've opted in on your device.

---

## 4. Data sharing

We do not sell your data. Full stop.

Data is shared only with processors, solely to operate the app:

- **Fly.io** — backend hosting (US).
- **PostHog** — analytics and session replay (see §3).
- **Apple** — (a) opt-in crash reporting; (b) when you catch a plane, the catch coordinates are sent to Apple's geocoding service to turn them into a place name ("Oakland, US") for your collection card; (c) if you allow notifications, our server sends them to your phone through Apple's push notification service.
- **Sentry** (sentry.io) — error monitoring for our server. When the server hits an error, a report of the failed request goes to Sentry. Your login token, your catch coordinates and the location values in the request are removed before the report leaves our server, and your IP address is not attached.
- **Planespotters.net** — when your collection shows a stock photo of an aircraft, the image loads directly from Planespotters' servers, which necessarily see your IP address (like any image on any website). The request identifies the aircraft, not you. The back of a catch card also loads the photo of that exact aircraft from Planespotters when one exists.
- **Wikipedia and Wikimedia Commons** (Wikimedia Foundation) — when you turn a catch card over, the app fetches a short summary of the aircraft type from Wikipedia. The back of the card may also load a photo of the type from Wikimedia Commons; on a catch's detail screen in your collection that photo can load when the screen opens, before the card is turned. These requests go directly from your phone to Wikimedia's servers, which see your IP address. They name the aircraft type (e.g. "Boeing 737"), not you, and carry no account or device identifier. The facts shown under SPECS ship inside the app (from Wikidata) and need no request.

---

## 5. Data retention, restore, and deletion

**On your device:** your catch collection and all catch photos live in the app's local database. **Photos exist only on your phone** — they are never uploaded, and deleting the app deletes them permanently; we cannot recover them.

**On our server:** your device ID, optional handle, and catch records are retained while your device is active. Because catch records are on the server, reinstalling the app on the same device can **restore your collection** (cards and scores — not photos).

**Server logs:** our server logs each request it receives: the time, the address requested, your IP address, and the app or browser name your device sends. We use these logs only for security, abuse prevention, and fixing problems. Location values in a request (such as the area the app asks about) are blanked out before a request is logged. We can search these logs for only about three days; Fly.io, our host, then removes them. Some log lines also note the device ID a request came from, so a log can connect an IP address to a device ID. IP addresses are never saved in our database with your catches or device ID.

**Deletion:** email privacy@tailspot.app with subject "Data deletion request." We will delete your device ID, handle, and all associated catch records within 30 days and confirm by reply. Deleting a single catch in the app also deletes it from our server. There is currently no in-app flow to delete everything; we plan to add one. Analytics deletion requests are forwarded to PostHog for the same device ID.

> REVIEW: If you anticipate significant EU user volume, the 30-day response window satisfies GDPR Article 12(3). Consider whether you want to offer a shorter window (e.g. 14 days) to set a higher bar.

---

## 6. GDPR / EEA residents

You have the rights of **access**, **erasure**, **portability** (your catch records in machine-readable form), and **objection** (your catches then stay on-device only). Email privacy@tailspot.app; we respond within 30 days. Legal basis: legitimate interest (operating a game whose core mechanic records catches; understanding and fixing the app) and, for the handle, contract performance.

> REVIEW: Legitimate interest as the legal basis for processing catch GPS coordinates warrants specific review. A lawyer should confirm whether the "catch validation" purpose is proportionate under GDPR Article 6(1)(f) and whether a legitimate-interest assessment (LIA) should be documented internally, even if not published.

---

## 7. CCPA (California residents)

We do not sell personal information. California residents may request access or deletion via privacy@tailspot.app.

---

## 8. Children

Tailspot is rated 4+ and suitable for all ages. No account or email is required, so no age verification is performed. If you believe a child under 13 submitted data (e.g., a handle), contact us and we will delete it promptly.

> REVIEW: COPPA (US) applies if the app is "directed to children." A 4+ rating alone is not a COPPA safe harbor if the app's theme or marketing attracts a primarily under-13 audience. Plane-spotting is generally adult-leaning, but confirm this framing with a lawyer before the App Store submission.

---

## 9. Security

All transmission is HTTPS. The backend holds anonymous device IDs and catch records — no passwords, payment data, or government identifiers, because we never collect any. No system is perfectly secure; we take reasonable precautions.

---

## 10. Changes

Material changes get a new effective date and a note at the top of this document; significant ones get an in-app or App Store notice.

---

## 11. Contact

**Noah Landesberg**
privacy@tailspot.app
