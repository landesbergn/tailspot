import type { FastifyBaseLogger } from "fastify";

/**
 * Send one alert message to Sentry. Imported lazily so app.ts's static graph
 * stays Sentry-free (the test suite builds the app constantly and should
 * never load the SDK); `captureMessage` is itself a no-op without SENTRY_DSN.
 *
 * `title` is the issue title and the email subject: write it with
 * monitoring/alertTitles.ts. `details` (the upstream's own error, counts,
 * what to do) show on the event under Additional Data.
 *
 * An alert is raised from inside whichever request happened to trip it, and
 * Sentry would file it under that request ("GET /readyz", the caller's user
 * agent). That request is not the subject, so it is dropped and every alert is
 * filed under ALERT_SOURCE.
 *
 * Delivery: Sentry rule 3591520 emails on a new high-priority issue and rule
 * 6197797 re-emails hourly while an error-level issue keeps receiving events.
 * A pinned fingerprint keeps every repeat of one incident in ONE issue, so a
 * title can change without splitting an issue's history.
 */
export function reportToSentry(
  log: FastifyBaseLogger,
  title: string,
  level: "warning" | "error" | "fatal",
  fingerprint: string[],
  details: Record<string, unknown> = {},
): void {
  void import("@sentry/node")
    .then((Sentry) =>
      Sentry.withScope((scope) => {
        scope.setTransactionName(ALERT_SOURCE);
        if (fingerprint[0] !== undefined) scope.setTag("alert", fingerprint[0]);
        scope.setExtras(details);
        scope.addEventProcessor((event) => {
          event.request = undefined;
          return event;
        });
        Sentry.captureMessage(title, { level, fingerprint });
      }),
    )
    .catch((err) => log.warn({ err }, `could not report to Sentry: ${title}`));
}

/** Shown under the title where Sentry would otherwise name a request. */
export const ALERT_SOURCE = "backend monitor";

/** An error as alert detail: its message, and the cause's when it has one. */
export function errorDetail(error: unknown): string {
  if (!(error instanceof Error)) return String(error);
  const cause = (error as { cause?: unknown }).cause;
  if (cause instanceof Error && !error.message.includes(cause.message)) {
    return `${error.message} (cause: ${cause.message})`;
  }
  return error.message;
}
