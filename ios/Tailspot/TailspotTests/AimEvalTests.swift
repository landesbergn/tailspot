//
//  AimEvalTests.swift
//  TailspotTests
//
//  The aim eval's scorer: given a sample whose truth was made with a known
//  heading error, field of view or zoom model, the scorer must recover it.
//

import CoreGraphics
import Foundation
import Testing
@testable import Tailspot

@MainActor
@Suite("Aim eval")
struct AimEvalTests {

    private let view = AimSample.View(
        screenWidth: 393, screenHeight: 852, baseHfovDeg: 56, baseVfovDeg: 72
    )

    private func plane(bearing: Double, elevation: Double, icao: String = "abc123") -> AimSample.Plane {
        AimSample.Plane(
            icao24: icao, callsign: "TST1", bearingDeg: bearing, elevationDeg: elevation,
            slantMeters: 8000, tier: "full", grounded: false, fixAgeSeconds: 3
        )
    }

    /// A catch sample whose truth is where the plane lands when the real
    /// heading is `compassHeading + headingError`.
    private func sample(
        bearing: Double = 100, elevation: Double = 25,
        compassHeading: Double = 96, headingError: Double,
        cameraElevation: Double = 22, zoom: Double = 1,
        hfov: Double? = nil, vfov: Double? = nil,
        at seconds: TimeInterval = 0, kind: AimSample.Kind = .catchTarget,
        outcome: String = "snapped"
    ) -> AimSample {
        let size = CGSize(width: view.screenWidth, height: view.screenHeight)
        let truth = Geo.screenPosition(
            targetBearingDeg: bearing, targetElevationDeg: elevation,
            phoneHeadingDeg: compassHeading + headingError, cameraElevationDeg: cameraElevation,
            screenSize: size,
            hfovDeg: hfov ?? view.baseHfovDeg / zoom, vfovDeg: vfov ?? view.baseVfovDeg / zoom
        )
        let predicted = Geo.screenPosition(
            targetBearingDeg: bearing, targetElevationDeg: elevation,
            phoneHeadingDeg: compassHeading, cameraElevationDeg: cameraElevation,
            screenSize: size, hfovDeg: view.baseHfovDeg / zoom, vfovDeg: view.baseVfovDeg / zoom
        )
        return AimSample(
            kind: kind,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000 + seconds),
            pose: .init(headingDeg: compassHeading, headingAccuracyDeg: 10,
                        cameraElevationDeg: cameraElevation, rollDeg: 0, zoom: zoom),
            view: view,
            subject: plane(bearing: bearing, elevation: elevation),
            truth: truth.map { .init(x: Double($0.x), y: Double($0.y)) },
            predicted: predicted.map { .init(x: Double($0.x), y: Double($0.y)) },
            outcome: outcome, others: [], catchMode: "frame", appVersion: "test"
        )
    }

    @Test func perfectAimScoresZero() throws {
        let s = sample(headingError: 0)
        let err = try #require(AimEval.errorDeg(s))
        #expect(err < 0.01)
        let c = try #require(AimEval.correction(s))
        #expect(abs(c.headingDeg) < 0.01)
        #expect(abs(c.elevationDeg) < 0.01)
    }

    @Test func recoversAnInjectedHeadingError() throws {
        for injected in [-12.0, -4, 3, 9] {
            let s = sample(headingError: injected)
            let c = try #require(AimEval.correction(s))
            #expect(abs(c.headingDeg - injected) < 0.05, "injected \(injected), got \(c.headingDeg)")
            #expect(abs(c.elevationDeg) < 0.05)
            // The on-sky miss is smaller than the heading error by cos(elevation).
            let err = try #require(AimEval.errorDeg(s))
            let expected: Double = abs(injected) * cos(25.0 * Double.pi / 180)
            #expect(abs(err - expected) < 0.6)
            // Applying the correction as a heading offset removes the miss.
            let fixed = try #require(AimEval.errorDeg(s, headingOffsetDeg: c.headingDeg))
            #expect(fixed < 0.05)
        }
    }

    @Test func aSampleWithoutTruthHasNoError() {
        var s = sample(headingError: 5, outcome: "fallback")
        s.truth = nil
        #expect(AimEval.errorDeg(s) == nil)
        #expect(AimEval.correction(s) == nil)
        let card = AimEval.scorecard([s])
        #expect(card.catches == 1)
        #expect(card.catchesWithTruth == 0)
        #expect(card.catchMedianDeg == nil)
    }

    @Test func scorecardReadsASteadyOffsetAsBiasNotSpread() throws {
        var samples: [AimSample] = []
        for i in 0..<9 {
            let bearing: Double = 90 + Double(i) * 2
            let wobble: Double = Double(i % 3 - 1) * 0.5
            samples.append(sample(
                bearing: bearing, compassHeading: bearing - 3,
                headingError: 6 + wobble, at: Double(i) * 60
            ))
        }
        let card = AimEval.scorecard(samples)
        #expect(card.catchesWithTruth == 9)
        let bias = try #require(card.catchHeadingBiasDeg)
        let spread = try #require(card.catchHeadingSpreadDeg)
        #expect(abs(bias - 6) < 0.1)
        #expect(spread <= 0.5)
    }

    @Test func learningFromRecentCatchesRemovesASteadyOffset() throws {
        var samples: [AimSample] = []
        for i in 0..<12 { samples.append(sample(headingError: 7, at: Double(i) * 30)) }
        let shipped = AimEval.scorecard(samples)
        let learned = AimEval.scorecard(samples, variant: .init(
            name: "learned", heading: .recentCatches(count: 5, maxAgeSeconds: 900)
        ))
        let before = try #require(shipped.catchMedianDeg)
        let after = try #require(learned.catchMedianDeg)
        #expect(before > 5)
        #expect(after < 0.1)
        // Causal: the first sample has no history, so it is not corrected.
        let offsets = AimEval.headingOffsets(
            for: samples, correction: .recentCatches(count: 5, maxAgeSeconds: 900)
        )
        #expect(offsets[0] == 0)
        #expect(abs(offsets[1] - 7) < 0.05)
    }

    @Test func staleCatchesAreNotUsedForCorrection() {
        let samples = [sample(headingError: 7, at: 0), sample(headingError: 7, at: 3600)]
        let offsets = AimEval.headingOffsets(
            for: samples, correction: .recentCatches(count: 5, maxAgeSeconds: 900)
        )
        #expect(offsets == [0, 0])
    }

    @Test func planesOfOneCatchDoNotCorrectEachOther() {
        // Three planes caught in one press share a timestamp. None of them
        // may be corrected from the others: that photo did not exist yet.
        let samples = [
            sample(headingError: 5, at: 0), sample(headingError: 5, at: 0),
            sample(headingError: 5, at: 0), sample(headingError: 5, at: 30),
        ]
        let offsets = AimEval.headingOffsets(
            for: samples, correction: .recentCatches(count: 5, maxAgeSeconds: 900)
        )
        #expect(offsets[0] == 0 && offsets[1] == 0 && offsets[2] == 0)
        #expect(abs(offsets[3] - 5) < 0.05)
    }

    @Test func tangentZoomVariantScoresATangentWorldBetter() throws {
        // Truth made with the lens-correct zoomed FOV; the plane sits well
        // off centre, where the linear model is most wrong.
        let zoom = 3.0
        func narrowed(_ fov: Double) -> Double { 2 * atan(tan(fov * .pi / 360) / zoom) * 180 / .pi }
        let s = sample(bearing: 104, elevation: 27, compassHeading: 96, headingError: 0,
                       zoom: zoom, hfov: narrowed(56), vfov: narrowed(72))
        let linear = try #require(AimEval.errorDeg(s, variant: .shipped))
        let tangent = try #require(AimEval.errorDeg(
            s, variant: .init(name: "tangent", zoomModel: .tangent)
        ))
        #expect(tangent < 0.01)
        #expect(linear > tangent + 0.2)
    }

    @Test func tapsAreCountedByReasonAndScoredSeparately() throws {
        let samples = [
            sample(headingError: 4, at: 0, kind: .emptyTap, outcome: "filtered-far"),
            sample(headingError: 6, at: 10, kind: .emptyTap, outcome: "off-frame"),
            sample(headingError: 2, at: 20),
        ]
        let card = AimEval.scorecard(samples)
        #expect(card.taps == 2)
        #expect(card.tapsByReason == ["filtered-far": 1, "off-frame": 1])
        #expect(card.catchesWithTruth == 1)
        // Heading errors of 4° and 6° at 25° elevation are about 3.6° and
        // 5.4° on the sky; the catch's 2° must not pull the tap median down.
        let tapMedian = try #require(card.tapMedianDeg)
        #expect(tapMedian > 4 && tapMedian < 5)
        #expect(AimEval.report([card]).contains("empty-sky taps"))
    }

    @Test func jsonlRoundTripsAndSkipsBadLines() throws {
        let a = sample(headingError: 3), b = sample(headingError: -2, at: 5)
        var data = try AimJSONL.line(for: a)
        data.append(Data("not json\n".utf8))
        data.append(try AimJSONL.line(for: b))
        data.append(Data("{\"kind\":\"catch\"".utf8))   // truncated last line
        let decoded = AimJSONL.decode(data)
        #expect(decoded.samples == [a, b])
        #expect(decoded.skipped == 2)
    }

    @Test func logAppendsOneLinePerSample() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aimlog-\(UUID().uuidString)", isDirectory: true)
        AimLog.directoryOverride = dir
        defer {
            AimLog.directoryOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }
        let a = sample(headingError: 3), b = sample(headingError: 5, at: 5)
        AimLog.record(a)
        AimLog.record(b)
        let url = dir.appendingPathComponent(AimLog.fileName(for: a.timestamp))
        let decoded = AimJSONL.decode(try Data(contentsOf: url))
        #expect(decoded.samples == [a, b])
    }
}

