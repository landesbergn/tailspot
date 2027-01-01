//
//  GuessRoundChipsTests.swift
//  TailspotTests
//
//  Bonus-round chips: Bold Text steps weights up, and a visual pass renders
//  the chips-up and just-answered beats on three phone sizes plus Bold Text
//  and large Dynamic Type to /private/tmp/tailspot_snaps/guess_style. Every
//  render must produce an image. The 44 pt chip floor was measured with
//  sizeThatFits when it was set (SE 44.0, 16 44.7, Pro Max 50.5).
//

#if DEBUG
import Testing
import SwiftUI
import UIKit
@testable import Tailspot

@MainActor
@Suite("Guess-round chips across devices and type settings")
struct GuessRoundChipsTests {

    static let screens: [(String, CGSize)] = [
        ("se", CGSize(width: 375, height: 667)),
        ("16", CGSize(width: 393, height: 852)),
        ("promax", CGSize(width: 440, height: 956)),
    ]

    @Test func boldTextStepsWeightUp() {
        #expect(GuessRoundFont.bolder(.regular) == .semibold)
        #expect(GuessRoundFont.bolder(.medium) == .bold)
        #expect(GuessRoundFont.bolder(.bold) == .heavy)
        #expect(GuessRoundFont.bolder(.heavy) == .black)
    }

    private func question() -> GuessRoundQuestion? {
        var rng = SeededRNG(seed: 7)
        return GuessOptions.routeQuestion(
            originIcao: "KSFO", destIcao: "VHHH",
            observerLat: 37.87, observerLon: -122.27, using: &rng
        ).map { GuessRoundQuestion(route: $0) }
    }

    private let plane = CardPlane(
        callsign: "UPS945", model: "Boeing 767-300", carrier: "UPS Airlines",
        rarity: .common, type: .wide,
        altText: "4,175 ft", speedText: "320 mph", distText: "6.0 km",
        originIcao: "SFO", destIcao: "HKG",
        originName: "San Francisco", destName: "Hong Kong"
    )

    @Test func renderAcrossDevicesAndTypeSettings() {
        let dir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps/guess_style", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let question = question() else {
            Issue.record("route question fixture failed to build")
            return
        }
        func reveal() -> CatchRevealView {
            CatchRevealView(plane: plane, entryNumber: 62, onDismiss: {}, onViewInHangar: {},
                            guess: question)
        }
        let popped = CatchRevealView.GuessSnapshotState(
            render: .init(question: question, resolution: nil, chipsInLayout: true, popClock: 1),
            bt: 0)
        let answered = CatchRevealView.GuessSnapshotState(
            render: .init(question: question,
                          resolution: .init(answeredValue: question.correctValue, correct: true),
                          chipsInLayout: true, popClock: 1),
            bt: 0)
        for (name, size) in Self.screens {
            let w = min(size.width - 28, 420)
            write(reveal()._snapshotScreen(width: w, size: size, guessState: popped),
                  name: name, to: dir)
            write(reveal()._snapshotScreen(width: w, size: size, guessState: popped)
                    .environment(\.legibilityWeight, .bold),
                  name: "\(name)_boldtext", to: dir)
            write(reveal()._snapshotScreen(width: w, size: size, guessState: popped)
                    .environment(\.dynamicTypeSize, .accessibility3),
                  name: "\(name)_largetext", to: dir)
            write(reveal()._snapshotScreen(width: w, size: size, guessState: answered),
                  name: "\(name)_answered", to: dir)
        }
    }

    private func write(_ view: some View, name: String, to dir: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let img = renderer.uiImage, let data = img.pngData() else {
            Issue.record("\(name) rendered no image")
            return
        }
        try? data.write(to: dir.appendingPathComponent("\(name).png"))
    }
}
#endif
