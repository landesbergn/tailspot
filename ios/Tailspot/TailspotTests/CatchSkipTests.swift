//
//  CatchSkipTests.swift
//  TailspotTests
//
//  Tap-to-skip (2026-12-12): a lit plane can be tapped out of a press and
//  tapped back in. Pure-rule tests for membership with skipped planes, the
//  press hold, the label-tap table (skip / restore / tap a tapped-in plane
//  back out) and the telemetry payload.
//

import Testing
import CoreGraphics
import Foundation
@testable import Tailspot

@Suite("Catch skip: membership")
struct CatchSkipMembershipTests {
    private func cand(
        _ icao: String, arcmin: Double, fullTier: Bool = true,
        asserted: Bool = false, occluded: Bool = false, skipped: Bool = false
    ) -> MembershipCandidate {
        MembershipCandidate(icao24: icao, arcmin: arcmin, isFullTier: fullTier,
                            isAsserted: asserted, isOccluded: occluded, isSkipped: skipped)
    }

    @Test func aSkippedPlaneIsNotInThePress() {
        let m = chooseCatchMembers([
            cand("big", arcmin: 30), cand("tree", arcmin: 20, skipped: true), cand("small", arcmin: 10),
        ])
        #expect(m.chosen == ["big", "small"])
        #expect(m.overflow.isEmpty)
    }

    @Test func skippingDownToOnePlaneLeavesASingleCatch() {
        let m = chooseCatchMembers([
            cand("a", arcmin: 30), cand("b", arcmin: 20, skipped: true), cand("c", arcmin: 10, skipped: true),
        ])
        #expect(m.chosen == ["a"])
    }

    @Test func skippingEveryPlaneEmptiesThePress() {
        let m = chooseCatchMembers([
            cand("a", arcmin: 30, skipped: true), cand("b", arcmin: 20, skipped: true),
        ])
        #expect(m == .empty)
    }

    @Test func aSkipFreesItsSlotForTheNextRankedPlane() {
        // Four bright planes: the fourth waits past the cap until one of
        // the chosen three is skipped.
        let before = chooseCatchMembers([
            cand("a", arcmin: 40), cand("b", arcmin: 30), cand("c", arcmin: 20), cand("d", arcmin: 10),
        ])
        #expect(before.chosen == ["a", "b", "c"])
        #expect(before.overflow == ["d"])
        let after = chooseCatchMembers([
            cand("a", arcmin: 40), cand("b", arcmin: 30, skipped: true),
            cand("c", arcmin: 20), cand("d", arcmin: 10),
        ])
        #expect(after.chosen == ["a", "c", "d"])
        #expect(after.overflow.isEmpty)
    }

    @Test func aSkipBeatsAnAssertion() {
        // The view never holds both, but the rule must not let a stale
        // assertion drag a skipped plane back in.
        let m = chooseCatchMembers([cand("mine", arcmin: 8, asserted: true, skipped: true)])
        #expect(m.chosen.isEmpty)
    }

    @Test func candidatesDefaultToNotSkipped() {
        let c = MembershipCandidate(icao24: "a", arcmin: 1, isFullTier: true,
                                    isAsserted: false, isOccluded: false)
        #expect(!c.isSkipped)
    }
}

@MainActor
@Suite("Catch skip: press hold")
struct CatchSkipPressHoldTests {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test func aSkippedPlaneLeavesThePressAtOnce() {
        let hold = PressHold()
        _ = hold.steady(raw: ["a", "b"], onScreen: ["a", "b"], now: at(0))
        // Without the exclusion the hold would keep b for 0.6 s.
        #expect(hold.steady(raw: ["a"], onScreen: ["a", "b"], now: at(0.1)) == ["a", "b"])
        #expect(hold.steady(raw: ["a"], onScreen: ["a", "b"], now: at(0.2), excluding: ["b"]) == ["a"])
        // Restored, it rejoins only when the rules choose it again.
        #expect(hold.steady(raw: ["a"], onScreen: ["a", "b"], now: at(0.3)) == ["a"])
        #expect(hold.steady(raw: ["a", "b"], onScreen: ["a", "b"], now: at(0.4)) == ["a", "b"])
    }

    @Test func currentIsTheLastSteadiedPress() {
        let hold = PressHold()
        #expect(hold.current.isEmpty)
        _ = hold.steady(raw: ["a", "b"], onScreen: ["a", "b"], now: at(0))
        #expect(hold.current == ["a", "b"])
        _ = hold.steady(raw: ["a"], onScreen: ["a", "b"], now: at(0.1))
        #expect(hold.current == ["a", "b"])  // b is held
        hold.reset()
        #expect(hold.current.isEmpty)
    }
}

