import { AdsbFiProvider } from "./adsbfi.js";
import { AdsbLolProvider } from "./adsblol.js";
import { AdsbLolReApiProvider } from "./adsblolReapi.js";
import { AirplanesLiveProvider } from "./airplaneslive.js";
import { type BackupQuotaOptions, QuotaProvider } from "./backupQuota.js";
import { type CircuitBreakerOptions, CircuitBreakerProvider } from "./circuitBreaker.js";
import { FallbackProvider, type FallbackProviderOptions } from "./fallback.js";
import type { PositionProvider } from "./types.js";

export * from "./types.js";
export { AdsbLolProvider, normalizeAdsbLol } from "./adsblol.js";
export { AdsbLolReApiProvider } from "./adsblolReapi.js";
export { AirplanesLiveProvider } from "./airplaneslive.js";
export { AdsbFiProvider } from "./adsbfi.js";
export { FallbackProvider, SlowPrimaryError } from "./fallback.js";
export { CircuitBreakerProvider, CircuitOpenError } from "./circuitBreaker.js";
export {
  isPacedRefusal,
  QuotaExceededError,
  QuotaProvider,
  REAPI_LIMITS,
} from "./backupQuota.js";
export { UpstreamBudget } from "./upstreamBudget.js";
export { countryForIcao24 } from "./icaoCountry.js";
export {
  validateBbox,
  bboxCenter,
  bboxCoveringRadiusNm,
  haversineNm,
  isInsideBbox,
} from "./geo.js";

/**
 * True when an adsb.lol feed is anywhere in the chain, which turns on route
 * enrichment. A composite's name is its members joined by "+", and adsb.lol
 * runs as "adsblol" (public) or "adsblolreapi" (keyed), hence the prefix.
 */
export function chainIncludesAdsbLol(providerName: string): boolean {
  return providerName.split("+").some((member) => member.startsWith("adsblol"));
}

/**
 * Select the active position provider from config. Read ONCE at app build time
 * (the result is captured in buildApp's closure), so flipping the env mid-run
 * has no effect — restart to change providers.
 *
 *   (unset)                          — adsb.fi primary, adsb.lol fallback
 *                                      (adsb.lol was primary until 2026-10-20:
 *                                      it now caps a client at 500 requests a
 *                                      DAY, which one polling phone exhausts
 *                                      in ~80 min; adsb.fi publishes 1 req/s
 *                                      and no daily cap — see adsbfi.ts.
 *                                      airplanes.live 403s Fly's network.)
 *                                      With ADSBLOL_REAPI_KEY set, the
 *                                      fallback is the keyed adsb.lol re-api
 *                                      instead (2026-10-24, adsblolReapi.ts).
 *   POSITION_PROVIDER=adsblol       — adsb.lol only (pre-2026-07 behavior)
 *   POSITION_PROVIDER=adsbfi        — adsb.fi only (debugging a feed)
 *   POSITION_PROVIDER=adsblolreapi  — keyed adsb.lol re-api only (needs the key)
 *   POSITION_PROVIDER=airplaneslive — airplanes.live only (if they grant access)
 *
 * In the default pair, each feed sits behind its own CircuitBreakerProvider
 * (`breakerOptions` carries the alert hooks): a feed that 429s, 403s or keeps
 * failing is skipped for a cooldown instead of being retried on every poll.
 *
 * The pair hedges a slow primary: after FEED_HEDGE_AFTER_MS (default 2000,
 * `0` turns it off) without an answer from adsb.fi the fallback is asked too,
 * and the first good answer is served (fallback.ts), at most
 * DEFAULT_MAX_HEDGES_PER_DAY times a UTC day.
 *
 * The keyed re-api also sits behind a QuotaProvider (`quotaOptions`), which
 * keeps every request sent to it, hedges included, under the key's hourly and
 * daily limits (backupQuota.ts).
 *
 * Any other value (e.g. the long-removed "opensky") throws at startup rather
 * than silently degrading to the fallback pair — a misconfigured deploy should
 * fail loudly, not quietly change providers.
 */
