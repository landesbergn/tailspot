//
//  PressRulesTests.swift
//  TailspotTests
//
//  What the camera shows and what a press catches, through the same
//  functions ContentView calls each frame: tap → reveal → label → press.
//

import CoreGraphics
import Foundation
import Testing
@testable import Tailspot

@Suite("Press rules")
@MainActor
struct PressRulesTests {

    private static let screen = CGSize(width: 393, height: 852)
    private static let heading = 90.0
    private static let cameraElevation = 25.0
    private static let hfov = 56.0
    private static let vfov = 72.0

    private func plane(_ icao: String, bearing: Double, elevation: Double, km: Double,
                       grounded: Bool = false, typecode: String? = "B738",
                       origin: String? = nil, dest: String? = nil) -> ObservedAircraft {
        ObservedAircraft(
            aircraft: Aircraft(
                icao24: icao, callsign: "UAL1", originCountry: "US", longitude: 0, latitude: 0,
                altitudeMeters: 9000, velocityMps: 200, trackDeg: 0, onGround: grounded,
                positionTimestamp: nil, typecode: typecode, originIcao: origin, destIcao: dest,
                originIata: origin.map { String($0.dropFirst()) },
                destIata: dest.map { String($0.dropFirst()) },
                originName: origin.map { _ in "San Francisco" },
                destName: dest.map { _ in "London" }),
            bearingDeg: bearing, elevationDeg: elevation,
            groundDistanceMeters: km * 1000, slantDistanceMeters: km * 1000, grounded: grounded)
    }

    private func positions(_ planes: [ObservedAircraft]) -> [String: CGPoint] {
        let basis = Geo.cameraBasis(headingDeg: Self.heading,
                                    cameraElevationDeg: Self.cameraElevation, rollDeg: 0)
        var out: [String: CGPoint] = [:]
        for p in planes {
            out[p.aircraft.icao24] = p.screenPosition(basis: basis, in: Self.screen,
                                                      hfovDeg: Self.hfov, vfovDeg: Self.vfov)
        }
        return out
    }

    /// What a press catches right after `revealed` was tapped in, by the
    /// same calls ContentView makes per frame.
    private func press(_ mode: CatchMode, sky: [ObservedAircraft], revealed: String? = nil,
                       suppressed: Bool = false, occluded: Bool = false) -> [String] {
        switch mode {
        case .frame:
            let asserted = revealed.map { [$0: Date()] } ?? [:]
            let visible = interactivePlanes(sky, suppressed: suppressed, asserted: asserted)
            return chooseCatchMembers(membershipCandidates(
                visible: visible, onScreenPositions: positions(visible),
                asserted: asserted, skipped: [:], isOccluded: { _ in occluded })).chosen
        case .legacy:
            let visible = interactivePlanes(sky, suppressed: suppressed, revealedIcao: revealed)
            return legacyCaptureMode(
                visible: visible, onScreenPositions: positions(visible), pinned: revealed,
                screenSize: Self.screen, headingDeg: Self.heading,
                cameraElevationDeg: Self.cameraElevation, rollDeg: 0,
                hfovDeg: Self.hfov, vfovDeg: Self.vfov,
                headingAccuracyDeg: 5, zoneRadius: 100).icaos
        }
    }

    /// The empty-sky tap's verdict for a tap right on `target`.
    private func tapReveals(_ target: ObservedAircraft, onScreen: Bool, offsetDeg: Double = 0) -> Bool {
        let choice = chooseEmptySkyTapSubject([EmptySkyTapCandidate(
            index: 0, offsetDeg: offsetDeg, onScreen: onScreen, grounded: target.grounded,
            slantMeters: target.slantDistanceMeters, tier: target.visibilityTier,
            plausiblyRevealable: target.isPlausiblyRevealable,
            aboveHorizon: target.elevationDeg > 0)])
        return choice.map { shouldTapReveal(reason: $0.reason) } ?? false
    }

    // MARK: Anything a tap lets in can be caught

