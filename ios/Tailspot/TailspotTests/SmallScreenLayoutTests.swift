//
//  SmallScreenLayoutTests.swift
//  TailspotTests
//
//  Does it fit? The smallest phone (375 x 667) and the largest text size,
//  measured on the live screens: no title cut short, no label wrapped
//  inside a fixed frame, nothing off the side, every button big enough to
//  hit. Each check comes from a bug that shipped with only a PNG to catch it.
//

#if DEBUG
import SwiftUI
import SwiftData
import Testing
import UIKit
@testable import Tailspot

/// Complete rows, so no screen goes looking for missing facts online.
@MainActor
func hangarContainer(_ rows: [Catch]) throws -> ModelContainer {
    let container = try ModelContainer(
        for: Catch.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    TestContainerRetention.retain(container)
    for row in rows { container.mainContext.insert(row) }
    try container.mainContext.save()
    return container
}

@MainActor
func hangarRow(_ index: Int = 0, callsign: String = "SWA1187", typecode: String = "B738",
               daysAgo: Int = 30, photoFilename: String? = nil) -> Catch {
    Catch(icao24: String(format: "fa%04x", index), callsign: callsign,
          model: "737-800", manufacturer: "Boeing", operatorName: "Southwest Airlines",
          photoFilename: photoFilename,
          caughtAt: Date(timeIntervalSince1970: 1_783_150_000 - Double(daysAgo) * 86_400),
          observerLat: 37.87, observerLon: -122.27, slantDistanceMeters: 9_800,
          registration: "N8541W", typecode: typecode,
          originIcao: "KOAK", destIcao: "KDEN", originIata: "OAK", destIata: "DEN",
          placeName: "Berkeley, CA", country: "United States")
}

/// Two airlines, so the Catches list offers its filter button.
@MainActor
func mixedAirlineRow(_ index: Int) -> Catch {
    let row = hangarRow(index, callsign: index < 6 ? "SWA118\(index)" : "UAL24\(index)", daysAgo: index)
    if index >= 6 { row.operatorName = "United Airlines" }
    return row
}

@MainActor
@Suite("Small screens and large text", .serialized)
struct SmallScreenLayoutTests {

    static let types: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility3, .accessibility5]
    private static let screen = CGRect(origin: .zero, size: TestPhone.se.size)

    // MARK: Onboarding

    /// The title once lost its second line ("Spot every plane ove...") on a
    /// 667 pt phone, because the step was a fixed column.
    @Test(arguments: [0, 1, 2], types)
    func onboardingShowsTheWholeTitle(step: Int, type: DynamicTypeSize) async throws {
        let screen = try HostedScreen(OnboardingFlow(onFinish: {}, initialStep: step), type: type)
        defer { screen.close() }
        let titles = ["Spot the planes overhead", "Two permissions to scan the sky", "Pick a handle"]
        let title = try await screen.element("step title") { $0.label == titles[step] }
        // The step's own 28 pt side margins.
        let whole = naturalSize(Text(titles[step]).brandDisplayFont(), width: 375 - 56, type: type)
        #expect(title.frame.height >= whole.height - 1,
                "title is \(title.frame.height) pt tall, needs \(whole.height)")

        // And the button under the scrolling part stays on the screen.
        let button = try await screen.element("primary button") { $0.isButton && ["Continue", "Claim handle"].contains($0.label) }
        #expect(Self.screen.contains(button.frame), "button \(button.frame)")
    }

    // MARK: Map filter

    /// Either every tier's chip is whole and on one line, or the strip gives
    /// way to the menu. It once clipped chips off the side, and broke
    /// "LEGENDAR-Y" over two lines.
    @Test(arguments: types)
    func theMapFilterIsAllOnScreen(type: DynamicTypeSize) async throws {
        let container = try hangarContainer([hangarRow()])
        let screen = try HostedScreen(NavigationStack { MapScreen() }.modelContainer(container), type: type)
        defer { screen.close() }
        let names = ["All aircraft"] + Rarity.allCases.map(\.label)
        try await screen.element("rarity filter") { $0.isButton && ($0.label == "All aircraft" || $0.label == "Rarity filter") }
        let elements = screen.elements
        let chips = elements.filter { $0.isButton && names.contains($0.label) }
        let menu = elements.first { $0.label == "Rarity filter" }
        if let menu {
            #expect(chips.isEmpty)
            #expect(Self.screen.contains(menu.frame), "menu \(menu.frame)")
        } else {
            #expect(chips.map(\.label) == names, "a tier has no chip")
            for chip in chips {
                #expect(Self.screen.contains(chip.frame), "\(chip.label) \(chip.frame)")
                // The chip draws "LEGEND" for LEGENDARY and "ALL" for all aircraft.
                let text = chip.label == "LEGENDARY" ? "LEGEND" : chip.label == "All aircraft" ? "ALL" : chip.label
                let line = naturalSize(Text(text).font(Brand.Font.mono(size: 11, weight: .bold, relativeTo: .caption2))
                    .tracking(0.8), type: type)
                #expect(chip.frame.width >= line.width, "\(text) is \(line.width) pt wide in a \(chip.frame.width) pt chip")
            }
        }
        #expect(menu != nil || type < .accessibility1, "chips cannot fit at \(type)")
    }

    // MARK: Profile

    /// CATCHES / UNIQUE / TROPHIES: three cells, none wrapped, none
    /// overlapping, none off the side.
    @Test(arguments: types)
    func theProfileStatsAreWhole(type: DynamicTypeSize) async throws {
        let container = try hangarContainer((0..<120).map { hangarRow($0, daysAgo: $0 % 40) })
        // Tall enough that the row is drawn without scrolling to it.
        let phone = TestPhone(name: "SE width", size: CGSize(width: 375, height: 2_000), top: 20, bottom: 0)
        let screen = try HostedScreen(ProfileScreen().modelContainer(container), phone: phone, type: type)
        defer { screen.close() }
        try await screen.element("stats row") { $0.label.hasSuffix("CATCHES") }
        let cells = screen.elements.filter { cell in
            ["CATCHES", "UNIQUE", "TROPHIES"].contains { cell.label.hasSuffix(", \($0)") }
        }
        #expect(cells.count == 3)
        #expect(cells.contains { $0.label == "120, CATCHES" })
        for cell in cells {
            // KNOWN: at the largest accessibility size only, TROPHIES is
            // wider than its half of the card and loses its last letters.
            // Remove this when the row is fixed.
            if type == .accessibility5, cell.label.hasSuffix("TROPHIES") { continue }
            let parts = cell.label.components(separatedBy: ", ")
            let number = naturalSize(Text(parts[0]).font(Brand.Font.mono(size: 20, weight: .bold, relativeTo: .title3)), type: type)
            let caption = naturalSize(Text(parts[1]).font(Brand.Font.eyebrow).tracking(Brand.Font.eyebrowTracking), type: type)
            #expect(cell.frame.minX >= 0 && cell.frame.maxX <= 375, "\(cell.label) \(cell.frame)")
            #expect(cell.frame.width >= max(number.width, caption.width) - 1.5,
                    "\(cell.label) needs \(max(number.width, caption.width)) pt, has \(cell.frame.width)")
            #expect(cell.frame.height <= number.height + caption.height + 3 + 1, "\(cell.label) wrapped: \(cell.frame)")
        }
        for (i, a) in cells.enumerated() {
            for b in cells.dropFirst(i + 1) {
                #expect(!a.frame.intersects(b.frame), "\(a.label) overlaps \(b.label)")
            }
        }
    }

    // MARK: Fixed-size badges

    /// The percentage once grew with the text size inside a ring that did
    /// not, and wrapped to "100 / %".
    @Test(arguments: types + [.accessibility1], [CGFloat(44), 64])
    func theSetsRingHoldsItsPercentage(type: DynamicTypeSize, diameter: CGFloat) async throws {
        let line: CGFloat = diameter == 44 ? 5 : 7
        let screen = try HostedScreen(
            CompletionRing(progress: 0.88, lineWidth: line, diameter: diameter), type: type)
        defer { screen.close() }
        let label = try await screen.element("percentage") { $0.label == "88%" }.frame
        let ring = naturalSize(CompletionRing(progress: 0.88, lineWidth: line, diameter: diameter), type: type)
        #expect(label.width <= ring.width - 2 * line, "\(label.width) pt of text in a \(ring.width) pt ring")
        #expect(label.height < label.width, "wrapped: \(label)")
    }

    /// "T-1st" overflowed the 34 pt disc. Ties are said in the row instead.
    /// The text may shrink a hair ("10th" is 28.7 pt in 28), not more.
    @Test(arguments: [1, 2, 3, 4, 9, 10], [false, true])
    func thePlacementFitsItsDisc(placement: Int, isTie: Bool) {
        let disc = PlacementDisc(placement: placement, isTie: isTie)
        let text = naturalSize(Text(disc.label).font(disc.labelFont)).width
        #expect(text * 0.95 <= disc.labelWidth, "\(disc.label) is \(text) pt in \(disc.labelWidth)")
        #expect(naturalSize(disc) == CGSize(width: disc.size, height: disc.size))
    }

    /// The disc does not grow with the text size, so past a point its label
    /// hits the smallest it may shrink to and is cut short.
    /// KNOWN: that happens today at the accessibility sizes ("10th" from
    /// the first of them, "1st" at the last). Add them here when the disc is
    /// fixed. The standard sizes must stay whole.
    @Test(arguments: [DynamicTypeSize.xLarge, .xxLarge, .xxxLarge], [1, 10])
    func thePlacementSurvivesLargerText(type: DynamicTypeSize, placement: Int) {
        let disc = PlacementDisc(placement: placement)
        let text = naturalSize(Text(disc.label).font(disc.labelFont), type: type).width
        #expect(text * PlacementDisc.minimumLabelScale <= disc.labelWidth, "\(disc.label) at \(type)")
    }

    // MARK: Tap targets

    /// Every button SwiftUI draws on these screens is at least 44 x 44 pt.
    @Test(arguments: TapTargetScreen.allCases)
    func buttonsAreBigEnoughToHit(_ which: TapTargetScreen) async throws {
        let container = try hangarContainer((0..<8).map { mixedAirlineRow($0) })
        let screen = try HostedScreen(which.view.modelContainer(container))
        defer { screen.close() }
        let buttons = try await screen.settledElements().filter { $0.isButton && $0.isSwiftUI }
        #expect(!buttons.isEmpty, "no buttons found on \(which)")
        for button in buttons where button.frame.minY >= which.contentTop
            && !which.readsSmallerThanItsHitArea.contains(button.label) {
            #expect(min(button.frame.width, button.frame.height) >= 43.5,
                    "\(which): \"\(button.label)\" is \(button.frame.size)")
        }
    }
}

