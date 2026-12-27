//
//  CatchUploaderBacklogTests.swift
//  TailspotTests
//
//  The real `CatchUploader` against a fake server: a backlog under the
//  60-a-minute limit, a fresh catch uploading at once, one catch counted
//  once when two sweeps overlap, and the shutter-press pose reaching the
//  request.
//

import CoreGraphics
import Foundation
import SwiftData
import Testing
@testable import Tailspot

/// A server with a token bucket: every upload spends one token, an empty
/// bucket answers 429, and each pause the uploader takes puts one back.
@MainActor
private final class BucketServer: UploadCatchClient {
    var tokens: Int
    let refillsPerPause: Int
    private(set) var attempts = 0
    private(set) var accepted: [(icao24: String, uuid: String)] = []
    private(set) var poses: [String: CatchUploadPose] = [:]
    private(set) var pauses = 0
    /// Main-actor turns a POST takes, so overlapping sweeps interleave.
    var turnsPerPost = 0

    init(tokens: Int = .max, refillsPerPause: Int = 1) {
        self.tokens = tokens
        self.refillsPerPause = refillsPerPause
    }

    func pause() {
        pauses += 1
        tokens += refillsPerPause
    }

    func ensureRegistered() async throws -> String { "device" }

    func uploadCatch(
        catchUuid: String, icao24: String, callsign: String?, caughtAt: Date,
        observerLat: Double, observerLon: Double, headingDeg: Double?, elevationDeg: Double?,
        headingAccuracyDeg: Double?, aircraft: UploadCatchRequest.Aircraft?,
        guessKind: String?, guessValue: String?, guessLocalCorrect: Bool?, notableClaim: Bool
    ) async throws -> UploadCatchResponse {
        attempts += 1
        guard tokens > 0 else { throw AccountError.http(status: 429) }
        tokens -= 1
        let duplicate = accepted.contains { $0.uuid == catchUuid }
        accepted.append((icao24, catchUuid))
        poses[icao24] = CatchUploadPose(headingDeg: headingDeg, elevationDeg: elevationDeg,
                                        headingAccuracyDeg: headingAccuracyDeg, aircraft: aircraft)
        for _ in 0..<turnsPerPost { await Task.yield() }
        return UploadCatchResponse(catchId: catchUuid, points: 10, rarity: nil, typecode: nil,
                                   duplicate: duplicate, firstOfType: nil, guessCorrect: nil)
    }
}

