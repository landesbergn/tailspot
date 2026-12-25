//
//  RevealStallTests.swift
//  TailspotTests
//
//  Regression guard for the half-faded bonus round (user report,
//  2026-12-24): only the first of the four choices was readable, the rest
//  faded down the list, and taps on the invisible ones did nothing.
//
//  A TimelineView that pauses redraws with the date of its LAST TICK, not
//  the current date. When the main thread stalled during the 0.6 s chip pop,
//  the pause landed before the next tick and froze the pop where it was.
//

import Testing
import SwiftUI
import UIKit
@testable import Tailspot

@Suite("Reveal clock after a stall")
struct RevealClockDateTests {
    private let tick = Date(timeIntervalSinceReferenceDate: 1000)

    @Test func runningClockFollowsTheTick() {
        #expect(revealClockDate(tick: tick, settledThrough: nil) == tick)
    }

    /// The bug: paused on a tick from before the animation finished.
    @Test func staleTickIsLiftedToTheSettledInstant() {
        let settled = tick.addingTimeInterval(0.7)
        #expect(revealClockDate(tick: tick, settledThrough: settled) == settled)
    }

    /// A clock that starts after an earlier settle still runs from zero.
    @Test func earlierSettleDoesNotSkipALaterClock() {
        #expect(revealClockDate(tick: tick, settledThrough: tick.addingTimeInterval(-5)) == tick)
    }
}

#if DEBUG
@MainActor
@Suite("Bonus-round chips after a main-thread stall", .serialized)
struct RevealStallTests {

    private static let size = CGSize(width: 393, height: 759)
    private static let snapDir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps/reveal_stall", isDirectory: true)

    private final class Shown { var fired = false }

    /// Hosts the live reveal and blocks the main thread for `stall` seconds
    /// partway through the chip pop, past the moment the clocks pause. The
    /// block is deliberate: it is the condition under test.
    private func host(stall: Double) async throws -> UIWindow {
        var rng = SeededRNG(seed: 7)
        let route = try #require(GuessOptions.routeQuestion(
            originIcao: "KSFO", destIcao: "VHHH",
            observerLat: 37.87, observerLon: -122.27, using: &rng))
        let plane = CardPlane(
            callsign: "UAL566", model: "Boeing 757-200", carrier: "United Airlines",
            rarity: .common, type: .narrow,
            altText: "21,300 ft", speedText: "503 mph", distText: "6.0 km",
            originIcao: "SFO", destIcao: "HKG",
            originName: "San Francisco", destName: "Hong Kong")
        let shown = Shown()
        let reveal = CatchRevealView(
            plane: plane, entryNumber: 62, onDismiss: {}, onViewInHangar: {},
            guess: GuessRoundQuestion(route: route),
            onGuessShown: {
                shown.fired = true
                guard stall > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    Thread.sleep(forTimeInterval: stall)
                }
            })
        let window = UIWindow(frame: CGRect(origin: .zero, size: Self.size))
        window.rootViewController = UIHostingController(rootView: reveal.ignoresSafeArea())
        window.overrideUserInterfaceStyle = .dark
        window.makeKeyAndVisible()
        let started = Date()
        while !shown.fired, Date().timeIntervalSince(started) < 30 {
            try await Task.sleep(for: .seconds(0.1))
        }
        #expect(shown.fired, "the bonus round never popped")
        try await Task.sleep(for: .seconds(1.5 + stall))
        return window
    }

    private func draw(_ window: UIWindow, as name: String) throws -> [UInt8] {
        let view = try #require(window.rootViewController?.view)
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bounds = CGRect(origin: .zero, size: Self.size)
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        try? FileManager.default.createDirectory(at: Self.snapDir, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: Self.snapDir.appendingPathComponent("\(name)_ios\(UIDevice.current.systemVersion).png"))
        let cg = try #require(image.cgImage)
        var gray = [UInt8](repeating: 0, count: cg.width * cg.height)
        gray.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: cg.width, height: cg.height,
                      bitsPerComponent: 8, bytesPerRow: cg.width,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?
                .draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        // A blank capture would make any two reveals "match".
        #expect(gray.contains { $0 > 200 } && gray.contains { $0 < 40 }, "\(name) drew blank")
        return gray
    }

    /// A reveal that stalled mid-pop must come to rest looking like one that
    /// didn't: all four choices and Skip fully drawn.
    @Test func chipsFinishPoppingAfterAStall() async throws {
        let smooth = try await host(stall: 0)
        let stalled = try await host(stall: 1.0)
        defer { smooth.isHidden = true; stalled.isHidden = true }

        // Poll: a loaded CI machine can take longer than `host` waits to
        // settle. A frozen reveal never catches up, so it still fails.
        var differing = Int.max
        let started = Date()
        repeat {
            let expected = try draw(smooth, as: "smooth")
            let actual = try draw(stalled, as: "stalled")
            try #require(expected.count == actual.count)
            differing = zip(expected, actual).count { abs(Int($0) - Int($1)) > 24 }
            if differing < 50 { break }
            try await Task.sleep(for: .seconds(0.5))
        } while Date().timeIntervalSince(started) < 10
        #expect(differing < 50, "\(differing) pixels differ from the unstalled reveal")
    }
}
#endif
