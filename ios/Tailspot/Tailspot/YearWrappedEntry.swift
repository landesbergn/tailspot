//
//  YearWrappedEntry.swift
//  Tailspot
//
//  The ways in to Tailspot Wrapped, and its analytics.
//
//  Season: 15 December to 31 January. In December it covers the year that is
//  ending (and keeps counting until midnight on the 31st); in January, the
//  year that just ended.
//
//  Four ways in, because the version with one small banner in the Hangar was
//  easy to miss (Noah, 2026-12-23 and 24):
//   - it opens by itself, once, the first time the app is launched in season;
//   - a banner at the top of the camera, all season until it is closed;
//   - a large tile at the top of the Hangar, smaller once it has been seen;
//   - the same tile on Profile.
//

import SwiftUI
import SwiftData

nonisolated enum YearWrappedSeason {
    /// Each holds the year it is about, so next December starts afresh.
    static let openedKey = "tailspot.yearWrapped.opened"
    static let autoOpenedKey = "tailspot.yearWrapped.autoOpened"
    static let hiddenKey = "tailspot.yearWrapped.tileHidden"
    static let bannerClosedKey = "tailspot.yearWrapped.bannerClosed"
    static let shownKey = "tailspot.yearWrapped.tileShown"
    private static func choiceKey(_ year: Int) -> String { "tailspot.yearWrapped.catchOfYear.\(year)" }

    /// The year Wrapped is about on this day, or nil out of season.
    static func year(todayKey: String) -> Int? {
        let p = todayKey.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        if p[1] == 12, p[2] >= 15 { return p[0] }
        if p[1] == 1 { return p[0] - 1 }
        return nil
    }

    static func year(now: Date = Date(), timeZone: TimeZone = .current) -> Int? {
        year(todayKey: Streaks.dayKey(for: now, timeZone: timeZone))
    }

    /// Past the first page: opening it and closing it at once doesn't count.
    static func markOpened(_ year: Int, _ store: UserDefaults = .standard) { store.set(String(year), forKey: openedKey) }

    static func saveChoice(_ plane: String, year: Int, _ store: UserDefaults = .standard) {
        store.set(plane, forKey: choiceKey(year))
    }
    static func choice(year: Int, _ store: UserDefaults = .standard) -> String? { store.string(forKey: choiceKey(year)) }
}

// MARK: - Analytics

enum YearWrappedTelemetry {
    /// App Store campaign on the shared link, so App Store Connect counts
    /// the installs it brings.
    static let campaign = "Tailspot Wrapped"

    static func properties(_ w: YearWrapped) -> [String: AnalyticsValue] {
        [
            "year": .int(w.year),
            "plane_count": .int(w.planeCount),
            "days_out": .int(w.daysOut),
            "page_count": .int(w.pages.count),
        ]
    }

    private static func fire(_ event: String, _ w: YearWrapped, _ extra: [String: AnalyticsValue] = [:]) {
        Analytics.capture(event, properties(w).merging(extra) { _, new in new })
    }

    static func shown(_ w: YearWrapped) { fire("year_wrapped_shown", w) }
    static func dismissed(_ w: YearWrapped) { fire("year_wrapped_dismissed", w) }
    static func bannerClosed(year: Int) { Analytics.capture("year_wrapped_banner_closed", ["year": .int(year)]) }
    /// `via`: launch, camera, hangar or profile.
    static func opened(_ w: YearWrapped, via: String) { fire("year_wrapped_opened", w, ["via": .string(via)]) }
    static func finished(_ w: YearWrapped, via: String) { fire("year_wrapped_finished", w, ["via": .string(via)]) }
    /// `reason`: the seal of the suggestion taken, or "all".
    static func chose(_ w: YearWrapped, reason: String) { fire("year_wrapped_catch_chosen", w, ["reason": .string(reason)]) }
    /// `page`: result (the catch of the year) or end (the year's card).
    static func shareTapped(_ w: YearWrapped, page: YearWrapped.Page) {
        fire("year_wrapped_share_tapped", w, ["page": .string(page.rawValue)])
    }
    static func shared(_ w: YearWrapped, page: YearWrapped.Page, method: String) {
        fire("year_wrapped_shared", w, ["page": .string(page.rawValue), "method": .string(method)])
    }

