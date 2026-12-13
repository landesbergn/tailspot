//
//  ServerScore.swift
//  Tailspot
//
//  Cards follow the server (2026-12-13).
//
//  A catch's card used to be computed on the phone: the type from the live
//  feed at the press, the tier from the bundled AircraftTypes.json, the
//  bonuses from the phone's own Hangar. The leaderboard is computed on the
//  server from its own registry, and the two could disagree. The owner's
//  case: N901DM's card said "Piper PA-46-500TP Meridian, Uncommon, +30";
//  the server scored a piston PA-46, Common, 15.
//
//  The owner's rules (final):
//    1. The server's registry is the one answer for a plane's type. The
//       card follows the server.
//    2. A card CAN lose points when the server's type is a lower tier. The
//       points shown on a device's cards must add up to that device's
//       points on the leaderboard.
//
//  How:
//    - Every server answer (the upload reply, `GET /v1/catches`, a Hangar
//      restore) goes through ONE funnel, `Catch.applyServerScore`, which
//      stores the server's type, tier, total and flags on the row and, when
//      the server's type differs, rewrites the row's typecode and names from
//      the bundled table for the SERVER'S typecode. Rewriting the stored
//      airframe fields (rather than adding a second "effective" type every
//      reader must remember) is what makes every reader follow: naming,
//      grouping, sets, trophies, type collection, search. The phone's
//      original values are kept once in `phoneTypecode`/`phoneModel`/
//      `phoneManufacturer` for audit.
//    - `Catch.resolvedRarity` returns the server's tier once it has spoken.
//    - `PointsLedger` turns the server's flags into the card's breakdown
//      lines and FITS them to the server's total: a line the phone can't
//      make add up (an era rule it doesn't know) is left out, never shown
//      with numbers that disagree.
//    - `ServerScoreReconcile` re-reads the server's list at most once a day
//      (and once after each app update), so a registry correction followed
//      by a server re-score reaches catches uploaded long ago.
//
//  The reveal at catch time is unchanged (phone-computed): the reply has
//  not arrived yet. The stored card settles to the server's values when
//  it lands, silently.
//

import Foundation
import SwiftData
import os

// MARK: - The server's answer for one catch

/// What the server says about one catch, from any of its three sources.
nonisolated struct ServerScore: Equatable, Sendable {
    var typecode: String?
    var rarity: String?
    /// The server's total for the catch, every bonus included.
    var points: Int
    /// nil = the source didn't say (an older backend's upload reply).
    var firstOfType: Bool?
    var guessCorrect: Bool?
    /// nil = the source didn't carry it (the list endpoint on servers that
    /// predate it).
    var pressSize: Int?
    /// Clean names from the server's typecode join (the list endpoint
    /// only). Used only when the bundled table lacks the server's typecode.
    var manufacturerName: String? = nil
    var modelName: String? = nil

    init(typecode: String?, rarity: String?, points: Int, firstOfType: Bool?,
         guessCorrect: Bool?, pressSize: Int?,
         manufacturerName: String? = nil, modelName: String? = nil) {
        self.typecode = typecode
        self.rarity = rarity
        self.points = points
        self.firstOfType = firstOfType
        self.guessCorrect = guessCorrect
        self.pressSize = pressSize
        self.manufacturerName = manufacturerName
        self.modelName = modelName
    }

    init(_ r: UploadCatchResponse) {
        self.init(typecode: r.typecode, rarity: r.rarity, points: r.points,
                  firstOfType: r.firstOfType, guessCorrect: r.guessCorrect,
                  pressSize: r.pressSize)
    }

    init(_ r: RestoredCatchRow) {
        self.init(typecode: r.typecode, rarity: r.rarity, points: r.points,
                  firstOfType: r.firstOfType, guessCorrect: r.guessCorrect,
                  pressSize: r.pressSize,
                  manufacturerName: r.manufacturer, modelName: r.model)
    }

    /// Trimmed + uppercased, blank → nil. The one typecode comparison rule.
    static func normalized(_ typecode: String?) -> String? {
        guard let t = typecode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !t.isEmpty else { return nil }
        return t
    }
}

