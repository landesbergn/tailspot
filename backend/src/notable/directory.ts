/**
 * The in-memory directory of notable airframes.
 *
 * No table, no migration, no network: the server loads the committed snapshot
 * (`data/notable-airframes.json`, already filtered and mapped) once at boot
 * and serves it until the next deploy. The list changes slowly, so the
 * snapshot is regenerated once a month by the refresh workflow (`npm run
 * notable:refresh`, refresh.ts) or by hand (`npm run notable:snapshot`,
 * snapshot.ts), and the diff is reviewed like any other change.
 * A missing or corrupt snapshot is logged and leaves the directory empty; it
 * never stops the boot.
 */

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { type Notable, type NotableLookup, isNotableKind, makeNotable } from "./mapping.js";

const __dirname = dirname(fileURLToPath(import.meta.url));

/** The committed snapshot, relative to this module (src/ or dist/ alike). */
export const DEFAULT_NOTABLE_SNAPSHOT_PATH = join(__dirname, "../../data/notable-airframes.json");

const ICAO24_RE = /^[0-9a-f]{6}$/;

// ── Snapshot file ────────────────────────────────────────────────────────────

/**
 * The snapshot's shape. One `[icao24, kind]` or `[icao24, kind, name]` tuple
 * per airframe, sorted by icao24 and written one per line so a regenerated
 * file diffs row by row. Labels are not stored: they derive from the kind.
 */
export interface NotableSnapshotFile {
  source: string;
  license: string;
  generatedAt: string;
  count: number;
  airframes: [string, string, string?][];
}

/** Serialize a mapped directory as the committed snapshot. */
export function serializeNotableSnapshot(
  entries: ReadonlyMap<string, Notable>,
  generatedAt: string,
): string {
  const rows = [...entries.entries()]
    .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
    .map(([icao24, n]) =>
      JSON.stringify(n.name === undefined ? [icao24, n.kind] : [icao24, n.kind, n.name]),
    );
  const head = {
    source: "https://github.com/sdr-enthusiasts/plane-alert-db",
    license: "ODbL-1.0 (see NOTICE.md)",
    generatedAt,
    count: rows.length,
  };
  return `${JSON.stringify(head).slice(0, -1)},"airframes":[\n${rows.join(",\n")}\n]}\n`;
}

/** Parse snapshot JSON text. Throws on a malformed file; skips malformed rows. */
export function parseNotableSnapshot(jsonText: string): Map<string, Notable> {
  const parsed = JSON.parse(jsonText) as Partial<NotableSnapshotFile>;
  if (!Array.isArray(parsed.airframes)) throw new Error("notable snapshot has no airframes array");
  const out = new Map<string, Notable>();
  for (const row of parsed.airframes) {
    if (!Array.isArray(row)) continue;
    const [icao24, kind, name] = row as unknown[];
    if (typeof icao24 !== "string" || !ICAO24_RE.test(icao24) || !isNotableKind(kind)) continue;
    out.set(icao24, makeNotable(kind, typeof name === "string" && name !== "" ? name : undefined));
  }
  return out;
}

let cachedDefaultSnapshot: Map<string, Notable> | undefined;

/**
 * Read the snapshot from disk. The default path is memoized (the test suite
 * builds the app hundreds of times); the returned map is shared and must be
 * treated as read-only, which `NotableDirectory` does.
 */
export function loadNotableSnapshot(
  path: string = DEFAULT_NOTABLE_SNAPSHOT_PATH,
): Map<string, Notable> {
  if (path === DEFAULT_NOTABLE_SNAPSHOT_PATH && cachedDefaultSnapshot) return cachedDefaultSnapshot;
  const map = parseNotableSnapshot(readFileSync(path, "utf8"));
  if (path === DEFAULT_NOTABLE_SNAPSHOT_PATH) cachedDefaultSnapshot = map;
  return map;
}

// ── Directory ────────────────────────────────────────────────────────────────

export class NotableDirectory implements NotableLookup {
  constructor(private readonly entries: ReadonlyMap<string, Notable> = new Map()) {}

  /**
   * A directory over the committed snapshot. Never throws: if the file is
   * missing or unreadable, `onError` hears about it and the directory is
   * empty (no plane is notable, and the catch routes omit the `notable` key).
   */
  static fromSnapshot(
    opts: { path?: string; onError?: (err: unknown) => void } = {},
  ): NotableDirectory {
    try {
      return new NotableDirectory(loadNotableSnapshot(opts.path));
    } catch (err) {
      opts.onError?.(err);
      return new NotableDirectory();
    }
  }

  get size(): number {
    return this.entries.size;
  }

  lookup(icao24: string): Notable | undefined {
    return this.entries.get(icao24) ?? this.entries.get(icao24.trim().toLowerCase());
  }
}
