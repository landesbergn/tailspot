//
//  ScreenContentTests.swift
//  TailspotTests
//
//  What a screen says and does, read off the live screen: the permissions
//  onboarding promises, the points and route on a catch, where a tap goes,
//  and how much work one render does.
//

#if DEBUG
import AVFoundation
import CoreLocation
import SwiftUI
import SwiftData
import Testing
import UIKit
@testable import Tailspot

@MainActor
@Suite("What screens show", .serialized)
struct ScreenContentTests {

    // MARK: Permissions

    /// The step lists exactly the prompts that follow it, and iOS can show
    /// each of them. It once listed motion, which has no prompt.
    @Test func onboardingListsThePermissionsItAsksFor() async throws {
        let all = OnboardingPermission.allCases
        for permission in all {
            let sentence = Bundle.main.object(forInfoDictionaryKey: permission.usageDescriptionKey) as? String
            #expect(sentence?.isEmpty == false, "iOS shows no prompt without \(permission.usageDescriptionKey)")
        }
        let screen = try HostedScreen(OnboardingFlow(onFinish: {}, initialStep: 1))
        defer { screen.close() }
        let count = try #require(["One", "Two", "Three", "Four"][safe: all.count - 1])
        try await screen.element("heading that counts them") { $0.label.hasPrefix("\(count) permission") }
        let rows = screen.elements.filter { !$0.isButton && !$0.label.hasPrefix(count) }.map(\.label)
        #expect(rows == all.map { "\($0.title), \($0.reason)" })
    }

    /// A blocked permission shows the way to Settings. An unanswered one
    /// does not: the prompt may still come.
    @Test func deniedAndRestrictedBothNeedSettings() {
        #expect(PermissionDenial.isDenied(AVAuthorizationStatus.denied))
        #expect(PermissionDenial.isDenied(AVAuthorizationStatus.restricted))
        #expect(!PermissionDenial.isDenied(AVAuthorizationStatus.notDetermined))
        #expect(!PermissionDenial.isDenied(AVAuthorizationStatus.authorized))
        #expect(PermissionDenial.isDenied(CLAuthorizationStatus.denied))
        #expect(PermissionDenial.isDenied(CLAuthorizationStatus.restricted))
        #expect(!PermissionDenial.isDenied(CLAuthorizationStatus.notDetermined))
        #expect(!PermissionDenial.isDenied(CLAuthorizationStatus.authorizedWhenInUse))
        #expect(!PermissionDenial.isDenied(CLAuthorizationStatus.authorizedAlways))
    }

    /// The card names what is off and offers the one tap that fixes it.
    @Test(arguments: [(true, false), (false, true), (true, true)])
    func theRecoveryCardNamesWhatIsOff(camera: Bool, location: Bool) async throws {
        let screen = try HostedScreen(PermissionRecoveryCard(cameraDenied: camera, locationDenied: location))
        defer { screen.close() }
        try await screen.element("Open Settings") { $0.isButton && $0.label == "Open Settings" }
        let copy = screen.elements.map(\.label).joined(separator: " ").lowercased()
        #expect(copy.contains("camera") == camera)
        #expect(copy.contains("location") == location)
    }

    // MARK: A catch reads the same everywhere