// MARK: - Catch: the one write funnel and the server-first reads

extension Catch {
    /// Whether the server has answered for this catch.
    var hasServerScore: Bool { serverSyncedAt != nil }

    /// Would `applyServerScore(score)` change anything? Pure read, so the
    /// reconcile pass can decide off the main thread.
    nonisolated func needsServerScore(_ score: ServerScore) -> Bool {
        if serverSyncedAt == nil { return true }
        if serverTypecode != score.typecode || serverRarity != score.rarity
            || serverPoints != score.points { return true }
        if let f = score.firstOfType, f != serverFirstOfType { return true }
        if let g = score.guessCorrect, g != serverGuessCorrect { return true }
        if let p = score.pressSize, p != serverPressSize { return true }
        if let stc = ServerScore.normalized(score.typecode),
           stc != ServerScore.normalized(typecode) { return true }
        // Names the row lacks and the server can supply (the list's
        // typecode join), e.g. a typecode an older bundled table lacks.
        if canFillNames(from: score) { return true }
        return false
    }

    /// The row has no model, the server sent clean names, and the bundled
    /// table can't name the row's type (the server's typecode when it sent
    /// one) itself.
    nonisolated func canFillNames(from score: ServerScore) -> Bool {
        guard model == nil, score.modelName != nil else { return false }
        let code = ServerScore.normalized(score.typecode) ?? ServerScore.normalized(typecode)
        return code.map { AircraftNaming.table[$0] == nil } ?? true
    }

    /// Store the server's answer on this row. THE one writer of the server
    /// fields (upload reply, reconcile, restore all come through here).
    /// When the server's typecode differs from the row's, the row's
    /// typecode, model and manufacturer become the bundled table's entry
    /// for the server's typecode, so every name, group, set and trophy
    /// follows the server; the phone's originals are kept once for audit.
    /// A nil server typecode (the server can't resolve the airframe) leaves
    /// the row's type alone: the server has no answer to follow, though its
    /// tier and points still win. Returns true when anything changed; the
    /// caller saves.
    @discardableResult
    func applyServerScore(_ score: ServerScore, now: Date = Date()) -> Bool {
        guard needsServerScore(score) else { return false }
        serverTypecode = score.typecode
        serverRarity = score.rarity
        serverPoints = score.points
        if let f = score.firstOfType { serverFirstOfType = f }
        if let g = score.guessCorrect { serverGuessCorrect = g }
        if let p = score.pressSize { serverPressSize = p }
        if let stc = ServerScore.normalized(score.typecode),
           stc != ServerScore.normalized(typecode) {
            if phoneTypecode == nil {
                phoneTypecode = typecode ?? ""
                phoneModel = model ?? ""
                phoneManufacturer = manufacturer ?? ""
                phoneAircraftType = aircraftType ?? ""
            }
            typecode = stc
            if let hit = AircraftNaming.table[stc] {
                manufacturer = hit.make
                model = hit.model
                if let t = hit.type { aircraftType = t.rawValue }
            } else if score.modelName != nil || score.manufacturerName != nil {
                // Not in the bundled table (an older app): the server's own
                // clean names when it sent them (the list does, the upload
                // reply doesn't).
                manufacturer = score.manufacturerName
                model = score.modelName
            }
            // A table miss with no names from the server keeps the row's
            // current names and stored type rather than blanking them:
            // nothing would ever refill them (the registry backfill only
            // fills a nil typecode). The reconcile fills them later from the
            // list's names (see `needsServerScore`).
        } else if canFillNames(from: score) {
            manufacturer = score.manufacturerName
            model = score.modelName
        }
        serverSyncedAt = now
        return true
    }

    /// First of type as the card shows it: the server's flag once it has
    /// answered, else the phone's own Hangar scan (`local`).
    func firstOfTypeShown(local: Bool) -> Bool {
        hasServerScore ? (serverFirstOfType ?? local) : local
    }

