//
//  TailspotAccountClientTests.swift
//  TailspotTests
//
//  Part 5 of WP 1.7: Swift Testing suites for the account/leaderboard
//  layer. Uses @Test / #expect / @Suite — NOT XCTest.
//
//  Covers:
//    - KeychainStore round-trip (save/load/delete, multi-account isolation)
//    - TailspotAccountClient DTO decoding (hand-crafted JSON fixtures
//      per the backend contracts in backend/src/routes/{devices,catches,
//      leaderboard}.ts)
//    - CatchUploader semantics with a FakeAccountClient (success marks
//      uploaded; failure stays pending; duplicate marks uploaded)
//    - Catch migration additivity (serverUuid + uploadedAt default nil)
//

import Foundation
import Testing
import SwiftData
@testable import Tailspot

// MARK: - KeychainStore round-trip

@Suite("KeychainStore")
struct KeychainStoreTests {
    // Use a test-specific service prefix to avoid colliding with the live
    // app's Keychain entries during test runs on a real device.
    private let testAccount = "tailspot.test.\(UUID().uuidString)"

    /// GitHub Actions runs the suite on parallel simulator CLONES, which
    /// have no keychain entitlement context — every SecItemAdd fails with
    /// an environment error there, while the same tests pass on a local
    /// booted simulator or device. Probe once: if the keychain can't store
    /// at all, the storage tests skip (recorded as a known environment
    /// issue) instead of failing CI for a non-bug. The probe itself still
    /// catches a REAL regression locally: a broken save fails the probe
    /// where the keychain IS available, and `saveReportsSuccessWhereAvailable`
    /// asserts save() must succeed whenever the probe succeeded.
    private static let keychainAvailable: Bool = {
        let probe = "tailspot.test.probe.\(UUID().uuidString)"
        let ok = KeychainStore.save(secret: "probe", account: probe)
        KeychainStore.delete(account: probe)
        return ok
    }()

    @Test func saveReportsSuccessWhereAvailable() {
        guard Self.keychainAvailable else {
            withKnownIssue("Keychain unavailable in CI simulator clones") { #expect(Bool(false)) }
            return
        }
        #expect(KeychainStore.save(secret: "test-token", account: testAccount))
        KeychainStore.delete(account: testAccount)
    }

    @Test func saveAndLoad() {
        guard Self.keychainAvailable else { return }
        KeychainStore.save(secret: "test-token-abc", account: testAccount)
        let loaded = KeychainStore.load(account: testAccount)
        #expect(loaded == "test-token-abc")
        // Cleanup.
        KeychainStore.delete(account: testAccount)
    }

    @Test func overwriteReplacesExisting() {
        guard Self.keychainAvailable else { return }
        KeychainStore.save(secret: "first", account: testAccount)
        KeychainStore.save(secret: "second", account: testAccount)
        let loaded = KeychainStore.load(account: testAccount)
        #expect(loaded == "second")
        KeychainStore.delete(account: testAccount)
    }

    @Test func loadAbsentAccountReturnsNil() {
        let absent = "tailspot.test.absent.\(UUID().uuidString)"
        #expect(KeychainStore.load(account: absent) == nil)
    }

    @Test func deleteRemovesSecret() {
        guard Self.keychainAvailable else { return }
        KeychainStore.save(secret: "to-delete", account: testAccount)
        KeychainStore.delete(account: testAccount)
        #expect(KeychainStore.load(account: testAccount) == nil)
    }

    @Test func multipleAccountsAreIsolated() {
        guard Self.keychainAvailable else { return }
        let acct1 = testAccount + ".1"
        let acct2 = testAccount + ".2"
        KeychainStore.save(secret: "alpha", account: acct1)
        KeychainStore.save(secret: "beta",  account: acct2)
        #expect(KeychainStore.load(account: acct1) == "alpha")
        #expect(KeychainStore.load(account: acct2) == "beta")
        KeychainStore.delete(account: acct1)
        KeychainStore.delete(account: acct2)
    }
}

// MARK: - DTO decode fixtures

@Suite("TailspotAccountClient DTO decoding")
struct TailspotAccountClientDTOTests {

    // ── UploadCatchResponse ───────────────────────────────────────────

    @Test func decodesUploadCatchResponse_fresh() throws {
        let json = """
        {
          "catchId": "00000000-0000-4000-8000-000000000001",
          "points": 100,
          "rarity": "rare",
          "typecode": "B77W",
          "duplicate": false
        }
        """.data(using: .utf8)!

        let r = try JSONDecoder().decode(UploadCatchResponse.self, from: json)
        #expect(r.catchId == "00000000-0000-4000-8000-000000000001")
        #expect(r.points == 100)
        #expect(r.rarity == "rare")
        #expect(r.typecode == "B77W")
        #expect(r.duplicate == false)
        // DECODE REGRESSION (game-layer PR2): this fixture deliberately
        // predates the firstOfType/guessCorrect response keys. Old payloads
        // (or a backend rollback) must keep decoding — the additive keys
        // come back nil, never a decode failure.
        #expect(r.firstOfType == nil)
        #expect(r.guessCorrect == nil)
    }