    // Past bug (#169): a tap pinned a plane the capture button could not
    // target, so the shutter was dead and two catches were lost. Swept over
    // the frame and over every distance band, with three big near planes
    // competing for the press.
    @Test("a plane tapped in on the frame is in the press, in both catch modes")
    func tappedInPlaneIsCatchable() {
        let rivals = [plane("r1", bearing: 80, elevation: 25, km: 2),
                      plane("r2", bearing: 90, elevation: 15, km: 2),
                      plane("r3", bearing: 100, elevation: 35, km: 2)]
        var reveals = 0
        for bearing in stride(from: 64.0, through: 116, by: 4) {
            for elevation in stride(from: 2.0, through: 58, by: 4) {
                for km in [4.0, 12, 20, 30, 45, 60] {
                    let target = plane("t", bearing: bearing, elevation: elevation, km: km)
                    guard positions([target])["t"] != nil,
                          tapReveals(target, onScreen: true) else { continue }
                    reveals += 1
                    let sky = rivals + [target]
                    let at = "bearing \(bearing), elevation \(elevation), \(km) km"
                    #expect(press(.frame, sky: sky, revealed: "t", occluded: true).contains("t"),
                            "\(at)")
                    #expect(press(.legacy, sky: sky, revealed: "t") == ["t"], "\(at)")
                }
            }
        }
        #expect(reveals > 100, "the sweep must actually reveal planes")
    }

    // KNOWN GAP, still open since #169: the tap cone (40°) is wider than half
    // the frame (28°), so a tap near the edge can let in a plane that does
    // not project onto the screen. It has no label and no press slot until
    // the user turns toward it. Changing that is a product decision; when it
    // is fixed this known issue stops firing and the test asks to be updated.
    @Test("a plane tapped in from outside the frame is catchable")
    func offFrameRevealIsCatchable() {
        let target = plane("t", bearing: 90 + 35, elevation: 25, km: 5)
        #expect(positions([target])["t"] == nil)
        #expect(tapReveals(target, onScreen: false, offsetDeg: 10))
        withKnownIssue("off-frame tap reveal has no press slot (#169)") {
            #expect(press(.frame, sky: [target], revealed: "t") == ["t"])
        }
        withKnownIssue("off-frame tap reveal has no press slot (#169)") {
            #expect(press(.legacy, sky: [target], revealed: "t") == ["t"])
        }
    }

    // MARK: The legacy rule

    // Past bug (#145): one off-centre plane, never tapped, left the shutter
    // dead because the rule asked for a plane in the central zone.
    @Test("a lone plane anywhere on the frame is catchable")
    func lonePlaneIsCatchable() {
        let corner = plane("lone", bearing: 90 + 20, elevation: 25 + 25, km: 4)
        #expect(corner.visibilityTier == .full)
        #expect(press(.legacy, sky: [corner]) == ["lone"])
        // Two off-centre planes: which one is meant is not clear, so aim.
        let other = plane("other", bearing: 90 - 20, elevation: 25 + 25, km: 4)
        #expect(press(.legacy, sky: [corner, other]).isEmpty)
        // A centred plane is still preferred over an off-centre one.
        let centred = plane("mid", bearing: 90, elevation: 25, km: 4)
        #expect(press(.legacy, sky: [corner, centred]) == ["mid"])
    }

    // MARK: Indoors

    // Past bug (NYC couch, 2026-07-12): labels and catches of planes behind
    // the wall. The suppression clears everything, a tapped-in plane too.
    @Test("nothing is shown or catchable while the camera is not on the sky")
    func indoorsShowsNothing() {
        let near = plane("near", bearing: 90, elevation: 25, km: 3)
        #expect(interactivePlanes([near], suppressed: false).count == 1)
        #expect(interactivePlanes([near], suppressed: true, asserted: ["near": Date()],
                                  revealedIcao: "near").isEmpty)
        for mode in CatchMode.allCases {
            #expect(press(mode, sky: [near]) == ["near"])
            #expect(press(mode, sky: [near], revealed: "near", suppressed: true).isEmpty)
        }
    }

    @Test("a tap never lets a parked plane in")
    func groundedPlaneStaysOut() {
        let parked = plane("park", bearing: 90, elevation: 1, km: 1, grounded: true)
        #expect(interactivePlanes([parked], suppressed: false, asserted: ["park": Date()],
                                  revealedIcao: "park").isEmpty)
    }

    // MARK: The photo's bracket

    // Past bug (ACA708 photo, 2026-07-08): a target that was off frame at
    // exposure got a clipped bracket at the photo's edge, around nothing.
    @Test("an off-frame prediction with no detection draws no bracket")
    func offFrameTargetHasNoBracket() {
        func place(_ predicted: CGPoint, snapped: CGPoint? = nil) -> (position: CGPoint?, outcome: String) {
            bracketPlacement(for: TargetSnap(icao24: "a", predicted: predicted, snapped: snapped),
                             screenSize: Self.screen)
        }
        for outside in [CGPoint(x: -5, y: 400), CGPoint(x: 400, y: 400),
                        CGPoint(x: 200, y: -1), CGPoint(x: 200, y: 900)] {
            #expect(place(outside).position == nil)
            #expect(place(outside).outcome == "offframe")
            // A real detection still wins.
            let hit = CGPoint(x: 30, y: 400)
            #expect(place(outside, snapped: hit).position == hit)
        }
        let inside = CGPoint(x: 200, y: 400)
        #expect(place(inside).position == inside)
        #expect(place(inside).outcome == "fallback")
    }

    // MARK: Detector verdicts

    // Past bug (#429): each plane of a multi-catch was searched, and only a
    // single catch reported what the search found.
    @Test("every plane of a press is searched, judged and reported")
    func everyPlaneOfAPressIsReported() {
        #expect(CatchMode.frame.snapsStill(targetCount: 1))
        #expect(CatchMode.frame.snapsStill(targetCount: maxCatchTargets))

        func target(_ icao: String, source: CatchPhotoSnapper.Source?, kept: Bool) -> DetectorGate.PressTarget {
            .init(icao24: icao,
                  snap: .init(screenPoint: source == nil ? nil : .zero, searched: true,
                              photoWidthPx: 3024, source: source),
                  keptSnap: kept, liveFix: false, wingspanMeters: 36, slantMeters: 3000)
        }
        var reports: [DetectorGate.PressReport] = []
        let verdicts = DetectorGate().judgePress(
            [target("hit", source: .detector, kept: true),
             target("miss", source: nil, kept: false),
             target("lost", source: .detector, kept: false)],
            effectiveHfovDeg: 56, meanLuminance: 0.6, enforcing: true, targetCount: 3
        ) { reports.append($0) }

        #expect(reports.map(\.icao24) == ["hit", "miss", "lost"])
        #expect(verdicts == ["hit": .corroborated, "miss": .noDetection, "lost": .noDetection])
        #expect(reports.map(\.snapConflict) == [false, false, true])
    }

    // MARK: The early reveal shell

    // Past bug (PR #184): the shell showed the real route, then the bonus
    // round asked the user to guess it.
    @Test("the early shell never carries the route")
    func shellWithholdsTheRoute() {
        let observed = plane("a1b2c3", bearing: 90, elevation: 25, km: 5,
                             origin: "KSFO", dest: "EGLL")
        #expect(observed.aircraft.originIcao == "KSFO" && observed.aircraft.destName == "London")
        let shell = CardPlane.shell(observed: observed, metadata: nil, isFirstOfType: { _ in false })
        #expect(shell.originIcao == nil)
        #expect(shell.destIcao == nil)
        #expect(shell.originName == nil)
        #expect(shell.destName == nil)
        // The rest of the card is filled, so this isn't passing on a blank one.
        #expect(shell.icao24 == "a1b2c3")
        #expect(shell.distText != nil)
        #expect(shell.model != nil)
    }
}
