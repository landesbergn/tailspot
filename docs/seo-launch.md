# SEO launch: the steps only Noah can do

Companion to the crawlability PR (How it works page, JSON-LD, robots/sitemap,
canonicals, IndexNow; see `web/README.md` → "Search engines and AI
crawlers"). Everything below needs your accounts, so none of it is done.
Drafted 2026-11-28.

Background: Google already indexes tailspot.app, but a non-Google web search
for "best plane spotting game iPhone" and "Tailspot plane spotting app"
returned nothing for us. Several non-Google engines (DuckDuckGo, Yahoo,
Ecosia) build on Bing's results, and Bing is the main IndexNow participant,
so Bing is the first account to set up.

## 0. Deploy first

Bing and IndexNow should see the new pages, so deploy before step 1:

```sh
web/deploy --dry-run   # from an up-to-date main, after the PR merges
web/deploy
```

Then run the curl checklist in `web/README.md` → "Search engines and AI
crawlers". It checks the www → apex 301 and that the association file and
`/c/` still answer on www, which the preview app can't exercise.

## 1. Bing Webmaster Tools

1. Go to <https://www.bing.com/webmasters> and sign in (Microsoft, Google or
   Facebook account).
2. **Fastest path: "Import your sites from Google Search Console".** Bing
   copies the verified site and its sitemaps from GSC, so there is no
   separate verification step. Pick `tailspot.app` (the domain property, if
   that's what GSC has).
3. If you'd rather add it by hand ("Add your site manually"), enter
   `https://tailspot.app/` and verify with one of:
   - **DNS (recommended, no deploy):** add the CNAME record Bing shows at
     Namecheap. It covers the domain without touching the site.
   - **HTML meta tag** or **BingSiteAuth.xml**: either one needs a web
     deploy. Send me the tag or file and I'll add it in a PR.
4. **Sitemaps → Submit sitemap:** `https://tailspot.app/sitemap.xml`
5. **URL Inspection:** inspect `https://tailspot.app/` and request indexing.
6. **IndexNow** is already wired: `web/deploy` sends changed URLs on every
   deploy with the key at `https://tailspot.app/16147985971573ef518b036a6f5d03b3.txt`.
   Bing Webmaster Tools → IndexNow should start listing submissions after
   the first `web/deploy`. Nothing to configure.
7. Optional, same session: the **Site Explorer / SEO reports** list crawl
   errors. Expect `/c/CODE` 302s to show as redirects; they're fine.

Also worth doing once, since you're in GSC: submit the same sitemap in
Google Search Console → Sitemaps, and inspect `https://www.tailspot.app/`
to confirm Google now sees the 301 to the apex.

## 2. App Store Connect: subtitle, keywords, description

The name stays `Tailspot: Catch Real Planes` (27 chars). Apple indexes the
name, subtitle and keyword field together, so words already in the name
(catch, real, planes, Tailspot) are left out of the other two. "Plane" in
the subtitle is kept anyway: it's part of the phrase "plane spotting", and
singular and plural aren't guaranteed to match each other.

Subtitle and keywords only change with a new version submission. Promotional
text changes any time, but Apple doesn't index it for search.

### Subtitle (30 chars max)

| | Value | Chars |
|---|---|---|
| **Current** (live listing, 2026-11-28) | `The plane spotting game` | 23 |
| **Proposed** | `The AR plane spotting game` | 26 |
| Alternative | `Plane spotting game, live ID` | 28 |

"AR" is the hook in the screenshots and costs three characters. The
alternative trades it for "ID", aimed at people searching "identify plane".

### Keyword field (100 chars max)

The live keyword field isn't public. The value below is the one recorded at
the v1.0 submission in `docs/ga/appstore-listing.md` (gitignored, so not in
a fresh checkout). **Check App Store
Connect for the real current value before replacing it.**

| | Value | Chars |
|---|---|---|
| **Current** (as recorded for v1.0; confirm in ASC) | `planespotting,spotter,aircraft,flight,radar,aviation,avgeek,adsb,sky,catch,collect,airline,tracker` | 98 |
| **Proposed** | `spotter,aircraft,airplane,flight,aviation,avgeek,adsb,radar,identify,airline,jet,military,airport` | 97 |

What changed and why:
- **Dropped** `planespotting` (the subtitle now carries "plane spotting" as
  two words, which is how people type it), `catch` (in the name), `sky`
  and `collect` (low intent, and "collect" is weak as a search term),
  `tracker` (draws flight-tracker searches the app deliberately doesn't
  serve).
- **Added** `airplane` (US spelling people search), `identify` ("identify
  plane overhead"), `jet`, `military` (legendary-tier catches are a big
  draw), `airport`.
- No competitor or trademark names; no spaces after commas.

### First three lines of the description

Only these show before "more" on the product page, so they carry the pitch.

**Current:**

> Point up at a plane and Tailspot tells you the make, model, airline, and route based on live air-traffic data. Tap to catch it and add it to your collection. Some planes are common, while others are uncommon, rare, or epic.

**Proposed:**

> Tailspot is the plane spotting game for iPhone. Point your phone at a plane overhead and it identifies the make, model, airline and route from live ADS-B data. Tap to catch it.
>
> Every catch has a rarity, from common to legendary: an everyday A320, a 747-400, a U-2. Fill your Hangar, unlock trophies and climb the weekly leaderboards.
>
> Free, with no ads and no account. Race up to 10 players in challenges to see who catches the most planes.

Notes:
- The current text stops at "epic", but the app has a fifth tier
  (legendary, 500 points) that the listing never mentions.
- The current bullet says "Race up to 10 friends". The backend caps a
  challenge at 10 participants including you, so "up to 10 players" is
  the accurate version.
- Every claim matches the FAQ on tailspot.app/how-it-works.html, so the site and the listing say the
  same things.

## 3. Outreach targets

Checked 2026-11-28, read only: each page was opened and its newest post
dated. Nothing was submitted, posted or signed up for. "Active" means a dated
post within the last few weeks.

### Verified targets (15)

| # | Target | Type | Activity seen | Route in | Fit |
|---|---|---|---|---|---|
| 1 | [Spotterguide.net](https://www.spotterguide.net/) | AvGeek blog | Guide dated Nov 22, 2026; comments Nov 27 | [/contact/](https://www.spotterguide.net/contact/) | Pure plane-spotting audience. Best fit. |
| 2 | [The Aviationist](https://theaviationist.com/) | AvGeek blog | Articles dated Nov 28, 2026 | [/contact/](https://theaviationist.com/contact/) | Military-heavy and spotter-heavy. Legendary-tier catches (E-6, U-2) are the hook. |
| 3 | [AirlineGeeks](https://airlinegeeks.com/) | AvGeek blog | Articles dated Nov 27, 2026 | [/contactus/](https://airlinegeeks.com/contactus/), or an op-ed | Self-described avgeek readership. |
| 4 | [Simple Flying](https://simpleflying.com/) | AvGeek news | Forum thread Nov 21; posts "8 hours ago" | [/contact/](https://simpleflying.com/contact/) (news tips) | Very large; runs listicles apps can land in. |
| 5 | [Airways Magazine](https://airwaysmag.com/) | AvGeek magazine | Article dated Nov 28, 2026 | [/contact](https://airwaysmag.com/contact) | Enthusiast readership. |
| 6 | [AeroXplorer](https://aeroxplorer.com/) | AvGeek news + photos | Article "6 hours ago" | [contact.php](https://aeroxplorer.com/contact.php) | Has a photo leaderboard, so its readers already treat spotting as a game. |
| 7 | [One Mile at a Time](https://onemileatatime.com/) | Travel/aviation blog | Post dated Nov 20; another "3 hours ago" | "Share Your Story" form | Big avgeek-leaning audience. |
| 8 | [9to5Mac](https://9to5mac.com/) | App/Apple news | Article dated Nov 28, 2026 | [Tips form](https://9to5mac.com/contact/) | Large iPhone audience; covers indie apps. |
| 9 | [MacStories](https://www.macstories.net/) | App coverage | Newest item Nov 27 (dated by its image upload, so inferred) | No contact page linked; reach the editors through their socials | Influential for indie apps, and picky. |
| 10 | [iDownloadBlog](https://www.idownloadblog.com/) | App/Apple news | Article dated Nov 27, 2026 | [/contact/](https://www.idownloadblog.com/contact/) | iPhone how-tos and app picks. |
| 11 | [MacRumors forums: iOS Apps](https://forums.macrumors.com/forums/ios-apps-and-apple-arcade.133/) | Community | "[Developer]" threads this week; reply 56 min before the check | One thread, "[Developer]" prefix | Developers may post their own app; read the sticky "iOS application developers: Read Before Posting!" first. |
| 12 | [Product Hunt](https://www.producthunt.com/) | Launch platform | Daily launches through Nov 28 | Self-launch from a personal account | See the launch notes below. |
| 13 | [Hacker News: Show HN](https://news.ycombinator.com/showhn.html) | Community | New Show HNs within minutes | "Show HN: …" post | The geometric ADS-B identification is the story here, not the game. |
| 14 | [PPRuNe: Spectators Balcony (Spotters Corner)](https://www.pprune.org/) | Forum | Spotters Corner post Nov 28, 2026 | Forum post (account) | Pilots and spotters; skeptical of promotion. Read the forum rules first. |
| 15 | [ADS-B Exchange Discord](https://discord.gg/ad8SSMpWvH) (linked from adsbexchange.com) | Community | About 14,000 members, about 1,800 online | Join, read #rules, then post | ADS-B hobbyists. Channel rules weren't visible without joining. |

Courtesy contact, not a promo channel: **adsb.lol** ([GitHub](https://github.com/adsblol),
IRC #adsblol on Libera). Tailspot runs on its data, so a "built on adsb.lol"
note to the project is a natural fit. The GitHub org is active (pushes on
Nov 20 and Nov 28); IRC activity was not checked.

**Not verified, so not in the list:**
- **Subreddits:** r/planespotting, r/aviation, r/ADSB, r/flightradar24,
  r/iosgaming and r/AppHookup. Reddit wouldn't load for automated
  checking. These are probably the highest-fit targets, so open each
  sidebar yourself for activity and self-promotion rules. An older mirror
  suggests r/iosgaming wants a "[Dev]" tag and Saturday-only
  self-promotion; confirm that before posting.
- **Airliners.net forum** (paywalled to bots), **Planespotters.net** and
  **JetPhotos** (403). All three are likely active and relevant.
- **TouchArcade** shut down (its page reads "Game over") and **AppAdvice**
  no longer resolves, so skip both.

### Pitch drafts, by type

Every claim below is on tailspot.app/how-it-works.html or the listing, so nothing needs
fact-checking twice. Replace the bracketed parts.

**AvGeek blogs and news (1–7)**, by email or tips form:

> Subject: A plane spotting game that IDs real aircraft overhead
>
> Hi [name], I built Tailspot, a free iPhone game for plane spotters. You
> point your phone at a plane overhead, it matches your position, heading
> and camera angle against live ADS-B (via adsb.lol's community
> receivers), and you tap to catch the actual aircraft. Catches are tiered
> from common to legendary: an A320 is common; an E-6 Mercury or a U-2 is
> legendary. Players fill a Hangar, complete sets, and race friends in
> challenges. [One line tying it to their coverage, e.g. "Your spotting
> guides are exactly where people would use it."] No ads, no account. App
> Store: https://apps.apple.com/app/id6773470079 · https://tailspot.app.
> Happy to send screenshots or real catch photos. [Name]

**App and Apple sites (8–10)**, tips form, shorter:

> Tailspot (free, iPhone) turns plane spotting into a collection game:
> point at a plane overhead and it's identified from live ADS-B data, by
> geometry rather than image recognition, then you tap to catch it.
> Five rarity tiers, leaderboards, and challenges with up to 10 players.
> No ads, no IAP, no account. https://apps.apple.com/app/id6773470079

**Forums and communities (11, 14, 15)**: one post, written as the
developer and asking for feedback, not downloads:

> [Developer] Tailspot: point your iPhone at a plane, catch the real
> aircraft
>
> I'm the solo developer. Tailspot identifies the plane you're pointing at
> from live ADS-B (adsb.lol), using your GPS, compass and camera angle, and
> lets you catch it into a collection: common through legendary,
> leaderboards, and challenges with friends. It's free, with no ads or
> account. I'd love feedback from people who actually spot, especially on
> how rarity is tiered for what you see where you are. [link]

**Show HN (13):** lead with the engineering:

> Show HN: Tailspot – identify the plane overhead from ADS-B and your
> phone's sensors
>
> [2–3 sentences in the first comment: identification is geometric (GPS +
> true-north heading + camera elevation matched against live ADS-B
> positions), the bracket detector only snaps onto the plane and never
> decides which plane it is, and why: a catch has to be real.] Free
> iPhone app, no signup.

**Product Hunt (12):**
- Free; launch from a personal account with a verified email. You can hunt
  it yourself. Schedule 1–30 days ahead; it goes live at 12:01 AM PT.
- Needs: name (≤40), tagline (≤60), description (≤500), square logo (240×240),
  at least one gallery image (1270×760), up to three tags. Post a maker comment.
- Don't ask for upvotes, run vote-linked giveaways, or mass-DM people.
- Tagline: `Point your iPhone at a plane overhead and catch it` (50)
- Description: `Tailspot is a free plane spotting game for iPhone. Point your phone at a plane overhead and it's identified from live ADS-B data, then tap to catch it. Five rarity tiers from common to legendary, a Hangar to fill, leaderboards, and challenges with up to 10 players. No ads, no account.` (≈290)
- Gallery: the v1.2.6 App Store screenshots in
  `marketing/releases/v1.2.6/screenshots-6.9in/` need cropping to 1270×760,
  or use `web/public/img/og-image.jpg` (1200×630) as the first image.

**Subreddits** (once checked): use the forum draft. Post where the rules
allow it, and stay around to answer the comments.