    @Test func decodesUploadCatchResponse_withGuessAndFirstOfType() throws {
        // The current backend response shape (backend/src/routes/catches.ts):
        // firstOfType + guessCorrect are always present.
        let json = """
        {
          "catchId": "00000000-0000-4000-8000-000000000003",
          "points": 165,
          "rarity": "epic",
          "typecode": "A124",
          "firstOfType": true,
          "guessCorrect": true,
          "duplicate": false
        }
        """.data(using: .utf8)!

        let r = try JSONDecoder().decode(UploadCatchResponse.self, from: json)
        #expect(r.firstOfType == true)
        #expect(r.guessCorrect == true)
        #expect(r.points == 165)
    }

    @Test func decodesUploadCatchResponse_duplicate() throws {
        let json = """
        {
          "catchId": "00000000-0000-4000-8000-000000000002",
          "points": 10,
          "rarity": null,
          "typecode": null,
          "duplicate": true
        }
        """.data(using: .utf8)!

        let r = try JSONDecoder().decode(UploadCatchResponse.self, from: json)
        #expect(r.duplicate == true)
        #expect(r.rarity == nil)
        #expect(r.typecode == nil)
    }

    // ── LeaderboardEntry ─────────────────────────────────────────────

    @Test func decodesLeaderboardEntry() throws {
        let json = """
        {
          "rank": 1,
          "handle": "vapor_trail",
          "points": 38420,
          "catches": 142
        }
        """.data(using: .utf8)!

        let e = try JSONDecoder().decode(LeaderboardEntry.self, from: json)
        #expect(e.rank == 1)
        #expect(e.handle == "vapor_trail")
        #expect(e.points == 38_420)
        #expect(e.catches == 142)
        #expect(e.id == "vapor_trail")
    }

    // ── LeaderboardResponse ──────────────────────────────────────────

    @Test func decodesLeaderboardResponse_withMe() throws {
        let json = """
        {
          "entries": [
            { "rank": 1, "handle": "vapor_trail", "points": 38420, "catches": 142 },
            { "rank": 2, "handle": "approach_287", "points": 31605, "catches": 98 }
          ],
          "me": { "rank": 3, "points": 28910 }
        }
        """.data(using: .utf8)!

        let r = try JSONDecoder().decode(LeaderboardResponse.self, from: json)
        #expect(r.entries.count == 2)
        #expect(r.entries[0].handle == "vapor_trail")
        #expect(r.me?.rank == 3)
        #expect(r.me?.points == 28_910)
    }

    @Test func decodesLeaderboardResponse_noMe() throws {
        let json = """
        {
          "entries": [
            { "rank": 1, "handle": "vapor_trail", "points": 38420, "catches": 142 }
          ],
          "me": null
        }
        """.data(using: .utf8)!

        let r = try JSONDecoder().decode(LeaderboardResponse.self, from: json)
        #expect(r.me == nil)
    }

    @Test func decodesLeaderboardResponse_emptyEntries() throws {
        let json = """
        { "entries": [], "me": null }
        """.data(using: .utf8)!

        let r = try JSONDecoder().decode(LeaderboardResponse.self, from: json)
        #expect(r.entries.isEmpty)
    }

    // ── SuggestHandlesResponse ────────────────────────────────────────

    @Test func decodesSuggestHandlesResponse() throws {
        let json = """
        { "suggestions": ["contrail_4821", "approach_2274", "vapor_9013"] }
        """.data(using: .utf8)!

        let r = try JSONDecoder().decode(SuggestHandlesResponse.self, from: json)
        #expect(r.suggestions == ["contrail_4821", "approach_2274", "vapor_9013"])
    }

    @Test func decodesSuggestHandlesResponse_empty() throws {
        let json = """
        { "suggestions": [] }
        """.data(using: .utf8)!

        let r = try JSONDecoder().decode(SuggestHandlesResponse.self, from: json)
        #expect(r.suggestions.isEmpty)
    }

    // ── UploadCatchRequest encoding ───────────────────────────────────

    @Test func uploadCatchRequestEncodes_aircraftNull() throws {
        // The request MUST encode `aircraft` as JSON null (not omit the key).
        let req = UploadCatchRequest(
            catchUuid: "11111111-1111-4111-8111-111111111111",
            icao24: "a1b2c3",
            callsign: "UAL248",
            caughtAt: 1_715_000_000.0,
            observer: .init(lat: 37.87, lon: -122.27,
                            headingDeg: 45.0, elevationDeg: 20.0,
                            headingAccuracyDeg: nil),
            aircraft: nil,
            guess: nil
        )

        let data = try JSONEncoder().encode(req)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        // Key must be present...
        #expect(obj.keys.contains("aircraft"))
        // ...and its value must be NSNull (JSON null).
        #expect(obj["aircraft"] is NSNull)
        #expect((obj["observer"] as? [String: Any])?["lat"] as? Double == 37.87)
        // A nil pose angle must encode as EXPLICIT null, present in the object —
        // the backend 422s an absent pose key. (This previously asserted the key
        // was absent, codifying the catch-upload 422 bug.)
        #expect((obj["observer"] as? [String: Any])?.keys.contains("headingAccuracyDeg") == true)
        #expect((obj["observer"] as? [String: Any])?["headingAccuracyDeg"] is NSNull)
    }

