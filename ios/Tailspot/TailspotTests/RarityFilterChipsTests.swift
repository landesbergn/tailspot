//
//  RarityFilterChipsTests.swift
//  TailspotTests
//

import Testing
import SwiftUI
@testable import Tailspot

@MainActor
@Suite("Map rarity chips")
struct RarityFilterChipsTests {
    /// Wider than this and the row silently becomes a menu (`ViewThatFits`).
    @Test("Every rarity, spelled out, fits a 375 pt phone")
    func chipsFit() {
        let host = UIHostingController(
            rootView: RarityFilterChips(selection: .constant(nil)).dynamicTypeSize(.large))
        let width = host.sizeThatFits(in: CGSize(width: 2_000, height: 200)).width
        #expect(width > 200 && width <= 375 - 28, "\(width)")
    }
}