    /// The bonus-round guess the card credits: the server's verdict once it
    /// has answered, else the phone's frozen verdict. nil = no guess bonus.
    var creditedGuessKind: GuessKind? {
        let correct = hasServerScore ? (serverGuessCorrect ?? guessCorrect) : guessCorrect
        guard correct == true else { return nil }
        return guessKind.flatMap(GuessKind.init(rawValue:))
    }

    /// The press size the multi-catch line is offered at: the server's
    /// when it has counted a press (2 or more), else the phone's own. The
    /// server's reply can lag its own press (the first row of a press to
    /// arrive reports 1), so the phone's size is still offered, but only as
    /// an UNCONFIRMED line the ledger fit drops first (`multiCatchConfirmed`).
    var scoredPressSize: Int {
        if hasServerScore, let s = serverPressSize, s >= 2 { return s }
        return pressSize ?? 1
    }

    /// Whether the multi-catch line comes from the server's own press count.
    var multiCatchConfirmed: Bool {
        !hasServerScore || (serverPressSize ?? 1) >= 2
    }

    /// The server's total, once it has answered.
    var syncedServerPoints: Int? { hasServerScore ? serverPoints : nil }

    /// The guess bonus amount for `creditedGuessKind` at this row's tier and
    /// era (0 when none).
    var creditedGuessBonus: Int {
        creditedGuessKind.map {
            ScoringBonuses.guessBonus(base: resolvedRarity.basePoints, kind: $0, caughtAt: caughtAt)
        } ?? 0
    }

    /// The card's points for this row. `localFirstOfType` is the phone's
    /// own Hangar answer, used only until the server has spoken.
    func pointsLedger(localFirstOfType: Bool) -> PointsLedger {
        PointsLedger.make(
            base: resolvedRarity.basePoints,
            firstOfType: firstOfTypeShown(local: localFirstOfType),
            guess: creditedGuessKind.map { ($0, creditedGuessBonus) },
            pressSize: scoredPressSize,
            notable: notableInfo != nil,
            serverTotal: syncedServerPoints,
            multiCatchConfirmed: multiCatchConfirmed)
    }
}

// MARK: - The card's points breakdown

