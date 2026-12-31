//
//  HangarGrouping.swift
//  Tailspot
//
//  Pure grouping helpers for the Hangar collection view. Kept out of
//  HangarView so the logic is unit-testable without spinning up SwiftUI.
//
//  v0 supports two grouping modes:
//   - .aircraftType — by canonical model name (e.g., "Boeing 737-800")
//   - .airline      — by operatorName (e.g., "United Airlines")
//
//  v1 (this file) adds dedupe: within a group, catches sharing an
//  icao24 collapse into a single HangarRow with a count + the full
//  list of catches (for delete-all and possible future per-tap drill).
//  Groups are ordered alphabetically by title; an "Unknown" bucket
//  for catches with no usable key falls at the end. Within each
//  group, rows are sorted most-recent-first.
//

import Foundation

/// One card in a Hangar list.
///
/// In the Catches list a card is one CATCH: one plane on one day
/// (`Streaks.catchKey`, Noah 2026-12-26), so a plane caught on three days
/// is three cards and `dayKey` is set. In a set's model page a card is one
/// PLANE (every catch of an `icao24`), and `dayKey` is nil.
///
/// `mostRecent` is the catch used for display (callsign, type,
/// timestamp). `allCatches` holds the full underlying set so the
/// swipe-to-delete action can drop every matching record.
struct HangarRow: Identifiable, Hashable {
    let icao24: String
    let mostRecent: Catch
    let count: Int
    let allCatches: [Catch]
    /// The catch's day when this card is one catch; nil when it stands for
    /// every catch of the plane.
    let dayKey: String?

    init(icao24: String, mostRecent: Catch, count: Int, allCatches: [Catch], dayKey: String? = nil) {
        self.icao24 = icao24
        self.mostRecent = mostRecent
        self.count = count
        self.allCatches = allCatches
        self.dayKey = dayKey
    }

    var id: String { dayKey.map { "\(icao24)|\($0)" } ?? icao24 }

    /// Earliest catch in the row's history. Re-catching an airframe stores
    /// a new Catch (Southwest flies one 737 under many flight numbers), so
    /// this can differ from `mostRecent`. Display surfaces (the Hangar cell
    /// and CatchDetailView) show `mostRecent`; this is for set ordering.
    var firstCatch: Catch { allCatches.last ?? mostRecent }

    /// Rarity tier from the most-recent catch. Derived live via
    /// `resolvedRarity` (the server's tier once it has answered, else
    /// typecode → activity table, else common), so the
    /// Hangar re-tiers prior catches on read rather than showing a stored
    /// snapshot (spec 2026-06-08).
    var rarity: Rarity { mostRecent.resolvedRarity }

    /// Aircraft type of the most-recent catch (`resolvedType`: typecode
    /// table first, then the stored snapshot).
    var aircraftType: AircraftType { mostRecent.resolvedType }

    /// The notable flag (NotablePlane.swift) of the catch the row shows.
    /// The flag belongs to a catch, not to the airframe: the star, the name
    /// line and the bonus in the row's points all come from `mostRecent`,
    /// so a row never shows a star its points do not include.
    var notableInfo: NotablePlane? { mostRecent.notableInfo }
}

/// A single bucket of dedup'd catch rows sharing a group key.
///
/// `id` is the group key (stable, used by SwiftUI's ForEach); `title`
/// is what we render. They're the same string in v0 but split so we
/// could localize titles later without breaking identity.
struct HangarGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let rows: [HangarRow]
}

enum HangarGrouping {
    case aircraftType
    case airline
    /// Single flat list, newest first, one row per PLANE (catches sharing
    /// an icao24 collapse into one row). Backs a set's model page, which
    /// lists the tails caught.
    case recent
    /// Single flat list, newest first, one row per CATCH: a plane on a day
    /// (`Streaks.catchKey`). Backs the Hangar's Catches segment, so the
    /// list has as many cards as the pill says catches.
    case catches

