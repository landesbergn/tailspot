/**
 * Leaderboard window math.
 *
 * Weeks and months are CALENDAR periods that turn over at midnight US Eastern
 * time (`America/New_York`, so the boundary follows daylight saving): a week
 * starts Monday 00:00 Eastern, a month on the 1st 00:00 Eastern (Noah,
 * 2026-12-14). Two weeks a year are therefore 167 or 169 hours long.
 *
 * Until that date the boundaries were midnight UTC (Noah, 2026-07-09), and
 * every champion decided before the change was decided on those. So each
 * period has ONE fixed start that depends on which period it is:
 *
 *   - the week of Monday 2026-12-14 and every earlier week start 00:00 UTC;
 *   - December 2026 and every earlier month start 00:00 UTC;
 *   - everything later starts 00:00 Eastern.
 *
 * A period ends where the next one starts, so the last UTC-started week and
 * month each run five hours long (to 05:00 UTC) and no catch falls between
 * two periods or into both.
 *
 * A period's KEY is its start's calendar date, "YYYY-MM-DD" (the Monday, the
 * 1st): what `weekly_champions.week_start` and `monthly_champions.month_start`
 * store and what goes on the wire. Midnight Eastern is 04:00 or 05:00 UTC on
 * that same date, so `periodKey` reads the key off either kind of start.
 *
 * Every function is pure (Date in → Date out, inputs never mutated).
 */

/** The leaderboard windows the API accepts. */
export type LeaderboardWindow = "week" | "month" | "all";

/**
 * Parse the `window` query param. Absent or unrecognized values fall back to
 * "all" — old clients send no param and must see the all-time board unchanged.
 */
export function parseWindow(v: unknown): LeaderboardWindow {
  return v === "week" || v === "month" ? v : "all";
}

/** The timezone whose midnight turns a week or a month over. */
export const BOUNDARY_TIME_ZONE = "America/New_York";

/** The last week (its Monday) that starts at 00:00 UTC rather than Eastern. */
const LAST_UTC_WEEK_MS = Date.UTC(2026, 11, 14);

/** The last month (its 1st) that starts at 00:00 UTC rather than Eastern. */
const LAST_UTC_MONTH_MS = Date.UTC(2026, 11, 1);

const HOUR_MS = 60 * 60 * 1000;
const DAY_MS = 24 * HOUR_MS;

const easternClock = new Intl.DateTimeFormat("en-US", {
  timeZone: BOUNDARY_TIME_ZONE,
  hourCycle: "h23",
  year: "numeric",
  month: "numeric",
  day: "numeric",
  hour: "numeric",
});

/**
 * The instant of 00:00 Eastern on the calendar date that `dayMs` (a midnight
 * UTC) names. Eastern is UTC−4 in summer and UTC−5 in winter, and the clock
 * only ever changes at 02:00, so midnight always exists exactly once: it is
 * whichever of 04:00 and 05:00 UTC reads as hour 0 of that date in New York.
 */
function easternMidnightMs(dayMs: number): number {
  const day = new Date(dayMs);
  for (const offsetHours of [4, 5]) {
    const candidate = dayMs + offsetHours * HOUR_MS;
    const parts = easternClock.formatToParts(new Date(candidate));
    const part = (type: string) => Number(parts.find((p) => p.type === type)?.value);
    if (
      part("hour") === 0 &&
      part("day") === day.getUTCDate() &&
      part("month") === day.getUTCMonth() + 1 &&
      part("year") === day.getUTCFullYear()
    ) {
      return candidate;
    }
  }
  throw new Error(`no Eastern midnight found for ${day.toISOString()}`);
}

/** When the week keyed by Monday `mondayMs` (a midnight UTC) starts. */
function weekBoundaryMs(mondayMs: number): number {
  return mondayMs <= LAST_UTC_WEEK_MS ? mondayMs : easternMidnightMs(mondayMs);
}

/** When the month keyed by `firstMs` (midnight UTC on a 1st) starts. */
function monthBoundaryMs(firstMs: number): number {
  return firstMs <= LAST_UTC_MONTH_MS ? firstMs : easternMidnightMs(firstMs);
}

/** Midnight UTC of the Monday keying the week that contains `d`. */
function weekMondayMs(d: Date): number {
  // JS `getUTCDay()` numbers Sunday 0 … Saturday 6; `(day + 6) % 7` re-bases
  // that to "days since Monday".
  const daysSinceMonday = (d.getUTCDay() + 6) % 7;
  const monday = Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate() - daysSinceMonday);
  // A week never starts before its Monday's 00:00 UTC, so the UTC date's
  // Monday is this week or, in the first hours of an Eastern-started week's
  // Monday, the one after it.
  return weekBoundaryMs(monday) <= d.getTime() ? monday : monday - 7 * DAY_MS;
}

/** Midnight UTC of the 1st keying the month that contains `d`. */
function monthFirstMs(d: Date): number {
  const first = Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 1);
  return monthBoundaryMs(first) <= d.getTime()
    ? first
    : Date.UTC(d.getUTCFullYear(), d.getUTCMonth() - 1, 1);
}

/** The first of the month `months` after the one `firstMs` names (negative allowed). */
function shiftMonthMs(firstMs: number, months: number): number {
  const first = new Date(firstMs);
  // `Date.UTC` normalizes month 12 / −1 into the neighbouring year.
  return Date.UTC(first.getUTCFullYear(), first.getUTCMonth() + months, 1);
}

/** The start of the week containing `d`. */
export function weekStart(d: Date): Date {
  return new Date(weekBoundaryMs(weekMondayMs(d)));
}

/** The start of the week after the one containing `d` — the week window's `resetsAt`. */
export function nextWeekStart(d: Date): Date {
  return new Date(weekBoundaryMs(weekMondayMs(d) + 7 * DAY_MS));
}

/** The start of the week before the one containing `d` — the last closed week. */
export function previousWeekStart(d: Date): Date {
  return new Date(weekBoundaryMs(weekMondayMs(d) - 7 * DAY_MS));
}

/** The start of the month containing `d`. */
export function monthStart(d: Date): Date {
  return new Date(monthBoundaryMs(monthFirstMs(d)));
}

/** The start of the month after the one containing `d` — the month window's `resetsAt`. */
export function nextMonthStart(d: Date): Date {
  return new Date(monthBoundaryMs(shiftMonthMs(monthFirstMs(d), 1)));
}

/** The start of the month before the one containing `d` — the last closed month. */
export function previousMonthStart(d: Date): Date {
  return new Date(monthBoundaryMs(shiftMonthMs(monthFirstMs(d), -1)));
}

/**
 * The key ("YYYY-MM-DD") of the period that starts at `start`: the wire/DB
 * format for `weekly_champions.week_start` and `monthly_champions.month_start`.
 * Pass a period START (what the functions above return), not any instant.
 */
export function periodKey(start: Date): string {
  return start.toISOString().slice(0, 10);
}