/// The ledger lines a card shows and the total they add up to.
///
/// Without a server total the lines are the phone's own derivation and the
/// total is their sum (the reveal math). With one, the total IS the
/// server's, and the lines are a set of the derived lines that adds up to
/// it exactly. A line that can't be made to fit (a rule the phone doesn't
/// know, a press the server hasn't counted yet) is left out rather than
/// shown with numbers that disagree; if nothing fits, only the total shows.
///
/// Which set, when several fit (several bonuses are always equal: double
/// catch = type guess = route guess = 25%; triple = notable = first of type
/// = 50%): a multi-catch line based only on the phone's press size
/// (unconfirmed) is dropped first and kept only when no fit exists without
/// it; then the most server-confirmed lines win (base, first of type,
/// guess, notable, and multi when the server counted the press); then the
/// earlier lines.
nonisolated struct PointsLedger: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case base
        case firstOfType
        case multiCatch(pressSize: Int)
        case notable
        case guess(GuessKind)
    }

    struct Line: Equatable, Sendable {
        let kind: Kind
        let points: Int
    }

    let lines: [Line]
    let total: Int

    /// The base line's points, or nil when the base line was left out.
    var base: Int? { lines.first { $0.kind == .base }?.points }
    /// Everything shown above the base (0 when the base line is out).
    var bonus: Int { base.map { total - $0 } ?? 0 }

    func points(_ kind: Kind) -> Int { lines.first { $0.kind == kind }?.points ?? 0 }
    var firstOfType: Int { points(.firstOfType) }
    var notable: Int { points(.notable) }
    var multiCatch: Line? {
        lines.first { if case .multiCatch = $0.kind { return true } else { return false } }
    }
    var guess: Line? {
        lines.first { if case .guess = $0.kind { return true } else { return false } }
    }

    static func make(base: Int, firstOfType: Bool, guess: (GuessKind, Int)?,
                     pressSize: Int, notable: Bool, serverTotal: Int?,
                     multiCatchConfirmed: Bool = true) -> PointsLedger {
        var lines = [Line(kind: .base, points: base)]
        if firstOfType {
            lines.append(Line(kind: .firstOfType, points: ScoringBonuses.firstOfTypeBonus(base: base)))
        }
        let multi = ScoringBonuses.multiCatchBonus(base: base, pressSize: pressSize)
        if multi > 0 { lines.append(Line(kind: .multiCatch(pressSize: pressSize), points: multi)) }
        if notable {
            lines.append(Line(kind: .notable, points: ScoringBonuses.notableBonus(base: base)))
        }
        if let guess, guess.1 > 0 {
            lines.append(Line(kind: .guess(guess.0), points: guess.1))
        }
        let sum = lines.reduce(0) { $0 + $1.points }
        guard let serverTotal, serverTotal != sum else {
            return PointsLedger(lines: lines, total: sum)
        }
        return PointsLedger(lines: fit(lines, to: serverTotal, unconfirmedMulti: !multiCatchConfirmed),
                            total: serverTotal)
    }

    /// The best subset of `lines` (order kept) summing to `total`, ranked
    /// as the type comment says. At most five lines, so 32 subsets.
    private static func fit(_ lines: [Line], to total: Int, unconfirmedMulti: Bool) -> [Line] {
        func isUnconfirmed(_ line: Line) -> Bool {
            guard unconfirmedMulti else { return false }
            if case .multiCatch = line.kind { return true }
            return false
        }
        // Rank: (no unconfirmed line, confirmed count); the first mask in
        // ascending order wins a tie, which keeps the base and earlier lines.
        var best: (mask: Int, rank: (Int, Int))? = nil
        for mask in 1..<(1 << lines.count) {
            var sum = 0
            var confirmed = 0
            var unconfirmed = 0
            for (i, line) in lines.enumerated() where mask & (1 << i) != 0 {
                sum += line.points
                if isUnconfirmed(line) { unconfirmed += 1 } else { confirmed += 1 }
            }
            guard sum == total else { continue }
            let rank = (unconfirmed == 0 ? 1 : 0, confirmed)
            if let b = best, !(rank > b.rank) { continue }
            best = (mask, rank)
        }
        guard let best else { return [] }
        return lines.enumerated().filter { best.mask & (1 << $0.offset) != 0 }.map(\.element)
    }
}

extension ScoringBonuses {
    /// Ledger label for a guess bonus line, by kind and the catch's era
    /// (the route fraction changed on 2026-08-13).
    static func guessLabel(kind: GuessKind, caughtAt: Date) -> String {
        switch kind {
        case .route: return caughtAt < routeGuessCutover ? "10% ROUTE BONUS" : "25% ROUTE BONUS"
        case .type: return "25% TYPE BONUS"
        }
    }
}

// MARK: - The sync check

nonisolated enum CardPointsSync {
    /// The sum of the points the cards show for every UPLOADED catch. When
    /// every uploaded catch carries the server's answer this equals the
    /// device's leaderboard total exactly (each card's total IS the
    /// server's total); a gap means some card hasn't heard back yet, or the
    /// server re-scored since the last reconcile. Rows not uploaded yet
    /// don't count (the server doesn't have them).
    ///
    /// First of type for rows without a server answer uses the same rule
    /// as the Hangar (no catch of the typecode strictly predates it).
    static func uploadedTotal(_ catches: [Catch]) -> Int {
        var earliest: [String: Date] = [:]
        for c in catches {
            guard let tc = ServerScore.normalized(c.typecode) else { continue }
            if earliest[tc].map({ c.caughtAt < $0 }) ?? true { earliest[tc] = c.caughtAt }
        }
        var total = 0
        for c in catches where c.uploadedAt != nil {
            let local = ServerScore.normalized(c.typecode).map { earliest[$0] == c.caughtAt } ?? false
            total += c.pointsLedger(localFirstOfType: local).total
        }
        return total
    }
}

// MARK: - Reconcile: keep long-ago uploads current