    /// Title shown when a catch has no usable key for the selected
    /// grouping mode (e.g., no manufacturer + model, or no operator).
    static let unknownTitle = "Unknown"

    /// Section title used for the single bucket produced in `.recent`
    /// mode. Callers can choose to hide the header for this group
    /// (since there's no meaningful subgroup to label).
    static let recentTitle = "Recent"

    /// Returns ordered, deduped groups for the given catches.
    ///
    /// Within each group, catches sharing an `icao24` are collapsed
    /// into one `HangarRow` (count + list). Rows are sorted by the
    /// most-recent catch in each row, descending. Empty input returns
    /// an empty array — callers render their own empty-state.
    static func group(_ catches: [Catch], by mode: HangarGrouping) -> [HangarGroup] {
        // Recent mode skips bucketing entirely: every dedup'd row
        // lands in a single chronological group.
        if mode == .recent || mode == .catches {
            guard !catches.isEmpty else { return [] }
            return [
                HangarGroup(
                    id: recentTitle,
                    title: recentTitle,
                    rows: mode == .catches ? perCatch(catches) : dedupe(catches)
                )
            ]
        }

        let buckets = Dictionary(grouping: catches) { key(for: $0, mode: mode) }
        return buckets
            .map { key, items in
                HangarGroup(
                    id: key,
                    title: key,
                    rows: dedupe(items)
                )
            }
            .sorted { lhs, rhs in
                // Unknown bucket sorts to the end; otherwise alphabetical.
                switch (lhs.title == unknownTitle, rhs.title == unknownTitle) {
                case (true, false):  return false
                case (false, true):  return true
                default:             return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
            }
    }

    /// The Catches list shows its search field once it holds at least this
    /// many cards; below that, scanning beats typing.
    static let searchMinRows = 6

    /// What `search` matches one row against: its folded card text, its
    /// rarity tier, and the maker and airline the card shows. Built once
    /// per Hangar change (callers memoize it), never per keystroke.
    struct SearchEntry {
        let text: String
        let rarity: Rarity
        /// The row is a notable airframe (the server's flag).
        var isNotablePlane: Bool = false
        /// "Boeing", "Airbus". nil when the type isn't known.
        var maker: String?
        /// The card's operator label, so "Private" and "Operator unknown"
        /// are values too.
        var airline: String = ""
    }

    /// The search word that means "notable airframes only", like a tier
    /// name.
    static let notableTerm = "notable"

    /// Filters rows to those matching `query`, keeping order. Each
    /// whitespace-separated term must match. A term that is exactly a
    /// tier name ("rare", "epic") matches rows of that tier and nothing
    /// else, so "common" doesn't also pull in UNCOMMON. The word "notable"
    /// works the same way for notable airframes. Any other term is
    /// a substring match on the card's identity and flight text
    /// (callsign, registration, hex id, airline, make/model, typecode,
    /// place, route codes) for the row's most recent catch, the one the
    /// card shows. Case- and diacritic-insensitive; terms combine
    /// ("epic boeing"). A blank query returns the rows unchanged.
    ///
    /// `index` must be `searchIndex(for: rows)`.
    ///
    /// `filters` come from the filter sheet. They narrow on top of
    /// whatever is typed.
    static func search(
        _ rows: [HangarRow], index: [SearchEntry], query: String,
        filters: SearchFilters = SearchFilters()
    ) -> [HangarRow] {
        guard !query.allSatisfy(\.isWhitespace) || filters.isActive else { return rows }
        let matchers = matchers(query: query, filters: filters)
        return zip(rows, index).compactMap { row, entry in
            matchers.allSatisfy { $0(entry) } ? row : nil
        }
    }

    private static func matchers(
        query: String, filters: SearchFilters
    ) -> [(SearchEntry) -> Bool] {
        var matchers: [(SearchEntry) -> Bool] = query
            .split(whereSeparator: \.isWhitespace)
            .map { fold(String($0)) }
            .map { term in
                if let tier = Rarity(rawValue: term) {
                    return { $0.rarity == tier }
                }
                if term == notableTerm {
                    return { $0.isNotablePlane }
                }
                return { $0.text.contains(term) }
            }
        if filters.notableOnly { matchers.append { $0.isNotablePlane } }
        if let tier = filters.tier { matchers.append { $0.rarity == tier } }
        if let maker = filters.maker { matchers.append { $0.maker == maker } }
        if let airline = filters.airline { matchers.append { $0.airline == airline } }
        return matchers
    }

    /// Convenience for callers without a memo (tests).
    static func search(
        _ rows: [HangarRow], query: String, filters: SearchFilters = SearchFilters()
    ) -> [HangarRow] {
        search(rows, index: searchIndex(for: rows), query: query, filters: filters)
    }

    /// What the filter sheet has switched on: notable planes only, and at
    /// most one tier, one maker and one airline.
    struct SearchFilters: Equatable {
        var notableOnly = false
        var tier: Rarity?
        var maker: String?
        var airline: String?

        var isActive: Bool { activeCount > 0 }

        /// The number on the filter button.
        var activeCount: Int {
            (notableOnly ? 1 : 0) + (tier == nil ? 0 : 1)
                + (maker == nil ? 0 : 1) + (airline == nil ? 0 : 1)
        }

        /// Drops any filter the Hangar no longer offers, so deleting the
        /// last notable catch can't leave an invisible filter hiding cards.
        func limited(to options: SearchOptions) -> SearchFilters {
            SearchFilters(
                notableOnly: notableOnly && options.notableCount > 0,
                tier: tier.flatMap { t in options.tiers.contains { $0.value == t } ? t : nil },
                maker: maker.flatMap { m in options.makers.contains { $0.value == m } ? m : nil },
                airline: airline.flatMap { a in options.airlines.contains { $0.value == a } ? a : nil }
            )
        }
    }

    /// One value the sheet offers and how many cards it would keep.
    struct FilterOption<Value: Hashable>: Equatable {
        let value: Value
        let count: Int
    }

    /// What the filter sheet offers. A value only exists when picking it
    /// would show something and hide something: Notable once a notable
    /// plane is caught, and a group (tiers, makers, airlines) once the
    /// Hangar holds at least two values of it. Tiers run rarest first;
    /// makers and airlines run most-caught first.
    struct SearchOptions: Equatable {
        var notableCount = 0
        var tiers: [FilterOption<Rarity>] = []
        var makers: [FilterOption<String>] = []
        var airlines: [FilterOption<String>] = []

        var isEmpty: Bool {
            notableCount == 0 && tiers.isEmpty && makers.isEmpty && airlines.isEmpty
        }
    }

    static func searchOptions(for index: [SearchEntry]) -> SearchOptions {
        var tierCounts: [Rarity: Int] = [:]
        var makerCounts: [String: Int] = [:]
        var airlineCounts: [String: Int] = [:]
        var notable = 0
        for entry in index {
            tierCounts[entry.rarity, default: 0] += 1
            if let maker = entry.maker { makerCounts[maker, default: 0] += 1 }
            if !entry.airline.isEmpty { airlineCounts[entry.airline, default: 0] += 1 }
            if entry.isNotablePlane { notable += 1 }
        }
        func ranked(_ counts: [String: Int]) -> [FilterOption<String>] {
            guard counts.count >= 2 else { return [] }
            return counts
                .map { FilterOption(value: $0.key, count: $0.value) }
                .sorted {
                    $0.count != $1.count
                        ? $0.count > $1.count
                        : $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending
                }
        }
        let tiers = Rarity.allCases.reversed().compactMap { tier in
            tierCounts[tier].map { FilterOption(value: tier, count: $0) }
        }
        return SearchOptions(
            notableCount: notable,
            tiers: tiers.count >= 2 ? tiers : [],
            makers: ranked(makerCounts),
            airlines: ranked(airlineCounts)
        )
    }

    /// What the open sheet shows: `base` with every count narrowed to
    /// what picking that value would leave, given the typed text and the
    /// filters in the OTHER groups. A value with nothing left drops out,
    /// except the one that is picked (so it can be tapped off). A group
    /// ignores its own pick, so its other values stay there to switch to.
    static func narrowedOptions(
        _ base: SearchOptions, index: [SearchEntry], query: String, filters: SearchFilters
    ) -> SearchOptions {
        func entries(without clear: (inout SearchFilters) -> Void) -> [SearchEntry] {
            var others = filters
            clear(&others)
            let matchers = matchers(query: query, filters: others)
            return matchers.isEmpty ? index : index.filter { e in matchers.allSatisfy { $0(e) } }
        }
        func narrowed<V: Hashable>(
            _ group: [FilterOption<V>], picked: V?, counts: [V: Int], resort: Bool
        ) -> [FilterOption<V>] {
            let kept = group.compactMap { option -> FilterOption<V>? in
                let count = counts[option.value] ?? 0
                guard count > 0 || option.value == picked else { return nil }
                return FilterOption(value: option.value, count: count)
            }
            // The sort is stable, so ties keep the base order.
            return resort ? kept.sorted { $0.count > $1.count } : kept
        }
        func tally<V: Hashable>(_ entries: [SearchEntry], _ value: (SearchEntry) -> V?) -> [V: Int] {
            var counts: [V: Int] = [:]
            for entry in entries {
                if let v = value(entry) { counts[v, default: 0] += 1 }
            }
            return counts
        }
        let notable = base.notableCount == 0 ? 0
            : entries { $0.notableOnly = false }.count { $0.isNotablePlane }
        return SearchOptions(
            notableCount: notable,
            tiers: narrowed(base.tiers, picked: filters.tier,
                            counts: tally(entries { $0.tier = nil }) { $0.rarity }, resort: false),
            makers: narrowed(base.makers, picked: filters.maker,
                             counts: tally(entries { $0.maker = nil }) { $0.maker }, resort: true),
            airlines: narrowed(base.airlines, picked: filters.airline,
                               counts: tally(entries { $0.airline = nil }) { $0.airline }, resort: true)
        )
    }

    /// One entry per row, in row order, for `search`.
    static func searchIndex(for rows: [HangarRow]) -> [SearchEntry] {
        rows.map { row in
            let c = row.mostRecent
            let notable = row.notableInfo
            let airline = Airlines.operatorLabel(operatorName: c.operatorName, callsign: c.callsign)
            let name = AircraftNaming.canonical(
                typecode: c.typecode, manufacturer: c.manufacturer, model: c.model
            )
            let fields: [String?] = [
                c.callsign,
                c.registration,
                row.icao24,
                airline,
                name.displayName,
                c.typecode,
                c.placeName,
                c.originIata, c.originIcao, c.destIata, c.destIcao,
                // A notable airframe is findable by who it is and by its
                // category ("warriors", "team plane").
                notable?.name, notable?.label, notable?.kind,
            ]
            let maker = name.make?.trimmingCharacters(in: .whitespacesAndNewlines)
            return SearchEntry(
                text: fold(fields.compactMap { $0 }.joined(separator: " ")),
                rarity: row.rarity,
                isNotablePlane: notable != nil,
                maker: maker?.isEmpty == false ? maker : nil,
                airline: airline
            )
        }
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Collapse catches sharing an icao24 into HangarRow entries.
    /// Within each row, `allCatches` is sorted most-recent-first so
    /// `allCatches.first == mostRecent`. The rows themselves are
    /// then sorted by `mostRecent.caughtAt` descending.
    private static func dedupe(_ catches: [Catch]) -> [HangarRow] {
        let byIcao = Dictionary(grouping: catches) { $0.icao24 }
        return byIcao
            .map { icao, items in
                let sorted = items.sorted { $0.caughtAt > $1.caughtAt }
                return HangarRow(
                    icao24: icao,
                    mostRecent: sorted[0],
                    count: sorted.count,
                    allCatches: sorted
                )
            }
            .sorted { $0.mostRecent.caughtAt > $1.mostRecent.caughtAt }
    }

    /// One row per catch: a plane on a day. Two records of one plane on
    /// one day (it came back under a new flight number) share a row, which
    /// shows the later one. Newest first.
    private static func perCatch(_ catches: [Catch]) -> [HangarRow] {
        var byKey: [String: (day: String, items: [Catch])] = [:]
        for c in catches {
            byKey[Streaks.catchKey(for: c), default: (Streaks.dayKey(for: c), [])].items.append(c)
        }
        return byKey.values
            .map { day, items in
                let sorted = items.sorted { $0.caughtAt > $1.caughtAt }
                return HangarRow(
                    icao24: sorted[0].icao24,
                    mostRecent: sorted[0],
                    count: sorted.count,
                    allCatches: sorted,
                    dayKey: day
                )
            }
            .sorted { $0.mostRecent.caughtAt > $1.mostRecent.caughtAt }
    }

    /// Ids of rows whose DISPLAYED catch (`mostRecent`) was the
    /// device's first-ever catch of its typecode — i.e. no catch of that
    /// typecode (any airframe, legacy duplicates included) strictly
    /// predates it. Drives the Recent card's first-of-type sparkle and
    /// its share of the +50% display bonus, mirroring the server's award
    /// for that catch. Re-derived like `resolvedRarity` (no stored flag);
    /// one O(n) pass over `allCatches` so the Recent feed never scans
    /// catches × rows (the Profile-sheet freeze class).
    ///
    /// Typeless catches are never first-of-type. Two catches of the same
    /// type sharing an exact timestamp both count as first — harmless,
    /// and stable across renders.
    static func firstOfTypeRowIDs(rows: [HangarRow], allCatches: [Catch]) -> Set<String> {
        var earliest: [String: Date] = [:]
        for c in allCatches {
            guard let tc = c.typecode?.nonEmpty else { continue }
            if let current = earliest[tc] {
                if c.caughtAt < current { earliest[tc] = c.caughtAt }
            } else {
                earliest[tc] = c.caughtAt
            }
        }
        var ids = Set<String>()
        for row in rows {
            // The server's flag wins once it has answered (ServerScore.swift).
            if row.mostRecent.hasServerScore, let server = row.mostRecent.serverFirstOfType {
                if server { ids.insert(row.id) }
                continue
            }
            guard let tc = row.mostRecent.typecode?.nonEmpty,
                  let first = earliest[tc], first >= row.mostRecent.caughtAt
            else { continue }
            ids.insert(row.id)
        }
        return ids
    }

    /// Derives the group key for a single catch under a given mode.
    /// Trims whitespace and collapses empties so blank-string fields
    /// don't create phantom groups.
    static func key(for c: Catch, mode: HangarGrouping) -> String {
        switch mode {
        case .aircraftType:
            // Canonical official name (DOC 8643 typecode first, string
            // cleanup fallback) so Boeing customer-code variants of
            // the same model land in one bucket regardless of airline.
            return AircraftNaming.canonical(
                typecode: c.typecode,
                manufacturer: c.manufacturer,
                model: c.model
            ).displayName ?? unknownTitle
        case .airline:
            return c.operatorName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nonEmpty ?? unknownTitle
        case .recent, .catches:
            // The flat modes don't bucket — every row goes into one
            // group. Returning `recentTitle` keeps the function total
            // for callers that introspect a single catch's key.
            return recentTitle
        }
    }

    /// Returns the representative catch for a model group — the earliest
    /// first-caught Catch across all tails in the group. "Earliest" is
    /// the collectible-meaningful choice: it's the moment the user first
    /// encountered this model. Ties (same caughtAt on two
    /// different rows' firstCatch) are broken by icao24 ascending so the
    /// result is stable across re-renders and test runs.
    ///
    /// Returns nil only when `tails` is empty (no catches for this model).
    static func representativeCatch(in tails: [HangarRow]) -> Catch? {
        tails
            .min {
                let aDate = $0.firstCatch.caughtAt
                let bDate = $1.firstCatch.caughtAt
                if aDate != bDate { return aDate < bDate }
                return $0.icao24 < $1.icao24
            }?
            .firstCatch
    }

    /// Returns one `ModelSlot` per entry in the given set, with the
    /// dedup'd HangarRows that fall into each slot attached. Rows that
    /// don't match any entry in the set are dropped from the result —
    /// sets are a curated lens, not a universal bucket; those rows
    /// still surface in Recent. Empty `tails` means the slot is locked.
    ///
    /// The Catch → CardSetEntry pairing reuses the existing matcher
    /// in `Sets.swift` (`CardSets.matches(catch:entry:)`) so this
    /// resolver and `CardSets.status` / `CardSets.progress` stay in
    /// lockstep. Spec § 9.2 — no new matcher introduced here.
    ///
    /// **Deprecated for the Hangar Sets surface (2026-05-26).** The
    /// revamped Hangar Sets tab now uses `modelGroups(in:type:)` to
    /// derive the model layer dynamically. `resolveSlots` is kept for
    /// any future surface that wants the locked-slot card set treatment.
    ///
    /// Implicitly MainActor (Xcode 26 default): `HangarRow.mostRecent`
    /// is a `Catch` which is @MainActor via SwiftData's `@Model`. The
    /// earlier `nonisolated` annotation triggered Swift 6 warnings;
    /// callers (UI + tests) are already on MainActor, so the constraint
    /// is free.
    static func resolveSlots(for set: CardSet, in rows: [HangarRow]) -> [ModelSlot] {
        set.entries.map { entry in
            let matchingTails = rows.filter { row in
                CardSets.matches(catch: row.mostRecent, entry: entry)
            }
            return ModelSlot(entry: entry, tails: matchingTails)
        }
    }

    /// Returns model groups for a single `AircraftType`, derived
    /// entirely from the dedup'd `HangarRow` list — no curated entry
    /// list, no enumeration of "possible" planes. Each group bundles
    /// a model display string (the canonical official name
    /// produced by `key(for:mode:)` in `.aircraftType` mode) with the rows
    /// that share it. Sorted alphabetically (A–Z) by canonical model
    /// name; the Unknown bucket is always pinned last.
    ///
    /// Powers the Hangar Sets surface: tap a type tile → see the
    /// model groups you've actually caught, no locked silhouettes.
    /// The UI grows as the user catches new model strings; we don't
    /// have to pre-enumerate the model space.
    /// Implicitly MainActor for the same reason as `resolveSlots`
    /// above — touches `HangarRow.mostRecent` which is @MainActor.
    static func modelGroups(
        in rows: [HangarRow],
        type: AircraftType
    ) -> [ModelGroup] {
        let filtered = rows.filter { $0.aircraftType == type }
        let buckets = Dictionary(grouping: filtered) { row in
            key(for: row.mostRecent, mode: .aircraftType)
        }
        return buckets
            .map { ModelGroup(model: $0.key, type: type, tails: $0.value) }
            .sorted { lhs, rhs in
                // Unknown pins to the END (junk drawer, not a headline);
                // everything else is A–Z by canonical model name, which
                // is exactly what the Set detail list displays.
                let lUnknown = lhs.model == unknownTitle
                let rUnknown = rhs.model == unknownTitle
                if lUnknown != rUnknown { return rUnknown }
                return lhs.model.localizedCaseInsensitiveCompare(rhs.model)
                    == .orderedAscending
            }
    }
}

private extension String {
    /// Returns self if non-empty, otherwise nil. Used to fold empty
    /// strings into the "no data" branch alongside actual nils.
    var nonEmpty: String? { isEmpty ? nil : self }
}