    @Test func uploadCatchRequestEncodes_trackVerticalRateAndLocalVerdict() throws {
        // Additive 2026-12-12. Present when known…
        func encode(_ aircraft: UploadCatchRequest.Aircraft,
                    _ guess: UploadCatchRequest.Guess) throws -> [String: Any] {
            let req = UploadCatchRequest(
                catchUuid: "11111111-1111-4111-8111-111111111111", icao24: "a1b2c3",
                callsign: "UAL248", caughtAt: 1_715_000_000.0,
                observer: .init(lat: 37.87, lon: -122.27, headingDeg: nil,
                                elevationDeg: nil, headingAccuracyDeg: nil),
                aircraft: aircraft, guess: guess
            )
            return try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(req)) as! [String: Any]
        }
        let full = try encode(
            .init(lat: 37.9, lon: -122.3, altitudeMeters: 3000, positionTimestamp: nil,
                  trackDeg: 300, verticalRateMps: -4.5),
            .init(kind: "route", value: "KSFO", localCorrect: true))
        let aircraft = try #require(full["aircraft"] as? [String: Any])
        #expect(aircraft["trackDeg"] as? Double == 300)
        #expect(aircraft["verticalRateMps"] as? Double == -4.5)
        #expect(aircraft["positionTimestamp"] is NSNull)
        #expect((full["guess"] as? [String: Any])?["localCorrect"] as? Bool == true)

        // …and OMITTED when not (rows recorded before the app stored them),
        // so those uploads are byte-for-byte what they were.
        let bare = try encode(
            .init(lat: 37.9, lon: -122.3, altitudeMeters: 3000, positionTimestamp: nil),
            .init(kind: "route", value: "KSFO"))
        let bareAircraft = try #require(bare["aircraft"] as? [String: Any])
        #expect(!bareAircraft.keys.contains("trackDeg"))
        #expect(!bareAircraft.keys.contains("verticalRateMps"))
        #expect((bare["guess"] as? [String: Any])?.keys.contains("localCorrect") == false)
    }

    @Test func uploadCatchRequestEncodes_callsignNull() throws {
        // A plane broadcasting no flight id (military MLAT, much GA) has a nil
        // callsign. It must encode as an EXPLICIT null: backends before
        // 2026-10-10 422'd the absent key, and the catch never uploaded.
        let req = UploadCatchRequest(
            catchUuid: "22222222-2222-4222-8222-222222222222",
            icao24: "af9e20",
            callsign: nil,
            caughtAt: 1_791_680_099.0,
            observer: .init(lat: 37.80, lon: -122.45,
                            headingDeg: 300.0, elevationDeg: 10.0,
                            headingAccuracyDeg: 8.0),
            aircraft: nil,
            guess: nil
        )

        let data = try JSONEncoder().encode(req)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        #expect(obj.keys.contains("callsign"))
        #expect(obj["callsign"] is NSNull)
    }

    // ── AccountError ─────────────────────────────────────────────────

    @Test func accountErrorDescriptions() {
        #expect(AccountError.handleTaken.errorDescription == "Handle already taken")
        #expect(AccountError.http(status: 500).errorDescription == "HTTP 500")
        #expect(AccountError.notRegistered.errorDescription?.isEmpty == false)
    }
}

// MARK: - CatchUploader semantics

/// A minimal stand-in for `TailspotAccountClient` that records calls and
/// returns configurable results. We can't inherit or mock the struct directly
/// (Swift structs can't be subclassed), so CatchUploader is initialised with
/// a real client in production — for tests we expose the CatchUploader's
/// internal `uploadCatch` call via a protocol seam.
///
/// Rather than refactoring the production client behind a protocol (an
/// architectural change larger than this WP scope), we test the uploader
/// semantics by injecting a test-double client subclass via a thin
/// protocol-based seam that only the tests know about.

protocol UploadCatchClient {
    func ensureRegistered() async throws -> String
    func uploadCatch(
        catchUuid: String,
        icao24: String,
        callsign: String?,
        caughtAt: Date,
        observerLat: Double,
        observerLon: Double,
        headingDeg: Double?,
        elevationDeg: Double?,
        headingAccuracyDeg: Double?,
        aircraft: UploadCatchRequest.Aircraft?,
        guessKind: String?,
        guessValue: String?,
        guessLocalCorrect: Bool?,
        notableClaim: Bool
    ) async throws -> UploadCatchResponse
}