    /// The list row says the total the reveal celebrated, not the tier's
    /// base points ("+875" on the reveal, "500 PTS" in the list).
    @Test func theCatchesListShowsTheFullTotal() async throws {
        let row = hangarRow()
        let container = try hangarContainer([row])
        let ledger = row.pointsLedger(localFirstOfType: true)
        try #require(ledger.bonus > 0, "the first of a type earns a bonus")
        let screen = try HostedScreen(NavigationStack { HangarRecentView() }.modelContainer(container))
        defer { screen.close() }
        let card = try await screen.element("catch row") { $0.label.hasPrefix("SWA1187") }
        #expect(card.label.hasSuffix("\(ledger.total) points, \(ledger.base ?? 0) base plus \(ledger.bonus) bonus"),
                "\(card.label)")
    }

    /// The reveal (built with the live observation) and the Hangar detail
    /// (built without) name one catch the same way.
    @Test func theLiveObservationNeverRenamesTheCatch() {
        let row = hangarRow()
        // No operator recorded: both must fall back to the callsign's airline.
        row.operatorName = nil
        let live = ObservedAircraft(
            aircraft: Aircraft(icao24: row.icao24, callsign: "XXX9", originCountry: "",
                               longitude: -122, latitude: 38, altitudeMeters: 1_234, velocityMps: 99,
                               trackDeg: nil, onGround: false, positionTimestamp: nil,
                               typecode: "A320", registration: "N0",
                               originIcao: "KSFO", destIcao: "RJTT", originIata: "SFO", destIata: "HND"),
            bearingDeg: 0, elevationDeg: 30, groundDistanceMeters: 5_000, slantDistanceMeters: 4_321)
        func card(_ observed: ObservedAircraft?) -> CardPlane {
            CardPlane.settled(row, photoURL: nil, photoFocus: nil, rarity: row.resolvedRarity,
                              type: row.resolvedType, isFirstOfType: false, observed: observed)
        }
        let reveal = card(live), detail = card(nil)
        #expect(reveal.callsign == detail.callsign)
        #expect(reveal.model == detail.model)
        #expect(reveal.carrier == detail.carrier)
        #expect(detail.carrier == "Southwest Airlines")
        #expect(reveal.registration == detail.registration)
        #expect(reveal.rarity == detail.rarity && reveal.type == detail.type)
        #expect(reveal.notable == detail.notable)
        // What the observation is for.
        #expect(reveal.altText == CardPlane.altText(fromMeters: 1_234))
        #expect(reveal.speedText == CardPlane.speedText(fromMps: 99))
        #expect(reveal.distText == CardPlane.distText(fromMeters: 4_321))
        #expect(reveal.originIcao == "SFO" && reveal.destIcao == "HND")
        #expect(detail.originIcao == "OAK" && detail.destIcao == "DEN")
    }

    /// A redesign once left the route off the detail screen.
    @Test func theCatchDetailShowsTheRoute() async throws {
        let row = hangarRow()
        let container = try hangarContainer([row])
        let screen = try HostedScreen(
            CatchDetailView(row: HangarRow(icao24: row.icao24, mostRecent: row, count: 1, allCatches: [row]))
                .modelContainer(container), phone: .iPhone16)
        defer { screen.close() }
        try await screen.element("callsign") { $0.label.contains("SWA1187") }
        let copy = screen.elements.map(\.label).joined(separator: "\n")
        #expect(copy.contains("OAK") && copy.contains("DEN"), "\(copy)")
    }

    // MARK: Taps land

    /// A `navigationDestination` inside the Hangar's paged TabView never
    /// registers, and tapping a set did nothing.
    @Test func tappingASetOpensIt() async throws {
        let container = try hangarContainer([hangarRow()])
        let screen = try HostedScreen(HangarView().modelContainer(container), phone: .iPhone16)
        defer { screen.close() }
        let set = try await screen.element("Boeing 737 set") { $0.isButton && $0.label.hasPrefix("Boeing 737,") }
        #expect(set.object.accessibilityActivate())
        try await screen.element("the set's model list") { $0.label == "MODELS" }
    }

    /// The search field's filter button and the filter tags sit outside the
    /// list, so a tap on one can't open the card underneath.
    @Test func filterControlsAreNotInsideTheScrollingList() async throws {
        let container = try hangarContainer((0..<8).map { mixedAirlineRow($0) })
        var filters = HangarGrouping.SearchFilters()
        filters.airline = "Southwest Airlines"
        let screen = try HostedScreen(
            NavigationStack { HangarRecentView(initialFilters: filters) }.modelContainer(container))
        defer { screen.close() }
        let tag = try await screen.element("filter tag") { $0.label == "Southwest Airlines filter" }
        let button = try await screen.element("filter button") { $0.label == "Filter catches" }
        try await screen.element("catch row") { $0.label.hasPrefix("SWA118") }
        for control in [tag, button] {
            let centre = CGPoint(x: control.frame.midX, y: control.frame.midY)
            var hit = screen.view.hitTest(screen.view.convert(centre, from: nil), with: nil)
            while let view = hit {
                #expect(!(view is UIScrollView), "\(control.label) is inside a scroll view")
                hit = view.superview
            }
        }
    }

    // MARK: Work per render

    /// One pass over the Hangar for the first render and none for a
    /// re-render. The screen once made a pass per trophy, per render, and
    /// froze as it opened. No awaits, so no other suite's passes are counted.
    @Test func profileReadsTheHangarOnce() throws {
        let container = try hangarContainer((0..<20).map { hangarRow($0, daysAgo: $0) })
        func passes() -> Int { Trophies.mainThreadInputsPasses + ProfileStats.passes }
        let before = passes()
        let screen = try HostedScreen(ProfileScreen().modelContainer(container))
        defer { screen.close() }
        let first = passes()
        #expect(first - before <= 2, "\(first - before) whole-Hangar passes to open Profile")
        #expect(ProfileStats.passes > 0, "the screen was drawn")
        // The screen reads the text size, so this re-runs its body.
        for type in [DynamicTypeSize.xLarge, .accessibility2, .large] {
            screen.host.rootView = AnyView(ProfileScreen().modelContainer(container).dynamicTypeSize(type))
            screen.layout()
        }
        #expect(passes() == first, "a re-render read the Hangar again")
    }

    /// Scrolling draws new rows without going back to the Hangar for each.
    /// The Catches list once read its grouped rows from inside the row
    /// closure, which re-hashed every catch for every row scrolled in.
    @Test func scrollingTheCatchesListReadsNoHangar() async throws {
        let container = try hangarContainer((0..<60).map { hangarRow($0, callsign: "SWA\(1000 + $0)", daysAgo: $0) })
        let screen = try HostedScreen(NavigationStack { HangarRecentView() }.modelContainer(container))
        defer { screen.close() }
        try await screen.element("first row") { $0.label.hasPrefix("SWA1000") }
        let list = try #require(HostedScreen.descendants(of: screen.view)
            .compactMap { $0 as? UIScrollView }.first { $0.contentSize.height > $0.bounds.height })
        // From here to the end nothing awaits, so the count is this list's.
        let before = HangarDerivedReads.count
        for page in 1...4 {
            list.contentOffset.y = CGFloat(page) * 400
            screen.layout()
        }
        #expect(screen.elements.contains { $0.label.hasPrefix("SWA1018") }, "the list scrolled to new rows")
        #expect(HangarDerivedReads.count - before <= 4, "\(HangarDerivedReads.count - before) reads for 4 scroll steps")
    }

    // MARK: Dark, always

    /// The app locks its window to dark. The simulator is set to light in CI,
    /// so without the lock this reads light.
    @Test func theAppWindowIsLockedToDark() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // The app's own window, not one a test opened.
        let window = try #require(scene.windows.first { $0.overrideUserInterfaceStyle == .unspecified })
        #expect(window.traitCollection.userInterfaceStyle == .dark)
    }

    /// The brand palette is dark on every phone. A List that keeps the
    /// system's background turns white on a phone set to light, and the
    /// light text on it disappears.
    @Test(arguments: ListScreen.allCases)
    func listsKeepTheBrandBackgroundInLightMode(_ which: ListScreen) async throws {
        let container = try hangarContainer([hangarRow()])
        let screen = try HostedScreen(which.view.modelContainer(container), style: .light)
        defer { screen.close() }
        _ = try await screen.settledElements()
        let bounds = screen.view.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            screen.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        // Under the navigation bar, which is the system's.
        let share = image.shareOfPixels(from: 120) { r, g, b in min(r, g, b) > 200 }
        #expect(share < 0.1, "\(Int(share * 100))% of \(which) is near-white")
    }
}

