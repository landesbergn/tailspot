# Tailspot

Tailspot is a free plane spotting game for iPhone: point your phone at the sky and it identifies the planes overhead from live ADS-B data, then you tap to catch real planes for your collection. Rarity tiers, sets, trophies, leaderboards and challenges with friends turn every flight overhead into something to collect.

**[Download on the App Store](https://apps.apple.com/app/id6773470079)** · **[tailspot.app](https://tailspot.app)**

<p align="center">
  <img src="marketing/releases/v1.2.6/screenshots-6.9in/01-what-plane.png" alt="Tailspot catch card: a US Navy E-6 Mercury caught overhead, legendary tier, +500 points" width="260">
  <img src="marketing/releases/v1.2.6/screenshots-6.9in/02-hangar.png" alt="The Hangar, Tailspot's collection of caught planes" width="260">
  <img src="marketing/releases/v1.2.6/screenshots-6.9in/07-challenges.png" alt="A Tailspot challenge between friends" width="260">
</p>

**Status:** live on the App Store since August 2026 (v1.0.0), currently at v1.3.2, worldwide, iPhone with iOS 26.2 or later. New builds go through TestFlight first. The catch flow, Hangar collection, scoring and rarity, trophies, leaderboards, challenges, sharing and the production backend are all live. See [PLAN.md §9](PLAN.md) for the ranked backlog and current status, [CHANGELOG.md](CHANGELOG.md) for history, [CONTRIBUTING.md](CONTRIBUTING.md) for the release process, and [CLAUDE.md](CLAUDE.md) for working conventions.

## Goals (v1)

- Make plane spotting feel like a game, not a research project
- Reward repeat engagement
- Build a community of avgeeks and casual users alongside each other

## Non-goals (v1)

- Replacing serious flight trackers (Flightradar24, FlightAware)
- Indoor / non-AR identification
- Real-time multiplayer, trading, Android

## Build and run

iOS app, built via Xcode (`⌘R`) on a physical iPhone. Simulator can't provide GPS/compass/camera, so device is required.

For tighter iteration there is also a Bash-driven deploy loop: `bin/deploy` builds, installs over the paired iPhone's wireless link, and launches the app. `bin/log-start` / `bin/log-tail` capture the device syslog via `idevicesyslog` (system-emitted lines about the app; the app's own `os_log` output still needs Xcode's console). See [CLAUDE.md](CLAUDE.md) for details.

ADS-B data comes from the Tailspot backend (`api.tailspot.app`), so the app needs no per-device credentials — just build and run.

Unit tests via `xcodebuild test -project ios/Tailspot/Tailspot.xcodeproj -scheme Tailspot -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' -only-testing:TailspotTests`.

## Repo layout

See [PLAN.md §8](PLAN.md#8-repo-structure-current). The two deployables are `ios/Tailspot/` (the app) and `backend/` (the Fly.io API at `api.tailspot.app`); `web/` is tailspot.app (the static landing, legal and invite pages; see [web/README.md](web/README.md)), `tools/` holds dataset generators and eval harnesses, and `docs/` carries plans, runbooks, and legal text (historical material in `docs/archive/`).