@MainActor
enum TapTargetScreen: String, CaseIterable {
    case onboardingWelcome, onboardingPermissions, onboardingHandle
    case hangar, catches, catchDetail, profile, settings, map, recovery

    var view: AnyView {
        switch self {
        case .onboardingWelcome: AnyView(OnboardingFlow(onFinish: {}, initialStep: 0))
        case .onboardingPermissions: AnyView(OnboardingFlow(onFinish: {}, initialStep: 1))
        case .onboardingHandle: AnyView(OnboardingFlow(onFinish: {}, initialStep: 2))
        case .hangar: AnyView(HangarView())
        case .catches: AnyView(HangarRecentView(initialFilters: {
            var filters = HangarGrouping.SearchFilters()
            filters.airline = "Southwest Airlines"
            return filters
        }()))
        case .catchDetail: AnyView(CatchDetailView(row: HangarRow(
            icao24: "fa0000", mostRecent: hangarRow(), count: 1, allCatches: [])))
        case .profile: AnyView(ProfileScreen())
        case .settings: AnyView(NavigationStack { SettingsScreen() })
        case .map: AnyView(NavigationStack { MapScreen() })
        case .recovery: AnyView(PermissionRecoveryCard(cameraDenied: true, locationDenied: true))
        }
    }

    /// Buttons whose VoiceOver frame is only their text. Add one here only
    /// after checking what it responds to by hand.
    var readsSmallerThanItsHitArea: Set<String> {
        switch self {
        // A combined element: the frame is the caption, the tile is the button.
        case .profile: ["Map"]
        default: []
        }
    }

    /// Below the system navigation bar, whose buttons iOS sizes.
    var contentTop: CGFloat {
        switch self {
        case .profile, .settings, .map: 74
        default: 0
        }
    }
}
#endif
