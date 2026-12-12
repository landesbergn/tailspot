/**
 * Airframes that score as Legendary whatever their typecode's tier.
 *
 * Rarity is otherwise a property of the TYPE (registry → typecode → tier).
 * That undersells a few individual aircraft: Air Force One is a 747, and a
 * 747-8 is Epic, so a catch of the President's plane scored like a cargo
 * 747-8 (two players, 2026-12-12, 225 points each). The planes listed here
 * are Legendary by airframe (scoring v13, Noah's call).
 *
 * A short hand-reviewed list by ICAO hex, lowercase. Adding one is a scoring
 * LOGIC change: bump `CURRENT_SCORING_VERSION` and rescore, so past catches
 * of the airframe float up with it.
 *
 * The canonical copy is `ios/Tailspot/Tailspot/legendary-airframes.json`,
 * bundled by the app, which shows the same tier on the catch card.
 * `points.parity.test.ts` and the iOS `LegendaryAirframesParityTests` pin
 * both literals to that file.
 */
export const LEGENDARY_AIRFRAMES: ReadonlySet<string> = new Set([
  // The presidential 747s, the aircraft that fly as Air Force One.
  "adfdf8", // 82-8000, VC-25A
  "adfdf9", // 92-9000, VC-25A
  "af83f3", // USAF 747-8, flew as AF1 on 2026-12-12
]);

/** True when the airframe is Legendary by hex, whatever its typecode. */
export function isLegendaryAirframe(icao24: string): boolean {
  return LEGENDARY_AIRFRAMES.has(icao24.trim().toLowerCase());
}
