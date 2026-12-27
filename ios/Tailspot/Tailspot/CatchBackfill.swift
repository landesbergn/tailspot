//
//  CatchBackfill.swift
//  Tailspot
//
//  Shared airframe-fact backfill for catches. Names resolve from the
//  ICAO typecode table, so a catch missing its typecode shows a messy
//  free-text name; this recovers typecode (+ other airframe-static
//  facts) once per catch. Used per-catch by CatchDetailView and
//  collection-wide by HangarView on open.
//
//  Fill-only-if-nil (recorded values never overwritten); moment-data
//  (altitude/speed/distance/date) is NEVER touched. TWO documented
//  best-effort exceptions resolve from the CURRENT record, not as-flown:
//  operatorName, and — since 2026-07-04 (Noah's call: backfill old cards)
//  — the route (origin → destination by callsign, `GET /v1/routes`).
//  Scheduled callsigns keep their city pair for their scheduled life, so
//  the current filing is almost always the flown route. A THIRD carve-out
//  (2026-07-19): a stored route provably implausible for where the catch
//  happened (`clearImplausibleRoutes`) is cleared and re-resolved — those
//  values were bad enrichment, not observations.
//

import Foundation
import SwiftData

@MainActor
enum CatchBackfill {
    /// One shared backend client for all backfill (per-catch + bulk).
    /// Bypasses ADSBManager's MetadataCache by design — the manager
    /// isn't reachable from the Hangar sheet; this is a one-shot
    /// recovery path. The backend serves merged FAA / DOC-8643 metadata.
    /// `nonisolated`: referenced from `backfillAll`'s default argument,
    /// which Swift evaluates outside the enum's MainActor isolation —
    /// safe because `ADSBSource` is Sendable and the let is immutable.
    nonisolated static let client: ADSBSource = TailspotBackendClient()
    /// Concrete client for route lookups — `route(forCallsign:)` is a
    /// backfill concern and deliberately NOT part of the ADSBSource seam.
    static let routeClient = TailspotBackendClient()

    // MARK: - Negative cache
    //
    // Rows for airframes the backend has no record of (foreign GA — e.g.
    // Noah's Bali catches) and callsigns whose route lookup keeps answering
    // null (military and GA callsigns) stay `needsMetadata` / `needsRoute`
    // forever, so without a memory of the miss `backfillAll` re-fires the
    // same doomed lookups on every Hangar open. A definite miss (not a
    // transport error, which retries next open) is remembered in
    // `BackfillNegativeCache`, across launches since 2026-12: a Hangar with
    // a thousand routeless rows was re-asking for all of them on the first
    // open of every launch, with the Hangar on screen.
    // MainActor-isolated (default isolation), so no locking is needed.
    private static var negativeCache = BackfillNegativeCache.appDefault()

    /// Test-only reset — the cache is process static, so tests must clear
    /// it to stay independent of each other.
    static func _resetNegativeCacheForTesting() {
        negativeCache = BackfillNegativeCache(defaults: nil)
    }

    /// Test-only: swap in a cache (a persisted one over a throwaway suite).
    static func _setNegativeCacheForTesting(_ cache: BackfillNegativeCache) {
        negativeCache = cache
    }

    /// Fill nil airframe fields on `catches` (all sharing one icao24)
    /// from `meta`. Pure given the inputs — no I/O. Returns true if it
    /// changed anything. alt/speed/place are NOT touched here.
    static func applyMetadata(_ meta: AircraftMetadata, to catches: [Catch]) -> Bool {
        var changed = false
        for c in catches {
            if c.registration == nil, let v = meta.registration?.trimmedNonEmpty { c.registration = v; changed = true }
            if c.typecode == nil,     let v = meta.typecode?.trimmedNonEmpty     { c.typecode = v; changed = true }
            if c.manufacturer == nil, let v = meta.manufacturerName?.trimmedNonEmpty { c.manufacturer = v; changed = true }
            if c.model == nil,        let v = meta.model?.trimmedNonEmpty        { c.model = v; changed = true }
            if c.operatorName == nil, let v = meta.operatorName?.trimmedNonEmpty { c.operatorName = v; changed = true }
        }
        return changed
    }

    /// Whether this catch still needs an airframe fetch (the gate the
    /// callers use to avoid redundant network calls).
    static func needsMetadata(_ c: Catch) -> Bool {
        c.typecode == nil || c.registration == nil
    }