// MARK: - Tripod sessions

@MainActor
@Suite("Aim eval tripod")
struct AimTripodTests {

    private let view = AimSample.View(
        screenWidth: 393, screenHeight: 852, baseHfovDeg: 56, baseVfovDeg: 72
    )
    private let trueHeading = 100.0
    private let trueElevation = 30.0

    /// A plane crossing the view: bearing moves `rate` °/s from `start`.
    private struct Track {
        var icao: String
        var start: Double
        var rate: Double
        var elevation: Double
        var tier: String = "full"
    }

    /// A session on a fixed phone. The compass reads `compassError` high
    /// (plus a small wobble); detections sit where each plane really is
    /// `lag` seconds after its logged position, plus one stray per frame.
    private func session(
        compassError: Double, lag: Double = 0, frames count: Int = 80,
        tracks: [Track]? = nil
    ) -> [TripodFrame] {
        let tracks = tracks ?? [
            Track(icao: "aaa111", start: 80, rate: 0.25, elevation: 24),
            Track(icao: "bbb222", start: 122, rate: -0.3, elevation: 37),
            Track(icao: "ccc333", start: 88, rate: 0.2, elevation: 44, tier: "hidden"),
        ]
        let size = CGSize(width: view.screenWidth, height: view.screenHeight)
        var out: [TripodFrame] = []
        for i in 0..<count {
            let t = Double(i) * 3
            var planes: [AimSample.Plane] = []
            var dets: [TripodFrame.Detection] = []
            for track in tracks {
                let bearing = track.start + track.rate * t
                planes.append(AimSample.Plane(
                    icao24: track.icao, callsign: nil, bearingDeg: bearing,
                    elevationDeg: track.elevation, slantMeters: 30_000, tier: track.tier,
                    grounded: false, fixAgeSeconds: 2
                ))
                let seen = Geo.screenPosition(
                    targetBearingDeg: bearing + track.rate * lag, targetElevationDeg: track.elevation,
                    phoneHeadingDeg: trueHeading, cameraElevationDeg: trueElevation,
                    screenSize: size, hfovDeg: view.baseHfovDeg, vfovDeg: view.baseVfovDeg
                )
                if let seen {
                    dets.append(.init(x: Double(seen.x), y: Double(seen.y), width: 12, height: 8,
                                      confidence: 0.8, crop: nil))
                }
            }
            // A stray that wanders deterministically over the frame.
            let strayX = Double((i * 97) % 393), strayY = Double((i * 211) % 852)
            dets.append(.init(x: strayX, y: strayY, width: 10, height: 10, confidence: 0.4, crop: nil))
            let wobble = Double(i % 5) * 0.2 - 0.4
            out.append(TripodFrame(
                session: "test", timestamp: Date(timeIntervalSince1970: 1_800_000_000 + t),
                pose: .init(headingDeg: trueHeading + compassError + wobble, headingAccuracyDeg: 10,
                            cameraElevationDeg: trueElevation + 0.3, rollDeg: 0, zoom: 1),
                view: view, planes: planes, detections: dets, appVersion: "test"
            ))
        }
        return out
    }

