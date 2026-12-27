# Attributions

<!-- Markdown copy of the published page, web/public/attributions.html. Keep
the two in step: change the page and this file together. The REVIEW notes
below are internal and are not on the published page. -->

**Last updated:** October 25, 2026

Tailspot is built on the work of several open data projects, public-domain government databases, and open-source contributors. This page is the canonical credits list.

---

## Live aircraft position data — adsb.fi

Live aircraft positions are provided by **adsb.fi**, a community ADS-B aggregation network based in Finland. Tailspot uses it for personal, non-commercial purposes under adsb.fi's open data terms.

**Source:** https://adsb.fi
**Terms:** https://github.com/adsbfi/opendata

---

## Backup aircraft position data — adsb.lol

When adsb.fi is slow or unreachable, live aircraft positions come from **adsb.lol**, a community ADS-B aggregation network.

**License:** Open Database License (ODbL) 1.0
**License text:** https://opendatacommons.org/licenses/odbl/1-0/
**Source:** https://www.adsb.lol

**Required ODbL attribution statement:**

> This product uses data from adsb.lol, which is made available under the Open Database License (ODbL) v1.0. You are free to copy, distribute, transmit, and adapt this data, provided you attribute adsb.lol and its contributors. If you alter, transform, or build upon this data, you may distribute the resulting data only under the same license. Full license text: https://opendatacommons.org/licenses/odbl/1-0/

> REVIEW: ODbL's "share-alike" condition applies to *produced works* derived from the database. The in-app display of individual position fixes is a "Produced Work" (not a database redistribution) and does not trigger share-alike. However, if Tailspot's leaderboard or hangar ever publicly redistributes a *collection* of flight records derived from adsb.lol, that collection may constitute a "Derivative Database" subject to ODbL share-alike. Have a lawyer confirm the share-alike boundary before launching any feature that publishes aggregated position data.

---

## Flight routes — adsb.lol route database

Origin and destination airports for scheduled flights are looked up by callsign through **adsb.lol**'s route API, which serves the community-maintained **Virtual Radar Server standing data**.

**License:** CC0 1.0 (public domain dedication)
**Source:** https://github.com/vradarserver/standing-data, served via adsb.lol (https://github.com/adsblol/api)

---

## Aircraft registry data — FAA Releasable Aircraft Database

Aircraft registration and identity data for US-registered aircraft (N-numbers) is sourced from the **FAA Releasable Aircraft Database**.

**License:** Public domain
**Source:** https://www.faa.gov/licenses_certificates/aircraft_certification/aircraft_registry/releasable_aircraft_download
**Credit note:** Per the FAA: "All digital products published by the FAA are in the public domain… a written release or credit is not required." This credit is provided as a courtesy.

---

## Worldwide aircraft registry data — ADS-B Exchange

Registrations and type designators for aircraft registered outside the US come from the **ADS-B Exchange** basic aircraft database, which draws on government registries and community contributions. Registry details are also filled in from the live position feeds above as aircraft are seen.

**Source:** https://www.adsbexchange.com

> REVIEW: ADS-B Exchange publishes no explicit license for `basic-ac-db`, and its site states that commercial use requires written authorization. Confirm Tailspot's use (imported into the backend registry, served to the App Store app) is permitted, or get written OK, before relying on further imports.

---

## Notable aircraft — plane-alert-db

The notable-aircraft flag shown on some planes and catches comes from a filtered extract of **plane-alert-db**, a community-maintained list of notable aircraft. Copyright © 2022–2024 SDR-Enthusiasts, Ramon F. Kolb (kx1t), and contributors.

**License:** Open Database License (ODbL) 1.0. Tailspot's extract is offered under the same license.
**License text:** https://opendatacommons.org/licenses/odbl/1-0/
**Source:** https://github.com/sdr-enthusiasts/plane-alert-db

---

## Airports and airlines — OurAirports and Virtual Radar Server standing data

The airport table bundled with the app comes from **OurAirports**. The airline name table bundled with the app comes from the **Virtual Radar Server standing data**.

**OurAirports license:** Public domain
**Standing data license:** CC0 1.0 (public domain dedication)
**Source:** https://ourairports.com/data/, https://github.com/vradarserver/standing-data

---

## Aircraft type designators — ICAO DOC 8643

