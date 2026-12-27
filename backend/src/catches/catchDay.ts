/**
 * What a "catch" is, everywhere a catch COUNT shows: one plane, in one
 * Hangar, on one day (Noah, 2026-12-26). The same plane on a later day is
 * another catch; two catch rows for it on one day are one catch. Points are
 * a separate matter and still sum every row.
 *
 * The server stores no local day, so the day is the observer's solar day:
 * `caught_at` shifted by an hour per 15 degrees of longitude. A plain UTC
 * date would cut the day at 4 pm in California, in the middle of an
 * afternoon's spotting. The app uses the phone's own calendar day, so the
 * two can disagree for a repeat catch within an hour or two of midnight.
 */

import { sql } from "drizzle-orm";
import { catches } from "../db/schema.js";

/** The catch's day (a `date`), for drizzle queries over `catches`. */
export const catchDay = sql<string>`((${catches.caughtAt} at time zone 'UTC') + ${catches.observerLon} / 15.0 * interval '1 hour')::date`;

/**
 * The same expression for hand-written SQL over an unaliased `catches`.
 * Keep the two in step.
 */
export const CATCH_DAY_SQL = sql.raw(
  `((caught_at at time zone 'UTC') + observer_lon / 15.0 * interval '1 hour')::date`,
);
