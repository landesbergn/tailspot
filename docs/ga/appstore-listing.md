# App Store listing — GA draft

Drafted 2026-07-11 (PLAN §9 #8). **Submitted 2026-07-21 (v1.0.0, Waiting for Review)** — the ☐ items below were clicked through in ASC; kept for the next version's checklist. Region decision per Noah: **worldwide** —
supersedes PLAN §6.6's US + W. Europe default. Everything marked ☐ is a manual
App Store Connect step only Noah can click.

## Name and subtitle (30 chars each)

| Field | Draft | Chars |
|---|---|---|
| **Name** | `Tailspot: Catch Real Planes` | 27 |
| Name (alt, minimal) | `Tailspot` | 8 |
| **Subtitle** | `Catch the planes overhead` | 25 |
| Subtitle (alt) | `Point. Catch. Collect.` | 22 |

Recommendation: the descriptor name + "Catch the planes overhead." Name and
subtitle are the two strongest ASO fields; "Tailspot" alone spends 22 free
characters on nothing.

## Description (draft)

> That plane crossing the sky — you have about thirty seconds before it's gone.
> Tailspot tells you what it is while you can still see it. Point your phone up:
> the app matches your position and heading against live transponder data from
> thousands of community receivers and locks onto the actual aircraft overhead.
> Tap it. Caught.
>
> Every catch is real. The type, the airline, where it came from, where it's
> headed — pinned to the moment you saw it, with the photo you snapped. Catches
> earn points by rarity: an everyday A320 is common; a military transport, a
> vanishing jumbo, or a warbird is not. Guess the type or the route before the
> reveal for a bonus.
>
> Your Hangar fills up from there — sets to complete, trophies for the hard
> stuff, a leaderboard if you claim a handle. No account, no email, no ads.
> Just you, the sky, and a collection that proves you were looking up.
>
> Tailspot uses ADS-B data aggregated by adsb.lol. Coverage depends on
> community receivers in your area and is strongest near cities and airports.
> A game, not a navigation tool.

(The last paragraph is the honest coverage caveat — it matters for a worldwide
launch; it's the in-listing version of the empty-sky expectation-setting.)

## Promotional text (170 chars, editable without review)

> Point your phone at the sky. Tailspot IDs the actual plane overhead from live
> transponder data — then you catch it, score it, and build the collection.

(156 chars.)

## Keywords (100 chars)

```
planespotting,spotter,aircraft,flight,radar,aviation,avgeek,adsb,sky,catch,collect,airline,tracker
```

98 chars. Notes: don't repeat "plane" (substring of "planespotting"); "Tailspot"
and words in name/subtitle are already indexed; no competitor names.

## Category

- **Primary: Games → Casual.** The strategy is explicit that it's a collection
  *game* (catch → collect → trophies → leaderboard), and Games is where
  collection loops are judged on their own terms.
- **Secondary: Education** — the "learn what's overhead" half; also honest.
- Alternative considered: primary **Travel** (where Flightradar24 lives). Rejected:
  Tailspot would be compared to flight trackers and lose on tracker features it
  deliberately doesn't have.

## Age rating (questionnaire answers)

All content questions **None** (no violence, sexual content, profanity, drugs,
gambling, horror). Unrestricted web access: **No** (only developer-chosen links
open in Safari). Gambling/contests: **No**. Result: **4+**.

Two honest wrinkles to answer correctly if asked in the current questionnaire:

- **User-generated content:** handles are user-chosen text visible to all users
  on the leaderboard. Mitigations that exist today: server-side uniqueness +
  reset ability (ToS §3). There is **no in-app report/block mechanism** — if
  App Review pushes on Guideline 1.2, the fallback answer is that the handle is
  the *only* UGC surface (no free-text messaging, no images), and moderation is
  operator-reset. Post-GA candidate: a profanity list on the claim endpoint.
- **Location:** the questionnaire asks about precise location — yes, when-in-use
  only.

## Privacy "nutrition label" (App Privacy section)

Ground truth verified in source (see `privacy-policy.md` appendix). Data below
is what the app actually sends off-device. **"Linked to you":** every backend
and analytics record is keyed to the anonymous device ID. Apple's definition
of "linked" includes data tied to a device-level identifier, so the honest
answers are **Linked = Yes** wherever the device ID is the key.
`PrivacyInfo.xcprivacy` matches this table (every type Linked = true since the
2026-07-11 GA review; Other User Content added 2026-10-02 for v1.2.0).

**v1.2.0 re-check (2026-10-02): no label change in App Store Connect.**
Challenges adds new *data* but no new *category*: the challenge name, who
joined, and placements are Other User Content; the APNs push token sits on the
device row, so it is Device ID; the shutter-press pose sent with a catch (#257)
is part of the catch record. Open App Privacy once before submitting to confirm
the live label still matches this table.
Nothing is used for **Tracking** (Apple's cross-app/ad sense) — `NSPrivacyTracking=false` stands.

| Apple category | Data | Collected? | Linked | Tracking | Purpose |
|---|---|---|---|---|---|
| Location → Precise Location | Observer lat/lon uploaded with each catch; bounding-box aircraft queries while open | **Yes** | Yes | No | App Functionality |
| Identifiers → Device ID | Anonymous server-minted device ID (Keychain); APNs push token on the same device row (v1.2) | **Yes** | Yes | No | App Functionality, Analytics |
| User Content → Other User Content | Catch records (aircraft, timestamp, guess answer, shutter-press pose); challenge names, membership and placements (v1.2) | **Yes** | Yes | No | App Functionality |
| Identifiers → User ID | Optional public handle | **Yes** | Yes | No | App Functionality |
| Usage Data → Product Interaction | PostHog events + **session replay screen recordings** | **Yes** | Yes | No | Analytics |
| Diagnostics → Crash Data | MetricKit crash counts → PostHog | **Yes** | Yes | No | Analytics, App Functionality |
| Diagnostics → Performance Data | Hang rate, memory → PostHog | **Yes** | Yes | No | Analytics, App Functionality |
| Photos or Videos | Catch photos | **No** (never uploaded) | — | — | Stays on device. Caveat: replay screenshots can include a photo *as displayed in the UI* — see the camera/photo masking open item in `privacy-policy.md`; resolve it before answering this row. |
| Contact info, Financial, Health, Browsing, Search history, Contacts | — | **No** | — | — | Never collected. |

## Availability and pricing

- **Price:** Free. No IAP.
- **Region: worldwide** (Noah's call, 2026-07). PLAN §6.6's US + W. Europe
  default is superseded; the accepted risk is coverage-desert disappointment
  (Bali field data). Mitigation is expectation-setting: the description's
  coverage paragraph + the in-app empty-sky messaging.

## What's New — v1.3.1 — PREPARED 2026-12-16, not submitted (candidate: build 138)

Covers everything on `main` after **ad4707d**, the last commit in the shipped
1.3.0 build 129. Candidate is Xcode Cloud **build 138** from `787923f8`
(`main` on 2026-12-16; `main`'s own test run was green). It reached the
external TestFlight group on 2026-12-15. No 1.3.1 version exists in App Store
Connect yet; Noah creates it, picks the build and submits.

App Store "What's New", draft (Noah usually rewrites this shorter):

> Sharing got a glow-up: every catch photo now carries the tail number, your
> points and where you caught it, sized for a post or a story.
>
> Also:
> - Filter your catches by tier, maker, airline or notable planes
> - The bracket now finds distant planes and contrails in your catch photo
> - Catching several planes at once? Tap one to leave it out
> - Your cards and the leaderboard now always agree on type, tier and points
> - Air Force One and Air Force Two are Legendary
> - Much faster launch and smoother scrolling for big collections
> - No more "Game Mode" banner over the camera

Promotional text, optional swap on release day (145 chars):

> New: share your catch photo with the tail number, your points and the place
> you caught it. Plus filters for your collection and sharper brackets.

TestFlight "What to Test" (tester-notes voice):

> • share a catch photo. it now brags for you: tail number, points, place
> • catching a pile of planes at once? tap one to drop it before the shutter
> • big collections should open and scroll like they mean it. tell me if not

App Review notes: unchanged from 1.3.0 (the open-sky paragraph and the
Challenges paragraph). Nothing in 1.3.1 adds a permission, an account step or
a screen a reviewer must reach.

**App Privacy re-check (2026-12-16): no label change.** `PrivacyInfo.xcprivacy`
and the permission strings are unchanged since 1.3.0. The new server-score
sync only reads the device's own catches back (`GET /v1/catches`); the place
on the share image is the catch's stored place name, drawn on the device.

**Screenshots: no required change.** None of the seven slides shows the share
sheet or the Catches filter. A share-image slide would be new marketing, not
a correction.

**Server:** nothing to deploy on release day. Every server half is already
live (route confidence v75, Legendary callsigns v14 rescore, registry feed
types v78, ATR 42 tiers v81 and rescore v16).

**SwiftData:** `Catch` gains eleven optional fields (`server*`, `phone*`),
all additive.

Soak evidence as of 2026-12-16 07:00 PT, TestFlight builds only (PostHog):

| Build | On TestFlight | People | Catches | Hangs / crashes |
|---|---|---|---|---|
| 136 (ecd962d2: bracket stages, tap-to-skip, cards follow the server) | 2026-12-13 | 2 | 28 | 0 |
| 137 (cf570539: + share image, ATR 42 labels) | 2026-12-15, internal only | 1 | 3 | 0 |
| 138 (787923f8: + Game Mode opt-out) | 2026-12-15 evening | 2 | 0 | 1 hang, 1.1 s, a fresh install |

Four people in all (noah, babyjoda and two fresh installs); the 31 catches
are two people's. Builds 131 to 135 have no tester group attached in App
Store Connect today and sent no events in this window. The largest Hangar
that has run the first server-score pass is 841 catches (Noah's phone).

Against the soak table in CONTRIBUTING.md:

- Identify path and camera (2 to 3 days with an outdoor session): build 136
  has had 28 real catches by one tester since 2026-12-13, and Noah's phone ran
  the same code from `bin/deploy`. Met on days, thin on people.
- SwiftData change (3+ days on an existing Hangar): two Hangars have it.
  Noah's (841 catches) took it from `bin/deploy` on 2026-12-13 22:08 PT, so
  three days are up late on 2026-12-16; babyjoda's (567) took it from
  TestFlight build 136 on 2026-12-14 10:34 PT, so 2026-12-17. **No tester with a
  Hangar in the thousands has run any 1.3.1 build.**

Why that gap matters, and why 1.3.1 also matters most to those players: on
the live 1.3.0 the two biggest collections are being killed by the iOS
watchdog when the app comes back to the foreground (`metrickit_crash`,
0x8BADF00D "scene-update watchdog", 10 s; last 30 days: 13 for Skidplate_73
on build 129 from 2026-12-01 to 12-10, and 26 for P40E, who is still on
1.2.6 build 124, from 2026-11-27 to 12-08; nobody else has more than one).
[PR #474](https://github.com/landesbergn/tailspot/pull/474) and
[PR #475](https://github.com/landesbergn/tailspot/pull/475) in 1.3.1 move
that work off the main thread. The same players will also be the first to
run the new server-score pass over a whole large Hangar.
Measured 2026-12-16 (`ServerScoreTests`, new test, 10,000 uploaded
catches, Debug build on the iPhone 17 simulator): the first server-score
pass rewrites all 10,000 rows in about 3.8 s, in 51 pieces that each hold
the main thread 70 to 95 ms. So the pass itself cannot hang a launch the
way 1.2.1's did. Not measured: the screen redraws each of its 50 saves
causes while the camera or Hangar is showing, which only a real big Hangar
will show.

Before submitting (Noah):

1. Decide on the big-Hangar gap: submit now, or first ask Skidplate_73 or
   P40E to open build 138 from TestFlight and watch `server_score_synced`
   and `metrickit_hang` for them.
2. Create version 1.3.1 in App Store Connect, pick build 138, paste What's New.
3. Open App Privacy once to confirm the live label still matches the table above.
4. Choose phased release and manual release (CONTRIBUTING.md step 8). Phased
   is the one brake for a big-Hangar problem.

After it is live: tag `v1.3.1` at `787923f8`, check App Store Connect
Crashes, `metrickit_crash` for the two big Hangars, ratings and the
first-catch funnel by version, then open the next train.

## What's New — v1.3.0 — SUBMITTED 2026-11-29 (build 129, release after approval)

Covers everything on `main` after **ce31085**, the last commit in the shipped
1.2.6 build 124: the multi-catch bonus (#428), notable planes (#438, #441,
#447), the bonus-round chips (#446) and the SH33 set slot (#440). The 1.2.7
TestFlight builds 125–128 carried the same code; the release was renumbered to
1.3.0 on 2026-11-29 (#450, ad4707d). Server halves are live (API v66
multi-catch, v67 notable). Noah submitted it 2026-11-29 with release type
"after approval" and no phased release.

App Store "What's New", as submitted by Noah:

> Notable planes are here! Government jets, celebrity private planes, team
> charters and other special tails are labeled in the app and get a 50% catch
> bonus.
>
> Also:
> - Fixed scoring for multi-catch bonuses
> - New trophy: Star Sighting, for your first notable plane
> - Fixes to slots and sets

## v1.2.2 — ✅ SHIPPED 2026-10-12 (build 107, released all at once)

Promotional text (swapped in on release day, 2026-10-13):

> New: share your catches. Turn any plane into a post, a square, a story or
> the full card, and send it straight to Messages or Instagram.

(135 chars.) Replaces the 1.2.0 Challenges line.

What's New: Noah's text as submitted in App Store Connect (the draft was
share sheet / real names and tiers for warbirds and military jets / no-callsign
catches now count). Screenshots and the first header / search results creative
assets: `marketing/releases/v1.2.2/`.

## What's New — v1.2.0 — ✅ SHIPPED 2026-10-03 (build 102)

Covers everything on `main` after **c5955a4**, the last commit in the shipped
1.1.1 build 94. The Challenges release. Backend (API v42, migrations 0010 +
0011, APNs) is deployed in prod with `CHALLENGES_ENABLED=true`. The app never
reads `CHALLENGES_AVAILABILITY`, so the review build sees Challenges either way;
set it to `public` on release day so the config endpoint tells the truth.

App Store "What's New" (paste into ASC):

> Challenges are here. Start a race with up to 10 friends, pick how long it
> runs (an hour, a day, three days or a week), and send them the invite link
> or code. Every plane you catch while it's live scores points, and the
> standings update as you go. We'll nudge you when someone passes you.
>
> Also in this release:
> • Leaders has its own button on the camera screen. Your profile is now the
>   button in the top right.
> • Change your handle by tapping it on your profile.
> • Trophies show the day you earned them.
> • The leaderboard shows where you stand even outside the top 50.
> • Deleted catches no longer count toward the leaderboard.
> • No more bright flash when you press the shutter.
> • Far fewer "Tailspot unreachable" warnings on a weak signal.
> • New sets to fill, including the Maule M-7, EMB-120, T-34C, AW169,
>   Pilatus PC-7, Pitts, Cessna 414 and Luscombe 8.

Promotional text (170 chars, no review needed — swap in on release day):

> New: Challenges. Race up to 10 friends to catch the most planes in an hour,
> a day or a week.

App Review notes (keep the open-sky paragraph from 1.1.1, add this). On
submission day, create a 7-day challenge from your phone and put its code in
place of [CODE]; joins stay open until it ends, which covers a slow review.

> New in 1.2: Challenges, under Leaders (bottom bar, flag icon) or the
> Challenges tile on Profile. A reviewer can create one from a desk: tap the
> flag, Create, leave Start on "Starts now" and pick 1 hour. Points only come from real catches, so
> standings stay at zero indoors; that is expected. Joining needs an invite
> code from another player; to test the join flow, enter code [CODE] (a
> week-long challenge we opened for review). After the first create or join,
> the app may ask for notification permission so it can send challenge reminders and tell you
> when someone passes you. Notifications are optional and can be turned off in
> Settings → Reminders.

TestFlight "What to Test" (tester-notes voice):

> • challenges! start one from the flag on Leaders, send your friends the
>   code, and see who catches the most before the clock runs out
> • i'll ping you when someone passes you. you've been warned
> • the shutter stopped flashing and the "unreachable" pill should mostly
>   leave you alone now

## What's New — v1.1.1 — ✅ SHIPPED 2026-09-14 (build 94)

Covers everything on `main` after **db3d274**, the last commit in the shipped
1.1.0 build 89. A polish-and-accessibility release with one feature (monthly
champions). Backend for that feature is already deployed and migrated in prod.

Builds: **90** (2026-09-01, 64182b3) soaked a week with 11 testers and no
crashes, then an iPhone SE tester found the reveal CTA unreachable (#254).
**91** (2026-09-07, 099ceae) carried that fix plus the retired authenticity
prompts (#252), the Profile leaderboard consolidation (#244) and more sets.
**92** (2026-09-08, 785453b) is 91 plus a build-warning fix (#259) — the
submission candidate.

App Store "What's New" (paste into ASC):

> Monthly champions are here. Catch the most planes in a calendar month and
> your name goes up on the leaderboard's monthly roll, with a laurel on your
> profile to match.
>
> Also in this release:
> • No more "did you really catch this?" prompts. Catch, reveal, done.
> • On iPhone SE and other small screens the catch reveal now scrolls, so
>   the button to continue is always reachable.
> • New sets to fill: the Bell 505, sailplanes, the Piaggio Avanti, the
>   Aerostar and Navajo, and a few more helicopters.
> • Your leaderboard record now lives in one place at the top of your profile.
> • The catalog of aircraft you haven't caught yet is readable again.
> • Large text sizes now fit properly. The map's rarity filters and the
>   profile stats row no longer clip or overflow.
> • Warnings at the top of the camera no longer stack on top of each other.
> • "1 catch" instead of "1 catches."

TestFlight "What to Test" (tester-notes voice, build 91/92):

> • small phones can finally get past the reveal. sorry, SE folks
> • i stopped asking whether you really caught it. you did
> • catch more planes than anyone this month and I'll hang your name in
>   laurels. the month tab on the leaderboard is where to look

## What's New — v1.1.0 — ✅ SHIPPED 2026-08-29 (build 89)

**Released to the App Store 2026-08-29 16:10 UTC.** The notes actually pasted
into App Store Connect were shorter than the draft below — recorded here as
the shipped record:

> Streaks are here. Catch a plane every day to keep the run alive!
>
> Also in this release:
> - Route guessing now shows up 2x as often, and route guesses are worth even more
> - Get points for seeing the same tail number across different days rather than
>   having them marked as duplicates
> - Pinch to zoom on recent catches to see them up close
> - Added new sets, with increased coverage for helicopters and rare planes

The fuller draft that was written for the train, kept for reference:

### v1.1.0 draft (train opened 2026-08-25)

Covers everything since the public v1.0.0 (build 83): the never-submitted
1.0.1 accumulation plus the v1.1 "Habits & housekeeping" train.

App Store "What's New" (paste into ASC):

> Streaks are here. Catch a plane every day to keep the run alive — Tailspot
> nudges you in the late afternoon before a streak lapses.
>
> Also in this release:
> • Repeat sightings count. The same airframe on a new day (or a new flight)
>   is a fresh catch, points and all.
> • Pinch to zoom on any catch photo, from the reveal or the Hangar.
> • The guess round shows up twice as often — and no longer flashes the
>   route before you've guessed.
> • Route guesses are worth more.
> • Sets got fuller: every catchable type now fills a slot, helicopters
>   included, and McDonnell Douglas planes got their names back.
> • Sharing a catch now includes a link to the app.
> • Snappier capture: the shutter responds instantly and the reveal opens
>   while the catch finishes behind it.
> • Altitude trophies now unlock at their exact advertised heights.
> • Better battery life, friendlier error messages, and a pile of small
>   fixes — including new spotters no longer seeing a wildly wrong
>   leaderboard rank.

TestFlight "What to Test" (tester-notes voice):

> • catch me today and the streak chip lights up from day one — skip
>   tomorrow and my 5pm nudge will find you
> • spotted the same tail twice? on a new day it counts again. double
>   dipping is now legal
> • pinch a catch photo. full-res zoom, straight from the reveal
>
> (Heads-up: the App Store rating sheet never appears on TestFlight builds —
> that's Apple's behavior, not a bug.)

## First-submission checklist (one-time — DONE, kept as the record)

> **This is the v1.0 first-submission setup, completed for the 2026-08-08
> approval. Don't re-run it per release.** The recurring per-release checklist
> (version bump, soak, release notes, privacy-label re-sync, phased release)
> lives in `CONTRIBUTING.md` → "Cutting a release". What stays live here is the
> **nutrition-label table above** — re-check it against `PrivacyInfo.xcprivacy`
> whenever a release changes what data leaves the device.

Prep that must exist first:
- ☐ **Host the updated policy/terms** — port `privacy-policy.md` / `terms.md`
  into `web/public/`, deploy the `web/` Fly app. The app's Settings already
  links `tailspot.app/privacy.html` and `terms.html`.
- ☐ **Resolve the replay camera-mask open item** (see `privacy-policy.md`
  appendix) — it changes one nutrition-label row and one policy sentence.

Then, in App Store Connect (My Apps → Tailspot):
1. ☐ App Information: name, subtitle, category (Games/Casual + Education),
   content rights declaration.
2. ☐ Age rating questionnaire (answers above) → 4+.
3. ☐ App Privacy: enter the nutrition label exactly as the table above;
   set privacy policy URL `https://tailspot.app/privacy.html`.
4. ☐ Pricing & Availability: Free, **all countries/regions**.
5. ☐ Version page: description, promotional text, keywords, support URL
   (`https://tailspot.app`), marketing URL (optional), copyright
   "© 2026 Noah Landesberg".
6. ☐ Upload screenshots (see `screenshot-plan.md`) + optional app preview video.
7. ☐ **App Review notes** — critical for this app: review happens indoors at a
   desk, where the AR view shows an empty sky and catches are impossible.
   Provide: (a) a sentence explaining the app needs open sky + passing
   aircraft, (b) a link to a short screen-recording of a real outdoor catch,
   (c) note that camera + when-in-use location permission are required for the
   core flow, and the app shows a permission-recovery card if denied.
8. ☑ Export compliance: HTTPS-only → "standard encryption, exempt."
   **Resolved permanently** — `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO`
   is set on the app target (and in `Info.plist`), so the per-upload question no
   longer appears. Nothing to do per release.
9. ☑ Select the GA build (TestFlight → the build Noah cuts), submit for review.
10. ☑ After approval: release manually (recommended over auto-release, so the
    backend can be watched during the first hours), then check App Store
    Connect → Crashes and PostHog.

**Outcome:** v1.0.0 (build 83) approved and released 2026-08-08, after one
round-1 rejection under 5.1.1(iv) (onboarding CTA wording, fixed in #170).
