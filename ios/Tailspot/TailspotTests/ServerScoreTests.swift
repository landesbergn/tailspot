//
//  ServerScoreTests.swift
//  TailspotTests
//
//  Cards follow the server (ServerScore.swift):
//    - the upload reply's answer is stored on the row, and the row's type
//      and names follow the server's typecode;
//    - every display reader prefers the server's values once it has
//      answered and falls back to the phone's before;
//    - the points ledger adds up to the server's total, dropping a line it
//      can't make fit, including when the card drops a tier;
//    - the reconcile pass updates rows by serverUuid and never creates,
//      deletes or touches a row without a uuid; when it is due;
//    - the N901DM case end to end.
//

import Testing
import Foundation
import SwiftData
import SwiftUI
import UIKit
@testable import Tailspot

// Serialized: the reconcile manager has one app-wide "already running" guard,
// so two reconcile tests interleaving at an await would skip each other.
@Suite("Cards follow the server", .serialized)
@MainActor
struct ServerScoreTests {

    // MARK: - Fixtures

    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Catch.self, configurations: config)
        TestContainerRetention.retain(container)
        return container
    }

    private func makeDefaults() -> UserDefaults {
        let name = "ServerScoreTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    /// N901DM as the phone recorded it: the live feed said P46T (the
    /// turboprop Meridian, Uncommon in the bundled table).
    private func n901dm(uuid: String = "AAAAAAAA-0000-4000-8000-000000000001") -> Catch {
        let c = Catch(icao24: "ac4a21", callsign: "N901DM", model: "PA-46-500TP Meridian",
                      manufacturer: "Piper", caughtAt: Date(timeIntervalSince1970: 1_796_000_000),
                      observerLat: 37.8, observerLon: -122.27, slantDistanceMeters: 4000,
                      registration: "N901DM", typecode: "P46T")
        c.serverUuid = uuid
        c.uploadedAt = Date(timeIntervalSince1970: 1_796_000_010)
        return c
    }

    private func reply(typecode: String?, rarity: String?, points: Int, firstOfType: Bool? = false,
                       guessCorrect: Bool? = false, pressSize: Int? = 1) -> UploadCatchResponse {
        UploadCatchResponse(catchId: "x", points: points, rarity: rarity, typecode: typecode,
                            duplicate: false, firstOfType: firstOfType, guessCorrect: guessCorrect,
                            notable: .notNotable, pressSize: pressSize)
    }

    private func listRow(uuid: String, typecode: String?, rarity: String?, points: Int,
                         firstOfType: Bool = false) -> RestoredCatchRow {
        RestoredCatchRow(catchUuid: uuid, icao24: "ac4a21", callsign: "N901DM", typecode: typecode,
                         rarity: rarity, points: points, firstOfType: firstOfType, guessKind: nil,
                         guessValue: nil, guessCorrect: false, caughtAt: 1_796_000_000,
                         observerLat: 37.8, observerLon: -122.27, aircraftAltitudeMeters: nil,
                         registration: "N901DM", manufacturer: nil, model: nil)
    }

    // MARK: - The upload reply

    @Test func replyStoresTheServersAnswerAndTheTypeFollowsIt() {
        let c = n901dm()
        CatchUploader.applyServerScore(c, with: reply(typecode: "PA46", rarity: "common",
                                                       points: 15, firstOfType: true))
        #expect(c.hasServerScore)
        #expect(c.serverTypecode == "PA46")
        #expect(c.serverRarity == "common")
        #expect(c.serverPoints == 15)
        #expect(c.serverFirstOfType == true)
        #expect(c.serverGuessCorrect == false)
        #expect(c.serverPressSize == 1)
        // The row's airframe now names the server's type, from the bundled
        // table, not the stale feed strings.
        #expect(c.typecode == "PA46")
        #expect(c.manufacturer == "Piper")
        #expect(c.model == "PA-46-350P M350")
        // The phone's own answer is kept once, for audit.
        #expect(c.phoneTypecode == "P46T")
        #expect(c.phoneModel == "PA-46-500TP Meridian")
    }

    @Test func aRepeatedIdenticalReplyChangesNothing() {
        let c = n901dm()
        let r = reply(typecode: "PA46", rarity: "common", points: 15, firstOfType: true)
        #expect(c.applyServerScore(ServerScore(r)))
        let stamped = c.serverSyncedAt
        #expect(!c.applyServerScore(ServerScore(r), now: Date().addingTimeInterval(60)))
        #expect(c.serverSyncedAt == stamped)
    }

    @Test func aNilServerTypecodeKeepsThePhonesTypeButTheServersTier() {
        let c = n901dm()
        c.applyServerScore(ServerScore(reply(typecode: nil, rarity: nil, points: 10)))
        #expect(c.typecode == "P46T")
        #expect(c.phoneTypecode == nil)
        #expect(c.resolvedRarity == .common)   // the server scored "unknown" = 10
        #expect(c.pointsLedger(localFirstOfType: true).total == 10)
    }

    @Test func olderReplyWithoutFlagsFallsBackToThePhonesFlags() {
        let c = n901dm()
        c.applyServerScore(ServerScore(reply(typecode: "P46T", rarity: "uncommon", points: 30,
                                             firstOfType: nil, guessCorrect: nil, pressSize: nil)))
        #expect(c.serverFirstOfType == nil)
        #expect(c.firstOfTypeShown(local: true))
        #expect(c.pointsLedger(localFirstOfType: true).lines.map(\.points) == [20, 10])
    }

    // MARK: - Display prefers the server, falls back to the phone

    @Test func beforeTheReplyTheCardIsThePhones() {
        let c = n901dm()
        #expect(!c.hasServerScore)
        #expect(c.resolvedRarity == .uncommon)
        let ledger = c.pointsLedger(localFirstOfType: true)
        #expect(ledger.total == 30)
        #expect(ledger.base == 20)
        #expect(ledger.firstOfType == 10)
        #expect(CardPlane(catchRecord: c).model == "Piper PA-46-500TP Meridian M500")
    }

    @Test func afterTheReplyEveryReaderIsTheServers() {
        let c = n901dm()
        c.guessKind = "type"
        c.guessValue = "P46T"
        c.guessCorrect = true          // the phone thought the type call was right
        c.applyServerScore(ServerScore(reply(typecode: "PA46", rarity: "common", points: 15,
                                             firstOfType: true, guessCorrect: false)))
        #expect(c.resolvedRarity == .common)
        #expect(c.resolvedType == .ga)
        #expect(c.creditedGuessKind == nil)      // the server's verdict
        #expect(c.firstOfTypeShown(local: false))  // the server's flag beats the Hangar's
        let plane = CardPlane(catchRecord: c)
        #expect(plane.model == "Piper PA-46-350P M350")
        #expect(plane.rarity == .common)
        #expect(plane.serverPoints == 15)
        #expect(plane.ledger().total == 15)
        #expect(WeeklyRecap.displayPoints(c, isFirstOfType: false) == 15)
    }

    @Test func hangarFirstOfTypeRowsFollowTheServerFlag() {
        let first = n901dm(uuid: "A1")
        let second = n901dm(uuid: "A2")
        second.icao24 = "bbbbbb"
        second.caughtAt = first.caughtAt.addingTimeInterval(3600)
        let rows = [HangarRow(icao24: first.icao24, mostRecent: first, count: 1, allCatches: [first]),
                    HangarRow(icao24: second.icao24, mostRecent: second, count: 1, allCatches: [second])]
        // The phone's scan: the earlier one is first of type.
        #expect(HangarGrouping.firstOfTypeRowIDs(rows: rows, allCatches: [first, second]) == ["ac4a21"])
        // The server says otherwise (it saw the later one first): it wins.
        first.applyServerScore(ServerScore(reply(typecode: "P46T", rarity: "uncommon", points: 20,
                                                 firstOfType: false)))
        second.applyServerScore(ServerScore(reply(typecode: "P46T", rarity: "uncommon", points: 30,
                                                  firstOfType: true)))
        #expect(HangarGrouping.firstOfTypeRowIDs(rows: rows, allCatches: [first, second]) == ["bbbbbb"])
    }

    // MARK: - The ledger adds up to the server's total

    @Test func ledgerAddsUpWhenTheCardDropsATier() {
        // Phone: Uncommon 20 + first of type 10 = 30. Server: Common, 15.
        let c = n901dm()
        #expect(c.pointsLedger(localFirstOfType: true).total == 30)
        c.applyServerScore(ServerScore(reply(typecode: "PA46", rarity: "common", points: 15,
                                             firstOfType: true)))
        let ledger = c.pointsLedger(localFirstOfType: true)
        #expect(ledger.total == 15)
        #expect(ledger.lines == [.init(kind: .base, points: 10), .init(kind: .firstOfType, points: 5)])
        #expect(ledger.lines.reduce(0) { $0 + $1.points } == ledger.total)
    }

    @Test func aLineTheServerHasNotCountedIsLeftOut() {
        // A press of two on the phone; the server's reply for the first row
        // of the press hasn't counted the sibling yet.
        let ledger = PointsLedger.make(base: 10, firstOfType: true, guess: nil, pressSize: 2,
                                       notable: false, serverTotal: 15)
        #expect(ledger.lines == [.init(kind: .base, points: 10), .init(kind: .firstOfType, points: 5)])
        #expect(ledger.total == 15)
    }

    @Test func whenNothingFitsOnlyTheTotalShows() {
        // An era rule the phone doesn't know: no subset of the lines makes 11.
        let ledger = PointsLedger.make(base: 10, firstOfType: false, guess: (.route, 3), pressSize: 1,
                                       notable: false, serverTotal: 11)
        #expect(ledger.lines.isEmpty)
        #expect(ledger.total == 11)
        #expect(ledger.base == nil)
        #expect(ledger.bonus == 0)
    }

    @Test func withoutAServerTotalTheLedgerIsThePhonesSum() {
        let ledger = PointsLedger.make(base: 20, firstOfType: true, guess: (.route, 5), pressSize: 3,
                                       notable: true, serverTotal: nil)
        #expect(ledger.total == 20 + 10 + 10 + 10 + 5)
        #expect(ledger.lines.count == 5)
    }

    @Test func cardPlaneLedgerMatchesTheRowLedger() {
        let c = n901dm()
        c.applyServerScore(ServerScore(reply(typecode: "PA46", rarity: "common", points: 15,
                                             firstOfType: true)))
        #expect(CardPlane(catchRecord: c).ledger() == c.pointsLedger(localFirstOfType: false))
    }

    @Test func aLineTheServerConfirmedBeatsAnEqualStaleMultiLine() {
        // Reviewer case 1: a triple press, notable Uncommon. The first row's
        // reply says press size 1, notable confirmed, 30 points (20 + 10).
        // Triple catch (+10) and notable (+10) are equal; keep the notable.
        let c = n901dm()
        c.pressSize = 3
        c.setNotable(NotablePlane(kind: "team", label: "Team plane", name: nil))
        c.applyServerScore(ServerScore(typecode: "P46T", rarity: "uncommon", points: 30,
                                       firstOfType: false, guessCorrect: false, pressSize: 1))
        #expect(!c.multiCatchConfirmed)
        let ledger = c.pointsLedger(localFirstOfType: false)
        #expect(ledger.lines == [.init(kind: .base, points: 20), .init(kind: .notable, points: 10)])
        #expect(ledger.total == 30)
    }

    @Test func aConfirmedGuessBeatsAnEqualStaleDoubleCatch() {
        // Reviewer case 2: a double press, correct type guess, Uncommon.
        // Reply: press size 1, guess correct, 25 points (20 + 5).
        let c = n901dm()
        c.pressSize = 2
        c.guessKind = "type"
        c.guessValue = "P46T"
        c.guessCorrect = true
        c.applyServerScore(ServerScore(typecode: "P46T", rarity: "uncommon", points: 25,
                                       firstOfType: false, guessCorrect: true, pressSize: 1))
        let ledger = c.pointsLedger(localFirstOfType: false)
        #expect(ledger.lines == [.init(kind: .base, points: 20), .init(kind: .guess(.type), points: 5)])
    }

    @Test func anUnconfirmedMultiLineShowsWhenNothingElseExplainsTheTotal() {
        // The list has no press size yet; the server's total includes the
        // double-catch bonus and nothing else can make up the 5.
        let ledger = PointsLedger.make(base: 20, firstOfType: false, guess: nil, pressSize: 2,
                                       notable: false, serverTotal: 25, multiCatchConfirmed: false)
        #expect(ledger.lines == [.init(kind: .base, points: 20),
                                 .init(kind: .multiCatch(pressSize: 2), points: 5)])
    }

    @Test func theServersPressCountConfirmsTheMultiLine() {
        let c = n901dm()
        c.pressSize = 2
        c.applyServerScore(ServerScore(typecode: "P46T", rarity: "uncommon", points: 25,
                                       firstOfType: false, guessCorrect: false, pressSize: 2))
        #expect(c.multiCatchConfirmed)
        #expect(c.pointsLedger(localFirstOfType: false).multiCatch?.points == 5)
    }

    // MARK: - Names on a bundled-table miss

    @Test func aTableMissWithoutNamesKeepsTheRowsNamesAndType() {
        let c = n901dm()
        c.aircraftType = AircraftType.ga.rawValue
        c.applyServerScore(ServerScore(reply(typecode: "ZZZ9", rarity: "rare", points: 50)))
        #expect(c.typecode == "ZZZ9")
        #expect(c.model == "PA-46-500TP Meridian")
        #expect(c.manufacturer == "Piper")
        #expect(c.aircraftType == AircraftType.ga.rawValue)
        #expect(c.phoneTypecode == "P46T")
    }

    @Test func theReconcileFillsNamesFromTheListOnATableMiss() {
        let c = n901dm()
        c.model = nil
        c.manufacturer = nil
        c.applyServerScore(ServerScore(reply(typecode: "ZZZ9", rarity: "rare", points: 50)))
        #expect(c.model == nil)
        // The list carries the server's clean names: that is a change.
        let fromList = ServerScore(typecode: "ZZZ9", rarity: "rare", points: 50, firstOfType: false,
                                   guessCorrect: false, pressSize: 1,
                                   manufacturerName: "Acme", modelName: "Zephyr 9")
        #expect(c.needsServerScore(fromList))
        #expect(c.applyServerScore(fromList))
        #expect(c.manufacturer == "Acme")
        #expect(c.model == "Zephyr 9")
        // ...and only once.
        #expect(!c.needsServerScore(fromList))
    }

    @Test func aTableHitAuditsTheOriginalStoredType() {
        let c = n901dm()
        c.aircraftType = AircraftType.biz.rawValue
        c.applyServerScore(ServerScore(reply(typecode: "PA46", rarity: "common", points: 10)))
        #expect(c.aircraftType == AircraftType.ga.rawValue)
        #expect(c.phoneAircraftType == AircraftType.biz.rawValue)
    }

    @Test func uploadReplyDecodesWithAndWithoutPressSize() throws {
        let base = #"{"catchId":"c","points":15,"rarity":"common","typecode":"PA46","duplicate":false,"firstOfType":true,"guessCorrect":false,"notable":null"#
        #expect(try JSONDecoder().decode(UploadCatchResponse.self, from: Data((base + "}").utf8)).pressSize == nil)
        #expect(try JSONDecoder().decode(UploadCatchResponse.self,
                                         from: Data((base + #","pressSize":3}"#).utf8)).pressSize == 3)
    }

    // MARK: - The sync check

    @Test func uploadedTotalCountsUploadedCatchesOnly() {
        let a = n901dm(uuid: "A1")
        a.applyServerScore(ServerScore(reply(typecode: "PA46", rarity: "common", points: 15,
                                             firstOfType: true)))
        let b = n901dm(uuid: "A2")            // uploaded, no answer yet: the phone's 20
        b.caughtAt = a.caughtAt.addingTimeInterval(60)
        let pending = n901dm(uuid: "A3")       // not uploaded: not on the leaderboard
        pending.uploadedAt = nil
        #expect(CardPointsSync.uploadedTotal([a, b, pending]) == 15 + 20)
        b.applyServerScore(ServerScore(reply(typecode: "PA46", rarity: "common", points: 10)))
        #expect(CardPointsSync.uploadedTotal([a, b, pending]) == 25)
    }

    // MARK: - Reconcile

    @Test func reconcileUpdatesByUuidAndNeverCreatesOrDeletes() async throws {
        let container = try makeContainer()
        let ctx = container.mainContext
        let matched = n901dm(uuid: "AAAAAAAA-0000-4000-8000-000000000001")
        let noUuid = n901dm(uuid: "unused")
        noUuid.serverUuid = nil
        noUuid.uploadedAt = nil
        let unmatched = n901dm(uuid: "AAAAAAAA-0000-4000-8000-000000000009")
        [matched, noUuid, unmatched].forEach(ctx.insert)
        try ctx.save()

        let server = [
            // Lowercase, as the server returns them.
            listRow(uuid: "aaaaaaaa-0000-4000-8000-000000000001", typecode: "PA46", rarity: "common", points: 15),
            // A server row the phone doesn't have: ignored, never created.
            listRow(uuid: "aaaaaaaa-0000-4000-8000-000000000005", typecode: "B738", rarity: "common", points: 10),
        ]
        var events: [(String, [String: AnalyticsValue])] = []
        let manager = ServerScoreReconcileManager(
            defaults: makeDefaults(), hasToken: { true },
            fetchPage: { limit, offset in
                (Array(server.dropFirst(offset).prefix(limit)).map { (uuid: $0.catchUuid, score: ServerScore($0)) },
                 server.count)
            },
            version: "1.0 (1)",
            capture: { events.append(($0, $1)) })
        let changed = await manager.runIfDue(container: container)

        #expect(changed == 1)
        #expect(try ctx.fetchCount(FetchDescriptor<Catch>()) == 3)
        #expect(matched.serverPoints == 15)
        #expect(matched.typecode == "PA46")
        #expect(!noUuid.hasServerScore)
        #expect(noUuid.typecode == "P46T")
        #expect(!unmatched.hasServerScore)
        #expect(events.map(\.0) == ["server_score_synced"])
        #expect(events.first?.1["type_changed"]?.jsonValue as? Int == 1)
    }

    @Test func reconcileStopsQuietlyOnAnError() async throws {
        let container = try makeContainer()
        let c = n901dm()
        container.mainContext.insert(c)
        try container.mainContext.save()
        let defaults = makeDefaults()
        var events = 0
        let manager = ServerScoreReconcileManager(
            defaults: defaults, hasToken: { true },
            fetchPage: { _, _ in throw AccountError.http(status: 429) },
            version: "1.0 (1)", capture: { _, _ in events += 1 })
        #expect(await manager.runIfDue(container: container) == nil)
        #expect(!c.hasServerScore)
        #expect(events == 0)
        // Spaced: an immediate retry isn't due.
        #expect(!manager.isDue)
    }

    @Test func aRequestMadeDuringARunSurvivesIt() async throws {
        let container = try makeContainer()
        let c = n901dm()
        container.mainContext.insert(c)
        try container.mainContext.save()
        let defaults = makeDefaults()
        let server = [listRow(uuid: c.serverUuid!.lowercased(), typecode: "P46T", rarity: "uncommon", points: 30)]
        let manager = ServerScoreReconcileManager(
            defaults: defaults, hasToken: { true },
            fetchPage: { _, _ in
                // The next plane of a press uploads while the pass pages.
                ServerScoreReconcileManager.request(defaults: defaults)
                return (server.map { (uuid: $0.catchUuid, score: ServerScore($0)) }, 1)
            },
            version: "1.0 (1)", capture: { _, _ in })
        #expect(await manager.runIfDue(container: container) == 1)
        #expect(defaults.bool(forKey: ServerScoreReconcileManager.requestedKey))
    }

    @Test func aFailedRunKeepsTheRequest() async throws {
        let container = try makeContainer()
        let defaults = makeDefaults()
        ServerScoreReconcileManager.request(defaults: defaults)
        let manager = ServerScoreReconcileManager(
            defaults: defaults, hasToken: { true },
            fetchPage: { _, _ in throw URLError(.notConnectedToInternet) },
            version: "1.0 (1)", capture: { _, _ in })
        #expect(await manager.runIfDue(container: container) == nil)
        #expect(defaults.bool(forKey: ServerScoreReconcileManager.requestedKey))
    }

    @Test func reconcileIsDueAfterAnUpdateAndDaily() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func due(version: String = "1.3 (5)", success: TimeInterval?, successVersion: String? = "1.3 (5)",
                 attempt: TimeInterval? = nil, requested: Bool = false) -> Bool {
            ServerScoreReconcile.isDue(
                now: now, version: version,
                lastSuccessAt: success.map { now.addingTimeInterval(-$0) },
                lastSuccessVersion: successVersion,
                lastAttemptAt: attempt.map { now.addingTimeInterval(-$0) },
                requested: requested)
        }
        #expect(due(success: nil, successVersion: nil))               // never ran
        #expect(!due(success: 3600, attempt: 3600))                    // ran an hour ago
        #expect(due(success: 25 * 3600, attempt: 25 * 3600))           // a day later
        #expect(due(version: "1.4 (6)", success: 3600, attempt: 3600)) // right after an update
        #expect(due(success: 3600, attempt: 3600, requested: true))    // a press the server is counting
        #expect(!due(version: "1.4 (6)", success: 3600, attempt: 60))  // but never twice in 15 min
    }

    @Test func listRowDecodesWithAndWithoutPressSize() throws {
        let base = """
        {"catchUuid":"u","icao24":"a","callsign":null,"typecode":"PA46","rarity":"common","points":15,
         "firstOfType":true,"guessKind":null,"guessValue":null,"guessCorrect":false,"caughtAt":1,
         "observerLat":0,"observerLon":0,"aircraftAltitudeMeters":null,"registration":null,
         "manufacturer":null,"model":null,"notable":null
        """
        let without = try JSONDecoder().decode(RestoredCatchRow.self, from: Data((base + "}").utf8))
        #expect(without.pressSize == nil)
        let with = try JSONDecoder().decode(RestoredCatchRow.self, from: Data((base + ",\"pressSize\":2}").utf8))
        #expect(with.pressSize == 2)
    }

    @Test func restoredRowsCarryTheServersAnswer() {
        let row = listRow(uuid: "u1", typecode: "PA46", rarity: "common", points: 15, firstOfType: true)
        let c = HangarRestore.makeCatch(from: row)
        #expect(c.hasServerScore)
        #expect(c.serverPoints == 15)
        #expect(c.pointsLedger(localFirstOfType: false).total == 15)
    }

    // MARK: - N901DM end to end

    @Test func n901dmEndToEnd() async throws {
        let container = try makeContainer()
        let ctx = container.mainContext
        let c = n901dm()
        ctx.insert(c)
        try ctx.save()

        // At the press: the feed said P46T. The reveal and the card before
        // the reply are the phone's: Meridian, Uncommon, 20 + 10 = 30.
        #expect(CardPlane(catchRecord: c).model == "Piper PA-46-500TP Meridian M500")
        #expect(c.pointsLedger(localFirstOfType: true).total == 30)

        // The reply: the server's registry says PA46, Common, first of type, 15.
        CatchUploader.applyServerScore(c, with: reply(typecode: "PA46", rarity: "common",
                                                       points: 15, firstOfType: true))
        try ctx.save()
        var plane = CardPlane(catchRecord: c)
        #expect(plane.model == "Piper PA-46-350P M350")
        #expect(plane.rarity == .common)
        #expect(c.pointsLedger(localFirstOfType: true).lines.map(\.points) == [10, 5])
        #expect(c.pointsLedger(localFirstOfType: true).total == 15)
        #expect(CardPointsSync.uploadedTotal([c]) == 15)

        // The registry is corrected to P46T and the server re-scores the
        // catch: Uncommon, first of type, 30. The next reconcile settles it.
        let corrected = [listRow(uuid: c.serverUuid!.lowercased(), typecode: "P46T", rarity: "uncommon",
                                 points: 30, firstOfType: true)]
        let manager = ServerScoreReconcileManager(
            defaults: makeDefaults(), hasToken: { true },
            fetchPage: { _, _ in (corrected.map { (uuid: $0.catchUuid, score: ServerScore($0)) }, 1) },
            version: "1.0 (1)", capture: { _, _ in })
        #expect(await manager.runIfDue(container: container) == 1)
        plane = CardPlane(catchRecord: c)
        #expect(c.typecode == "P46T")
        #expect(plane.model == "Piper PA-46-500TP Meridian M500")
        #expect(plane.rarity == .uncommon)
        #expect(c.pointsLedger(localFirstOfType: false).lines.map(\.points) == [20, 10])
        #expect(CardPointsSync.uploadedTotal([c]) == 30)
        // The audit copy still says what the phone first recorded.
        #expect(c.phoneTypecode == "P46T")
    }

    // MARK: - The first pass on a big Hangar

    private final class MainThreadBeat {
        /// Every main-thread hold of 5 ms or more seen during the pass.
        var holds: [Duration] = []
        var done = false
    }

    /// The first launch of a build with this feature writes the server's
    /// answer onto EVERY uploaded row. At 10,000 rows the pass must stay a
    /// run of short main-thread chunks, never one long hold (the 1.2.1
    /// launch hang was a whole-Hangar pass in one piece). The main context
    /// holds every row, as it does under the camera screen's @Query.
    ///
    /// It lives in this serialized suite because the manager's `isRunning`
    /// is one static flag. The heartbeat sees ANY main-thread hold, another
    /// suite's included (run beside the launch-budget suite it recorded
    /// 3.4 s that was not this pass), so the budget is on the MEDIAN hold:
    /// the pass's own chunks are the many, a neighbour's holds the few.
    /// Alone, a chunk measures 70 to 95 ms (Debug, simulator). Not covered:
    /// the SwiftUI re-render each chunk's save causes.
    @Test func firstReconcileOfTenThousandCatchesNeverHoldsTheMainThread() async throws {
        let count = 10_000
        let container = try makeContainer()
        let ctx = container.mainContext
        let caughtAt = Date(timeIntervalSince1970: 1_796_000_000)
        var server: [(uuid: String, score: ServerScore)] = []
        server.reserveCapacity(count)
        for n in 0..<count {
            let row = Catch(icao24: String(format: "%06x", 0xA00000 + n % 2_500), callsign: "TS\(n % 900)",
                            model: "737-800", manufacturer: "Boeing",
                            caughtAt: caughtAt.addingTimeInterval(-Double(n) * 600),
                            observerLat: 37.8, observerLon: -122.27, slantDistanceMeters: 4000,
                            typecode: "B738")
            row.serverUuid = "uuid-\(n)"
            row.uploadedAt = caughtAt
            ctx.insert(row)
            server.append((uuid: "uuid-\(n)", score: ServerScore(
                typecode: "B738", rarity: "common", points: 10,
                firstOfType: false, guessCorrect: nil, pressSize: 1)))
        }
        try ctx.save()
        let rows = server
        let manager = ServerScoreReconcileManager(
            defaults: makeDefaults(), hasToken: { true },
            fetchPage: { limit, offset in
                (Array(rows.dropFirst(offset).prefix(limit)), rows.count)
            },
            version: "1.0 (1)", capture: { _, _ in })

        let clock = ContinuousClock()
        let beat = MainThreadBeat()
        let heartbeat = Task { @MainActor in
            var last = clock.now
            while !beat.done {
                await Task.yield()
                let now = clock.now
                if now - last >= .milliseconds(5) { beat.holds.append(now - last) }
                last = now
            }
        }
        let started = clock.now
        let changed = await manager.runIfDue(container: container)
        let wall = clock.now - started
        beat.done = true
        await heartbeat.value

        func ms(_ d: Duration) -> Int {
            Int(d.components.seconds) * 1000 + Int(d.components.attoseconds / 1_000_000_000_000_000)
        }
        let holds = beat.holds.sorted()
        let median = holds.isEmpty ? Duration.zero : holds[holds.count / 2]
        print("[ServerScore] first reconcile @\(count) rows: wall=\(ms(wall)) ms, main-thread holds=\(holds.count), median=\(ms(median)) ms, longest=\(ms(holds.last ?? .zero)) ms")
        #expect(changed == count)
        // One hold per chunk of writes: a pass done in one piece shows one.
        #expect(holds.count >= count / ServerScoreReconcile.applyChunk / 2,
                "the first reconcile ran in \(holds.count) main-thread pieces, not chunk by chunk")
        #expect(median < .milliseconds(500),
                "a typical chunk of the first reconcile held the main thread \(ms(median)) ms")
    }
}

