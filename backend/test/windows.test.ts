import { describe, expect, it } from "vitest";
import {
  monthStart,
  nextMonthStart,
  nextWeekStart,
  parseWindow,
  periodKey,
  previousMonthStart,
  previousWeekStart,
  weekStart,
} from "../src/identity/windows.js";

/**
 * Window math. Weeks start Monday 00:00 US Eastern and months on the 1st
 * 00:00 Eastern; up to the week of 2026-12-14 and December 2026 they started
 * 00:00 UTC. Covered here: the old UTC periods (unchanged), the changeover,
 * Eastern periods in winter and summer, both daylight-saving weeks, and
 * year wraps.
 */

/** Shorthand: a UTC instant. */
function utc(
  y: number,
  m1: number, // 1-based month, like a human reads a date
  d: number,
  h = 0,
  min = 0,
): Date {
  return new Date(Date.UTC(y, m1 - 1, d, h, min));
}

const iso = (d: Date) => d.toISOString();
const HOUR_MS = 3_600_000;

describe("parseWindow", () => {
  it("accepts the two named windows and falls back to all on anything else", () => {
    expect(parseWindow("week")).toBe("week");
    expect(parseWindow("month")).toBe("month");
    expect(parseWindow("all")).toBe("all");
    expect(parseWindow(undefined)).toBe("all"); // old clients: no param
    expect(parseWindow("WEEK")).toBe("all"); // case-sensitive by contract
    expect(parseWindow("fortnight")).toBe("all");
    expect(parseWindow(7)).toBe("all");
  });
});

describe("weeks before the changeover (00:00 UTC)", () => {
  it("maps every day of a week to its Monday (incl. the Sunday edge, JS day 0)", () => {
    const monday = utc(2026, 7, 6); // Mon 2026-07-06
    for (let offset = 0; offset < 7; offset++) {
      expect(iso(weekStart(utc(2026, 7, 6 + offset, 15, 30)))).toBe(iso(monday));
    }
    expect(iso(weekStart(utc(2026, 7, 13)))).toBe(iso(utc(2026, 7, 13)));
  });

  it("is exact at the boundary: Monday 00:00:00.000 UTC belongs to the new week", () => {
    expect(iso(weekStart(utc(2026, 7, 6, 0, 0)))).toBe("2026-07-06T00:00:00.000Z");
    const justBefore = new Date(utc(2026, 7, 6).getTime() - 1);
    expect(iso(weekStart(justBefore))).toBe("2026-06-29T00:00:00.000Z");
  });

  it("gives the next and the previous week", () => {
    expect(iso(nextWeekStart(utc(2026, 7, 11, 12)))).toBe("2026-07-13T00:00:00.000Z");
    expect(iso(previousWeekStart(utc(2026, 7, 11, 12)))).toBe("2026-06-29T00:00:00.000Z");
  });
});

describe("the changeover week (Mon 2026-12-14)", () => {
  it("starts at 00:00 UTC and ends at 00:00 Eastern the next Monday, 5 hours long", () => {
    const start = utc(2026, 12, 14);
    const end = utc(2026, 12, 21, 5); // 00:00 EST
    for (const d of [
      start,
      utc(2026, 12, 14, 3),
      utc(2026, 12, 17, 12),
      utc(2026, 12, 21, 4, 59),
    ]) {
      expect(iso(weekStart(d))).toBe(iso(start));
      expect(iso(nextWeekStart(d))).toBe(iso(end));
      expect(iso(previousWeekStart(d))).toBe("2026-12-07T00:00:00.000Z");
    }
    expect(end.getTime() - start.getTime()).toBe((7 * 24 + 5) * HOUR_MS);
  });

  it("hands over to the first Eastern week at 05:00 UTC on Dec 21", () => {
    const d = utc(2026, 12, 21, 5);
    expect(iso(weekStart(d))).toBe("2026-12-21T05:00:00.000Z");
    expect(iso(previousWeekStart(d))).toBe("2026-12-14T00:00:00.000Z");
    expect(iso(nextWeekStart(d))).toBe("2026-12-28T05:00:00.000Z");
  });

  it("puts every instant in exactly one week, hour by hour across the change", () => {
    let previous = weekStart(utc(2026, 12, 1));
    for (let t = utc(2026, 12, 1).getTime(); t < utc(2027, 1, 12).getTime(); t += HOUR_MS) {
      const d = new Date(t);
      const start = weekStart(d);
      const next = nextWeekStart(d);
      expect(start.getTime()).toBeLessThanOrEqual(t);
      expect(next.getTime()).toBeGreaterThan(t);
      // Weeks only move forward, and a new one starts exactly where the last ended.
      if (start.getTime() !== previous.getTime()) {
        expect(iso(start)).toBe(iso(nextWeekStart(previous)));
        expect(iso(previousWeekStart(d))).toBe(iso(previous));
        previous = start;
      }
    }
  });
});