    /// How far people get, and for how long.
    static func closed(_ w: YearWrapped, via: String, furthest: Int, seconds: Double) {
        let pages = w.pages
        fire("year_wrapped_closed", w, [
            "via": .string(via),
            "furthest_page": .string(pages[min(furthest, pages.count - 1)].rawValue),
            "seconds": .int(Int(seconds)),
        ])
    }
}

// MARK: - Tile

/// The Hangar and Profile tile: the runway the story opens on, seen from
/// above, with the year painted on it.
struct YearWrappedTile: View {
    let year: Int
    /// Big until the story has been seen.
    let large: Bool
    let onOpen: () -> Void
    /// nil leaves the X out (Profile).
    var onHide: (() -> Void)?

    private var height: CGFloat { large ? 156 : 76 }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: large ? 7 : 1) {
                    if large {
                        VStack(alignment: .leading, spacing: -9) {
                            Text("Tailspot")
                            Text("Wrapped")
                        }
                        .font(WrappedFont.display(33).font)
                        .foregroundStyle(.white)
                    } else {
                        Text("Tailspot Wrapped")
                            .font(WrappedFont.display(21).font)
                            .foregroundStyle(.white)
                    }
                    if large {
                        Text("See your \(String(year))")
                            .font(WrappedFont.label(16).font)
                            .foregroundStyle(WrappedInk.black.color())
                            .padding(.horizontal, 14)
                            .frame(height: 33)
                            .background(WrappedInk.yellow.color(), in: .rect(cornerRadius: Brand.Radius.chip))
                    } else {
                        Text("See your \(String(year))")
                            .font(WrappedFont.label(15).font)
                            .foregroundStyle(WrappedInk.yellow.color())
                    }
                }
                .padding(.leading, 20)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
                .background { art }
                .clipShape(.rect(cornerRadius: Brand.Radius.card))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tailspot Wrapped. See your \(String(year)).")
            .accessibilityAddTraits(.isButton)
            if let onHide {
                Button(action: onHide) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(WrappedInk.black.color(0.6), in: .circle)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Tailspot Wrapped")
            }
        }
    }

    private var art: some View {
        Canvas { context, size in
            let pen = WrappedPen(context, size: size, artboard: size)
            let w = size.width, h = size.height, grass = h * 0.07
            pen.rect(0, 0, w, h, WrappedInk(0x5A8C42))
            pen.rect(0, grass, w, h - grass * 2, WrappedInk(0x3B3E43))
            for y in [grass + 4, h - grass - 6.5] { pen.rect(0, y, w, 2.5, .paint) }
            // Tyre marks, threshold bars and the year, all lying on their side.
            for i in 0..<9 {
                let k = Double(i)
                pen.rect(M.scatter(k) * w, h * (0.3 + M.scatter(k + 5) * 0.4), 90 + M.scatter(k + 9) * 120, 3, WrappedInk(0x141518), 0.25)
            }
            let edge = w - (onHide == nil ? 14 : 48), bars = h - grass * 2 - 28
            for i in 0..<8 {
                let slot = bars / 8
                pen.rect(edge - 26, grass + 14 + Double(i) * slot + slot * 0.18, 26, slot * 0.64, .paint)
            }
            pen.save()
            pen.move(edge - 26 - h * 0.35, h / 2)
            pen.turn(-.pi / 2)
            pen.digits(String(year), 0, 0, bars, h * 0.5)
            pen.restore()
        }
        .accessibilityHidden(true)
    }
    private typealias M = WrappedMotion
}

// MARK: - Camera banner

/// A strip of runway at the top of the camera, beside the account button. It
/// stays all season, seen or not, until its X is tapped; the Hangar's tile
/// is still there after that.
struct YearWrappedBanner: View {
    /// False while something is over the sky or a catch is under way.
    let clear: Bool
    /// Changes with each catch, so the banner appears on the one that makes
    /// a story.
    let catchCount: Int
    /// The camera's own cover presents it (YearWrappedOpener).
    @Binding var opened: YearWrappedOpener.Opened?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(YearWrappedSeason.bannerClosedKey) private var closed = ""
    @State private var year: Int?
    @State private var loading = false
    /// `clear` as it is now: a task keeps the value it started with.
    @State private var clearNow = false

    private struct Check: Equatable { let count: Int; let phase: ScenePhase }

