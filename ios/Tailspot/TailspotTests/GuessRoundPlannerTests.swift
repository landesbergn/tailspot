//
//  GuessRoundPlannerTests.swift
//  TailspotTests
//
//  Pins the pure eligibility translation (game-layer PR3; route-only per Noah
//  2026-07-09): the mapping from a catch batch's shape + its single fresh
//  row's frozen route to the GuessScheduler inputs. Keeps ContentView's
//  sequencing a thin call — the "should this catch host a route round?" rule
//  lives here and is tested off the MainActor. Route availability delegates to
//  GuessOptions (pinned by GuessOptionsTests); these assert the batch gate +
//  wiring.
//

import Foundation
import Testing
@testable import Tailspot

@Suite("GuessRoundPlanner — eligibility inputs")
struct GuessRoundPlannerTests {

    @Test func freshSingleWithRouteCanOfferRound() {
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 1, duplicateCount: 0, suspectReason: nil,
            originIcao: "KSFO", destIcao: "VHHH"
        )
        #expect(inputs.isFreshSingle)
        #expect(!inputs.isSuspect)
        #expect(inputs.routeAvailable)
        #expect(inputs.canOfferRound)
    }

    @Test func aDuplicateInTheBatchIsNeverFreshSingle() {
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 1, duplicateCount: 1, suspectReason: nil,
            originIcao: "KSFO", destIcao: "VHHH"
        )
        #expect(!inputs.isFreshSingle)
        #expect(!inputs.canOfferRound)
    }

    @Test func aMultiCatchIsNeverFreshSingle() {
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 2, duplicateCount: 0, suspectReason: nil,
            originIcao: "KSFO", destIcao: "VHHH"
        )
        #expect(!inputs.isFreshSingle)
        #expect(!inputs.canOfferRound)
    }

    @Test func aDuplicateOnlyBatchIsNeverFreshSingle() {
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 0, duplicateCount: 1, suspectReason: nil,
            originIcao: nil, destIcao: nil
        )
        #expect(!inputs.isFreshSingle)
        #expect(!inputs.canOfferRound)
    }

    @Test func suspectReasonFlagsSuspectButStaysFreshSingle() {
        // The scheduler (not this flag) uses isSuspect to decline; a suspect
        // fresh single is still a fresh single, so the flag must surface.
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 1, duplicateCount: 0, suspectReason: "too_far",
            originIcao: "KSFO", destIcao: "VHHH"
        )
        #expect(inputs.isFreshSingle)
        #expect(inputs.isSuspect)
    }

    @Test func noRouteCannotOfferRound() {
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 1, duplicateCount: 0, suspectReason: nil,
            originIcao: nil, destIcao: nil
        )
        #expect(inputs.isFreshSingle)
        #expect(!inputs.routeAvailable)
        #expect(!inputs.canOfferRound)
    }

    @Test func routelessCatchCannotOfferRound() {
        // A routeless catch (small/unknown fields) hosts no round now that
        // type guessing is gone — even with a resolvable typecode.
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 1, duplicateCount: 0, suspectReason: nil,
            originIcao: "K0X9", destIcao: "K1X1"
        )
        #expect(inputs.isFreshSingle)
        #expect(!inputs.routeAvailable)
        #expect(!inputs.canOfferRound)
    }

    // MARK: - Route confidence (2026-12-12)

    /// The server's check of a route, as it rides on the feed or the
    /// catch-time lookup.
    private func check(_ confidence: String?, _ name: String? = nil,
                       source: RouteCheck.Source = .feed) -> RouteCheck {
        RouteCheck(source: source, confidence: confidence, filing: "fixed", check: name)
    }

    @Test func aLowConfidenceRouteSuppressesTheQuiz() {
        // A reversed or stale filing: the route is still on the row (and the
        // card), but it must not become a quiz answer key.
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 1, duplicateCount: 0, suspectReason: nil,
            originIcao: "KSFO", destIcao: "VHHH",
            routeCheck: check("low", "track")
        )
        #expect(inputs.isFreshSingle)
        #expect(!inputs.routeAvailable)
        #expect(!inputs.canOfferRound)
        #expect(inputs.suppressedForConfidence)
    }

    @Test func aHighConfidenceRouteRunsTheQuiz() {
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 1, duplicateCount: 0, suspectReason: nil,
            originIcao: "KSFO", destIcao: "VHHH",
            routeCheck: check("high", "enroute")
        )
        #expect(inputs.canOfferRound)
        #expect(!inputs.suppressedForConfidence)
    }

    @Test func aMissingConfidenceFromAnOlderServerBehavesAsBefore() {
        // No check at all, and a check with no verdict: both run the quiz.
        for routeCheck in [nil, check(nil)] {
            let inputs = GuessRoundPlanner.inputs(
                freshCount: 1, duplicateCount: 0, suspectReason: nil,
                originIcao: "KSFO", destIcao: "VHHH",
                routeCheck: routeCheck
            )
            #expect(inputs.canOfferRound)
            #expect(!inputs.suppressedForConfidence)
        }
        // An unrecognized value is not "low" either: only an explicit low
        // suppresses, so a future server value cannot silently kill the quiz.
        #expect(check("medium").allowsQuiz)
        #expect(!check("LOW").allowsQuiz)
    }

    @Test func suppressionIsOnlyReportedWhenARoundWasOtherwisePossible() {
        // No route at all: nothing was suppressed, there was nothing to ask.
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 1, duplicateCount: 0, suspectReason: nil,
            originIcao: nil, destIcao: nil,
            routeCheck: check("low", "track")
        )
        #expect(!inputs.routeAvailable)
        #expect(!inputs.suppressedForConfidence)
    }

    @Test func aSuppressedRoundNeverReachesTheScheduler() {
        // Whatever the roll, the scheduler declines when the planner says the
        // route is not available.
        let inputs = GuessRoundPlanner.inputs(
            freshCount: 1, duplicateCount: 0, suspectReason: nil,
            originIcao: "KSFO", destIcao: "VHHH",
            routeCheck: check("low", "climbing_at_destination")
        )
        for seed in UInt64(1)...50 {
            var rng = SeededRNG(seed: seed)
            #expect(GuessScheduler.decide(
                isFreshSingle: inputs.isFreshSingle, isDuplicate: false,
                isSuspect: inputs.isSuspect, routeAvailable: inputs.routeAvailable,
                priorCatchCount: 10, catchesSinceLastRound: 5, using: &rng
            ) == nil)
        }
    }

    // MARK: - Which check describes the row's route

    private func aircraft(origin: String?, dest: String?, check: RouteCheck?) -> Aircraft {
        Aircraft(icao24: "a1b2c3", callsign: "UAL1", originCountry: "United States",
                 longitude: -122.3, latitude: 37.6, altitudeMeters: 3000,
                 velocityMps: 200, trackDeg: 90, onGround: false, positionTimestamp: nil,
                 originIcao: origin, destIcao: dest, routeCheck: check)
    }

    @Test func theFeedsCheckWinsWhenTheFeedHadTheRoute() {
        let feed = aircraft(origin: "KSFO", dest: "VHHH", check: check("low", "track"))
        let resolved = BackendAircraft.Route(originIcao: "KSFO", destIcao: "VHHH", confidence: "high")
        let picked = GuessRoundPlanner.routeCheck(feed: feed, resolved: resolved)
        #expect(picked?.source == .feed)
        #expect(picked?.confidence == "low")
    }

    @Test func aFeedRouteFromAnOlderServerIsFeedSourcedWithNoVerdict() {
        let feed = aircraft(origin: "KSFO", dest: "VHHH", check: nil)
        let picked = GuessRoundPlanner.routeCheck(feed: feed, resolved: nil)
        #expect(picked?.source == .feed)
        #expect(picked?.confidence == nil)
        #expect(picked?.allowsQuiz == true)
    }

    @Test func theCatchTimeLookupsCheckIsUsedWhenTheFeedHadNoRoute() {
        let feed = aircraft(origin: nil, dest: nil, check: nil)
        let resolved = BackendAircraft.Route(
            originIcao: "KSFO", destIcao: "VHHH",
            confidence: "low", filing: "leg", check: "no_track", trackErrDeg: 12)
        let picked = GuessRoundPlanner.routeCheck(feed: feed, resolved: resolved)
        #expect(picked == RouteCheck(source: .catchTimeResolve, confidence: "low",
                                     filing: "leg", check: "no_track", trackErrDeg: 12))
        #expect(GuessRoundPlanner.routeCheck(feed: feed, resolved: nil) == nil)
        #expect(GuessRoundPlanner.routeCheck(feed: nil, resolved: nil) == nil)
    }
}