extension TailspotAccountClient: UploadCatchClient {}

/// A fake client whose behaviour is driven by a `[String: Outcome]`
/// map (keyed on icao24 for simplicity; in practice keyed on catchUuid).
/// Calls to ensureRegistered always succeed.
final class FakeUploadClient: UploadCatchClient {
    enum Outcome {
        case success(points: Int, duplicate: Bool)
        case failure(Error)
    }

    /// If set, override for ALL catch uploads (used for "always fail" tests).
    var globalOutcome: Outcome?
    /// Per-icao24 outcomes (consulted when globalOutcome is nil).
    var outcomes: [String: Outcome] = [:]
    var registrationError: Error? = nil

    var uploadedIcaos: [String] = []
    /// Guess block per icao24, recorded so tests can assert the frozen
    /// Catch.guessKind/guessValue reach the wire call unchanged.
    var uploadedGuesses: [String: (kind: String?, value: String?)] = [:]
    /// Pose + aircraft block per icao24, so tests can assert what the
    /// capture-diagnostics blob turned into on the wire.
    var uploadedPoses: [String: CatchUploadPose] = [:]
    var registrationCallCount = 0

    func ensureRegistered() async throws -> String {
        registrationCallCount += 1
        if let err = registrationError { throw err }
        return "fake-device-id"
    }

    func uploadCatch(
        catchUuid: String,
        icao24: String,
        callsign: String?,
        caughtAt: Date,
        observerLat: Double,
        observerLon: Double,
        headingDeg: Double?,
        elevationDeg: Double?,
        headingAccuracyDeg: Double?,
        aircraft: UploadCatchRequest.Aircraft?,
        guessKind: String?,
        guessValue: String?,
        guessLocalCorrect: Bool?,
        notableClaim: Bool
    ) async throws -> UploadCatchResponse {
        uploadedIcaos.append(icao24)
        uploadedGuesses[icao24] = (kind: guessKind, value: guessValue)
        uploadedPoses[icao24] = CatchUploadPose(
            headingDeg: headingDeg, elevationDeg: elevationDeg,
            headingAccuracyDeg: headingAccuracyDeg, aircraft: aircraft
        )
        let outcome = globalOutcome ?? outcomes[icao24]
        switch outcome {
        case .success(let pts, let dup):
            return UploadCatchResponse(
                catchId: catchUuid,
                points: pts,
                rarity: nil,
                typecode: nil,
                duplicate: dup,
                firstOfType: nil,
                guessCorrect: nil
            )
        case .failure(let e):
            throw e
        case nil:
            return UploadCatchResponse(
                catchId: catchUuid, points: 10, rarity: nil, typecode: nil,
                duplicate: false, firstOfType: nil, guessCorrect: nil
            )
        }
    }
}

/// A `CatchUploader` subclass-able variant for testing. We need to inject the
/// fake client, so we test via a helper function that replicates the core
/// uploadPending logic using the protocol seam.
///
/// Approach: extract the work into a free function that accepts a generic
/// client conforming to `UploadCatchClient`. Tests call that free function
/// directly. This is the smallest seam that keeps production code unchanged.
@MainActor
func uploadPendingWithClient(
    _ client: some UploadCatchClient,
    context: ModelContext
) async {
    let pendingRows: [Catch]
    do {
        var descriptor = FetchDescriptor<Catch>(
            predicate: #Predicate<Catch> { $0.uploadedAt == nil }
        )
        descriptor.sortBy = [SortDescriptor(\Catch.caughtAt, order: .forward)]
        pendingRows = try context.fetch(descriptor)
    } catch { return }

    guard !pendingRows.isEmpty else { return }

    do { _ = try await client.ensureRegistered() } catch { return }

    var anySuccess = false
    for catchRow in pendingRows {
        if catchRow.serverUuid == nil { catchRow.serverUuid = UUID().uuidString }
        guard let uuid = catchRow.serverUuid else { continue }
        // Mirrors production (`CatchUploader.uploadPending`): the pose and the
        // caught plane's position come out of the row's capture-diagnostics
        // blob, not from live sensors.
        let pose = CatchUploadPose.from(diagnosticsJSON: catchRow.captureDiagnosticsJSON)
        do {
            _ = try await client.uploadCatch(
                catchUuid: uuid,
                icao24: catchRow.icao24,
                callsign: catchRow.callsign,
                caughtAt: catchRow.caughtAt,
                observerLat: catchRow.observerLat,
                observerLon: catchRow.observerLon,
                headingDeg: pose.headingDeg,
                elevationDeg: pose.elevationDeg,
                headingAccuracyDeg: pose.headingAccuracyDeg,
                aircraft: pose.aircraft,
                guessKind: catchRow.guessKind, guessValue: catchRow.guessValue,
                guessLocalCorrect: catchRow.guessCorrect,
                notableClaim: catchRow.claimsNotable
            )
            catchRow.uploadedAt = Date()
            anySuccess = true
        } catch {
            // Leave pending.
        }
    }
    if anySuccess { try? context.save() }
}

