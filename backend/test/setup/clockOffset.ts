/**
 * Runs the suite as if it were TEST_CLOCK_OFFSET_DAYS days from now. Off
 * (nothing is touched) unless that variable is set.
 *
 *   TEST_CLOCK_OFFSET_DAYS=400 npx vitest run
 *
 * Finds tests that only pass until some date. overtakenRoute.test.ts pinned its
 * own clock while the row it uploaded took the database's now(), so it went red
 * for everyone one morning, a day after the pinned date (PR #290). Moving
 * `Date` moves both clocks: PGlite's now() reads Date.now() too.
 */
const days = Number(process.env.TEST_CLOCK_OFFSET_DAYS ?? 0);

if (days !== 0) {
  if (!Number.isFinite(days)) throw new Error("TEST_CLOCK_OFFSET_DAYS must be a number");
  const Real = globalThis.Date;
  const offsetMs = days * 86_400_000;
  globalThis.Date = new Proxy(Real, {
    construct: (target, args, newTarget) =>
      Reflect.construct(target, args.length === 0 ? [Real.now() + offsetMs] : args, newTarget),
    apply: () => new Real(Real.now() + offsetMs).toString(),
    get: (target, prop, receiver) =>
      prop === "now" ? () => Real.now() + offsetMs : Reflect.get(target, prop, receiver),
  });
}