@MainActor
enum ListScreen: String, CaseIterable {
    case settings, leaderboard, rarityGuide, setDetail

    var view: AnyView {
        switch self {
        case .settings: AnyView(NavigationStack { SettingsScreen() })
        case .leaderboard: AnyView(NavigationStack {
            LeaderboardScreen(_debugEntries: (1...12).map {
                LeaderboardEntry(rank: $0, handle: "spotter\($0)", points: 900 - $0, catches: 9)
            }, me: MyStanding(rank: 2, points: 898))
        })
        case .rarityGuide: AnyView(NavigationStack { RarityReferenceScreen() })
        case .setDetail: AnyView(NavigationStack { SetDetailScreen(set: CardSets.families[0]) })
        }
    }
}

extension UIImage {
    /// The share of pixels below `top` (points) that match.
    func shareOfPixels(from top: Int = 0, where matches: (Int, Int, Int) -> Bool) -> Double {
        guard let cg = cgImage else { return 0 }
        let width = cg.width, height = cg.height, first = Int(CGFloat(top) * scale)
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var hits = 0
        for pixel in (first * width)..<(height * width) {
            let i = pixel * 4
            if matches(Int(data[i]), Int(data[i + 1]), Int(data[i + 2])) { hits += 1 }
        }
        return Double(hits) / Double(max(1, (height - first) * width))
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
#endif
