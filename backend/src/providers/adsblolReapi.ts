import { AdsbLolProvider, type AdsbLolProviderOptions } from "./adsblol.js";

/**
 * adsb.lol re-api provider, keyed (FALLBACK since 2026-10-24, when
 * ADSBLOL_REAPI_KEY is set).
 *
 * re-api is readsb's own query interface, which adsb.lol serves at
 * https://re-api.adsb.lol and documents as its replacement for the deprecated
 * public /v2 API (https://www.adsb.lol/docs/feeders-only/re-api/). Until
 * 2026-10 it answered only the IP addresses of active feeders; adsb.lol now
 * issues API keys for it (Noah's was approved 2026-10-23), sent as the
 * `x-api-key` header. The query is a circle, radius in nautical miles:
 *
 *   GET https://re-api.adsb.lol/?circle={lat},{lon},{nm}
 *
 * Same per-aircraft readsb rows as /v2/point (hex/flight/r/t/category/
 * alt_baro/alt_geom/gs/track/lat/lon/seen_pos), with two wrapper differences,
 * confirmed live 2026-10-24 (Bay Area, 25 NM, 84 rows): rows sit under
 * `aircraft`, not `ac`, and `now` is unix SECONDS (1792881555.296), not ms.
 *
 * Why it exists: the public api.adsb.lol caps a client at 500 requests a DAY
 * (2026-10-20 incident), so adsb.lol could only be a thin fallback. The key's
 * limits are on adsb.lol's portal, not in the API (a 429 carries only
 * Retry-After): 300 an hour and 1,000 a day as of 2026-12-09. They live in
 * REAPI_LIMITS (backupQuota.ts), which keeps every request under them, and
 * they are far too small for a primary.
 * Route lookups (AdsbLolRouteService) do not use the key: they read
 * vrs-standing-data.adsb.lol, and the public api.adsb.lol on a transport error.
 */

const DEFAULT_BASE_URL = "https://re-api.adsb.lol";

export interface AdsbLolReApiProviderOptions extends AdsbLolProviderOptions {
  apiKey: string;
}

export class AdsbLolReApiProvider extends AdsbLolProvider {
  override readonly name: string = "adsblolreapi";
  protected override readonly nowIsSeconds = true;
  protected override readonly requiresAircraftArray = true;

  constructor({ apiKey, ...opts }: AdsbLolReApiProviderOptions) {
    super({
      baseUrl: DEFAULT_BASE_URL,
      ...opts,
      headers: { ...opts.headers, "x-api-key": apiKey },
    });
  }

  protected override pointUrl(lat: number, lon: number, radiusNm: number): string {
    return `${this.baseUrl}/?circle=${lat},${lon},${radiusNm}`;
  }
}