@Suite("CatchUploader: backlog, rate limit, exactly once")
@MainActor
struct CatchUploaderBacklogTests {

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: Catch.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        TestContainerRetention.retain(container)
        return ModelContext(container)
    }

    @discardableResult
    private func insert(_ count: Int, into context: ModelContext) throws -> [Catch] {
        let rows = (0..<count).map { i in
            Catch(icao24: String(format: "a%05x", i), callsign: nil, model: nil, manufacturer: nil,
                  caughtAt: Date(timeIntervalSince1970: 1_790_000_000 + Double(i) * 60),
                  observerLat: 37.8, observerLon: -122.27, slantDistanceMeters: 9000)
        }
        for row in rows { context.insert(row) }
        try context.save()
        return rows
    }

    private func uploader(_ server: BucketServer,
                          report: @escaping CatchUploader.Report = { _, _, _ in }) -> CatchUploader {
        CatchUploader(client: server, rateLimitPause: { server.pause() }, report: report)
    }

    // MARK: 429

    // Past bug (b882ffd5): the backlog was posted with no pacing. The first
    // 60 rows drained the bucket, the rest got a 429 and stayed behind, and
    // the same storm ran on the next launch.
    @Test("a backlog bigger than the bucket uploads completely in one sweep, in order")
    func backlogDrainsThroughTheRateLimit() async throws {
        let context = try makeContext()
        let rows = try insert(75, into: context)
        let server = BucketServer(tokens: 60)

        await uploader(server).uploadPending(context: context)

        #expect(server.accepted.map(\.icao24) == rows.map(\.icao24), "each row once, oldest first")
        #expect(rows.allSatisfy { $0.uploadedAt != nil })
        // One wait per missing token: it waits after a 429, never on a success.
        #expect(server.pauses == 15)
        #expect(server.attempts == 75 + 15)
    }

    @Test("a server that never stops saying 429 ends the sweep, and the rows stay pending")
    func endlessRateLimitGivesUp() async throws {
        let context = try makeContext()
        let rows = try insert(3, into: context)
        let server = BucketServer(tokens: 1, refillsPerPause: 0)

        await uploader(server).uploadPending(context: context)

        #expect(server.pauses == CatchUploader.maxRateLimitWaits)
        // It keeps retrying the SAME row; it does not move on and spend a
        // request on every other pending row.
        #expect(server.attempts == 1 + CatchUploader.maxRateLimitWaits + 1)
        #expect(rows.map { $0.uploadedAt != nil } == [true, false, false])

        // The next sweep picks up exactly what was left.
        server.tokens = 10
        await uploader(server).uploadPending(context: context)
        #expect(server.accepted.map(\.icao24) == rows.map(\.icao24))
    }

    // MARK: Fresh catches

    // Past bug (fix/zero-point-rank): a catch waited for the next foreground,
    // so a new spotter opened the leaderboard with zero points.
    @Test("a fresh catch uploads at once; only the row with an open guess waits")
    func freshCatchUploadsAtOnce() async throws {
        let context = try makeContext()
        let rows = try insert(2, into: context)
        let server = BucketServer()
        defer { rows.compactMap(\.serverUuid).forEach { CatchUploader.guessHolds.release($0) } }

        await CatchUploader.uploadFresh(holding: rows[1], context: context,
                                        uploader: uploader(server)).value
        #expect(server.accepted.map(\.icao24) == [rows[0].icao24])
        #expect(CatchUploader.isHeldForGuess(rows[1]))

        CatchUploader.guessHolds.release(try #require(rows[1].serverUuid))
        await CatchUploader.uploadFresh(holding: nil, context: context,
                                        uploader: uploader(server)).value
        #expect(server.accepted.map(\.icao24) == rows.map(\.icao24))
    }

    // MARK: Exactly once

    // Past bug (build 119): `catch_uploaded` arrived twice for one catch_uuid.
    // A catch's own upload and the foreground sweep both hold the row while
    // the first POST is in flight, and the second reply is a "duplicate".
    @Test("two overlapping sweeps report each catch once")
    func overlappingSweepsReportOnce() async throws {
        let context = try makeContext()
        let rows = try insert(3, into: context)
        let server = BucketServer()
        server.turnsPerPost = 20
        var reported: [String] = []
        let report: CatchUploader.Report = { row, _, _ in reported.append(row.icao24) }

        async let first: Void = uploader(server, report: report).uploadPending(context: context)
        async let second: Void = uploader(server, report: report).uploadPending(context: context)
        _ = await (first, second)

        #expect(reported.sorted() == rows.map(\.icao24).sorted())
        // However many POSTs it took, each row kept one uuid.
        #expect(Set(server.accepted.map(\.uuid)).count == rows.count)
        #expect(rows.allSatisfy { $0.uploadedAt != nil })
    }

    // MARK: Pose

    // Past bug (#257): the row never kept the pose, so every upload said
    // "no pose, no aircraft" and the server could verify nothing.
    @Test("the press's pose and aircraft fix travel from capture to the request")
    func capturedPoseReachesTheRequest() async throws {
        let context = try makeContext()
        let row = try insert(1, into: context)[0]
        let fix = Date(timeIntervalSince1970: 1_790_000_000)
        let aircraft = Aircraft(
            icao24: row.icao24, callsign: "UAL1", originCountry: "US",
            longitude: -122.218761, latitude: 37.712344, altitudeMeters: 3048.4,
            velocityMps: 200, trackDeg: 91.26, onGround: false, positionTimestamp: fix,
            verticalRateMps: -4.04)
        let observed = ObservedAircraft(aircraft: aircraft, bearingDeg: 186, elevationDeg: 25,
                                        groundDistanceMeters: 6000, slantDistanceMeters: 6700)
        row.captureDiagnosticsJSON = CatchCaptureDiagnostics.atPress(
            for: row.icao24, observed: observed, candidates: [],
            basis: Geo.cameraBasis(headingDeg: 186.7, cameraElevationDeg: 24.5, rollDeg: 1),
            headingDeg: 186.7, headingAccuracyDeg: 12, cameraElevationDeg: 24.5, rollDeg: 1,
            zoom: 1, wasTapped: false, catchMode: .frame
        ).jsonString()
        let server = BucketServer()

        await uploader(server).uploadPending(context: context)

        let sent = try #require(server.poses[row.icao24])
        #expect(sent.headingDeg == 186.7)
        #expect(sent.elevationDeg == 24.5)
        #expect(sent.headingAccuracyDeg == 12)
        let plane = try #require(sent.aircraft)
        #expect(plane.lat == 37.71234)
        #expect(plane.lon == -122.21876)
        #expect(plane.altitudeMeters == 3048)
        #expect(plane.positionTimestamp == fix.timeIntervalSince1970)
        #expect(plane.trackDeg == 91.3)
        #expect(plane.verticalRateMps == -4)
    }
}
