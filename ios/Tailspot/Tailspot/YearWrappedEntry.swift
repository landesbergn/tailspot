//
//  YearWrappedEntry.swift
//  Tailspot
//
//  The way in to Tailspot Wrapped: when it's in season, the banner above the
//  Hangar's switcher, the card on Profile, and the analytics.
//
//  Season: 15 December to 31 January. In December it covers the year that is
//  ending (and keeps counting until midnight on the 31st); in January, the
//  year that just ended. The Hangar banner goes away once Wrapped has been
//  opened or closed; the Profile card stays all season.
//

import SwiftUI
import SwiftData

nonisolated enum YearWrappedSeason {
    /// "2026" once the user has opened or closed that year's banner.
    static let bannerDoneKey = "tailspot.yearWrapped.bannerDone"
    /// "2026" once `year_wrapped_shown` was sent for it.
    static let shownKey = "tailspot.yearWrapped.shown"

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
    static func opened(_ w: YearWrapped, via: String) { fire("year_wrapped_opened", w, ["via": .string(via)]) }
    static func finished(_ w: YearWrapped, via: String) { fire("year_wrapped_finished", w, ["via": .string(via)]) }
    static func shareTapped(_ w: YearWrapped) { fire("year_wrapped_share_tapped", w) }
    static func shared(_ w: YearWrapped, method: String) { fire("year_wrapped_shared", w, ["method": .string(method)]) }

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

// MARK: - Banner

/// A strip of the user's own sky: the same lights the story opens on.
struct YearWrappedBannerArt: View {
    let wrapped: YearWrapped

    var body: some View {
        ZStack {
            LinearGradient(stops: [
                .init(color: Color(hex: 0x0B1230), location: 0),
                .init(color: Color(hex: 0x2A2A5E), location: 0.55),
                .init(color: Color(hex: 0x8A4F70), location: 0.9),
                .init(color: Color(hex: 0xE58A66), location: 1.12),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { ctx, size in
                let shown = Array(wrapped.lights.prefix(260))
                let k: CGFloat = shown.count < 20 ? 1.5 : 1
                let spots = shown.map { l in
                    // Between the words and the X (or the chevron).
                    WrappedSpot(x: size.width * 0.56 + (size.width * 0.44 - 44) * CGFloat(l.sky.map { $0.bearing / 360 } ?? l.seedA),
                                y: size.height * (0.92 - 0.84 * CGFloat(l.sky.map { $0.elevation / 90 } ?? l.seedB)),
                                r: WrappedSky.size(l.rarity) * 0.62 * k, a: 0.7)
                }
                WrappedPainter.lights(&ctx, spots, tiers: shown.map(\.rarity))
            }
            // Keeps the words readable over a busy year.
            LinearGradient(colors: [Color(hex: 0x0B1230).opacity(0.86), Color(hex: 0x0B1230).opacity(0)],
                           startPoint: .leading, endPoint: UnitPoint(x: 0.8, y: 0.5))
        }
        .accessibilityHidden(true)
    }
}

/// The words on the banner and the Profile card.
private struct YearWrappedLabel: View {
    let wrapped: YearWrapped

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("TAILSPOT WRAPPED")
                .font(Brand.Font.mono(size: 10, weight: .bold, relativeTo: .caption2))
                .tracking(1.2)
                .foregroundStyle(Color(hex: 0xC6D4E4))
            Text("Your \(String(wrapped.year)) sky is ready")
                .font(Brand.Font.cardTitle)
                .foregroundStyle(Brand.Color.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct YearWrappedBanner: View {
    let wrapped: YearWrapped
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                YearWrappedLabel(wrapped: wrapped)
                    .padding(.leading, 16)
                    .padding(.vertical, 18)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tailspot Wrapped. Your \(String(wrapped.year)) sky is ready.")
            .accessibilityHint("Opens your year in review")
            .accessibilityAddTraits(.isButton)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Brand.Color.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide Tailspot Wrapped")
        }
        .background(YearWrappedBannerArt(wrapped: wrapped))
        .clipShape(.rect(cornerRadius: Brand.Radius.card))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

/// The same strip on Profile, there all season.
struct YearWrappedProfileCard: View {
    let wrapped: YearWrapped
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack {
                YearWrappedLabel(wrapped: wrapped)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Brand.Color.textPrimary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .background(YearWrappedBannerArt(wrapped: wrapped))
            .clipShape(.rect(cornerRadius: Brand.Radius.card))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens your year in review")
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
    static func rows(planes: Int, posed: Bool = true, photo: String? = nil, focus: CGPoint? = nil) -> [Catch] {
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
            let routed = !light && type != "B52" && type != "C17"
            func catchRow(at when: Date) -> Catch {
                let star = type == "B52"
                let c = Catch(
                    icao24: String(format: "a%05x", 0x1000 + i * 37),
                    callsign: routed ? "UAL\(100 + i)" : nil, model: nil, manufacturer: nil,
                    photoFilename: star ? photo : nil, caughtAt: when,
                    observerLat: 37.87, observerLon: -122.27,
                    slantDistanceMeters: (alt * alt + ground * ground).squareRoot(),
                    registration: "N\(100 + i * 7)\(["UA", "SW", "TS", "QS"][i % 4])", typecode: type,
                    altitudeMeters: alt, velocityMps: light ? 55 : 110 + alt / 90,
                    originIcao: routed ? (inbound ? away : "KSFO") : nil,
                    destIcao: routed ? (inbound ? "KSFO" : away) : nil,
                    photoFocusX: star ? focus.map { Double($0.x) } : nil,
                    photoFocusY: star ? focus.map { Double($0.y) } : nil)
                c.caughtDayKey = Streaks.dayKey(for: when, timeZone: cal.timeZone)
                if posed, i % 17 != 4 {
                    // The bay is west and south: more sky is watched there.
                    let bearing = 235 + Double.random(in: -1...1, using: &rng) * Double.random(in: 20...180, using: &rng)
                    c.captureDiagnosticsJSON = CatchCaptureDiagnostics(
                        headingDeg: bearing, cameraElevationDeg: atan2(alt, ground) * 180 / .pi).jsonString()
                }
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

    static func year(planes: Int, posed: Bool = true, photo: String? = nil, focus: CGPoint? = nil) -> YearWrapped {
        let zone = TimeZone(identifier: "America/Los_Angeles")!
        return YearWrapped.build(
            year: 2026, rows: rows(planes: planes, posed: posed, photo: photo, focus: focus),
            now: Date(timeIntervalSince1970: 1_798_056_000), timeZone: zone)!   // 2026-12-23
    }
}
#endif