    @Test func solvesTheTruePoseDespiteABadCompass() throws {
        let frames = session(compassError: 17)
        let solution = try #require(AimTripod.solve(frames))
        #expect(abs(AimTripod.headingDiff(solution.headingDeg, trueHeading)) < 0.15)
        #expect(abs(solution.elevationDeg - trueElevation) < 0.15)
        #expect(solution.inliers > 3 * solution.backgroundInliers)
    }

    @Test func reportsCompassErrorAndTiltOffset() throws {
        let report = AimTripod.report(session: "test", frames: session(compassError: -9))
        let bias = try #require(report.compassBiasDeg)
        #expect(abs(bias + 9) < 0.3)
        let spread = try #require(report.compassSpreadDeg)
        #expect(spread < 0.5)
        let tilt = try #require(report.elevationOffsetDeg)
        #expect(abs(tilt + 0.3) < 0.15)
        let residual = try #require(report.residualMedianDeg)
        #expect(residual < 0.2)
    }

    @Test func namesPlanesTheCameraSawButTheAppHid() {
        let report = AimTripod.report(session: "test", frames: session(compassError: 5))
        #expect(report.unlabelled.map(\.icao24) == ["ccc333"])
        #expect(report.found["hidden", default: 0] > 10)
        // The strays match nothing.
        #expect(report.unmatched >= 70)
    }