@Suite("CatchUploader semantics")
@MainActor
struct CatchUploaderTests {
    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Catch.self, configurations: config)
        TestContainerRetention.retain(container)
        return container
    }

    private func insertCatch(icao24: String, context: ModelContext) -> Catch {
        let c = Catch(
            icao24: icao24,
            callsign: nil, model: nil, manufacturer: nil,
            caughtAt: Date(),
            observerLat: 37.87, observerLon: -122.27,
            slantDistanceMeters: 25_000
        )
        context.insert(c)
        try? context.save()
        return c
    }

    @Test func successMarksUploaded() async throws {
        let container = try makeContainer()
        let ctx = ModelContext(container)
        let c = insertCatch(icao24: "aaa001", context: ctx)
        #expect(c.uploadedAt == nil)

        let fake = FakeUploadClient()
        fake.globalOutcome = .success(points: 100, duplicate: false)

        await uploadPendingWithClient(fake, context: ctx)

        let fetched = try ctx.fetch(FetchDescriptor<Catch>())
        #expect(fetched.first?.uploadedAt != nil)
        #expect(fetched.first?.serverUuid != nil)
    }

    @Test func failureStaysPending() async throws {
        let container = try makeContainer()
        let ctx = ModelContext(container)
        _ = insertCatch(icao24: "aaa002", context: ctx)

        let fake = FakeUploadClient()
        fake.globalOutcome = .failure(AccountError.http(status: 500))

        await uploadPendingWithClient(fake, context: ctx)

        let fetched = try ctx.fetch(FetchDescriptor<Catch>())
        // uploadedAt stays nil — the row is still pending.
        #expect(fetched.first?.uploadedAt == nil)
        // serverUuid WAS assigned (so a retry reuses the same UUID).
        #expect(fetched.first?.serverUuid != nil)
    }

    @Test func duplicateMarksUploaded() async throws {
        let container = try makeContainer()
        let ctx = ModelContext(container)
        _ = insertCatch(icao24: "aaa003", context: ctx)

        let fake = FakeUploadClient()
        fake.globalOutcome = .success(points: 10, duplicate: true)

        await uploadPendingWithClient(fake, context: ctx)

        let fetched = try ctx.fetch(FetchDescriptor<Catch>())
        // duplicate:true is still treated as "accepted" → mark uploaded.
        #expect(fetched.first?.uploadedAt != nil)
    }

    @Test func frozenGuessFieldsReachTheUploadCall() async throws {
        // A row that answered a bonus round carries frozen guessKind/guessValue;
        // the uploader must ship them with the deferred upload untouched.
        // The local verdict (guessCorrect) rides along as `localCorrect`
        // (additive 2026-12-12) but is not a claim — the server verifies
        // the value against its own truth.
        let container = try makeContainer()
        let ctx = ModelContext(container)
        let c = insertCatch(icao24: "aaa010", context: ctx)
        c.guessKind = "route"
        c.guessValue = "VHHH"
        c.guessCorrect = true
        let plain = insertCatch(icao24: "aaa011", context: ctx)
        #expect(plain.guessKind == nil)

        let fake = FakeUploadClient()
        await uploadPendingWithClient(fake, context: ctx)

        #expect(fake.uploadedGuesses["aaa010"]?.kind == "route")
        #expect(fake.uploadedGuesses["aaa010"]?.value == "VHHH")
        // A guess-less row uploads with nil kind/value → the client omits
        // the block entirely (pinned by CatchUploadPayloadTests).
        #expect(fake.uploadedGuesses["aaa011"]?.kind == nil)
        #expect(fake.uploadedGuesses["aaa011"]?.value == nil)
    }

    @Test func alreadyUploadedRowsAreSkipped() async throws {
        let container = try makeContainer()
        let ctx = ModelContext(container)
        let c = insertCatch(icao24: "aaa004", context: ctx)
        c.uploadedAt = Date() // mark already uploaded
        try ctx.save()

        let fake = FakeUploadClient()

        await uploadPendingWithClient(fake, context: ctx)

        // No upload call should have happened.
        #expect(fake.uploadedIcaos.isEmpty)
    }

    @Test func multipleRows_partialFailure() async throws {
        let container = try makeContainer()
        let ctx = ModelContext(container)
        _ = insertCatch(icao24: "bbb001", context: ctx)
        _ = insertCatch(icao24: "bbb002", context: ctx)

        let fake = FakeUploadClient()
        fake.outcomes["bbb001"] = .success(points: 25, duplicate: false)
        fake.outcomes["bbb002"] = .failure(AccountError.http(status: 503))

        await uploadPendingWithClient(fake, context: ctx)

        let fetched = try ctx.fetch(FetchDescriptor<Catch>())
        let byIcao = Dictionary(uniqueKeysWithValues: fetched.map { ($0.icao24, $0) })
        #expect(byIcao["bbb001"]?.uploadedAt != nil)
        #expect(byIcao["bbb002"]?.uploadedAt == nil)
    }

    @Test func registrationFailureAbortsUpload() async throws {
        let container = try makeContainer()
        let ctx = ModelContext(container)
        _ = insertCatch(icao24: "ccc001", context: ctx)

        let fake = FakeUploadClient()
        fake.registrationError = AccountError.http(status: 503)

        await uploadPendingWithClient(fake, context: ctx)

        // Registration failed — no uploads.
        #expect(fake.uploadedIcaos.isEmpty)
        // Row still pending.
        let fetched = try ctx.fetch(FetchDescriptor<Catch>())
        #expect(fetched.first?.uploadedAt == nil)
    }

    @Test func serverUuidIsStableAcrossRetries() async throws {
        // Simulate first attempt fails (serverUuid assigned), second succeeds.
        let container = try makeContainer()
        let ctx = ModelContext(container)
        _ = insertCatch(icao24: "ddd001", context: ctx)

        let fake = FakeUploadClient()
        fake.globalOutcome = .failure(AccountError.http(status: 500))
        await uploadPendingWithClient(fake, context: ctx)

        // Capture the assigned UUID.
        let fetched1 = try ctx.fetch(FetchDescriptor<Catch>())
        let assignedUUID = fetched1.first?.serverUuid
        #expect(assignedUUID != nil)

        // Second attempt should succeed and NOT change the UUID.
        fake.globalOutcome = .success(points: 10, duplicate: false)
        await uploadPendingWithClient(fake, context: ctx)

        let fetched2 = try ctx.fetch(FetchDescriptor<Catch>())
        #expect(fetched2.first?.serverUuid == assignedUUID) // unchanged
        #expect(fetched2.first?.uploadedAt != nil)           // now uploaded
    }
}

