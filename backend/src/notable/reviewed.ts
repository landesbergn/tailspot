/**
 * Notable planes: the per-airframe decisions a person has reviewed.
 *
 * mapping.ts maps a whole upstream category to a kind. That is too coarse in
 * three places, and each is settled here by ICAO hex, with the reason.
 *
 * 1. CELEBRITY IS AN ALLOW-LIST. Upstream's celebrity category mixes people
 *    (Kylie Jenner) with the holding companies their jets are registered to
 *    (Falcon Landing LLC). "Celebrity · Falcon Landing LLC" tells a player
 *    nothing, so a row in that category is a `celebrity` only when its hex is
 *    listed in CELEBRITY_AIRFRAMES. Every other row there is a `business` jet
 *    under upstream's operator name (Noah, 2026-12-11). A row upstream adds
 *    later is therefore a business jet until someone lists it here.
 *
 * 2. NAMES WE CORRECT. NAME_OVERRIDES replaces upstream's operator with the
 *    person, for a company-registered jet whose owner is publicly documented,
 *    and fixes upstream misspellings. Check a public source before adding one:
 *    this puts a real person's name on a plane on our say-so.
 *
 * 3. ROWS WE DROP OR MOVE. EXCLUDED_AIRFRAMES removes a row that is wrong
 *    upstream. KIND_OVERRIDES moves a row to the kind that fits it.
 *
 * A US hex is derived from the N-number, so when a registration moves to
 * another aircraft the hex moves with it and upstream's row goes stale. When a
 * celebrity catch looks wrong, check the registration before the code.
 *
 * All keys are lowercase hex.
 */

import type { NotableKind } from "./mapping.js";

/**
 * Upstream celebrity rows that name a person (or carry a name override
 * below). The comment is upstream's registration and operator at review time,
 * 2026-12-11.
 */
export const CELEBRITY_AIRFRAMES: ReadonlySet<string> = new Set([
  "34254b", // EC-KBC Christian Ronaldo (spelling corrected below)
  "43e77a", // M-IABU Alisher Usmanov
  "43ea4a", // M-EDZE Elton John
  "4867e6", // PH-UTL Max Verstappen
  "80169f", // VT-AKV Reliance Commercial Dealers Ltd (named below)
  "a00050", // N1DC Jerry Jones
  "a00187", // N1RP Roger Penske
  "a0998a", // N138GL George Lucas
  "a0aefd", // N143MW Mark Wahlberg
  "a0cf7a", // N151SD Floyd Mayweather
  "a0f9e7", // N162JC Jim Carrey
  "a10d6c", // N167TV Jeffrey Vinik
  "a17907", // N194WM Bill Gates
  "a1820b", // N1969C P. Diddy
  "a1d821", // N218KF Stan Kroenke
  "a1e50a", // N221DG David Geffen
  "a1ede3", // N223TV Jeffrey Vinik
  "a21fe6", // N236MJ Michael Jordan
  "a2a720", // N270GP Troy Aikman
  "a35206", // N313AR Alex Rodriguez
  "a38348", // N3250N Shaq
  "a3975b", // N330RW Russel Wilson (spelling corrected below)
  "a4533a", // N378TP ETPC Aviation (named below)
  "a47b5a", // N3880 Mark Zuckerberg
  "a4a848", // N4DP Green Chair Productions Inc (named below)
  "a4d905", // N411NB Vivek Ramaswamy
  "a55b0c", // N444SC Jay Z
  "a55b7f", // N444WT Matt Damon
  "a55c76", // N44440 Jay-Z
  "a5bf2c", // N47EG Michael Bloomberg
  "a63665", // N5MV Michael Bloomberg
  "a6503c", // N506AB Luke Bryan
  "a67d2e", // N517TW Tiger Woods
  "a6d9e0", // N540W Oprah Winfrey
  "a7135e", // N555QB Judy Sheindlin
  "a77c26", // N5811M Jerry Moss
  "a7c336", // N6GU Harrison Ford
  "a7c7a5", // N600EB Len Blavatnik
  "a7fae3", // N613LF Frank Lowry (spelling corrected below)
  "a80239", // N615KG Robert Kraft
  "a88d6a", // N650HA Marc Benioff
  "a88dda", // N650MN Rory McIlroy
  "a89621", // N652WE Eric Schmidt
  "a8f213", // N676AS Rick Ross
  "a9247d", // N68885 Mark Zuckerberg
  "a950c0", // N7KC Kenny Chesney
  "a95892", // N701DB Dan Bilzerian
  "a97659", // N709DS Steve Ballmer
  "a97aa5", // N71KR Kid Rock
  "a9c5e2", // N729KF Stan Kroenke
  "aa5bc4", // N767CJ Drake
  "aa688a", // N77VA Tom Cruise
  "aadd32", // N8AG Michael Bloomberg
  "aae2f1", // N800MA Marco Andretti
  "ab013e", // N808T Tom Cruise
  "ab0a46", // N810KJ Kylie Jenner
  "ab2404", // N817GS Larry Ellison
  "ab772b", // N838MF Ronald Perelman
  "ac145b", // N878DB Peter Thiel
  "ac39d6", // N887WM Bill Gates
  "ac701e", // N900KS Steven Spielberg
  "acc306", // N921MT Mark Cuban
  "ad56fd", // N959KF Stan Kroenke
]);

/** The name we show in place of upstream's operator. Checked 2026-12-11. */
export const NAME_OVERRIDES: Readonly<Record<string, string>> = {
  // Company-registered, owner publicly documented.
  a4533a: "Tyler Perry", // N378TP, registered to ETPC Aviation LLC, Atlanta
  a4a848: "Phil McGraw", // N4DP, registered to Green Chair Productions Inc, Los Angeles
  "80169f": "Mukesh Ambani", // VT-AKV, Reliance Industries' Boeing 737 MAX 9
  // Upstream misspellings.
  "34254b": "Cristiano Ronaldo",
  a3975b: "Russell Wilson",
  a7fae3: "Frank Lowy",
};

/** Rows that fit another kind better than their category's. */
export const KIND_OVERRIDES: Readonly<Record<string, NotableKind>> = {
  // 3A-MGA, the Prince of Monaco's aircraft, filed upstream under celebrity.
  "4d403f": "government",
};

/** Rows that are wrong upstream. Not notable at all. */
export const EXCLUDED_AIRFRAMES: ReadonlySet<string> = new Set([
  // N830EC. Upstream lists a Challenger 350 of Areus Trilogy LLC (Kelly
  // Loeffler). The registration has been on a 1987 Cessna S550 owned by
  // Avfrac NB LLC since 2025-02-24, so the row stars the wrong plane.
  "ab58c1",
]);