Aircraft type identification uses type designators from **ICAO Document 8643 — Aircraft Type Designators**, published by the International Civil Aviation Organization.

**Source:** https://www.icao.int/publications/DOC8643/Pages/default.aspx
**Note:** DOC 8643 is a publicly accessible aeronautical reference. Type designators are factual identifiers (e.g., "B738" for the Boeing 737-800) and are not subject to creative copyright protection. This reference is used for aircraft identification, not for redistribution of the publication.

> REVIEW: ICAO publishes DOC 8643 as a public reference, but ICAO's broader publications carry copyright notices ("© ICAO"). The specific type-designator strings (short codes + manufacturer/model names) are widely treated as factual data and unlikely to attract copyright, but confirm with a lawyer if you plan to reproduce large extracts of the document's textual descriptions rather than just the designator codes and model names.

---

## Aircraft photos — Planespotters.net

Aircraft photographs shown in the app are provided by **Planespotters.net** via their API. Each photograph is credited to its individual photographer as returned by the API.

**Source:** https://www.planespotters.net
**Per-photo attribution:** Photographer name and link are displayed alongside each photo in the app, as required by Planespotters.net's terms of use.

> REVIEW: Review Planespotters.net's API terms before public beta and App Store launch to confirm that the photographer attribution displayed in the app satisfies their requirements. Their terms may specify minimum attribution display size or link requirements; confirm the in-app display meets the bar.

---

## Aircraft type photos — Wikimedia Commons

When Planespotters.net has no photo of a specific aircraft, the back of its catch card shows a freely licensed photo of the aircraft type from **Wikimedia Commons**.

**Source:** https://commons.wikimedia.org
**Licenses:** Public domain, CC0, CC BY or CC BY-SA, varying by photo.
**Per-photo attribution:** The author and license short name are shown under each photo in the app, and the photo and its credit link to the file's Commons page.

---

## Aircraft type information — Wikipedia and Wikidata

The back of a catch card shows the opening sentences of the aircraft type's English **Wikipedia** article, unedited, with a link to the article, and facts (first flight, number built, wingspan, length) from **Wikidata**, bundled with the app.

**Wikipedia text license:** CC BY-SA 4.0 (https://creativecommons.org/licenses/by-sa/4.0/), credited in the app as "From Wikipedia · CC BY-SA 4.0"
**Wikidata license:** CC0 1.0 (https://creativecommons.org/publicdomain/zero/1.0/)
**Source:** https://en.wikipedia.org, https://www.wikidata.org

---

## On-device airplane detection — YOLOX

Tailspot's visual-confirmation feature — which snaps the aiming reticle onto the detected aircraft — uses an on-device CoreML model derived from **YOLOX-Small**, pre-trained on the COCO dataset.

**License:** Apache License 2.0
**License text:** https://www.apache.org/licenses/LICENSE-2.0
**Source:** https://github.com/Megvii-BaseDetection/YOLOX (Megvii BaseDetection)
**Note:** The bundled model is a weight-quantized (INT8) CoreML conversion of the stock YOLOX-S COCO checkpoint, distributed under Apache-2.0 via the pixeltable-yolox project. Weights are unmodified beyond quantization.

---

## Typography — B612 Mono

The B612 Mono typeface is used in the app's UI.

**License:** SIL Open Font License 1.1 (OFL 1.1)
**License text:** https://openfontlicense.org/
**Creator:** Airbus, via the B612 project
**Source:** https://b612-font.com

The OFL permits use, distribution, and modification of the font, provided the font is not sold by itself and derivative fonts use a different reserved font name.

---

## Open-source software

The iOS app includes the **PostHog iOS SDK** for product analytics.

**License:** MIT License — Copyright © 2023 PostHog
**Source:** https://github.com/PostHog/posthog-ios

---

## Apple trademarks

Tailspot is distributed through the App Store and displays Apple's "Download on the App Store" badge, used unmodified under [Apple's Marketing Resources and Identity Guidelines](https://developer.apple.com/app-store/marketing/guidelines/).

Apple, the Apple logo, and iPhone are trademarks of Apple Inc., registered in the U.S. and other countries and regions. App Store is a service mark of Apple Inc.

Tailspot is not affiliated with, sponsored by, or endorsed by Apple Inc.