// MARK: - HandleSyncer semantics

/// A fake `HandleClaiming` whose claim outcome is configurable. Records the
/// handles it was asked to claim and how often registration was called.
final class FakeClaimClient: HandleClaiming {
    enum Outcome { case success, taken, failure(Error) }
    var outcome: Outcome = .success
    var registrationError: Error?
    var claimedHandles: [String] = []
    var registrationCallCount = 0

    @discardableResult
    func ensureRegistered() async throws -> String {
        registrationCallCount += 1
        if let e = registrationError { throw e }
        return "fake-device-id"
    }

    func claimHandle(_ handle: String) async throws {
        switch outcome {
        case .success: claimedHandles.append(handle)
        case .taken: throw AccountError.handleTaken
        case .failure(let e): throw e
        }
    }
}

@Suite("HandleSyncer semantics")
@MainActor
struct HandleSyncerTests {
    /// A UserDefaults suite isolated per-test so reads/writes don't touch the
    /// app's real handle state or collide across parallel tests.
    private func makeDefaults() -> UserDefaults {
        let suite = "tailspot.test.handle.\(UUID().uuidString)"
        return UserDefaults(suiteName: suite)!
    }

    /// The babyjoda case: a non-placeholder handle that was never confirmed on
    /// the backend gets claimed, and `confirmed` is recorded so it won't repeat.
    @Test func strandedHandleGetsClaimedAndConfirmed() async {
        let defaults = makeDefaults()
        defaults.set("babyjoda", forKey: SpotterHandle.storageKey)
        // confirmedKey absent → never synced.

        let fake = FakeClaimClient()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()

        #expect(fake.claimedHandles == ["babyjoda"])
        #expect(defaults.string(forKey: SpotterHandle.confirmedKey) == "babyjoda")
    }

    /// Steady state: local == confirmed → no network call at all.
    @Test func alreadyConfirmedIsNoOp() async {
        let defaults = makeDefaults()
        defaults.set("noah", forKey: SpotterHandle.storageKey)
        defaults.set("noah", forKey: SpotterHandle.confirmedKey)

        let fake = FakeClaimClient()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()

        #expect(fake.claimedHandles.isEmpty)
        #expect(fake.registrationCallCount == 0)
    }

    /// The untouched default placeholder (user never chose a handle) is never
    /// auto-claimed — that would collide everyone on "spotter_42".
    @Test func untouchedPlaceholderIsNotClaimed() async {
        let defaults = makeDefaults()
        defaults.set(SpotterHandle.defaultPlaceholder, forKey: SpotterHandle.storageKey)
        // confirmedKey absent.

        let fake = FakeClaimClient()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()

        #expect(fake.claimedHandles.isEmpty)
        #expect(defaults.string(forKey: SpotterHandle.confirmedKey) == nil)
    }

    /// No handle chosen at all → no-op.
    @Test func emptyHandleIsNoOp() async {
        let defaults = makeDefaults()
        let fake = FakeClaimClient()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()
        #expect(fake.claimedHandles.isEmpty)
    }