    var body: some View {
        // Always there, so the check below runs while nothing shows.
        ZStack {
            if let year, closed != String(year) {
                Strip(year: year, loading: loading, onOpen: { open(year) }) {
                    YearWrappedTelemetry.bannerClosed(year: year)
                    withAnimation(.snappy) { closed = String(year) }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onChange(of: clear, initial: true) { clearNow = clear }
        .task(id: Check(count: catchCount, phase: scenePhase)) {
            guard scenePhase == .active else { return }
            let due = YearWrappedSeason.year().flatMap { Self.enough(in: $0, modelContext) ? $0 : nil }
            if due != year { withAnimation(.snappy) { year = due } }
        }
    }

    /// Counts in the store: this is asked again after every catch, and the
    /// whole year is only worked out once the banner is tapped.
    static func enough(in year: Int, _ context: ModelContext) -> Bool {
        let cal = Calendar(identifier: .gregorian)
        guard let from = cal.date(from: DateComponents(year: year)),
              let to = cal.date(from: DateComponents(year: year + 1)) else { return false }
        let rows = FetchDescriptor<Catch>(predicate: #Predicate { $0.caughtAt >= from && $0.caughtAt < to })
        return ((try? context.fetchCount(rows)) ?? 0) >= YearWrappedOpener.fewestPlanes
    }

    private func open(_ year: Int) {
        guard clear, !loading, opened == nil else { return }
        loading = true
        Task {
            defer { loading = false }
            guard let built = await YearWrapped.load(year: year, in: modelContext.container), clearNow, opened == nil else { return }
            UserDefaults.standard.set(String(year), forKey: YearWrappedSeason.autoOpenedKey)
            YearWrappedTelemetry.opened(built, via: "camera")
            opened = .init(wrapped: built, via: "camera")
        }
    }

    struct Strip: View {
        let year: Int
        var loading = false
        let onOpen: () -> Void
        let onClose: () -> Void

        var body: some View {
            HStack(spacing: 0) {
                Button(action: onOpen) {
                    HStack(spacing: 11) {
                        // The runway's threshold bars.
                        HStack(spacing: 3) {
                            ForEach(0..<4, id: \.self) { _ in Rectangle().fill(WrappedInk.paint.color()).frame(width: 4, height: 20) }
                        }
                        .opacity(loading ? 0 : 1)
                        .overlay { if loading { ProgressView().tint(.white) } }
                        Text("See your \(Text("\(String(year)) Wrapped").foregroundStyle(WrappedInk.yellow.color()))")
                            .foregroundStyle(.white)
                            .font(WrappedFont.display(20).font)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 14)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("See your \(String(year)) Tailspot Wrapped")
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close the Wrapped banner")
            }
            .frame(height: 44)
            .background(WrappedInk(0x26282C).color(), in: .rect(cornerRadius: Brand.Radius.row))
            .overlay { RoundedRectangle(cornerRadius: Brand.Radius.row).strokeBorder(.white.opacity(0.22), lineWidth: 1) }
        }
    }
}

// MARK: - Opens by itself, once

/// A zero-size view in one of ContentView's overlay slots (its body is at the
/// type-checker's budget, like `WeeklyRecapRouter`). The first time the app
/// is on screen in season with nothing else up, it opens Wrapped.
struct YearWrappedOpener: View {
    /// False while a sheet, card, prompt or link is up. If that is so when
    /// the year is ready, it waits for the next launch or return.
    let clear: Bool
    /// True while the story covers the camera.
    @Binding var covering: Bool

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var clearNow = false
    /// What the cover shows. The cover is presented by this value, not by a
    /// flag beside it: with a flag, the first cover is built before the year
    /// is set and comes up black with no way out.
    /// ContentView holds it so a tapped invite or recap notification can
    /// close it first.
    @Binding var opened: Opened?
    /// True at launch and after each trip to the background. Coming back
    /// from Control Center is not a launch, and may be mid-aim.
    @State private var fresh = true

    struct Opened: Identifiable {
        let id = UUID()
        let wrapped: YearWrapped
        var via = "launch"
    }

    static let fewestPlanes = 3

    static func isDue(year: Int?, _ store: UserDefaults = .standard) -> Bool {
        guard let year else { return false }
        let done = String(year)
        return store.string(forKey: YearWrappedSeason.autoOpenedKey) != done
            && store.string(forKey: YearWrappedSeason.openedKey) != done
            && store.string(forKey: YearWrappedSeason.hiddenKey) != done
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: clear, initial: true) { clearNow = clear }
            .onChange(of: scenePhase) { if scenePhase == .background { fresh = true } }
            .task(id: scenePhase) { if scenePhase == .active, fresh { await open() } }
            .fullScreenCover(item: $opened, onDismiss: { covering = false }) { it in
                YearWrappedView(wrapped: it.wrapped, via: it.via) {
                    covering = false
                    opened = nil
                }
                // Only once the cover hides it, or the sky would freeze
                // behind the cover sliding up.
                .task {
                    try? await Task.sleep(for: .seconds(0.7))
                    if !Task.isCancelled, opened != nil { covering = true }
                }
            }
    }

    private func open() async {
        guard opened == nil, let year = YearWrappedSeason.year(), Self.isDue(year: year) else { return }
        // Lets the camera and the first planes appear, so the app is
        // recognisably itself before something covers it.
        try? await Task.sleep(for: .seconds(1.5))
        guard !Task.isCancelled else { return }
        fresh = false
        guard clearNow else { return }
        let built = await YearWrapped.load(year: year, in: modelContext.container)
        guard !Task.isCancelled, clearNow, Self.isDue(year: year),
              let built, built.planeCount >= Self.fewestPlanes else { return }
        UserDefaults.standard.set(String(year), forKey: YearWrappedSeason.autoOpenedKey)
        YearWrappedTelemetry.opened(built, via: "launch")
        opened = Opened(wrapped: built)
    }
}

// MARK: - Sample year (Debug)

#if DEBUG
/// A made-up year for the Simulator and the snapshot tests, which have no
/// camera to catch with. `-tailspotWrapped` opens the story on it at launch;
/// `-tailspotWrappedPlanes 3` sets how many planes it has.
enum YearWrappedSample {
    static let launchArgument = "-tailspotWrapped"
    static var hasPlanesArgument: Bool {
        ProcessInfo.processInfo.arguments.contains("-tailspotWrappedPlanes")
    }

    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains(launchArgument) }

    static var requestedPlanes: Int {
        let n = UserDefaults.standard.integer(forKey: "tailspotWrappedPlanes")
        return n > 0 ? n : 312
    }

    private struct RNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static let types: [(String, Double)] = [
        ("B738", 30), ("A21N", 12), ("B739", 12), ("A320", 10), ("E75L", 10), ("B38M", 8), ("A321", 7),
        ("B77W", 5), ("B789", 5), ("A359", 3), ("C172", 6), ("SR22", 3), ("PC12", 2), ("GLF6", 1.6),
        ("GLEX", 1.4), ("B744", 0.9), ("A388", 0.9), ("C17", 0.7), ("B06", 0.8), ("DC10", 0.3), ("B52", 0.15),
    ]
    private static let far = ["KSEA", "KLAX", "KDEN", "KORD", "KJFK", "KBOS", "PHNL", "EGLL", "EDDF", "RJTT",
                              "VHHH", "WSSS", "NZAA", "MMMX", "CYVR", "KPHX", "KLAS", "KATL", "KIAH", "RKSI"]

    /// `planes` airframes caught in 2026 from the East Bay, mostly on days
    /// out, with repeats, photos absent, and a pose for most of them.
    static func rows(planes: Int, photo: String? = nil, focus: CGPoint? = nil) -> [Catch] {
        var rng = RNG(state: 0x5EED)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let total = types.reduce(0) { $0 + $1.1 }
        let outings = max(1, Int(Double(planes).squareRoot() * 2.6))
        var days: [(Int, Int)] = []
        for _ in 0..<outings {
            // Busier toward autumn, the way a new hobby grows.
            let m = min(12, max(3, Int(pow(Double.random(in: 0...1, using: &rng), 0.6) * 10) + 3))
            days.append((m, Int.random(in: 1...(m == 12 ? 20 : 28), using: &rng)))
        }
        var out: [Catch] = []
        for i in 0..<planes {
            var pick = Double.random(in: 0..<total, using: &rng)
            var type = types[0].0
            for (t, w) in types { if pick < w { type = t; break }; pick -= w }
            if i == planes / 2 { type = "B52" }
            let (m, d) = days[min(days.count - 1, Int(pow(Double.random(in: 0..<1, using: &rng), 1.7) * Double(days.count)))]
            var hour = 16.6 + Double.random(in: -1...1, using: &rng) * Double.random(in: 0...9, using: &rng)
            if hour > 21 { hour -= 7 }
            let when = cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: Int(hour),
                                                     minute: Int(hour.truncatingRemainder(dividingBy: 1) * 60)))!
            let light = ["C172", "SR22", "B06"].contains(type)
            let alt = light ? Double.random(in: 300...1500, using: &rng)
                : (Bool.random(using: &rng) ? Double.random(in: 600...4500, using: &rng) : Double.random(in: 8800...12600, using: &rng))
            let ground = alt * Double.random(in: 0.5...5, using: &rng) * (light ? 1 : 0.8)
            let away = far[Int(pow(Double.random(in: 0..<1, using: &rng), 1.4) * Double(far.count))]
            let inbound = Bool.random(using: &rng)
            let airlines = ["UAL", "SWA", "ASA", "DAL", "JBU", "AAL", "SKW"]
            let routed = !light && type != "B52" && type != "C17"
            func catchRow(at when: Date) -> Catch {
                let star = type == "B52"
                let far = ["Santa Cruz", "San Francisco", "Oakland", "Half Moon Bay", "Napa", "Sausalito", "Monterey", "Reno", "Truckee"]
                let out = Double.random(in: 0..<1, using: &rng)
                let c = Catch(
                    icao24: String(format: "a%05x", 0x1000 + i * 37),
                    callsign: routed ? "\(airlines[i % airlines.count])\(100 + i % 900)" : nil, model: nil, manufacturer: nil,
                    photoFilename: star ? photo : nil, caughtAt: when,
                    observerLat: 37.87, observerLon: -122.27,
                    slantDistanceMeters: min(74_000, (alt * alt + ground * ground).squareRoot()),
                    registration: "N\(100 + i * 7)\(["UA", "SW", "TS", "QS"][i % 4])", typecode: type,
                    altitudeMeters: alt, velocityMps: light ? 55 : 110 + alt / 90,
                    originIcao: routed ? (inbound ? away : "KSFO") : nil,
                    destIcao: routed ? (inbound ? "KSFO" : away) : nil,
                    placeName: "\(out < 0.55 ? "Berkeley" : far[Int(pow((out - 0.55) / 0.45, 1.6) * Double(far.count))]), CA",
                    photoFocusX: star ? focus.map { Double($0.x) } : nil,
                    photoFocusY: star ? focus.map { Double($0.y) } : nil)
                c.caughtDayKey = Streaks.dayKey(for: when, timeZone: cal.timeZone)
                return c
            }
            out.append(catchRow(at: when))
            if i == 5 {   // one familiar tail
                for (mm, dd) in [(5, 3), (6, 14), (8, 2), (9, 21), (11, 8), (12, 4)] {
                    out.append(catchRow(at: cal.date(from: DateComponents(year: 2026, month: mm, day: dd, hour: 17))!))
                }
            }
        }
        return out
    }

    static func year(planes: Int, photo: String? = nil, focus: CGPoint? = nil) -> YearWrapped {
        YearWrapped.build(year: 2026, rows: rows(planes: planes, photo: photo, focus: focus),
                          timeZone: TimeZone(identifier: "America/Los_Angeles")!)!
    }

    /// The story over a throwaway Hangar holding the sample, so its cards and
    /// "choose from all" work like the real thing.
    struct Host: View {
        @State private var container: ModelContainer?
        @State private var wrapped: YearWrapped?

        var body: some View {
            ZStack {
                if let container, let wrapped {
                    YearWrappedView(wrapped: wrapped) { self.wrapped = nil }
                        .modelContainer(container)
                }
            }
            .task {
                guard let made = try? ModelContainer(for: Catch.self, configurations: .init(isStoredInMemoryOnly: true)) else { return }
                for row in rows(planes: requestedPlanes) { made.mainContext.insert(row) }
                try? made.mainContext.save()
                container = made
                wrapped = await YearWrapped.load(year: 2026, in: made)
            }
        }
    }
}
#endif
