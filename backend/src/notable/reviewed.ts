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
 *    and fixes upstream misspellings. It applies only to a row that is a
 *    reviewed celebrity, so every key must also be in CELEBRITY_AIRFRAMES.
 *    Check a public source before adding one: this puts a real person's name
 *    on a plane on our say-so.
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
 * Upstream celebrity rows that name a person, or carry an owner's name below:
 * hex → upstream's operator as it read when reviewed (2026-12-11). The row is
 * a celebrity only while upstream's operator still reads exactly that. If
 * upstream edits it (a sale, a reassigned registration) the row falls back to
 * a business jet under the new operator, and the snapshot test fails until
 * someone reviews the row again.
 */
export const CELEBRITY_AIRFRAMES: Readonly<Record<string, string>> = {
  "34254b": "Christian Ronaldo", // EC-KBC
  "43e77a": "Alisher Usmanov", // M-IABU
  "43ea4a": "Elton John", // M-EDZE
  "4867e6": "Max Verstappen", // PH-UTL
  "80169f": "Reliance Commercial Dealers Ltd", // VT-AKV
  a00050: "Jerry Jones", // N1DC
  a00187: "Roger Penske", // N1RP
  a0998a: "George Lucas", // N138GL
  a0aefd: "Mark Wahlberg", // N143MW
  a0cf7a: "Floyd Mayweather", // N151SD
  a0f9e7: "Jim Carrey", // N162JC
  a10d6c: "Jeffrey Vinik", // N167TV
  a17907: "Bill Gates", // N194WM
  a1820b: "P. Diddy", // N1969C
  a1d821: "Stan Kroenke", // N218KF
  a1e50a: "David Geffen", // N221DG
  a1ede3: "Jeffrey Vinik", // N223TV
  a21fe6: "Michael Jordan", // N236MJ
  a2a720: "Troy Aikman", // N270GP
  a35206: "Alex Rodriguez", // N313AR
  a38348: "Shaq", // N3250N
  a3975b: "Russel Wilson", // N330RW
  a4533a: "ETPC Aviation", // N378TP
  a47b5a: "Mark Zuckerberg", // N3880
  a4a848: "Green Chair Productions Inc", // N4DP
  a4d905: "Vivek Ramaswamy", // N411NB
  a55b0c: "Jay Z", // N444SC
  a55b7f: "Matt Damon", // N444WT
  a55c76: "Jay-Z", // N44440
  a5bf2c: "Michael Bloomberg", // N47EG
  a63665: "Michael Bloomberg", // N5MV
  a6503c: "Luke Bryan", // N506AB
  a67d2e: "Tiger Woods", // N517TW
  a6d9e0: "Oprah Winfrey", // N540W
  a7135e: "Judy Sheindlin", // N555QB
  a77c26: "Jerry Moss", // N5811M
  a7c336: "Harrison Ford", // N6GU
  a7c7a5: "Len Blavatnik", // N600EB
  a7fae3: "Frank Lowry", // N613LF
  a80239: "Robert Kraft", // N615KG
  a88d6a: "Marc Benioff", // N650HA
  a88dda: "Rory McIlroy", // N650MN
  a89621: "Eric Schmidt", // N652WE
  a8f213: "Rick Ross", // N676AS
  a9247d: "Mark Zuckerberg", // N68885
  a950c0: "Kenny Chesney", // N7KC
  a95892: "Dan Bilzerian", // N701DB
  a97659: "Steve Ballmer", // N709DS
  a97aa5: "Kid Rock", // N71KR
  a9c5e2: "Stan Kroenke", // N729KF
  aa5bc4: "Drake", // N767CJ
  aa688a: "Tom Cruise", // N77VA
  aadd32: "Michael Bloomberg", // N8AG
  aae2f1: "Marco Andretti", // N800MA
  ab013e: "Tom Cruise", // N808T
  ab0a46: "Kylie Jenner", // N810KJ
  ab2404: "Larry Ellison", // N817GS
  ab772b: "Ronald Perelman", // N838MF
  ac145b: "Peter Thiel", // N878DB
  ac39d6: "Bill Gates", // N887WM
  ac701e: "Steven Spielberg", // N900KS
  acc306: "Mark Cuban", // N921MT
  ad56fd: "Stan Kroenke", // N959KF
};

/**
 * The name we show in place of upstream's operator, for a reviewed celebrity
 * row. Checked 2026-12-11 against registry mirrors of the FAA file.
 */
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
  // US registrations that moved to an unrelated aircraft with an unrelated
  // owner, so the row stars the wrong plane. Checked against the FAA
  // registry file dated 2026-12-10. The two I- rows are Skycranes exported to
  // Italy whose old US hex now belongs to another US aircraft.
  "a001e0", // N1VC: listed as Commemorative Air Force Mikoyan-Gurevich MiG-17, now a Socata TBM 700
  "a0e7ea", // N158AC: listed as Erickson Air-Crane S-64F Skycrane, now a Zipline P2 delivery drone
  "a1008d", // N164AC: listed as Erickson Air-Crane S-64E Skycrane, now a DJI AGRAS T100
  "a11ce7", // N171AC: listed as Erickson Air-Crane S-64F Skycrane, now a Sikorsky UH-60L
  "a1822f", // I-CFAI: listed as Vigili del Fuoco S-64F Skycrane, now a homebuilt Air-Cam
  "a18372", // N197PA: listed as Phoenix Air Gulfstream III, now a DJI T40
  "a1d480", // N217LC: listed as Miami Dade Fire & Rescue AgustaWestland AW.139, now a DJI AGRAS T40
  "a2104e", // N232DW: listed as National Aircraft Leasing Corp (DOJ) Cessna 206H Stationair, now a Robinson Helicopter R44 II
  "a22284", // I-CFAM: listed as Vigili del Fuoco S-64F Skycrane, now a homebuilt Sport I
  "a24a03", // N247AC: listed as Erickson Air-Crane S-64E Skycrane, now a Gteex Revolution R-40
  "a25cd5", // N251SR: listed as National Aircraft Leasing Corp (DOJ) Cessna 206H Stationair, now a Cirrus Design Corp SR20
  "a32309", // N301A: listed as Worldwide Aircraft Leasing (DOJ) Cessna 208B Caravan, now a Jabiru J230-SP
  "a35aeb", // N315RR: listed as Department Of Justice (DOJ) Bell 407, now a Cameron A-315 balloon
  "a4cbeb", // N408SB: listed as Aircraft Associates Inc (DOJ) Bell 407, now a Gulfstream Aerospace Corp GVII-G600
  "a5244b", // N430NA: listed as NASA Short C-23, now a Leading Edge Aerial Tech Inc PV100X
  "a56214", // N446NA: listed as NASA Short C-23, now a DJI MATRICE 4E
  "a6a7d3", // N528NA: listed as NASA UC-12B Huron, now a Zipline P2 delivery drone
  "a7e624", // N608NA: listed as NASA Beech T-34C Turbo Mentor, now a Zipline P2 delivery drone
  "a8e205", // N67112: listed as Era Alaska DHC-6 Twin Otter 310, now a de Havilland DHC-2 Beaver
  "a9714d", // N70727: listed as Private DHC-1 Chipmunk 22, now a Robinson Helicopter Company R44 II
  "aa6d15", // N771DM: listed as Laredo Petroleum Cessna Citation CJ3, now a Zipline P2 delivery drone
  "acb947", // N919NA: listed as NASA Northrop T-38N Talon, now a DJI AGRAS T100
]);