describe("weeks after the changeover (00:00 Eastern)", () => {
  it("starts Monday 00:00 EST (05:00 UTC) in winter", () => {
    // Sun 2027-01-10 23:59 Eastern is still the week of Jan 4.
    expect(iso(weekStart(utc(2027, 1, 11, 4, 59)))).toBe("2027-01-04T05:00:00.000Z");
    expect(iso(weekStart(utc(2027, 1, 11, 5)))).toBe("2027-01-11T05:00:00.000Z");
    expect(iso(nextWeekStart(utc(2027, 1, 13, 12)))).toBe("2027-01-18T05:00:00.000Z");
  });

  it("starts Monday 00:00 EDT (04:00 UTC) in summer", () => {
    expect(iso(weekStart(utc(2027, 7, 12, 3, 59)))).toBe("2027-07-05T04:00:00.000Z");
    expect(iso(weekStart(utc(2027, 7, 12, 4)))).toBe("2027-07-12T04:00:00.000Z");
    expect(iso(nextWeekStart(utc(2027, 7, 14)))).toBe("2027-07-19T04:00:00.000Z");
  });

  it("the spring-forward week is 167 hours and the fall-back week 169", () => {
    // Clocks go forward Sun 2027-03-14 and back Sun 2027-11-07.
    const spring = weekStart(utc(2027, 3, 10));
    expect(iso(spring)).toBe("2027-03-08T05:00:00.000Z");
    expect(iso(nextWeekStart(spring))).toBe("2027-03-15T04:00:00.000Z");
    expect(nextWeekStart(spring).getTime() - spring.getTime()).toBe(167 * HOUR_MS);

    const fall = weekStart(utc(2027, 11, 3));
    expect(iso(fall)).toBe("2027-11-01T04:00:00.000Z");
    expect(iso(nextWeekStart(fall))).toBe("2027-11-08T05:00:00.000Z");
    expect(nextWeekStart(fall).getTime() - fall.getTime()).toBe(169 * HOUR_MS);
  });

  it("wraps the year: early-January days belong to a December Monday", () => {
    // Fri 2027-01-01 → week started Mon 2026-12-28 00:00 EST.
    expect(iso(weekStart(utc(2027, 1, 1, 12)))).toBe("2026-12-28T05:00:00.000Z");
    expect(iso(nextWeekStart(utc(2026, 12, 31)))).toBe("2027-01-04T05:00:00.000Z");
  });
});

describe("months", () => {
  it("before the changeover: the 1st 00:00 UTC, across month lengths", () => {
    expect(iso(monthStart(utc(2026, 7, 11, 12)))).toBe("2026-07-01T00:00:00.000Z");
    expect(iso(nextMonthStart(utc(2026, 7, 11)))).toBe("2026-08-01T00:00:00.000Z");
    expect(iso(previousMonthStart(utc(2026, 7, 11)))).toBe("2026-06-01T00:00:00.000Z");
    expect(iso(nextMonthStart(utc(2026, 6, 30, 23, 59)))).toBe("2026-07-01T00:00:00.000Z");
  });

  it("December 2026 starts 00:00 UTC and ends 00:00 Eastern on Jan 1", () => {
    for (const d of [utc(2026, 12, 1), utc(2026, 12, 15), utc(2027, 1, 1, 4, 59)]) {
      expect(iso(monthStart(d))).toBe("2026-12-01T00:00:00.000Z");
      expect(iso(nextMonthStart(d))).toBe("2027-01-01T05:00:00.000Z");
      expect(iso(previousMonthStart(d))).toBe("2026-11-01T00:00:00.000Z");
    }
    expect(iso(monthStart(utc(2027, 1, 1, 5)))).toBe("2027-01-01T05:00:00.000Z");
    expect(iso(previousMonthStart(utc(2027, 1, 1, 5)))).toBe("2026-12-01T00:00:00.000Z");
  });

  it("after the changeover: the 1st 00:00 Eastern, following daylight saving", () => {
    // Winter → summer: February starts at 05:00 UTC, April at 04:00 UTC.
    expect(iso(monthStart(utc(2027, 2, 15)))).toBe("2027-02-01T05:00:00.000Z");
    // 28-day February (2027 is not a leap year).
    expect(iso(nextMonthStart(utc(2027, 2, 28, 23, 59)))).toBe("2027-03-01T05:00:00.000Z");
    expect(iso(nextMonthStart(utc(2027, 3, 20)))).toBe("2027-04-01T04:00:00.000Z");
    // The last hours of a month in Eastern are already the next day in UTC.
    expect(iso(monthStart(utc(2027, 8, 1, 3, 59)))).toBe("2027-07-01T04:00:00.000Z");
    expect(iso(monthStart(utc(2027, 8, 1, 4)))).toBe("2027-08-01T04:00:00.000Z");
    // 29-day February (2028 is a leap year).
    expect(iso(nextMonthStart(utc(2028, 2, 29, 12)))).toBe("2028-03-01T05:00:00.000Z");
    // Summer → winter.
    expect(iso(nextMonthStart(utc(2027, 11, 20)))).toBe("2027-12-01T05:00:00.000Z");
    expect(iso(previousMonthStart(utc(2027, 11, 20)))).toBe("2027-10-01T04:00:00.000Z");
  });

  it("wraps the year", () => {
    expect(iso(nextMonthStart(utc(2027, 12, 15)))).toBe("2028-01-01T05:00:00.000Z");
    expect(iso(previousMonthStart(utc(2028, 1, 15)))).toBe("2027-12-01T05:00:00.000Z");
  });
});

describe("periodKey", () => {
  it("reads the Monday or the 1st off a UTC start and off an Eastern start", () => {
    expect(periodKey(weekStart(utc(2026, 7, 9)))).toBe("2026-07-06");
    expect(periodKey(weekStart(utc(2026, 12, 16)))).toBe("2026-12-14");
    expect(periodKey(weekStart(utc(2027, 1, 13)))).toBe("2027-01-11");
    expect(periodKey(weekStart(utc(2027, 7, 14)))).toBe("2027-07-12");
    expect(periodKey(previousWeekStart(utc(2027, 1, 4, 6)))).toBe("2026-12-28");
    expect(periodKey(monthStart(utc(2026, 12, 16)))).toBe("2026-12-01");
    expect(periodKey(monthStart(utc(2027, 7, 14)))).toBe("2027-07-01");
  });
});