#if DEBUG
/// Visual pass (SettledCardSnapshotTests pattern): the N901DM card as the
/// phone computed it, after the server's reply, after the registry
/// correction, and a row whose server total the phone can't split. Writes
/// PNGs to /private/tmp/tailspot_snaps and never fails.
@MainActor
@Suite("Cards follow the server: snapshots (visual pass)")
struct ServerScoreSnapshotTests {
    private func card(_ c: Catch, localFirstOfType: Bool) -> some View {
        let plane = CardPlane(
            callsign: Callsign.cardIdentifier(callsign: c.callsign, registration: c.registration),
            model: AircraftNaming.canonical(typecode: c.typecode, manufacturer: c.manufacturer,
                                            model: c.model).displayName ?? c.model,
            carrier: "Private", rarity: c.resolvedRarity, type: c.resolvedType,
            altText: "11,200 ft", speedText: "238 kt", distText: "4.0 km",
            isFirstOfType: c.firstOfTypeShown(local: localFirstOfType),
            guessKind: c.creditedGuessKind, guessBonusPoints: c.creditedGuessBonus,
            pressSize: c.scoredPressSize, notable: c.notableInfo, icao24: c.icao24,
            serverPoints: c.syncedServerPoints, caughtAt: c.caughtAt,
            multiCatchConfirmed: c.multiCatchConfirmed)
        return VStack {
            SettledCatchCard(plane: plane, isFirstOfType: plane.isFirstOfType, width: 357)
        }
        .padding(12)
        .background(Brand.Color.bgPrimary)
        .environment(\.colorScheme, .dark)
    }