export function selectProvider(
  env: NodeJS.ProcessEnv = process.env,
  fallbackOptions: FallbackProviderOptions = {},
  breakerOptions: CircuitBreakerOptions = {},
  quotaOptions: BackupQuotaOptions = {},
): PositionProvider {
  const choice = (env.POSITION_PROVIDER ?? "").toLowerCase();
  const reApiKey = env.ADSBLOL_REAPI_KEY?.trim() || undefined;
  switch (choice) {
    case "adsblol":
      return new AdsbLolProvider();
    case "adsbfi":
      return new AdsbFiProvider();
    case "adsblolreapi":
      if (!reApiKey) {
        throw new Error("POSITION_PROVIDER=adsblolreapi needs ADSBLOL_REAPI_KEY.");
      }
      // Budgeted here too: the key's limits do not care why we are asking.
      return new QuotaProvider(new AdsbLolReApiProvider({ apiKey: reApiKey }), quotaOptions);
    case "airplaneslive":
      return new AirplanesLiveProvider();
    case "":
      return new FallbackProvider(
        new CircuitBreakerProvider(new AdsbFiProvider(), breakerOptions),
        reApiKey
          ? // Outside the breaker, so a request the breaker skips is not counted.
            new QuotaProvider(
              new CircuitBreakerProvider(
                new AdsbLolReApiProvider({ apiKey: reApiKey }),
                breakerOptions,
              ),
              quotaOptions,
            )
          : new CircuitBreakerProvider(new AdsbLolProvider(), breakerOptions),
        {
          ...fallbackOptions,
          hedgeAfterMs: fallbackOptions.hedgeAfterMs ?? hedgeAfterMsFrom(env),
          maxHedgesPerDay: fallbackOptions.maxHedgesPerDay ?? DEFAULT_MAX_HEDGES_PER_DAY,
        },
      );
    default:
      throw new Error(
        `Unknown POSITION_PROVIDER "${env.POSITION_PROVIDER}" — use "adsblol", "adsbfi", "adsblolreapi", "airplaneslive", or leave unset for the fallback pair.`,
      );
  }
}

/** adsb.fi answers in ~0.2 s when healthy; 2 s of silence means it is struggling. */
export const DEFAULT_FEED_HEDGE_AFTER_MS = 2000;

/**
 * Hedged requests per UTC day. Each one is a request at the backup feed, and
 * the keyed re-api allows 1,000 a day (REAPI_LIMITS): this leaves four fifths
 * of that for a real failover, when the backup is the only feed. It was 3,000
 * until 2026-12-09, from a daily limit of 7,200 that turned out to be wrong.
 */
export const DEFAULT_MAX_HEDGES_PER_DAY = 200;

/** A hedge later than the feeds' own 8 s timeout would never fire. */
const MAX_FEED_HEDGE_AFTER_MS = 8000;

/**
 * FEED_HEDGE_AFTER_MS: unset or blank is the default, `0` disables hedging.
 * Anything that is not a whole number of milliseconds from 0 to 8000 fails
 * the boot, like a bad POSITION_PROVIDER. (Node also runs a timer longer than
 * 2^31 ms after 1 ms, so a huge value would hedge every request.)
 */
function hedgeAfterMsFrom(env: NodeJS.ProcessEnv): number {
  const raw = env.FEED_HEDGE_AFTER_MS?.trim();
  if (raw === undefined || raw === "") return DEFAULT_FEED_HEDGE_AFTER_MS;
  const ms = /^\d+$/.test(raw) ? Number.parseInt(raw, 10) : Number.NaN;
  if (!(ms <= MAX_FEED_HEDGE_AFTER_MS)) {
    throw new Error(
      `FEED_HEDGE_AFTER_MS must be a whole number of milliseconds from 0 to ${MAX_FEED_HEDGE_AFTER_MS}, got "${raw}"`,
    );
  }
  return ms;
}