    /// A transient failure leaves `confirmed` unset so the next foreground retries.
    @Test func transientFailureLeavesUnconfirmed() async {
        let defaults = makeDefaults()
        defaults.set("babyjoda", forKey: SpotterHandle.storageKey)

        let fake = FakeClaimClient()
        fake.outcome = .failure(AccountError.http(status: 503))
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()

        #expect(defaults.string(forKey: SpotterHandle.confirmedKey) == nil)

        // Next foreground: backend recovers → claim succeeds, now confirmed.
        fake.outcome = .success
        await syncer.syncIfNeeded()
        #expect(defaults.string(forKey: SpotterHandle.confirmedKey) == "babyjoda")
    }

    /// A server 422 (validation / profanity rejection) can never succeed on
    /// retry — the legacy-strand repair (GA hardening, 2026-07-20): the local
    /// handle reverts to the last confirmed value and the loop ends.
    @Test func rejectedHandleRevertsToConfirmed() async {
        let defaults = makeDefaults()
        defaults.set("sh1thead", forKey: SpotterHandle.storageKey)
        defaults.set("noah", forKey: SpotterHandle.confirmedKey)

        let fake = FakeClaimClient()
        fake.outcome = .failure(AccountError.handleNotAllowed)
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()

        #expect(defaults.string(forKey: SpotterHandle.storageKey) == "noah")

        // The loop actually ends: the next foreground makes no claim call.
        fake.claimedHandles.removeAll()
        await syncer.syncIfNeeded()
        #expect(fake.claimedHandles.isEmpty)
    }

    /// Same repair with no previously-confirmed handle: revert to the
    /// placeholder so the UI prompts a fresh pick instead of showing a
    /// handle the server will never accept.
    @Test func rejectedHandleWithNoConfirmedRevertsToPlaceholder() async {
        let defaults = makeDefaults()
        defaults.set("sh1thead", forKey: SpotterHandle.storageKey)

        let fake = FakeClaimClient()
        fake.outcome = .failure(AccountError.handleNotAllowed)
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()

        #expect(defaults.string(forKey: SpotterHandle.storageKey)
                == SpotterHandle.defaultPlaceholder)
        #expect(defaults.string(forKey: SpotterHandle.confirmedKey) == nil)
    }

    /// A 409 (taken by another device) leaves `confirmed` unset and doesn't crash.
    @Test func takenHandleLeavesUnconfirmed() async {
        let defaults = makeDefaults()
        defaults.set("popular_name", forKey: SpotterHandle.storageKey)

        let fake = FakeClaimClient()
        fake.outcome = .taken
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()

        #expect(defaults.string(forKey: SpotterHandle.confirmedKey) == nil)
    }

    /// A rename (local differs from a previously-confirmed value) re-claims.
    @Test func renameReclaims() async {
        let defaults = makeDefaults()
        defaults.set("newname", forKey: SpotterHandle.storageKey)
        defaults.set("oldname", forKey: SpotterHandle.confirmedKey)

        let fake = FakeClaimClient()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()

        #expect(fake.claimedHandles == ["newname"])
        #expect(defaults.string(forKey: SpotterHandle.confirmedKey) == "newname")
    }

    /// Registration failure aborts before claiming — handle stays unconfirmed.
    @Test func registrationFailureAborts() async {
        let defaults = makeDefaults()
        defaults.set("babyjoda", forKey: SpotterHandle.storageKey)

        let fake = FakeClaimClient()
        fake.registrationError = AccountError.http(status: 503)
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: { _, _ in })
        await syncer.syncIfNeeded()

        #expect(fake.claimedHandles.isEmpty)
        #expect(defaults.string(forKey: SpotterHandle.confirmedKey) == nil)
    }

    // MARK: Failure telemetry

    /// Records what the syncer reports, flattened to strings for easy asserts.
    private final class ReportLog {
        var events: [(name: String, props: [String: String])] = []
        func record(_ name: String, _ props: [String: AnalyticsValue]) {
            var flat: [String: String] = [:]
            for (k, v) in props { if case .string(let s) = v { flat[k] = s } }
            events.append((name, flat))
        }
    }

    /// The blue_hour case (2026-09-29): a 409 used to be log-only, so a device
    /// stranded behind another device's claim was invisible for months.
    @Test func takenHandleReportsSyncFailure() async {
        let defaults = makeDefaults()
        defaults.set("blue_hour", forKey: SpotterHandle.storageKey)
        let fake = FakeClaimClient()
        fake.outcome = .taken
        let log = ReportLog()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: log.record)
        await syncer.syncIfNeeded()

        #expect(log.events.count == 1)
        #expect(log.events.first?.name == "handle_sync_failed")
        #expect(log.events.first?.props == ["result": "taken", "handle": "blue_hour"])
    }

    @Test func transientFailureReportsSyncFailure() async {
        let defaults = makeDefaults()
        defaults.set("babyjoda", forKey: SpotterHandle.storageKey)
        let fake = FakeClaimClient()
        fake.outcome = .failure(AccountError.http(status: 503))
        let log = ReportLog()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: log.record)
        await syncer.syncIfNeeded()

        #expect(log.events.map(\.name) == ["handle_sync_failed"])
        #expect(log.events.first?.props == ["result": "transient", "handle": "babyjoda"])
    }

    /// Registration failing is the same "retry next foreground" state, so it
    /// reports as transient too.
    @Test func registrationFailureReportsTransient() async {
        let defaults = makeDefaults()
        defaults.set("babyjoda", forKey: SpotterHandle.storageKey)
        let fake = FakeClaimClient()
        fake.registrationError = AccountError.http(status: 503)
        let log = ReportLog()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: log.record)
        await syncer.syncIfNeeded()

        #expect(log.events.first?.props["result"] == "transient")
    }

    /// Success and the steady state stay silent — the event is only a failure
    /// signal, so it can be counted without filtering.
    @Test func successAndSteadyStateReportNothing() async {
        let defaults = makeDefaults()
        defaults.set("noah", forKey: SpotterHandle.storageKey)
        let fake = FakeClaimClient()
        let log = ReportLog()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: log.record)
        await syncer.syncIfNeeded()   // claims
        await syncer.syncIfNeeded()   // already confirmed → no-op

        #expect(fake.claimedHandles == ["noah"])
        #expect(log.events.isEmpty)
    }

    /// The 422 revert keeps its existing `handle_claimed` event and does not
    /// also report a sync failure.
    @Test func rejectedHandleReportsRevertOnly() async {
        let defaults = makeDefaults()
        defaults.set("sh1thead", forKey: SpotterHandle.storageKey)
        let fake = FakeClaimClient()
        fake.outcome = .failure(AccountError.handleNotAllowed)
        let log = ReportLog()
        let syncer = HandleSyncer(client: fake, defaults: defaults, report: log.record)
        await syncer.syncIfNeeded()

        #expect(log.events.map(\.name) == ["handle_claimed"])
        #expect(log.events.first?.props == ["result": "not_allowed_reverted"])
    }
}