@Suite("Catch skip: label tap table")
struct LabelTapTests {
    private func tap(
        skipped: Bool = false, asserted: Bool = false, full: Bool = true,
        faint: Bool = false, inPress: Bool = true, inside: Bool = true
    ) -> LabelTapOutcome {
        resolveLabelTap(isSkipped: skipped, isAsserted: asserted, isFullTier: full,
                        isFaintTier: faint, isInPress: inPress, insideBracket: inside)
    }

    @Test func tappingALitPlaneSkipsIt() {
        #expect(tap() == .skip)
    }

    @Test func tappingASkippedPlaneRestoresIt() {
        #expect(tap(skipped: true, inPress: false) == .restore)
        // Restoring is forgiving: a near miss still brings it back.
        #expect(tap(skipped: true, inPress: false, inside: false) == .restore)
    }

    @Test func aNearMissOnALitPlaneDoesNothing() {
        #expect(tap(inside: false) == .ignored(reason: "near_miss"))
    }

    @Test func aFaintPlaneStillPromotes() {
        #expect(tap(full: false, faint: true, inPress: false) == .promote)
        #expect(tap(full: false, faint: true, inPress: false, inside: false) == .promote)
    }

    @Test func aTappedInPlaneIsTappedOutAgain() {
        // A promoted faint plane goes back to faint.
        #expect(tap(asserted: true, full: false, faint: true) == .unassert(thenSkip: false))
        // A rescued hidden plane goes back to hidden.
        #expect(tap(asserted: true, full: false) == .unassert(thenSkip: false))
        // One the rules would light anyway is skipped as well, or the tap
        // would appear to do nothing.
        #expect(tap(asserted: true, full: true) == .unassert(thenSkip: true))
        // Tapping one out needs the bracket, like any removal.
        #expect(tap(asserted: true, full: false, inside: false) == .ignored(reason: "near_miss"))
    }

    @Test func aPlanePastTheCapIsNotSkippable() {
        #expect(tap(inPress: false) == .ignored(reason: "not_in_press"))
    }

    @Test func aSkipThenARestoreRoundTripsThroughMembership() {
        // The view's bookkeeping in miniature: apply outcomes to a skip set
        // and re-run membership.
        var skipped: Set<String> = []
        func press() -> [String] {
            chooseCatchMembers(["a", "b", "c"].enumerated().map { i, icao in
                MembershipCandidate(icao24: icao, arcmin: Double(30 - i), isFullTier: true,
                                    isAsserted: false, isOccluded: false,
                                    isSkipped: skipped.contains(icao))
            }).chosen
        }
        #expect(press() == ["a", "b", "c"])
        if tap(inPress: press().contains("b")) == .skip { skipped.insert("b") }
        #expect(press() == ["a", "c"])
        if tap(skipped: skipped.contains("b"), inPress: false) == .restore { skipped.remove("b") }
        #expect(press() == ["a", "b", "c"])
    }

    @Test func telemetryCarriesTheOutcomeName() {
        let props = CatchTelemetry.labelTapProperties(
            outcome: .unassert(thenSkip: true), icao24: "abc123", pressSizeBefore: 3)
        #expect(props["outcome"]?.jsonValue as? String == "unassert_skip")
        #expect(props["icao24"]?.jsonValue as? String == "abc123")
        #expect(props["press_size_before"]?.jsonValue as? Int == 3)
        #expect(LabelTapOutcome.skip.name == "skip")
        #expect(LabelTapOutcome.restore.name == "restore")
        #expect(LabelTapOutcome.promote.name == "promote")
        #expect(LabelTapOutcome.ignored(reason: "near_miss").name == "ignored_near_miss")
    }
}

@MainActor
@Suite("Catch skip: hit-testing a tapped-in plane")
struct TappedInHitTestTests {
    /// A plane just below the horizon: the filter hides it, but once tapped
    /// in it draws a label, and that label must be hittable to tap it out.
    private func hiddenPlane() -> ObservedAircraft {
        ObservedAircraft(
            aircraft: Aircraft(
                icao24: "abc123", callsign: "N512AB", originCountry: "United States",
                longitude: -122.3, latitude: 37.7, altitudeMeters: 300,
                velocityMps: 60, trackDeg: 90, onGround: false, positionTimestamp: nil,
                typecode: "C172", notable: nil),
            bearingDeg: 10, elevationDeg: -1,
            groundDistanceMeters: 9_000, slantDistanceMeters: 9_001)
    }

    @Test func aHiddenTappedInPlaneIsHitOnlyWhenNamed() {
        let obs = hiddenPlane()
        #expect(obs.visibilityTier == .hidden)
        let size = CGSize(width: 393, height: 852)
        func hit(_ extra: Set<String>) -> String? {
            closestTargetIcao24(
                in: [obs], at: CGPoint(x: size.width / 2, y: size.height / 2),
                phoneHeadingDeg: 10, cameraElevationDeg: -1,
                screenSize: size, lockZoneRadius: 70, alsoHitTesting: extra)
        }
        #expect(hit([]) == nil)
        #expect(hit(["abc123"]) == "abc123")
    }
}
