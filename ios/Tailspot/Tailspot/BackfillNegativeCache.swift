//
//  BackfillNegativeCache.swift
//  Tailspot
//
//  Remembers which backfill lookups came back a definite miss, so
//  `CatchBackfill.backfillAll` stops re-asking for them on every Hangar
//  open. Persisted across launches (UserDefaults) with a retry window:
//  a miss is not forever (the backend's registry gets healed, a route
//  gets filed), but it is not worth a network call per launch either.
//

import Foundation

struct BackfillNegativeCache {
    enum Kind: String {
        /// Keyed by icao24: the backend has no (or only partial) airframe record.
        case metadata
        /// Keyed by callsign + coarse observer position: no usable route.
        case route
    }

    /// How long a miss is trusted. A catch made in the last two days
    /// retries sooner: its route or registry row is the one most likely to
    /// turn up late (the backend attaches routes a poll or more behind).
    static let retryAfter: TimeInterval = 7 * 86_400
    static let freshRetryAfter: TimeInterval = 6 * 3_600
    static let freshCatchAge: TimeInterval = 2 * 86_400
    /// Entries kept per kind. Oldest go first; far above any real Hangar's
    /// count of unresolvable rows.
    static let maxEntries = 20_000

    static func isFresh(caughtAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(caughtAt) < freshCatchAge
    }

    /// nil = in-memory only (tests, and the app under the test host).
    private let defaults: UserDefaults?
    /// key → when the miss was recorded (seconds since 1970).
    private var misses: [Kind: [String: Double]] = [:]
    private var dirty = false

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let defaults else { return }
        for kind in [Kind.metadata, .route] {
            misses[kind] = defaults.dictionary(forKey: Self.storageKey(kind)) as? [String: Double] ?? [:]
        }
    }

    /// The app's cache. In-memory under the unit-test host, so a test run
    /// neither reads nor leaves misses in the simulator's defaults.
    static func appDefault() -> BackfillNegativeCache {
        let underTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        return BackfillNegativeCache(defaults: underTest ? nil : .standard)
    }

    static func storageKey(_ kind: Kind) -> String { "tailspot.backfill.misses.\(kind.rawValue)" }

    /// Whether a lookup for `key` should be skipped: it missed recently
    /// enough. `fresh` picks the short window (see `isFresh`).
    func isSuppressed(_ kind: Kind, key: String, fresh: Bool, now: Date) -> Bool {
        guard let at = misses[kind]?[key] else { return false }
        let age = now.timeIntervalSince1970 - at
        // A clock set backwards must not suppress forever.
        guard age >= 0 else { return false }
        return age < (fresh ? Self.freshRetryAfter : Self.retryAfter)
    }

    mutating func recordMiss(_ kind: Kind, key: String, now: Date) {
        misses[kind, default: [:]][key] = now.timeIntervalSince1970
        dirty = true
    }

    /// Write the misses recorded since the last call, dropping expired ones.
    /// One UserDefaults write per backfill pass, not one per miss.
    mutating func persist(now: Date) {
        guard dirty else { return }
        dirty = false
        let cutoff = now.timeIntervalSince1970 - Self.retryAfter
        for kind in [Kind.metadata, .route] {
            var kept = (misses[kind] ?? [:]).filter { $0.value >= cutoff }
            if kept.count > Self.maxEntries {
                let newest = kept.sorted { $0.value > $1.value }.prefix(Self.maxEntries)
                kept = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
            }
            misses[kind] = kept
            defaults?.set(kept, forKey: Self.storageKey(kind))
        }
    }
}