// MARK: - Catch migration additivity

@Suite("Catch migration additivity (WP 1.7 fields)")
@MainActor
struct CatchMigrationAdditivityTests {
    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Catch.self, configurations: config)
        TestContainerRetention.retain(container)
        return container
    }

    @Test func newFieldsDefaultToNil() throws {
        // A catch inserted without specifying serverUuid/uploadedAt (the
        // init signature doesn't expose them) should have both nil — just
        // as a pre-WP-1.7 row read off disk would. This proves the fields
        // are additive and don't affect existing Catch creation paths.
        let container = try makeContainer()
        let ctx = ModelContext(container)

        let c = Catch(
            icao24: "e1e1e1",
            callsign: "AAL100",
            model: "B777-200",
            manufacturer: "BOEING",
            caughtAt: Date(),
            observerLat: 37.87, observerLon: -122.27,
            slantDistanceMeters: 12_000
        )
        ctx.insert(c)
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<Catch>())
        #expect(fetched.first?.serverUuid == nil)
        #expect(fetched.first?.uploadedAt == nil)
        // Game-layer PR2 fields: same additive, nil-default contract.
        #expect(fetched.first?.guessKind == nil)
        #expect(fetched.first?.guessValue == nil)
        #expect(fetched.first?.guessCorrect == nil)
    }

    @Test func guessFieldsPersistRoundTrip() throws {
        // The frozen answer-time guess survives a save/fetch cycle — it's
        // what the deferred upload and the reveal ledger both read.
        let container = try makeContainer()
        let ctx = ModelContext(container)

        let c = Catch(
            icao24: "a3a3a3",
            callsign: "CPA873", model: nil, manufacturer: nil,
            caughtAt: Date(),
            observerLat: 37.87, observerLon: -122.27,
            slantDistanceMeters: 30_000
        )
        c.guessKind = "type"
        c.guessValue = "B77W"
        c.guessCorrect = false
        ctx.insert(c)
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<Catch>())
        #expect(fetched.first?.guessKind == "type")
        #expect(fetched.first?.guessValue == "B77W")
        #expect(fetched.first?.guessCorrect == false)
    }

    @Test func serverUuidPersistsRoundTrip() throws {
        let container = try makeContainer()
        let ctx = ModelContext(container)

        let c = Catch(
            icao24: "f2f2f2",
            callsign: nil, model: nil, manufacturer: nil,
            caughtAt: Date(),
            observerLat: 0, observerLon: 0, slantDistanceMeters: 0
        )
        let uuid = UUID().uuidString
        c.serverUuid = uuid
        c.uploadedAt = Date(timeIntervalSince1970: 1_715_000_000)
        ctx.insert(c)
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<Catch>())
        #expect(fetched.first?.serverUuid == uuid)
        #expect(fetched.first?.uploadedAt?.timeIntervalSince1970 == 1_715_000_000)
    }
}