    /// Whether this catch can gain something from a route lookup: it has a
    /// callsign, and EITHER both route codes are nil (full fill) OR it has a
    /// full ICAO route but no IATA display codes yet (translation fill —
    /// added 2026-07-05 with the IATA switch, so pre-IATA rows upgrade).
    /// A one-sided route recorded at catch time is moment-data and is left
    /// alone — mixing an as-flown origin with a currently-filed destination
    /// would fabricate a journey no one observed.
    static func needsRoute(_ c: Catch) -> Bool {
        guard Callsign.clean(c.callsign) != nil else { return false }
        let noRoute = c.originIcao == nil && c.destIcao == nil
        let fullRouteNoIata = c.originIcao != nil && c.destIcao != nil
            && c.originIata == nil && c.destIata == nil
        return noRoute || fullRouteNoIata
    }

    /// Catch-TIME route resolve (2026-07-12). The backend enriches routes
    /// opportunistically: adsb.lol carries a plane's position but not its
    /// route, so the backend looks the route up in a SEPARATE call and caches
    /// it by callsign — the first time it sees a callsign, `/v1/aircraft`
    /// ships WITHOUT the route and the value only rides a later poll (~1 poll,
    /// ~10–20 s). Since you spot-and-catch fast, the catch frequently freezes
    /// a route-less row, and the route-guess bonus round (which decides on the
    /// route present AT catch) never fires. This resolves the route right at
    /// catch — the SAME per-callsign `/v1/routes` lookup the Hangar backfill
    /// uses — so a fresh catch can carry its route immediately. Best-effort:
    /// nil on a miss, a round-trip (the resolver has no live track to pick a
    /// leg), or any transport error. Overlap it with the shutter so it adds
    /// no perceptible latency to the reveal.
    /// Bounded so a slow adsb.lol lookup can never stall the reveal (which is
    /// instant by design). The lookup overlaps the shutter/detector work at
    /// the call site, so this deadline caps only the ADDITIONAL wait past that;
    /// on a miss the row still heals later via the Hangar backfill, just
    /// without a round this time.
    static func resolveCatchTimeRoute(
        callsign: String?,
        lat: Double? = nil,
        lng: Double? = nil,
        track: Double? = nil,
        altitudeMeters: Double? = nil,
        verticalRateMps: Double? = nil,
        timeout: Duration = .milliseconds(1500)
    ) async -> BackendAircraft.Route? {
        guard let cs = Callsign.clean(callsign) else { return nil }
        // Capture the Sendable client into a local so the @Sendable task-group
        // children don't reach back into MainActor-isolated static state.
        let client = routeClient
        return await withTaskGroup(of: BackendAircraft.Route?.self) { group in
            // The plane's live position + track ride along (2026-07-19) so the
            // server can pick the current leg of a multi-leg filing and reject
            // a stale one — see `TailspotBackendClient.route(forCallsign:)`.
            group.addTask {
                (try? await client.route(
                    forCallsign: cs, lat: lat, lng: lng, track: track,
                    altitudeMeters: altitudeMeters, verticalRateMps: verticalRateMps
                )) ?? nil
            }
            group.addTask { try? await Task.sleep(for: timeout); return nil }
            // First to finish wins — a fast route (hit OR a definite miss)
            // returns immediately; if the network is slow, the sleep fires and
            // we proceed route-less. Cancel the loser either way.
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Fill route facts onto `catches` (all sharing one callsign) from a
    /// complete origin+dest answer (a half route is worse than none on the
    /// card). Two cases, both fill-only-if-nil:
    ///  - BOTH codes nil → fill the whole route (codes, IATA, names).
    ///  - Full ICAO route, IATA missing → fill IATA + names ONLY when the
    ///    lookup's ICAO pair MATCHES the stored one — translating the codes
    ///    we recorded, never re-routing a catch whose current filing differs.
    /// Returns true if anything changed.
    static func applyRoute(_ route: BackendAircraft.Route, to catches: [Catch]) -> Bool {
        guard let origin = route.originIcao?.trimmedNonEmpty,
              let dest = route.destIcao?.trimmedNonEmpty else { return false }
        var changed = false
        for c in catches {
            if c.originIcao == nil && c.destIcao == nil {
                c.originIcao = origin
                c.destIcao = dest
                if let v = route.originIata?.trimmedNonEmpty { c.originIata = v }
                if let v = route.destIata?.trimmedNonEmpty { c.destIata = v }
                if let v = route.originName?.trimmedNonEmpty { c.originName = v }
                if let v = route.destName?.trimmedNonEmpty { c.destName = v }
                changed = true
            } else if c.originIcao == origin, c.destIcao == dest {
                if c.originIata == nil, let v = route.originIata?.trimmedNonEmpty {
                    c.originIata = v; changed = true
                }
                if c.destIata == nil, let v = route.destIata?.trimmedNonEmpty {
                    c.destIata = v; changed = true
                }
                if c.originName == nil, let v = route.originName?.trimmedNonEmpty {
                    c.originName = v; changed = true
                }
                if c.destName == nil, let v = route.destName?.trimmedNonEmpty {
                    c.destName = v; changed = true
                }
            }
        }
        return changed
    }

    /// One-time repair for degenerate stored routes (origin == destination):
    /// an out-and-back filing ("KLGA-KTEB-KLGA") used to collapse to
    /// "KLGA → KLGA" (field report 2026-07-05; the parser now rejects it
    /// server-side). Clearing all four fields returns the row to the
    /// fill-nil-only pool — the next lookup now answers null and it stays
    /// clean. Returns true if anything changed.
    static func clearDegenerateRoutes(_ catches: [Catch]) -> Bool {
        var changed = false
        for c in catches where isDegenerateRoute(c) {
            clearRoute(c)
            changed = true
        }
        return changed
    }

    private static func clearRoute(_ c: Catch) {
        c.originIcao = nil
        c.destIcao = nil
        c.originIata = nil
        c.destIata = nil
        c.originName = nil
        c.destName = nil
    }

    /// Repair for IMPLAUSIBLE stored routes (2026-07-19, SFO-arrival field
    /// reports): two backend bugs wrote routes the catch was nowhere near —
    /// a multi-leg filing collapsed to first → last (UAL1375 "ONT → ORD" on
    /// an ONT → SFO arrival), and a stale per-callsign filing served verbatim
    /// (SWA1067 "MAF → DAL" on a BWI → SFO flight). Both leave the same
    /// signature: the observer (who was within slant range of the plane) is
    /// far from the stored route's great-circle corridor. Clearing the route
    /// returns the row to the fill-nil pool, where the now position-aware
    /// lookup re-fills it correctly — or honestly leaves it routeless.
    ///
    /// Deliberately LOOSER than the server's corridor gate (its tolerance
    /// plus the catch's slant distance): a route the server judged plausible
    /// for the PLANE must never be re-cleared here against the OBSERVER.
    /// A route with an endpoint missing from the bundled airport table can't
    /// be judged and is left alone. Returns true if anything changed.
    static func clearImplausibleRoutes(_ catches: [Catch]) -> Bool {
        var changed = false
        for c in catches where isImplausibleRoute(c) {
            clearRoute(c)
            changed = true
        }
        return changed
    }

    /// Corridor plausibility, mirroring the backend's gate (`isOnCorridor` in
    /// adsblolRoutes.ts): the point must lie within a tolerance of the
    /// great-circle SEGMENT origin → destination. Mid-corridor the tolerance
    /// scales with leg length (long-haul routings bow off the great circle);
    /// beyond an endpoint only the base tolerance applies. `extraToleranceKm`
    /// widens both (the observer-to-plane slant, see caller).
    static func isPlausiblyOnCorridor(
        lat: Double, lon: Double,
        fromLat: Double, fromLon: Double,
        toLat: Double, toLon: Double,
        extraToleranceKm: Double = 0
    ) -> Bool {
        let baseKm = 250.0
        let legFraction = 0.15
        let legKm = Geo.distance(fromLat: fromLat, lon: fromLon, toLat: toLat, lon: toLon) / 1000

        let d12 = legKm * 1000 / Geo.earthRadiusMeters // angular leg length
        if d12 == 0 {
            let toOrigin = Geo.distance(fromLat: lat, lon: lon, toLat: fromLat, lon: fromLon) / 1000
            return toOrigin <= baseKm + extraToleranceKm
        }
        let d13 = Geo.distance(fromLat: fromLat, lon: fromLon, toLat: lat, lon: lon)
            / Geo.earthRadiusMeters
        let θ12 = Geo.bearing(fromLat: fromLat, lon: fromLon, toLat: toLat, lon: toLon) * .pi / 180
        let θ13 = Geo.bearing(fromLat: fromLat, lon: fromLon, toLat: lat, lon: lon) * .pi / 180
        let crossTrack = asin(sin(d13) * sin(θ13 - θ12))
        let alongTrack = acos(min(1, max(-1, cos(d13) / max(cos(crossTrack), 1e-12))))
            * (cos(θ13 - θ12) < 0 ? -1 : 1)

        let distanceKm: Double
        let onSegment: Bool
        if alongTrack < 0 {
            distanceKm = Geo.distance(fromLat: lat, lon: lon, toLat: fromLat, lon: fromLon) / 1000
            onSegment = false
        } else if alongTrack > d12 {
            distanceKm = Geo.distance(fromLat: lat, lon: lon, toLat: toLat, lon: toLon) / 1000
            onSegment = false
        } else {
            distanceKm = abs(crossTrack) * Geo.earthRadiusMeters / 1000
            onSegment = true
        }
        let tolKm = (onSegment ? max(baseKm, legFraction * legKm) : baseKm) + extraToleranceKm
        return distanceKm <= tolKm
    }

    /// FAA-registry fallback for US aircraft the backend has no record of.
    /// Fills make/model/aircraftType/registration (fill-only-if-nil) from
    /// the bundled snapshot. Returns true if it changed anything.
    static func applyFAAFallback(to catches: [Catch], icao24: String) -> Bool {
        guard let rec = FAARegistry.record(forIcao24: icao24) else { return false }
        let nNumber = IcaoRegistry.nNumber(forIcao24: icao24)
        var changed = false
        for c in catches {
            if c.manufacturer == nil { c.manufacturer = rec.make; changed = true }
            if c.model == nil { c.model = rec.model; changed = true }
            if c.aircraftType == nil, let t = rec.type { c.aircraftType = t.rawValue; changed = true }
            if c.registration == nil, let n = nNumber { c.registration = n; changed = true }
        }
        return changed
    }

    /// What the lookups of one `backfillAll` pass found, held until the
    /// single write at the end.
    private struct MetadataFinding {
        let icao24: String
        let rows: [Catch]
        let metadata: AircraftMetadata?
        let transportError: Bool
    }

    private struct RouteFinding {
        let row: Catch
        let key: String
        let route: BackendAircraft.Route?
    }

    /// Collection-wide pass: for every catch missing airframe facts,
    /// fetch metadata ONCE per distinct icao24 and fill. Bounded,
    /// idempotent, swallows errors. Runs off a Hangar `.task`.
    ///
    /// Two phases since 2026-12. LOOK UP: every network call, reading the
    /// rows but writing nothing. APPLY: one synchronous stretch that writes
    /// every fill and repair and saves once. Each write to a catch makes the
    /// Hangar pages re-derive (and SwiftData re-run every `@Query`), so the
    /// old write-per-lookup did that once per resolved plane while the user
    /// scrolled. `applyWhen` is awaited between the phases; the Hangar
    /// passes "no list is scrolling". It must return when the task is
    /// cancelled (the Hangar closing), so what was found is still written.
    static func backfillAll(
        _ catches: [Catch],
        in context: ModelContext,
        source: ADSBSource = CatchBackfill.client,
        now: Date = Date(),
        applyWhen: () async -> Void = {}
    ) async {
        // Rows in a context when the pass starts; one that has left it by
        // the time we write was deleted mid-pass and must not be touched.
        let attached = Set(catches.filter { $0.modelContext != nil }.map(ObjectIdentifier.init))
        func isGone(_ c: Catch) -> Bool {
            c.isDeleted || (attached.contains(ObjectIdentifier(c)) && c.modelContext == nil)
        }

        // ---- Scan (no writes, no network) ----
        // One pass over the whole Hangar, in slices with a yield between
        // them: at 10k catches the route-repair check alone is thousands of
        // great-circle computations, and this runs with the Hangar on screen.
        var operatorFills: [(row: Catch, airline: String)] = []
        var needing: [Catch] = []
        var routeRepairs: [Catch] = []
        var routeCandidates: [Catch] = []
        for (index, c) in catches.enumerated() {
            if index > 0, index.isMultiple(of: scanSlice) {
                await Task.yield()
                if Task.isCancelled { break }
            }
            if isGone(c) { continue }
            // Offline operator backfill: resolve the airline from the
            // callsign's ICAO prefix for any catch missing an operator (the
            // feed often supplies none). Covers ALL catches — not just those
            // that also need typecode/registration.
            if c.operatorName == nil, let airline = Airlines.name(forCallsign: c.callsign) {
                operatorFills.append((c, airline))
            }
            if needsMetadata(c) { needing.append(c) }
            // The two route repairs (degenerate, implausible) clear a stored
            // route back into the fill pool. They are writes, so they happen
            // in the apply phase; the row is looked up now as if cleared.
            let repair = isDegenerateRoute(c) || isImplausibleRoute(c)
            if repair { routeRepairs.append(c) }
            if needsRoute(c) || (repair && Callsign.clean(c.callsign) != nil) {
                routeCandidates.append(c)
            }
        }

        // ---- Look up (no writes) ----

        // Group by icao24 so we fetch once per airframe, not per row.
        let byIcao = Dictionary(grouping: needing) { $0.icao24 }
        var metadataFindings: [MetadataFinding] = []
        for (icao, rows) in byIcao {
            if Task.isCancelled { break }
            let trimmed = icao.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // Negative cache: skip an icao24 that recently came back a
            // definite miss (foreign-GA airframes the backend has no record
            // of stay needsMetadata forever).
            let fresh = rows.contains { BackfillNegativeCache.isFresh(caughtAt: $0.caughtAt, now: now) }
            if negativeCache.isSuppressed(.metadata, key: trimmed, fresh: fresh, now: now) { continue }
            do {
                let meta = try await source.aircraftMetadata(icao24: trimmed)
                metadataFindings.append(MetadataFinding(icao24: trimmed, rows: rows, metadata: meta, transportError: false))
            } catch {
                // Transient (502/offline): a real attempt but NOT a definite
                // miss — it stays out of the cache so a later open retries.
                // Kept as a finding because the FAA fallback still applies.
                metadataFindings.append(MetadataFinding(icao24: trimmed, rows: rows, metadata: nil, transportError: true))
            }
        }

        // Route backfill (2026-07-04): fill origin → destination onto catches
        // that predate route capture — and, since 2026-07-05, IATA display
        // codes onto rows that have an ICAO route but predate the IATA
        // fields. PER ROW since 2026-07-19, because the lookup now carries
        // the catch's observer position (the plane was within slant range of
        // it) so the server can pick the leg of a multi-leg filing and gate a
        // stale one — and two catches sharing a callsign can be different
        // flights on different legs. Deduped by callsign + coarse position so
        // same-spot rows still cost one lookup. Errors are swallowed per
        // lookup (a 502/offline just means a later Hangar open retries); a
        // null route is a real answer we stop on for this pass.
        var routeCache: [String: BackendAircraft.Route?] = [:]
        var routeFindings: [RouteFinding] = []
        for c in routeCandidates {
            if Task.isCancelled { break }
            let callsign = (Callsign.clean(c.callsign) ?? "").uppercased()
            guard !callsign.isEmpty else { continue }
            // ~0.1° bucket (≈11 km) — catches from one spotting session share
            // a lookup; a different day's catch elsewhere gets its own. The
            // SAME key feeds the negative cache: answers are position-aware,
            // so a definite miss for one spot must not silence a different
            // spot's lookup for the same callsign.
            let key = "\(callsign)|\(Int(c.observerLat * 10))|\(Int(c.observerLon * 10))"
            let fresh = BackfillNegativeCache.isFresh(caughtAt: c.caughtAt, now: now)
            if negativeCache.isSuppressed(.route, key: key, fresh: fresh, now: now) { continue }
            let route: BackendAircraft.Route?
            if let cached = routeCache[key] {
                route = cached
            } else {
                guard let fetched = try? await routeClient.route(
                    forCallsign: callsign, lat: c.observerLat, lng: c.observerLon
                ) else { continue } // transport error → retry next pass, don't cache
                routeCache[key] = fetched
                route = fetched
            }
            routeFindings.append(RouteFinding(row: c, key: key, route: route))
        }

        // ---- Wait for a quiet moment, then apply everything at once ----

        await applyWhen()

        // From here to the save there is no suspension point: every write
        // lands in one main-actor turn, so the pages re-derive once.
        var changedAny = false
        for fill in operatorFills where !isGone(fill.row) && fill.row.operatorName == nil {
            fill.row.operatorName = fill.airline
            changedAny = true
        }
        for finding in metadataFindings {
            let rows = finding.rows.filter { !isGone($0) }
            guard !rows.isEmpty else { continue }
            if let meta = finding.metadata, applyMetadata(meta, to: rows) { changedAny = true }
            // FAA fallback: if the backend gave nothing (typecode + model still
            // nil after the metadata attempt), try the bundled FAA snapshot.
            let needsFAA = rows.contains { $0.typecode == nil && $0.model == nil }
            if needsFAA {
                if applyFAAFallback(to: rows, icao24: finding.icao24) { changedAny = true }
            }
            // Record a definite miss so later passes skip it. A full resolve
            // drops out of `needsMetadata` on its own (never cached); a
            // partial fill that still needs data IS cached — we've already
            // asked the backend everything it knows.
            if !finding.transportError && rows.contains(where: needsMetadata) {
                negativeCache.recordMiss(.metadata, key: finding.icao24, now: now)
            }
        }

        // Degenerate-route repair (2026-07-05): "KLGA → KLGA" rows from the
        // old first→last collapse of out-and-back filings get cleared, which
        // drops them back into the fill pool (where the fixed lookup now
        // answers null). Implausible-route repair (2026-07-19): a stored
        // route whose corridor the catch was nowhere near (the stale-filing /
        // first→last-collapse bugs) gets cleared the same way, and the
        // position-aware lookup re-answers correctly or honestly nil.
        // Re-checked here (the scan ran before the lookups), and BEFORE the
        // route fills below.
        let repairs = routeRepairs.filter { !isGone($0) }
        if clearDegenerateRoutes(repairs) { changedAny = true }
        if clearImplausibleRoutes(repairs) { changedAny = true }

        for finding in routeFindings where !isGone(finding.row) {
            if let route = finding.route, applyRoute(route, to: [finding.row]) { changedAny = true }
            // A definite answer (a null route, or one this row couldn't use)
            // that leaves the row still needing a route won't resolve soon —
            // negative-cache the callsign+spot so later Hangar opens skip
            // the doomed re-fetch. A successful fill drops out of
            // `needsRoute` on its own and is never cached.
            if needsRoute(finding.row) { negativeCache.recordMiss(.route, key: finding.key, now: now) }
        }

        negativeCache.persist(now: now)
        if changedAny { try? context.save() }
    }

    /// Rows scanned per main-actor turn in `backfillAll`'s first pass.
    static let scanSlice = 500

    /// The read-only halves of `clearDegenerateRoutes` and
    /// `clearImplausibleRoutes`, so the scan can find the rows the apply
    /// phase will clear (and fetch their replacement route) without writing.
    static func isDegenerateRoute(_ c: Catch) -> Bool {
        guard let o = c.originIcao?.trimmedNonEmpty,
              let d = c.destIcao?.trimmedNonEmpty else { return false }
        return o == d
    }

    static func isImplausibleRoute(_ c: Catch) -> Bool {
        guard let o = c.originIcao?.trimmedNonEmpty?.uppercased(),
              let d = c.destIcao?.trimmedNonEmpty?.uppercased(),
              let origin = GuessOptions.airportsByIcao[o],
              let dest = GuessOptions.airportsByIcao[d] else { return false }
        let slackKm = c.slantDistanceMeters / 1000
        return !isPlausiblyOnCorridor(
            lat: c.observerLat, lon: c.observerLon,
            fromLat: origin.lat, fromLon: origin.lon,
            toLat: dest.lat, toLon: dest.lon,
            extraToleranceKm: slackKm
        )
    }

    /// The press size of every multi-catch among `catches`, keyed by the
    /// shared `caughtAt`: the number of DISTINCT airframes stamped with that
    /// instant (to the millisecond, see `pressKey`), when it is two or more. Every row of one shutter press gets
    /// the same `caughtAt`, and two separate presses can't share one (it is
    /// a sub-millisecond timestamp), so this is exactly the server's rule
    /// (`reconcilePress` / migration 0013). Distinct airframes, so a restored
    /// duplicate row (same plane, same instant) never reads as a double.
    nonisolated static func pressSizes(
        _ rows: [(caughtAt: Date, icao24: String)]
    ) -> [Int64: Int] {
        var airframes: [Int64: Set<String>] = [:]
        for row in rows {
            airframes[pressKey(row.caughtAt), default: []].insert(row.icao24.lowercased())
        }
        return airframes.compactMapValues { $0.count >= 2 ? $0.count : nil }
    }

    /// The instant of a press as the server stores it: whole milliseconds
    /// since 1970, truncated (JavaScript's `new Date(seconds * 1000)`). A row
    /// made on this phone keeps sub-millisecond precision while a row
    /// restored from the server comes back truncated, so comparing `Date`s
    /// directly would split a press whose rows came from both places.
    nonisolated static func pressKey(_ caughtAt: Date) -> Int64 {
        Int64((caughtAt.timeIntervalSince1970 * 1000).rounded(.towardZero))
    }

    /// Fill `Catch.pressSize` on rows that predate the field or came from a
    /// Hangar restore. Only ever raises a size (a later delete of one plane
    /// of a press keeps the other's bonus, as on the server). One pass, no
    /// network; a no-op once every multi-catch row is stamped.
    static func backfillPressSizes(_ catches: [Catch], in context: ModelContext) {
        let sizes = pressSizes(catches.map { ($0.caughtAt, $0.icao24) })
        guard !sizes.isEmpty else { return }
        var changed = false
        for c in catches {
            guard let size = sizes[pressKey(c.caughtAt)], (c.pressSize ?? 1) < size else { continue }
            c.pressSize = size
            changed = true
        }
        if changed { try? context.save() }
    }

    /// UserDefaults key + current version for the one-time `photoFocus`
    /// recovery. Every new install runs it once, on its first Hangar open.
    static let focusBackfillVersionKey = "tailspot.focusBackfillVersion"
    static let focusBackfillVersion = 1

    /// One-time pass: for catches with a saved photo but no `photoFocus`
    /// (taken before the field existed), recover the crop focus from the
    /// baked cyan bracket (`CatchPhotoFocusRecovery`) so the Hangar centers
    /// the plane instead of center-cropping. Version-gated so it scans
    /// once; file read + pixel scan run off the MainActor, only the model
    /// write is here. A stored focus is never replaced: see `focusToFill`.
    static func backfillPhotoFocus(_ catches: [Catch], in context: ModelContext) async {
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: focusBackfillVersionKey) < focusBackfillVersion
        else { return }

        var changed = false
        var completed = true
        for c in catches {
            if Task.isCancelled { completed = false; break }
            let stored = c.photoFocusX.flatMap { x in c.photoFocusY.map { CGPoint(x: x, y: $0) } }
            // Skip the read and scan when there's nothing to fill.
            guard stored == nil, let name = c.photoFilename,
                  let url = CatchPhotoStore.url(forFilename: name) else { continue }
            let recovered = await Task.detached(priority: .utility) { () -> CGPoint? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return CatchPhotoFocusRecovery.recoverFocus(fromJPEG: data)
            }.value
            if let focus = focusToFill(stored: stored, recovered: recovered) {
                c.photoFocusX = Double(focus.x)
                c.photoFocusY = Double(focus.y)
                changed = true
            }
        }
        if changed { try? context.save() }
        // Only mark done on a full pass — a cancelled run resumes next open.
        if completed { defaults.set(focusBackfillVersion, forKey: focusBackfillVersionKey) }
    }

    /// The focus the backfill writes, or nil to leave the catch alone: the
    /// recovered point only when none is stored. A stored point came from
    /// the composer at catch time and is where the bracket was drawn. The
    /// recovery is a colour scan, and on a replay of 207 real photos taken
    /// since the field existed it landed on blue sky, a sign or a reflection
    /// instead of the bracket on about 1 in 16. It used to replace any
    /// stored point more than 0.03 away, which moved those crops off the
    /// plane on every new install.
    nonisolated static func focusToFill(stored: CGPoint?, recovered: CGPoint?) -> CGPoint? {
        stored == nil ? recovered : nil
    }
}

fileprivate extension String {
    var trimmedNonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