/// The plan half of the reconcile pass: pure values in, row updates out.
nonisolated enum ServerScoreReconcile {
    /// One local row, as the background reader hands it over.
    struct Update: Sendable {
        let id: PersistentIdentifier
        let score: ServerScore
    }

    /// Rows whose stored server answer differs from `server` (keyed by
    /// lowercased catch uuid). Rows without a `serverUuid` are never
    /// touched, and a server row with no local match is ignored: this pass
    /// never creates, deletes or re-uploads anything.
    static func updates(rows: [Catch], server: [String: ServerScore]) -> [Update] {
        rows.compactMap { row in
            guard let uuid = row.serverUuid?.lowercased(),
                  let score = server[uuid],
                  row.needsServerScore(score) else { return nil }
            return Update(id: row.persistentModelID, score: score)
        }
    }

    /// When the pass is due: once after each app update, else once a day,
    /// with failed attempts spaced so an offline phone doesn't retry on
    /// every foreground. `requested` (a multi-catch press the server is
    /// still counting) skips the daily wait but not the spacing.
    static func isDue(now: Date, version: String, lastSuccessAt: Date?,
                      lastSuccessVersion: String?, lastAttemptAt: Date?,
                      requested: Bool) -> Bool {
        if let lastAttemptAt, now.timeIntervalSince(lastAttemptAt) < attemptSpacing { return false }
        if lastSuccessVersion != version { return true }
        if requested { return true }
        guard let lastSuccessAt else { return true }
        return now.timeIntervalSince(lastSuccessAt) >= interval
    }

    static let interval: TimeInterval = 24 * 60 * 60
    static let attemptSpacing: TimeInterval = 15 * 60
    /// 500 per page (the endpoint's max), 40 pages: the same 20k cap as
    /// Hangar restore and HangarReconcile.
    static let pageSize = 500
    static let maxPages = 40
    /// Main-thread writes are applied in chunks with a yield between, so a
    /// first run over a big Hangar never holds the main thread long.
    static let applyChunk = 200
}

@MainActor
final class ServerScoreReconcileManager {
    static let lastSuccessAtKey = "tailspot.serverScore.lastSuccessAt"
    static let lastSuccessVersionKey = "tailspot.serverScore.lastSuccessVersion"
    static let lastAttemptAtKey = "tailspot.serverScore.lastAttemptAt"
    static let requestedKey = "tailspot.serverScore.requested"
    static let eventName = "server_score_synced"

    typealias FetchPage = (_ limit: Int, _ offset: Int) async throws -> (rows: [(uuid: String, score: ServerScore)], total: Int)

    private static var isRunning = false

    private let defaults: UserDefaults
    private let hasToken: () -> Bool
    private let fetchPage: FetchPage
    private let version: String
    private let now: () -> Date
    private let capture: (String, [String: AnalyticsValue]) -> Void

    init(
        defaults: UserDefaults = .standard,
        client: TailspotAccountClient = TailspotAccountClient(),
        hasToken: (() -> Bool)? = nil,
        fetchPage: FetchPage? = nil,
        version: String = ServerScoreReconcileManager.appVersion,
        now: @escaping () -> Date = Date.init,
        capture: @escaping (String, [String: AnalyticsValue]) -> Void = { Analytics.capture($0, $1) }
    ) {
        self.defaults = defaults
        self.hasToken = hasToken ?? { client.storedToken != nil }
        self.fetchPage = fetchPage ?? { limit, offset in
            let page = try await client.fetchCatches(limit: limit, offset: offset)
            return (page.catches.map { (uuid: $0.catchUuid, score: ServerScore($0)) }, page.total)
        }
        self.version = version
        self.now = now
        self.capture = capture
    }