    @Test func recoversATimingLag() throws {
        let report = AimTripod.report(session: "test", frames: session(compassError: 5, lag: 2))
        let lag = try #require(report.lagSeconds)
        // Two planes cross in opposite directions, so the lag cannot be
        // absorbed into the heading.
        #expect(abs(lag - 2) < 0.5)
    }

    @Test func refusesToSolveFromStraysAlone() {
        let frames = session(compassError: 5, tracks: [])
        #expect(AimTripod.solve(frames) == nil)
        let report = AimTripod.report(session: "test", frames: frames)
        #expect(report.solution == nil)
        #expect(AimTripod.text(report).contains("no pose solved"))
    }

    @Test func tripodFramesRoundTripThroughJSONL() throws {
        let frames = Array(session(compassError: 3).prefix(2))
        var data = Data()
        for f in frames { data.append(try AimJSONL.line(encoding: f)) }
        let decoded = AimJSONL.decode(data, as: TripodFrame.self)
        #expect(decoded.skipped == 0)
        #expect(decoded.samples.count == 2)
        #expect(decoded.samples[0].detections.count == frames[0].detections.count)
    }

    @Test func tilesCoverTheFrameWithOverlap() {
        let size = CGSize(width: 1080, height: 1920)
        let tiles = TripodTiling.tiles(covering: size)
        #expect(tiles.count == 8)
        for tile in tiles {
            #expect(tile.minX >= 0 && tile.minY >= 0)
            #expect(tile.maxX <= size.width && tile.maxY <= size.height)
        }
        // Every pixel on a coarse lattice is inside some tile.
        for x in stride(from: 0.0, to: 1080, by: 40) {
            for y in stride(from: 0.0, to: 1920, by: 40) {
                #expect(tiles.contains { $0.contains(CGPoint(x: x, y: y)) })
            }
        }
    }

    @Test func aPlaneSeenInTwoTilesIsLoggedOnce() {
        let merged = TripodTiling.merged([
            Detection(rect: CGRect(x: 500, y: 500, width: 40, height: 20), confidence: 0.6),
            Detection(rect: CGRect(x: 503, y: 498, width: 38, height: 22), confidence: 0.9),
            Detection(rect: CGRect(x: 900, y: 200, width: 30, height: 15), confidence: 0.5),
        ])
        #expect(merged.count == 2)
        #expect(merged[0].confidence == 0.9)
    }
}