    private func write(_ view: some View, _ name: String, to dir: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        guard let png = renderer.uiImage?.pngData() else { return }
        try? png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    @Test func renderBeforeAndAfter() {
        let dir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func n901dm() -> Catch {
            Catch(icao24: "ac4a21", callsign: "N901DM", model: "PA-46-500TP Meridian",
                  manufacturer: "Piper", caughtAt: Date(timeIntervalSince1970: 1_796_000_000),
                  observerLat: 37.8, observerLon: -122.27, slantDistanceMeters: 4000,
                  registration: "N901DM", typecode: "P46T")
        }
        let c = n901dm()
        write(card(c, localFirstOfType: true), "cards_follow_server_1_before_phone", to: dir)
        c.applyServerScore(ServerScore(typecode: "PA46", rarity: "common", points: 15, firstOfType: true,
                                       guessCorrect: false, pressSize: 1))
        write(card(c, localFirstOfType: true), "cards_follow_server_2_after_server", to: dir)
        c.applyServerScore(ServerScore(typecode: "P46T", rarity: "uncommon", points: 30, firstOfType: true,
                                       guessCorrect: false, pressSize: 1))
        write(card(c, localFirstOfType: true), "cards_follow_server_3_after_correction", to: dir)
        // A double catch the server hasn't counted yet: the DOUBLE CATCH
        // line is left out so the lines still add up to the server's 15.
        let d = n901dm()
        d.pressSize = 2
        d.applyServerScore(ServerScore(typecode: "PA46", rarity: "common", points: 15, firstOfType: true,
                                       guessCorrect: false, pressSize: 1))
        write(card(d, localFirstOfType: true), "cards_follow_server_4_line_left_out", to: dir)
        #expect(true)
    }
}
#endif