    /// "1.3.0 (123)": a new build re-runs the pass once.
    nonisolated static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// Ask for a pass at the next foreground even inside the daily window
    /// (the uploader calls this when a reply shows a multi-catch press the
    /// server is still counting: its siblings' server points went up).
    static func request(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: requestedKey)
    }

    var isDue: Bool {
        ServerScoreReconcile.isDue(
            now: now(), version: version,
            lastSuccessAt: defaults.object(forKey: Self.lastSuccessAtKey) as? Date,
            lastSuccessVersion: defaults.string(forKey: Self.lastSuccessVersionKey),
            lastAttemptAt: defaults.object(forKey: Self.lastAttemptAtKey) as? Date,
            requested: defaults.bool(forKey: Self.requestedKey))
    }

    /// Foreground entry. Never throws and never blocks the UI: the network
    /// is awaited, the Hangar diff runs on a background context, and the
    /// writes land on the main context in small chunks. Returns how many
    /// rows changed (for tests), nil when it didn't run to the end.
    @discardableResult
    func runIfDue(container: ModelContainer) async -> Int? {
        guard !Self.isRunning, hasToken(), isDue else { return nil }
        Self.isRunning = true
        defer { Self.isRunning = false }
        defaults.set(now(), forKey: Self.lastAttemptAtKey)
        // Take the request NOW: one made while this pass pages (the next
        // plane of a press uploading) must survive to the next foreground.
        // A failed pass puts it back.
        let wasRequested = defaults.bool(forKey: Self.requestedKey)
        defaults.set(false, forKey: Self.requestedKey)
        func failed() -> Int? {
            if wasRequested { defaults.set(true, forKey: Self.requestedKey) }
            return nil
        }

        // 1. The server's list, every page. Any error (429 included) stops
        //    quietly; the next due foreground tries again.
        var server: [String: ServerScore] = [:]
        var fetched = 0
        do {
            for _ in 0..<ServerScoreReconcile.maxPages {
                let page = try await fetchPage(ServerScoreReconcile.pageSize, fetched)
                fetched += page.rows.count
                for row in page.rows { server[row.uuid.lowercased()] = row.score }
                if fetched >= page.total || page.rows.isEmpty { break }
                if Task.isCancelled { return failed() }
            }
        } catch {
            Log.ui.info("ServerScoreReconcile: list failed; will retry later")
            return failed()
        }

        // 2. The diff, off the main thread over the SAVED Hangar.
        let snapshot = server
        let updates = await HangarBackgroundWork.withAllCatches(in: container) { rows in
            ServerScoreReconcile.updates(rows: rows, server: snapshot)
        }

        // 3. The writes, on main, by id (a row deleted meanwhile is simply
        //    not fetched), in chunks.
        let context = container.mainContext
        var changed = 0
        var typeChanged = 0
        var pointsDelta = 0
        var start = 0
        while start < updates.count {
            let chunk = updates[start..<min(start + ServerScoreReconcile.applyChunk, updates.count)]
            start += chunk.count
            let scores = Dictionary(chunk.map { ($0.id, $0.score) }, uniquingKeysWith: { a, _ in a })
            let ids = Set(scores.keys)
            let descriptor = FetchDescriptor<Catch>(predicate: #Predicate { ids.contains($0.persistentModelID) })
            for row in (try? context.fetch(descriptor)) ?? [] {
                guard !CatchUploader.isGone(row), let score = scores[row.persistentModelID] else { continue }
                let before = row.syncedServerPoints
                let typeBefore = ServerScore.normalized(row.typecode)
                if row.applyServerScore(score, now: now()) {
                    changed += 1
                    if let before { pointsDelta += score.points - before }
                    if typeBefore != ServerScore.normalized(row.typecode) { typeChanged += 1 }
                }
            }
            if context.hasChanges {
                do { try context.save() } catch {
                    Log.ui.error("ServerScoreReconcile: save failed: \(error.localizedDescription, privacy: .public)")
                    return failed()
                }
            }
            await Task.yield()
        }

        defaults.set(now(), forKey: Self.lastSuccessAtKey)
        defaults.set(version, forKey: Self.lastSuccessVersionKey)
        capture(Self.eventName, [
            "server_total": .int(fetched),
            "changed": .int(changed),
            "type_changed": .int(typeChanged),
            "points_delta": .int(pointsDelta),
        ])
        Log.ui.info("ServerScoreReconcile: \(fetched, privacy: .public) server rows, \(changed, privacy: .public) updated")
        return changed
    }
}
