/**
 * Notable by callsign.
 *
 * The directory (directory.ts) lists airframes. Air Force One and Air Force
 * Two are callsigns: whichever aircraft carries the President or the Vice
 * President flies as AF1 or AF2, and the same airframe is an ordinary
 * transport on other days. So a plane is ALSO notable while it broadcasts one
 * of these callsigns, and the callsign's entry wins over the airframe's (a
 * VC-25 flying as AF1 reads "Air Force One", not "USAF").
 *
 * The same callsigns make a catch Legendary (catches/legendaryAirframes.ts);
 * a test keeps the two lists in step. Like every notable flag this is going
 * forward only: it is decided at upload, for a catch the app claimed, and
 * frozen on the row.
 */

import { type Notable, type NotableLookup, makeNotable } from "./mapping.js";

/** Uppercase callsign → what the API says about a plane flying under it. */
export const NOTABLE_CALLSIGNS: ReadonlyMap<string, Notable> = new Map([
  ["AF1", makeNotable("government", "Air Force One")],
  ["AF2", makeNotable("government", "Air Force Two")],
]);

/** The notable entry for a callsign, exact match (case and padding ignored). */
export function notableForCallsign(callsign: string | null | undefined): Notable | undefined {
  if (!callsign) return undefined;
  return NOTABLE_CALLSIGNS.get(callsign.trim().toUpperCase());
}

/**
 * What the API says about one plane as it is flying now: the callsign's entry
 * when it has one, else the airframe's from the directory.
 */
export function notableFor(
  directory: NotableLookup,
  icao24: string,
  callsign: string | null | undefined,
): Notable | undefined {
  return notableForCallsign(callsign) ?? directory.lookup(icao24);
}
