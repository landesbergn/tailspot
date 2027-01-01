/**
 * Uptime probe for the marketing site, run from the API process.
 *
 * WHY: tailspot.app is unmonitored. Sentry's free plan has one uptime slot,
 * and it watches the API's /readyz. The site matters more than it looks: it
 * serves the apple-app-site-association file that makes challenge invite
 * links open the app, and the public catch counter.
 *
 * Every `INTERVAL_MS` it GETs each URL. A URL is down when it fails to answer
 * 2xx within `TIMEOUT_MS`. After `FAILURES_TO_ALERT` failed rounds in a row it
 * alerts, then at most once per `MIN_INTERVAL_MS` while it stays down, and logs
 * once when it comes back. If the API itself is down the probe is too, but
 * then the /readyz monitor is already paging.
 */

export interface SiteProbeAlert {
  url: string;
  consecutiveFailures: number;
  error: string;
}

const INTERVAL_MS = 60_000;
const TIMEOUT_MS = 10_000;
const FAILURES_TO_ALERT = 3;
const MIN_INTERVAL_MS = 60 * 60_000;

export interface SiteProbeOptions {
  urls: string[];
  fetchFn?: typeof fetch;
  now?: () => number;
  onAlert?: (alert: SiteProbeAlert) => void;
  onRecovered?: (url: string, downForRounds: number) => void;
}

export const DEFAULT_SITE_PROBE_URLS = [
  "https://tailspot.app/",
  "https://tailspot.app/.well-known/apple-app-site-association",
];

interface UrlState {
  failures: number;
  lastAlertAt: number | undefined;
}

export class SiteProbe {
  private readonly fetchFn: typeof fetch;
  private readonly now: () => number;
  private readonly state = new Map<string, UrlState>();
  private timer: ReturnType<typeof setInterval> | undefined;

  constructor(private readonly options: SiteProbeOptions) {
    this.fetchFn = options.fetchFn ?? fetch;
    this.now = options.now ?? Date.now;
    for (const url of options.urls) this.state.set(url, { failures: 0, lastAlertAt: undefined });
  }

  /** Start probing on an interval. The timer never keeps the process alive. */
  start(): void {
    if (this.timer !== undefined) return;
    this.timer = setInterval(() => void this.checkAll(), INTERVAL_MS);
    this.timer.unref();
  }

  stop(): void {
    if (this.timer !== undefined) clearInterval(this.timer);
    this.timer = undefined;
  }

  /** One round over every URL. Never throws. */
  async checkAll(): Promise<void> {
    await Promise.all(this.options.urls.map((url) => this.check(url)));
  }

  private async check(url: string): Promise<void> {
    const state = this.state.get(url);
    if (state === undefined) return;
    const error = await this.probe(url);
    if (error === undefined) {
      if (state.failures >= FAILURES_TO_ALERT) {
        try {
          this.options.onRecovered?.(url, state.failures);
        } catch {
          /* listener errors must not stop probing */
        }
      }
      state.failures = 0;
      state.lastAlertAt = undefined;
      return;
    }
    state.failures++;
    if (state.failures < FAILURES_TO_ALERT) return;
    const now = this.now();
    if (state.lastAlertAt !== undefined && now - state.lastAlertAt < MIN_INTERVAL_MS) return;
    state.lastAlertAt = now;
    try {
      this.options.onAlert?.({ url, consecutiveFailures: state.failures, error });
    } catch {
      /* listener errors must not stop probing */
    }
  }

  /** Undefined when healthy, else a short description of the failure. */
  private async probe(url: string): Promise<string | undefined> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);
    try {
      const res = await this.fetchFn(url, {
        method: "GET",
        headers: { "user-agent": "tailspot-api-site-probe" },
        signal: controller.signal,
        redirect: "follow",
      });
      // Drain the body so the socket is released.
      await res.arrayBuffer().catch(() => undefined);
      return res.ok ? undefined : `HTTP ${res.status}`;
    } catch (err) {
      if (controller.signal.aborted) return `no answer within ${TIMEOUT_MS} ms`;
      return err instanceof Error ? err.message : String(err);
    } finally {
      clearTimeout(timer);
    }
  }
}
