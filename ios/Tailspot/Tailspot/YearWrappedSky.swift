//
//  YearWrappedSky.swift
//  Tailspot
//
//  The lights of Tailspot Wrapped: where every one sits on every page, and
//  how they are drawn.
//
//  Explain-as-we-go: `WrappedSky` answers one question, "for this page and
//  this screen, where does each light go?", with plain maths and no views,
//  so it can be tested. `WrappedSkyView` then draws them all in ONE SwiftUI
//  `Canvas` (an immediate-mode drawing surface: hundreds of dots cost one
//  view, not hundreds) inside a `TimelineView`, which hands it the clock.
//  Moving between pages is each light travelling from its old spot to its
//  new one on its own small delay, so the sky moves like a flock.
//
//  ARTBOARD PALETTE: the sky colours and `WrappedInk` are local to this
//  feature on purpose (see the exceptions list at the top of Brand.swift).
//

import SwiftUI
import CoreText

// MARK: - Palette

nonisolated enum WrappedInk {
    /// A common plane is white starlight here, not the badges' grey: on a
    /// night sky grey reads as "off". The other tiers keep their own hue.
    static func light(_ r: Rarity) -> Color {
        switch r {
        case .common:    Color(hex: 0xDDE9F7)
        case .uncommon:  Color(hex: 0x5FE0B5)
        case .rare:      Brand.Color.cyan
        case .epic:      Color(hex: 0xB98CFF)
        case .legendary: Color(hex: 0xFFC74A)
        }
    }

    static let line = Color(hex: 0x9DB6D3)
    static let label = Color(hex: 0x9FB4CB)

    /// Top, middle and horizon colours of each page's sky. The story runs
    /// through one night: dusk on the cover, full dark in the middle, first
    /// light on the finished chart.
    static func sky(_ page: YearWrapped.Page) -> [Color] {
        switch page {
        case .cover:   [Color(hex: 0x070B1C), Color(hex: 0x1B2350), Color(hex: 0x6B3F6B), Color(hex: 0xE58A66)]
        case .count:   [Color(hex: 0x060A19), Color(hex: 0x131B40), Color(hex: 0x33285A), Color(hex: 0x6A3F63)]
        case .months:  [Color(hex: 0x050916), Color(hex: 0x0E1735), Color(hex: 0x1C2350), Color(hex: 0x2E2B5C)]
        case .bestDay: [Color(hex: 0x050815), Color(hex: 0x0B1430), Color(hex: 0x122046), Color(hex: 0x1A2A55)]
        case .clock:   [Color(hex: 0x040713), Color(hex: 0x09112A), Color(hex: 0x0D1A3B), Color(hex: 0x102248)]
        case .routes:  [Color(hex: 0x03060F), Color(hex: 0x060D20), Color(hex: 0x081430), Color(hex: 0x0A1A3C)]
        case .types:   [Color(hex: 0x03060F), Color(hex: 0x070F24), Color(hex: 0x0A1833), Color(hex: 0x0D2140)]
        case .friend:  [Color(hex: 0x040812), Color(hex: 0x081329), Color(hex: 0x0B1F3B), Color(hex: 0x0F2C4A)]
        case .records: [Color(hex: 0x050A16), Color(hex: 0x0A1830), Color(hex: 0x0F2947), Color(hex: 0x173B5C)]
        case .star:    [Color(hex: 0x050A18), Color(hex: 0x0D1A36), Color(hex: 0x1A2C50), Color(hex: 0x33406A)]
        case .sky:     [Color(hex: 0x060C1E), Color(hex: 0x10203F), Color(hex: 0x2B3C66), Color(hex: 0x8C6A86)]
        }
    }
}

// MARK: - Stage

/// The screen a page is laid out on.
nonisolated struct WrappedStage: Equatable, Sendable {
    let size: CGSize
    let safeTop: CGFloat
    let safeBottom: CGFloat

    /// Where a page's words start, under the progress bar and the X.
    var copyTop: CGFloat { safeTop + 66 }
    /// The words' share of the screen. Taller phones give them more air.
    var copyHeight: CGFloat { min(178, max(150, size.height * 0.2)) }
    /// The part of the screen that belongs to the lights.
    var rect: CGRect {
        let top = copyTop + copyHeight
        let bottom = size.height - max(safeBottom, 14) - 26
        return CGRect(x: 24, y: top, width: size.width - 48, height: max(120, bottom - top))
    }
    /// The horizon on the cover.
    var horizon: CGFloat { size.height * 0.87 }
    /// The big year on the cover, and where its words end.
    var yearHeight: CGFloat { min(112, size.width * 0.28) }
    var coverTop: CGFloat { copyTop + yearHeight + 160 }
}

nonisolated struct WrappedSpot: Equatable, Sendable {
    var x: CGFloat
    var y: CGFloat
    var r: CGFloat
    var a: CGFloat
}

// MARK: - Globe

/// The Earth seen from above the middle of the year's routes, close enough
/// that they fill the disc (a year of West Coast hops shouldn't be a smudge
/// on a whole planet).
nonisolated struct WrappedGlobe: Equatable, Sendable {
    let center: CGPoint
    let radius: CGFloat
    let lat0: Double
    let lon0: Double
    /// 1 = the whole hemisphere fits the disc.
    let zoom: Double

    init(routes: [YearWrapped.Route], longest: YearWrapped.Route? = nil, center: CGPoint, radius: CGFloat) {
        self.center = center
        self.radius = radius
        let ends = routes.flatMap { [$0.from, $0.to] }
        var v = (x: 0.0, y: 0.0, z: 0.0)
        for p in ends {
            let u = Self.unit(p.lat, p.lon)
            v = (v.x + u.x, v.y + u.y, v.z + u.z)
        }
        let len = (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
        var c = len > 1e-6 ? (x: v.x / len, y: v.y / len, z: v.z / len) : (x: 1.0, y: 0.0, z: 0.0)
        // The page names the longest route, so turn the Earth just far enough
        // for both of its ends to be on this side.
        if let longest {
            let a = Self.unit(longest.from.lat, longest.from.lon), b = Self.unit(longest.to.lat, longest.to.lon)
            let mid = Self.along(longest, 0.5)
            let start = c
            for k in 1...10 {
                let depth = min(a.x * c.x + a.y * c.y + a.z * c.z, b.x * c.x + b.y * c.y + b.z * c.z)
                if depth > 0.08 { break }
                let f = Double(k) / 10
                let m = (x: start.x * (1 - f) + mid.x * f, y: start.y * (1 - f) + mid.y * f, z: start.z * (1 - f) + mid.z * f)
                let l = (m.x * m.x + m.y * m.y + m.z * m.z).squareRoot()
                if l > 1e-6 { c = (m.x / l, m.y / l, m.z / l) }
            }
        }
        lat0 = asin(max(-1, min(1, c.z)))
        lon0 = atan2(c.y, c.x)
        // Angular distance that takes in nine of ten endpoints.
        let angles = ends.map { p -> Double in
            let u = Self.unit(p.lat, p.lon)
            return acos(max(-1, min(1, u.x * c.x + u.y * c.y + u.z * c.z)))
        }.sorted()
        var far = angles.isEmpty ? .pi / 2 : angles[Int(Double(angles.count - 1) * 0.9)]
        if let longest {
            for p in [longest.from, longest.to] {
                let u = Self.unit(p.lat, p.lon)
                far = max(far, acos(max(-1, min(1, u.x * c.x + u.y * c.y + u.z * c.z))))
            }
        }
        zoom = far >= 1.2 ? 1 : min(3.4, 0.86 / sin(max(0.05, far)))
    }

    static func unit(_ latDeg: Double, _ lonDeg: Double) -> (x: Double, y: Double, z: Double) {
        let la = latDeg * .pi / 180, lo = lonDeg * .pi / 180
        return (cos(la) * cos(lo), cos(la) * sin(lo), sin(la))
    }

    /// Screen position, and whether it is on the visible side and in the disc.
    func project(_ u: (x: Double, y: Double, z: Double)) -> (p: CGPoint, visible: Bool) {
        // Rotate so (lat0, lon0) faces the viewer.
        let x1 = u.x * cos(lon0) + u.y * sin(lon0)
        let y1 = -u.x * sin(lon0) + u.y * cos(lon0)
        let depth = x1 * cos(lat0) + u.z * sin(lat0)
        let up = -x1 * sin(lat0) + u.z * cos(lat0)
        let sx = y1 * zoom, sy = up * zoom
        let p = CGPoint(x: center.x + CGFloat(sx) * radius, y: center.y - CGFloat(sy) * radius)
        return (p, depth > 0 && sx * sx + sy * sy <= 1)
    }

    /// A point `f` of the way along the great circle between two airports.
    static func along(_ r: YearWrapped.Route, _ f: Double) -> (x: Double, y: Double, z: Double) {
        let a = unit(r.from.lat, r.from.lon), b = unit(r.to.lat, r.to.lon)
        let w = acos(max(-1, min(1, a.x * b.x + a.y * b.y + a.z * b.z)))
        guard w > 1e-6 else { return a }
        let s = sin(w)
        // Exactly opposite airports have no single great circle.
        guard abs(s) > 1e-6 else { return f < 0.5 ? a : b }
        let k0 = sin((1 - f) * w) / s, k1 = sin(f * w) / s
        return (a.x * k0 + b.x * k1, a.y * k0 + b.y * k1, a.z * k0 + b.z * k1)
    }
}

// MARK: - Where the lights go

nonisolated struct WrappedSky: Sendable {
    let wrapped: YearWrapped
    let stage: WrappedStage
    /// The lights drawn, as indices into `wrapped.lights`. All of them, up to
    /// `cap`; past that an even sample (plus every light a page names), and
    /// the story says how many planes a light stands for.
    let shown: [Int]
    /// Position of a light in `shown`.
    let slot: [Int: Int]
    /// Tier of each shown light, for drawing.
    let tiers: [Rarity]
    let globe: WrappedGlobe
    /// Airports drawn as the globe's surface, already projected.
    let land: [CGPoint]
    // Worked out once: drawing reads these on every frame, and a big Hangar
    // has 20,000 lights to go through.
    let typeRows: TypeRows
    let side: SideView
    let constellation: [(YearWrapped.SkyPoint, YearWrapped.SkyPoint)]
    /// The routes as finished lines, once they have drawn themselves in.
    let arcs: Path
    let longestArc: Path
    /// Dates and times as drawn, because a DateFormatter per frame is slow.
    let dayTimes: [String]
    let dialHours: [String]
    let friendDates: [String]
    let monthLetters: [String]
    private let settled: [YearWrapped.Page: [WrappedSpot]]
    private let unit: CGFloat

    static let cap = 900
    /// Rings around the regular, one a day.
    static let mostRings = 14

    /// How many planes one light stands for (1 for nearly everyone).
    var planesPerLight: Int {
        max(1, Int((Double(wrapped.lights.count) / Double(max(1, shown.count))).rounded()))
    }

    init(_ w: YearWrapped, stage: WrappedStage, airports: [GuessAirport] = GuessOptions.airports) {
        wrapped = w
        self.stage = stage
        shown = Self.sample(w)
        tiers = shown.map { w.lights[$0].rarity }
        slot = Dictionary(uniqueKeysWithValues: shown.enumerated().map { ($1, $0) })
        // A handful of lights get to be bigger than a thousand of them do.
        unit = max(0.85, min(2.1, 11 / CGFloat(shown.count).squareRoot()))
        let r = stage.rect
        globe = WrappedGlobe(routes: w.routes, longest: w.longestRoute,
                             center: CGPoint(x: r.midX, y: r.midY),
                             radius: min(r.width / 2 + 8, r.height / 2))
        let g = globe
        land = w.pages.contains(.routes) ? airports.compactMap {
            let hit = g.project(WrappedGlobe.unit($0.lat, $0.lon))
            return hit.visible ? hit.p : nil
        } : []
        typeRows = Self.typeRows(w, stage: stage)
        side = SideView(w, stage: stage)
        constellation = WrappedDome.constellation(w, among: Set(shown))
        (arcs, longestArc) = Self.arcs(w, globe: g, reach: 1)
        dayTimes = (w.bestDay?.listed ?? []).map { YearWrappedDates.time($0) }
        dialHours = [0, 6, 12, 18].map { YearWrappedDates.hour($0) }
        friendDates = (w.friend?.dayKeys.suffix(Self.mostRings) ?? []).map { YearWrappedDates.shortDay($0).uppercased() }
        monthLetters = YearWrappedDates.monthLetters()
        var all: [YearWrapped.Page: [WrappedSpot]] = [:]
        for page in w.pages where page != .routes {
            all[page] = Self.layout(page, w, shown: shown, slot: slot, stage: stage, unit: unit)
        }
        settled = all
    }

    /// Every light at rest on `page`. `drift` is seconds on the page; only
    /// the routes page uses it, to keep the planes flying.
    func spots(_ page: YearWrapped.Page, drift: Double = 0) -> [WrappedSpot] {
        if let s = settled[page] { return s }
        guard page == .routes else { return [] }
        return shown.map { i in
            let l = wrapped.lights[i]
            guard let ri = l.route else { return Self.dust(l, stage: stage, unit: unit) }
            let f = (l.seedA + drift * 0.035).truncatingRemainder(dividingBy: 1)
            let hit = globe.project(WrappedGlobe.along(wrapped.routes[ri], f))
            // Fade out at each end, so a light never jumps back to the start.
            let ends = CGFloat(min(1, min(f, 1 - f) * 9))
            return WrappedSpot(x: hit.p.x, y: hit.p.y, r: Self.size(l.rarity) * unit * 0.95,
                               a: hit.visible ? 0.95 * ends : 0)
        }
    }

    /// The routes drawn `reach` of the way along, the longest apart.
    static func arcs(_ w: YearWrapped, globe: WrappedGlobe, reach: Double) -> (rest: Path, longest: Path) {
        var arcs = Path()
        var hero = Path()
        for r in w.routes.prefix(260) + [w.longestRoute].compactMap({ $0 }) {
            var path = Path()
            var open = false
            let steps = 28
            for k in 0...steps {
                let f = Double(k) / Double(steps)
                guard f <= reach else { break }
                let hit = globe.project(WrappedGlobe.along(r, f))
                if hit.visible {
                    if open { path.addLine(to: hit.p) } else { path.move(to: hit.p) }
                }
                open = hit.visible
            }
            if r == w.longestRoute { hero = path } else { arcs.addPath(path) }
        }
        return (arcs, hero)
    }

    // MARK: Sampling

    static func sample(_ w: YearWrapped) -> [Int] {
        let n = w.lights.count
        guard n > cap else { return Array(0..<n) }
        var keep = Set<Int>([w.star.light])
        for r in [w.highest, w.fastest, w.farthest].compactMap({ $0 }) { keep.insert(r.light) }
        if let f = w.friend { keep.insert(f.light) }
        for e in w.bestDay?.listed ?? [] { keep.insert(e.light) }
        let step = Double(n) / Double(cap)
        for k in 0..<cap { keep.insert(min(n - 1, Int(Double(k) * step))) }
        return keep.sorted()
    }

    /// How the best-day list divides the stage.
    enum BestDayRows {
        static let max = YearWrapped.BestDay.most
        /// Centre of the "and 23 more" line.
        static func tailY(_ stage: WrappedStage, count: Int) -> CGFloat {
            stage.rect.minY + CGFloat(max) * height(stage, count: count) + 12
        }
        static func height(_ stage: WrappedStage, count: Int) -> CGFloat {
            min(count <= 4 ? 70 : 54, (stage.rect.height - (count > max ? 56 : 0)) / CGFloat(Swift.min(count, max)))
        }
    }

    // MARK: Layouts

    static func size(_ r: Rarity) -> CGFloat {
        switch r {
        case .common: 1.7
        case .uncommon: 1.9
        case .rare: 2.3
        case .epic: 2.8
        case .legendary: 3.6
        }
    }

    /// Lights a page doesn't need settle low on the screen, like a town at
    /// night seen from a hill.
    static func dust(_ l: YearWrapped.Light, stage: WrappedStage, unit: CGFloat) -> WrappedSpot {
        WrappedSpot(x: CGFloat(l.seedA) * stage.size.width,
                    y: stage.size.height - 6 - CGFloat(l.seedB * l.seedB) * 46,
                    r: size(l.rarity) * unit * 0.6, a: 0.3)
    }

    /// The user's own sky, unrolled: left to right is a full turn from north
    /// to north, and height is height above the horizon.
    static func panorama(_ l: YearWrapped.Light, stage: WrappedStage, top: CGFloat, unit: CGFloat, alpha: CGFloat) -> WrappedSpot {
        let b = l.sky.map { $0.bearing / 360 } ?? l.seedA
        let e = l.sky.map { $0.elevation / 90 } ?? (0.12 + 0.75 * l.seedB)
        return WrappedSpot(x: CGFloat(b) * stage.size.width,
                           y: stage.horizon - 58 - CGFloat(e) * (stage.horizon - top - 58),
                           r: size(l.rarity) * unit, a: alpha)
    }

    private static func layout(_ page: YearWrapped.Page, _ w: YearWrapped, shown: [Int],
                               slot: [Int: Int], stage: WrappedStage, unit: CGFloat) -> [WrappedSpot] {
        let rect = stage.rect
        let lights = shown.map { w.lights[$0] }
        let rest = lights.map { dust($0, stage: stage, unit: unit) }

        switch page {
        case .cover:
            return lights.map { panorama($0, stage: stage, top: stage.coverTop, unit: unit, alpha: 0.95) }

        case .count:
            if let digits = WrappedDigits.spots(for: w.planeCount, count: shown.count, in: digitRect(stage)) {
                return digits
            }
            // Too few to spell the number: a sunflower-seed spiral, which
            // looks composed with one light or a hundred.
            let r = digitRect(stage)
            return spiral(lights, center: CGPoint(x: r.midX, y: r.midY),
                          radius: min(r.width, r.height) / 2, step: 34, unit: unit * 1.5)

        case .months:
            let columnW = rect.width / 12
            let base = rect.maxY - 24
            let height = rect.height - 40
            var counts = Array(repeating: 0, count: 12)
            for l in lights { counts[l.month - 1] += 1 }
            let peak = counts.max() ?? 1
            // The biggest dot spacing at which the busiest month still fits.
            var s = columnW - 3
            func across(_ s: CGFloat) -> Int { max(1, Int((columnW - 3) / s)) }
            while s > 2, CGFloat((peak + across(s) - 1) / across(s)) * s > height { s -= 0.25 }
            let per = across(s)
            var used = Array(repeating: 0, count: 12)
            return lights.map { l in
                let m = l.month - 1
                let k = used[m]
                used[m] += 1
                let col = CGFloat(k % per) - CGFloat(per - 1) / 2
                return WrappedSpot(x: rect.minX + (CGFloat(m) + 0.5) * columnW + col * s,
                                   y: base - (CGFloat(k / per) + 0.5) * s,
                                   r: min(7, s * 0.36), a: 1)
            }

        case .bestDay:
            guard let day = w.bestDay else { return rest }
            var out = rest
            let rowH = BestDayRows.height(stage, count: day.entries.count)
            var tail: CGFloat = 0
            for (k, e) in day.listed.enumerated() {
                guard let j = slot[e.light] else { continue }
                out[j] = WrappedSpot(x: rect.minX + 78, y: rect.minY + (CGFloat(k) + 0.5) * rowH,
                                     r: max(4.2, size(lights[j].rarity) * 1.9), a: 1)
            }
            // The rest of that day, two rows under "and 23 more", but only
            // when there is a dot for each of them.
            let named = Set(day.listed.map(\.light))
            let others = day.entries.filter { !named.contains($0.light) }
            let across = ((rect.width - 98) / 9).rounded(.down)
            let dots = others.compactMap { slot[$0.light] }
            guard dots.count == others.count, CGFloat(dots.count) <= across * 2 else { return out }
            for j in dots {
                let row = (tail / across).rounded(.down)
                out[j] = WrappedSpot(x: rect.minX + 98 + (tail - row * across + 0.5) * 9,
                                     y: BestDayRows.tailY(stage, count: day.entries.count) + 19 + row * 9,
                                     r: 2.4, a: 1)
                tail += 1
            }
            return out

        case .clock:
            let d = dial(stage)
            var bins: [Int: Int] = [:]
            for l in lights { bins[Int(l.hour * 2), default: 0] += 1 }
            let deep = CGFloat(bins.values.max() ?? 1)
            let room = d.radius - d.inner - 8
            let s = min(16, room / deep)
            var used: [Int: Int] = [:]
            return lights.map { l in
                let bin = Int(l.hour * 2)
                let k = CGFloat(used[bin, default: 0])
                used[bin, default: 0] += 1
                let p = d.point(hour: l.hour, radius: d.inner + 6 + (k + 0.5) * s)
                let inPeak = inWindow(l.hour, start: w.peakHour)
                return WrappedSpot(x: p.x, y: p.y, r: max(1.3, min(4.5, s * 0.4)), a: inPeak ? 1 : 0.42)
            }

        case .types:
            var out = rest
            let rows = typeRows(w, stage: stage)
            for row in rows.rows {
                let mine = row.lights.compactMap { slot[$0] }
                for (k, j) in mine.enumerated() {
                    out[j] = WrappedSpot(
                        x: rect.minX + rows.spacing * (CGFloat(k % rows.across) + 0.5),
                        y: row.y + rows.spacing * (CGFloat(k / rows.across) + 0.5),
                        r: rows.spacing * 0.36, a: 1)
                }
            }
            return out

        case .friend:
            var out = lights.map { panorama($0, stage: stage, top: rect.minY, unit: unit, alpha: 0.2) }
            if let f = w.friend, let j = slot[f.light] {
                out[j] = WrappedSpot(x: rect.midX, y: rect.midY, r: 9, a: 1)
            }
            return out

        case .records:
            let v = SideView(w, stage: stage)
            return zip(lights, rest).map { l, d in
                guard let p = v.point(l) else { return d }
                return WrappedSpot(x: p.x, y: p.y, r: size(l.rarity) * unit, a: 0.9)
            }

        case .star:
            var out = lights.map { panorama($0, stage: stage, top: rect.minY, unit: unit, alpha: 0.28) }
            if let j = slot[w.star.light] {
                out[j] = WrappedSpot(x: rect.midX, y: rect.minY + rect.height * 0.36, r: 22, a: 1)
            }
            return out

        case .sky:
            return dome(lights, dome: WrappedDome(stage), unit: unit, directions: w.chartsDirections)

        case .routes:
            return rest
        }
    }

    /// Lights on the all-sky chart. One with no recorded direction waits on
    /// the rim, evenly spaced, rather than at a made-up bearing.
    static func dome(_ lights: [YearWrapped.Light], dome d: WrappedDome, unit: CGFloat,
                     directions: Bool) -> [WrappedSpot] {
        guard directions else {
            return spiral(lights, center: d.center, radius: d.radius - 14 * d.scale, step: 26 * d.scale,
                          unit: unit * 1.2 * d.scale)
        }
        let unknown = lights.filter { $0.sky == nil }.count
        var k = 0
        return lights.map { l in
            if let s = l.sky {
                let p = d.point(s)
                return WrappedSpot(x: p.x, y: p.y, r: size(l.rarity) * unit * d.scale, a: 1)
            }
            let a = CGFloat(k) / CGFloat(max(1, unknown)) * 2 * .pi - .pi / 2
            k += 1
            return WrappedSpot(x: d.center.x + cos(a) * d.rim, y: d.center.y + sin(a) * d.rim,
                               r: size(l.rarity) * unit * d.scale * 0.75, a: 0.6)
        }
    }

    /// The lights in the order they were caught, first in the middle.
    static func spiral(_ lights: [YearWrapped.Light], center: CGPoint, radius: CGFloat, step most: CGFloat,
                       unit: CGFloat) -> [WrappedSpot] {
        let n = CGFloat(max(1, lights.count))
        let step = min(most, radius / n.squareRoot())
        return lights.enumerated().map { i, l in
            let rad = step * (CGFloat(i) + (n == 1 ? 0 : 0.35)).squareRoot()
            let ang = CGFloat(i) * 2.399_963
            return WrappedSpot(x: center.x + rad * cos(ang), y: center.y + rad * sin(ang),
                               r: min(step * 0.36, size(l.rarity) * unit), a: 1)
        }
    }

    static func digitRect(_ stage: WrappedStage) -> CGRect {
        let r = stage.rect
        return CGRect(x: 26, y: r.minY, width: stage.size.width - 52, height: r.height - 90)
    }

    static func inWindow(_ hour: Double, start: Int) -> Bool {
        (Int(hour) - start + 24) % 24 < 3
    }

    // MARK: Instruments the lights sit on

    struct Dial {
        let center: CGPoint
        let radius: CGFloat
        let inner: CGFloat
        /// Noon at the top, midnight at the bottom, clockwise.
        func point(hour: Double, radius r: CGFloat) -> CGPoint {
            let a = CGFloat(hour / 24) * 2 * .pi + .pi / 2
            return CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
        }
    }

    static func dial(_ stage: WrappedStage) -> Dial {
        let r = stage.rect
        // Room outside the ring for "6 AM" either side.
        let radius = min(r.width / 2 - 34, r.height / 2 - 20)
        return Dial(center: CGPoint(x: r.midX, y: r.midY), radius: radius, inner: radius * 0.36)
    }

    struct TypeRows {
        struct Row { let name: String; let count: Int; let y: CGFloat; let lights: [Int] }
        let rows: [Row]
        let spacing: CGFloat
        let across: Int
    }

    /// One spacing for every row, so a longer row really is more planes.
    static func typeRows(_ w: YearWrapped, stage: WrappedStage) -> TypeRows {
        let rect = stage.rect
        let n = CGFloat(max(1, w.topTypes.count))
        let most = CGFloat(w.topTypes.first?.count ?? 1)
            * min(1, CGFloat(cap) / CGFloat(max(1, w.lights.count)))
        func lines(_ count: CGFloat, _ s: CGFloat) -> CGFloat { max(1, (count / (rect.width / s).rounded(.down)).rounded(.up)) }
        let label: CGFloat = 24, gap: CGFloat = 16
        // The biggest dots at which every row still fits.
        let scale = most / CGFloat(max(1, w.topTypes.first?.count ?? 1))
        func height(_ s: CGFloat) -> CGFloat {
            w.topTypes.reduce(0) { $0 + label + lines(CGFloat($1.count) * scale, s) * s } + gap * (n - 1)
        }
        var s: CGFloat = 18
        while s > 2.2, height(s) > rect.height - 20 { s -= 0.2 }
        let spare = n > 1 ? min(14, max(0, rect.height - 20 - height(s)) / (n - 1)) : 0
        var y = rect.minY
        let rows = w.topTypes.map { t in
            defer { y += label + lines(CGFloat(t.count) * scale, s) * s + gap + spare }
            return TypeRows.Row(name: t.name, count: t.count, y: y + label, lights: t.lights)
        }
        return TypeRows(rows: rows, spacing: s, across: max(1, Int(rect.width / s)))
    }

    /// The year from the side: the user bottom left, distance to the right,
    /// height up. Distance is on a square-root scale because most planes are
    /// close and a few are very far; the tick labels carry the real values.
    struct SideView {
        let origin: CGPoint
        let width: CGFloat
        let height: CGFloat
        let topMeters: Double
        let farMeters: Double

        init(_ w: YearWrapped, stage: WrappedStage) {
            let r = stage.rect
            origin = CGPoint(x: r.minX + 8, y: r.maxY - 26)
            width = r.width - 30
            height = r.height - 62
            let records = [w.highest, w.farthest, w.fastest].compactMap { $0 }
            topMeters = (w.lights.compactMap(\.altitudeMeters) + records.map(\.altitudeMeters) + [1500]).max()!
            farMeters = (w.lights.compactMap(\.groundMeters) + records.map(\.groundMeters) + [3000]).max()!
        }

        func x(_ meters: Double) -> CGFloat { origin.x + CGFloat((meters / farMeters).squareRoot()) * width }
        func y(_ meters: Double) -> CGFloat { origin.y - CGFloat(meters / topMeters) * height }
        func point(_ l: YearWrapped.Light) -> CGPoint? {
            guard let a = l.altitudeMeters, let g = l.groundMeters else { return nil }
            return CGPoint(x: x(g), y: y(a))
        }
    }
}

/// The all-sky chart: straight overhead in the middle, the horizon at the
/// edge, north up.
nonisolated struct WrappedDome: Equatable, Sendable {
    let center: CGPoint
    let radius: CGFloat
    /// Dot size relative to the on-screen chart (the poster's is bigger).
    var scale: CGFloat = 1

    var rim: CGFloat { radius + 7 * scale }

    init(center: CGPoint, radius: CGFloat, scale: CGFloat = 1) {
        self.center = center
        self.radius = radius
        self.scale = scale
    }

    init(_ stage: WrappedStage) {
        let r = stage.rect
        // Leaves room under the chart for the Share button.
        let h = r.height - 78
        let radius = min(r.width / 2 - 14, h / 2 - 16)
        self.init(center: CGPoint(x: r.midX, y: r.minY + h / 2 - 2), radius: radius)
    }

    func point(_ s: YearWrapped.SkyPoint) -> CGPoint {
        let rr = CGFloat(1 - s.elevation / 90) * radius
        let a = CGFloat(s.bearing) * .pi / 180
        return CGPoint(x: center.x + sin(a) * rr, y: center.y - cos(a) * rr)
    }

    /// The best day out as a constellation: its planes joined each to its
    /// nearest neighbour (a minimum spanning tree), so the lines never tangle.
    /// `among` limits it to the lights that are drawn.
    static func constellation(_ w: YearWrapped, among shown: Set<Int>) -> [(YearWrapped.SkyPoint, YearWrapped.SkyPoint)] {
        guard w.chartsDirections, let day = w.bestDay else { return [] }
        let known = day.entries.filter { shown.contains($0.light) }.compactMap { w.lights[$0.light].sky }
        // Two or three planes across the sky are a scribble, not a figure.
        guard known.count >= 5 else { return [] }
        // Past a couple of dozen it stops looking like a figure.
        let most = 24
        let stars = known.count <= most ? known : (0..<most).map { known[$0 * known.count / most] }
        let flat = WrappedDome(center: .zero, radius: 1)
        let at = stars.map { flat.point($0) }
        var joined = [0]
        var left = Set(1..<stars.count)
        var out: [(YearWrapped.SkyPoint, YearWrapped.SkyPoint)] = []
        while !left.isEmpty {
            var best = (from: 0, to: 0, d: CGFloat.infinity)
            for a in joined {
                for b in left.sorted() {
                    let d = hypot(at[a].x - at[b].x, at[a].y - at[b].y)
                    if d < best.d { best = (a, b, d) }
                }
            }
            out.append((stars[best.from], stars[best.to]))
            joined.append(best.to)
            left.remove(best.to)
        }
        return out
    }
}

// MARK: - A number made of lights

nonisolated enum WrappedDigits {
    /// Fewer lights than this can't draw a readable digit.
    static let minimum = 110

    static func spots(for number: Int, count: Int, in rect: CGRect) -> [WrappedSpot]? {
        guard count >= minimum, let path = path(String(number), in: rect) else { return nil }
        let box = path.boundingBoxOfPath
        // The digits as a small bitmap: tens of thousands of points are
        // tested below, and looking up a pixel beats testing an outline.
        let fine: CGFloat = 3
        let wide = Int((box.width * fine).rounded(.up)), tall = Int((box.height * fine).rounded(.up))
        guard wide > 0, tall > 0,
              let bitmap = CGContext(data: nil, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: wide,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = bitmap.data else { return nil }
        bitmap.setFillColor(gray: 1, alpha: 1)
        // Row 0 of the bitmap is its top, as on the screen.
        bitmap.translateBy(x: 0, y: CGFloat(tall))
        bitmap.scaleBy(x: fine, y: -fine)
        bitmap.translateBy(x: -box.minX, y: -box.minY)
        bitmap.addPath(path)
        bitmap.fillPath()
        let ink = data.bindMemory(to: UInt8.self, capacity: wide * tall)
        func inside(_ p: CGPoint) -> Bool {
            let x = Int((p.x - box.minX) * fine), y = Int((p.y - box.minY) * fine)
            return x >= 0 && y >= 0 && x < wide && y < tall && ink[y * wide + x] > 127
        }
        // Hex grid inside the digits; find the spacing that gives every light
        // a place, then thin evenly to exactly `count`.
        func grid(_ s: CGFloat) -> [CGPoint] {
            var out: [CGPoint] = []
            var row = 0
            var y = box.minY + s * 0.4
            while y < box.maxY {
                var x = box.minX + (row % 2 == 0 ? s * 0.4 : s * 0.9)
                while x < box.maxX {
                    let p = CGPoint(x: x, y: y)
                    if inside(p) { out.append(p) }
                    x += s
                }
                y += s * 0.866
                row += 1
            }
            return out
        }
        var lo: CGFloat = 1.5, hi: CGFloat = 26
        for _ in 0..<12 {
            let mid = (lo + hi) / 2
            if grid(mid).count >= count { lo = mid } else { hi = mid }
        }
        let points = grid(lo).sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        guard points.count >= count else { return nil }
        return (0..<count).map { i in
            let p = points[i * points.count / count]
            return WrappedSpot(x: p.x, y: p.y, r: min(4.6, lo * 0.4), a: 1)
        }
    }

    /// The number's outline in the brand's cockpit face, centred in `rect`.
    static func path(_ text: String, in rect: CGRect) -> CGPath? {
        let font = CTFontCreateWithName("B612Mono-Bold" as CFString, 100, nil)
        let out = CGMutablePath()
        var x: CGFloat = 0
        for ch in text.utf16 {
            var c = ch
            var glyph = CGGlyph()
            guard CTFontGetGlyphsForCharacters(font, &c, &glyph, 1) else { return nil }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
            if let g = CTFontCreatePathForGlyph(font, glyph, nil) {
                out.addPath(g, transform: CGAffineTransform(translationX: x, y: 0))
            }
            x += advance.width
        }
        let box = out.boundingBoxOfPath
        guard box.width > 0, box.height > 0 else { return nil }
        let k = min(rect.width / box.width, rect.height / box.height)
        // Font outlines are y-up; the screen is y-down.
        var t = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: k, y: -k)
            .translatedBy(x: -box.midX, y: -box.midY)
        return out.copy(using: &t)
    }
}

// MARK: - Motion

/// One move of the whole sky: from wherever the lights are now to `page`.
nonisolated struct WrappedMove: Sendable {
    var from: [WrappedSpot]
    var page: YearWrapped.Page
    var previous: YearWrapped.Page?
    var start: Date

    static let travel = 1.05
    static let stagger = 0.55
    static var total: Double { travel + stagger }

    static func ease(_ x: Double) -> Double {
        let u = min(1, max(0, x))
        return u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
    }

    /// Every light `elapsed` seconds into the move.
    func spots(_ sky: WrappedSky, elapsed: Double) -> [WrappedSpot] {
        let to = sky.spots(page, drift: max(0, elapsed))
        guard elapsed < Self.total, from.count == to.count else { return to }
        return to.indices.map { i in
            let l = sky.wrapped.lights[sky.shown[i]]
            let p = CGFloat(Self.ease((elapsed - l.seedB * Self.stagger) / Self.travel))
            let a = from[i], b = to[i]
            let dx = b.x - a.x, dy = b.y - a.y
            // A gentle bow to one side, so the lights sweep instead of
            // sliding on rails.
            let bow = sin(p * .pi) * 0.16 * CGFloat(l.seedA > 0.5 ? 1 : -1) * CGFloat(0.4 + l.seedA)
            return WrappedSpot(x: a.x + dx * p - dy * bow, y: a.y + dy * p + dx * bow,
                               r: a.r + (b.r - a.r) * p, a: a.a + (b.a - a.a) * p)
        }
    }
}

// MARK: - Drawing

enum WrappedPainter {
    /// All the lights. Commons are plain points, grouped by brightness so a
    /// thousand of them are a dozen fills; the rarer ones each get a glow.
    /// `packed` is for lights set shoulder to shoulder (a number, a column),
    /// where a halo on every one would smear into an outline.
    static func lights(_ ctx: inout GraphicsContext, _ spots: [WrappedSpot], tiers: [Rarity], packed: Bool = false) {
        struct Key: Hashable { let tier: Int; let level: Int }
        var cores: [Key: Path] = [:]
        let few = spots.count <= 150
        for (s, tier) in zip(spots, tiers) where s.a > 0.02 && s.r > 0 {
            let key = Key(tier: tier.ordinal, level: Int((s.a * 10).rounded()))
            cores[key, default: Path()].addEllipse(in: CGRect(x: s.x - s.r, y: s.y - s.r, width: s.r * 2, height: s.r * 2))
            guard tier.ordinal >= 2 || s.r >= 8 || (few && !packed) else { continue }
            let reach = s.r * (packed ? 2.6 : tier.ordinal >= 3 ? 5.5 : 4)
            let tint = WrappedInk.light(tier)
            ctx.fill(Path(ellipseIn: CGRect(x: s.x - reach, y: s.y - reach, width: reach * 2, height: reach * 2)),
                     with: .radialGradient(Gradient(stops: [
                        .init(color: tint.opacity(0.5 * s.a), location: 0),
                        .init(color: tint.opacity(0.16 * s.a), location: 0.38),
                        .init(color: tint.opacity(0), location: 1),
                     ]), center: CGPoint(x: s.x, y: s.y), startRadius: s.r * 0.6, endRadius: reach))
        }
        // Rarer lights on top, and always in the same order: a dictionary's
        // own order changes from frame to frame.
        for (k, p) in cores.sorted(by: { ($0.key.tier, $0.key.level) < ($1.key.tier, $1.key.level) }) {
            ctx.fill(p, with: .color(WrappedInk.light(Rarity.allCases[k.tier]).opacity(Double(k.level) / 10)))
        }
    }

    /// Pages whose lights are set edge to edge.
    static func isPacked(_ page: YearWrapped.Page, count: Int) -> Bool {
        switch page {
        case .count: count >= WrappedDigits.minimum
        case .months, .types: true
        default: false
        }
    }

    private static func mono(_ s: String, _ size: CGFloat, _ color: Color, bold: Bool = true) -> Text {
        var text = Brand.monoTight(s, size: size)
        // A clock's colon gets the same treatment as the comma.
        if let colon = text.range(of: ":") { text[colon].kern = -0.3 * size }
        return Text(text).font(Brand.Font.mono(fixedSize: size, weight: bold ? .bold : .regular)).foregroundStyle(color)
    }

    private static func fade(_ p: Double, _ a: Double, _ b: Double) -> Double {
        let u = min(1, max(0, (p - a) / (b - a)))
        return u * u * (3 - 2 * u)
    }

    /// The instrument under the lights. `t` is 0…1 through its drawing-in.
    static func instrument(_ ctx: inout GraphicsContext, _ page: YearWrapped.Page, _ sky: WrappedSky,
                           t: Double, units: DisplayUnits) {
        let w = sky.wrapped
        let rect = sky.stage.rect
        let line = WrappedInk.line
        switch page {
        case .cover, .count, .star:
            break

        case .months:
            let y = rect.maxY - 22
            var base = Path()
            base.move(to: CGPoint(x: rect.minX, y: y))
            base.addLine(to: CGPoint(x: rect.minX + rect.width * CGFloat(fade(t, 0, 0.7)), y: y))
            ctx.stroke(base, with: .color(line.opacity(0.4)), lineWidth: 1)
            let peak = w.monthCounts.max() ?? 0
            for (m, l) in sky.monthLetters.enumerated() where m < 12 {
                let hot = w.monthCounts[m] == peak
                let x = rect.minX + (CGFloat(m) + 0.5) * rect.width / 12
                ctx.draw(mono(l, 11, (hot ? Brand.Color.textPrimary : WrappedInk.label).opacity(fade(t, 0.1, 0.6))),
                         at: CGPoint(x: x, y: y + 13))
            }

        case .bestDay:
            guard let day = w.bestDay else { return }
            let rowH = WrappedSky.BestDayRows.height(sky.stage, count: day.entries.count)
            let shown = day.listed
            let x = rect.minX + 78
            var rail = Path()
            rail.move(to: CGPoint(x: x, y: rect.minY + rowH / 2))
            rail.addLine(to: CGPoint(x: x, y: rect.minY + rowH / 2
                                     + rowH * CGFloat(shown.count - 1) * CGFloat(fade(t, 0.1, 0.8))))
            ctx.stroke(rail, with: .color(line.opacity(0.35)), lineWidth: 1)
            for (k, e) in shown.enumerated() {
                let o = fade(t, 0.15 + Double(k) * 0.08, 0.45 + Double(k) * 0.08)
                let y = rect.minY + (CGFloat(k) + 0.5) * rowH
                let time = ctx.resolve(mono(sky.dayTimes[k], 11, WrappedInk.label.opacity(o)))
                ctx.draw(time, at: CGPoint(x: x - 14, y: y), anchor: .trailing)
                let room = CGSize(width: rect.maxX - x - 20, height: 20)
                func put(_ text: Text, y: CGFloat) {
                    let r = ctx.resolve(text)
                    // A long type name shrinks to fit instead of wrapping.
                    let natural = r.measure(in: CGSize(width: 2000, height: 40))
                    let k = min(1, room.width / max(1, natural.width))
                    var c = ctx
                    c.translateBy(x: x + 20, y: y)
                    c.scaleBy(x: k, y: k)
                    c.draw(r, at: .zero, anchor: .leading)
                }
                if let type = e.typeName {
                    put(Text(type).font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Brand.Color.textPrimary.opacity(o)), y: y - 8)
                    put(mono(e.title, 11, WrappedInk.light(w.lights[e.light].rarity).opacity(o)), y: y + 10)
                } else {
                    put(mono(e.title, 14, Brand.Color.textPrimary.opacity(o)), y: y)
                }
            }
            let more = day.entries.count - shown.count
            if more > 0 {
                let y = WrappedSky.BestDayRows.tailY(sky.stage, count: day.entries.count)
                ctx.draw(Text("and \(more.formatted()) more").font(.system(size: 13))
                    .foregroundStyle(WrappedInk.label.opacity(fade(t, 0.7, 1))),
                         at: CGPoint(x: x + 20, y: y), anchor: .leading)
            }

        case .clock:
            let d = WrappedSky.dial(sky.stage)
            // The busiest three hours, as a lit wedge.
            var wedge = Path()
            let a0 = Angle.radians(Double(w.peakHour) / 24 * 2 * .pi + .pi / 2)
            wedge.addArc(center: d.center, radius: d.radius, startAngle: a0,
                         endAngle: a0 + .radians(.pi / 4), clockwise: false)
            wedge.addArc(center: d.center, radius: d.inner, startAngle: a0 + .radians(.pi / 4),
                         endAngle: a0, clockwise: true)
            wedge.closeSubpath()
            ctx.fill(wedge, with: .color(Brand.Color.cyan.opacity(0.13 * fade(t, 0.5, 1))))
            for h in 0..<24 {
                let o = fade(t, Double(h) / 48, Double(h) / 48 + 0.4)
                let major = h % 6 == 0
                var tick = Path()
                tick.move(to: d.point(hour: Double(h), radius: d.radius - (major ? 9 : 4)))
                tick.addLine(to: d.point(hour: Double(h), radius: d.radius))
                ctx.stroke(tick, with: .color(line.opacity((major ? 0.9 : 0.4) * o)), lineWidth: major ? 1.5 : 1)
                if major {
                    ctx.draw(mono(sky.dialHours[h / 6], 11, WrappedInk.label.opacity(o)),
                             at: d.point(hour: Double(h), radius: d.radius + (h % 12 == 0 ? 12 : 24)))
                }
            }
            ctx.stroke(Path(ellipseIn: CGRect(x: d.center.x - d.radius, y: d.center.y - d.radius,
                                              width: d.radius * 2, height: d.radius * 2)),
                       with: .color(line.opacity(0.3 * fade(t, 0, 0.5))), lineWidth: 1)
            ctx.draw(mono(w.peakHourCount.formatted(), 24, Brand.Color.textPrimary.opacity(fade(t, 0.6, 1))),
                     at: CGPoint(x: d.center.x, y: d.center.y - 7))
            ctx.draw(mono("OF \(w.planeCount.formatted())", 11, WrappedInk.label.opacity(fade(t, 0.6, 1))),
                     at: CGPoint(x: d.center.x, y: d.center.y + 15))

        case .routes:
            let g = sky.globe
            let disc = Path(ellipseIn: CGRect(x: g.center.x - g.radius, y: g.center.y - g.radius,
                                              width: g.radius * 2, height: g.radius * 2))
            ctx.fill(disc, with: .radialGradient(
                Gradient(colors: [Color(hex: 0x15305C).opacity(0.75 * fade(t, 0, 0.5)),
                                  Color(hex: 0x081226).opacity(0.75 * fade(t, 0, 0.5))]),
                center: CGPoint(x: g.center.x - g.radius * 0.3, y: g.center.y - g.radius * 0.4),
                startRadius: 0, endRadius: g.radius * 1.5))
            ctx.stroke(disc, with: .color(line.opacity(0.35 * fade(t, 0, 0.5))), lineWidth: 1)
            // The ground is the world's airports, a dot each.
            var land = Path()
            for p in sky.land { land.addRect(CGRect(x: p.x - 0.95, y: p.y - 0.95, width: 1.9, height: 1.9)) }
            ctx.fill(land, with: .color(line.opacity(0.58 * fade(t, 0.1, 0.6))))
            let reach = fade(t, 0.15, 1)
            let (arcs, hero) = reach >= 1 ? (sky.arcs, sky.longestArc) : WrappedSky.arcs(w, globe: g, reach: reach)
            let many = Double(w.routes.count)
            ctx.stroke(arcs, with: .color(line.opacity(max(0.16, min(0.5, 14 / many)))), lineWidth: 0.9)
            ctx.stroke(hero, with: .color(Color(hex: 0xF2A97C).opacity(0.95)), lineWidth: 1.8)

        case .types:
            let rows = sky.typeRows
            for (i, row) in rows.rows.enumerated() {
                let o = fade(t, Double(i) * 0.1, Double(i) * 0.1 + 0.4)
                ctx.draw(Text(row.name).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Brand.Color.textPrimary.opacity(o)),
                         at: CGPoint(x: rect.minX, y: row.y - 11), anchor: .leading)
                ctx.draw(mono(row.count.formatted(), 13, WrappedInk.label.opacity(o)),
                         at: CGPoint(x: rect.maxX, y: row.y - 11), anchor: .trailing)
            }

        case .friend:
            guard let f = w.friend else { return }
            // One ring for every day you met, dated like a contour line.
            let n = sky.friendDates.count
            let maxR = min(rect.width, rect.height) / 2 - 8
            let first: CGFloat = 34
            let step = min(22, (maxR - first) / CGFloat(max(1, n - 1)))
            let every = max(1, Int((17 / step).rounded(.up)))
            let c = CGPoint(x: rect.midX, y: rect.midY)
            let tint = WrappedInk.light(w.lights[f.light].rarity)
            for (k, date) in sky.friendDates.enumerated() {
                let o = fade(t, Double(k) / Double(n) * 0.7, Double(k) / Double(n) * 0.7 + 0.3)
                let r = first + step * CGFloat(k) - 6 * CGFloat(1 - o)
                let dated = (n - 1 - k) % every == 0
                let text = dated ? ctx.resolve(mono(date, 11, Brand.Color.textPrimary.opacity(o))) : nil
                // Leaves a gap at the top for the date.
                let gap = text.map { Double(($0.measure(in: CGSize(width: 120, height: 20)).width / 2 + 5) / r) } ?? 0
                var ring = Path()
                ring.addArc(center: c, radius: r, startAngle: .radians(-.pi / 2 + gap),
                            endAngle: .radians(1.5 * .pi - gap), clockwise: false)
                ctx.stroke(ring, with: .color(tint.opacity(o * (0.7 - 0.4 * Double(k) / Double(n)))), lineWidth: 1.4)
                if let text { ctx.draw(text, at: CGPoint(x: c.x, y: c.y - r)) }
            }

        case .records:
            let v = sky.side
            var axis = Path()
            axis.move(to: CGPoint(x: v.origin.x, y: v.origin.y - v.height * CGFloat(fade(t, 0, 0.6))))
            axis.addLine(to: v.origin)
            axis.addLine(to: CGPoint(x: v.origin.x + v.width * CGFloat(fade(t, 0, 0.6)), y: v.origin.y))
            ctx.stroke(axis, with: .color(line.opacity(0.45)), lineWidth: 1)
            let o = fade(t, 0.2, 0.7)
            for m in altitudeTicks(v.topMeters, units.altitude) {
                var tick = Path()
                tick.move(to: CGPoint(x: v.origin.x, y: v.y(m)))
                tick.addLine(to: CGPoint(x: v.origin.x + v.width, y: v.y(m)))
                ctx.stroke(tick, with: .color(line.opacity(0.13 * o)), lineWidth: 1)
                ctx.draw(mono(units.altitude.format(meters: m), 11, WrappedInk.label.opacity(o)),
                         at: CGPoint(x: v.origin.x + 5, y: v.y(m) - 8), anchor: .leading)
            }
            for m in distanceTicks(v.farMeters, units.distance) {
                ctx.draw(mono(whole(units.distance, m), 11, WrappedInk.label.opacity(o)),
                         at: CGPoint(x: v.x(m), y: v.origin.y + 13))
            }
            ctx.draw(mono("YOU", 11, Brand.Color.cyan.opacity(o)), at: CGPoint(x: v.origin.x + 2, y: v.origin.y + 13))
            ctx.fill(Path(ellipseIn: CGRect(x: v.origin.x - 3.5, y: v.origin.y - 3.5, width: 7, height: 7)),
                     with: .color(Brand.Color.cyan.opacity(o)))

        case .sky:
            dome(&ctx, WrappedDome(sky.stage), directions: w.chartsDirections, lines: sky.constellation, t: t)
        }
    }

    /// The two ends of the longest route, named.
    static func routeEnds(_ ctx: inout GraphicsContext, _ sky: WrappedSky, t: Double) {
        guard let r = sky.wrapped.longestRoute else { return }
        for (p, at) in [(r.from, 0.35), (r.to, 0.9)] {
            let hit = sky.globe.project(WrappedGlobe.unit(p.lat, p.lon))
            guard hit.visible else { continue }
            let o = fade(t, at, at + 0.1)
            ctx.fill(Path(ellipseIn: CGRect(x: hit.p.x - 3.5, y: hit.p.y - 3.5, width: 7, height: 7)),
                     with: .color(constellationInk.opacity(o)))
            label(&ctx, p.code, near: hit.p, in: sky.stage.rect, color: Brand.Color.textPrimary.opacity(o))
        }
    }

    // MARK: Side-view labels

    static func whole(_ unit: DistanceUnit, _ m: Double) -> String {
        "\(Int(unit.value(meters: m).rounded()).formatted()) \(unit.symbol)"
    }

    private static func altitudeTicks(_ top: Double, _ unit: AltitudeUnit) -> [Double] {
        let step: Double = switch unit {
        case .feet: top > 6000 ? 10_000 * 0.3048 : 2_000 * 0.3048
        case .meters: top > 6000 ? 3000 : 1000
        }
        return Array(stride(from: step, to: top * 0.93, by: step))
    }

    private static func distanceTicks(_ far: Double, _ unit: DistanceUnit) -> [Double] {
        let one: Double = unit == .miles ? 1609.344 : 1000
        // Far enough apart on the square-root scale not to touch each other.
        var out: [Double] = []
        for n in [1.0, 5, 20, 50, 100, 200] where n * one < far * 0.97 {
            let gap = (n * one / far).squareRoot() - ((out.last ?? 0) / far).squareRoot()
            if gap > 0.16 { out.append(n * one) }
        }
        return out
    }

    /// Highest, farthest, fastest: a ring on the light and its number.
    static func records(_ ctx: inout GraphicsContext, _ sky: WrappedSky, t: Double, units: DisplayUnits) {
        let w = sky.wrapped
        let rect = sky.stage.rect
        let v = sky.side
        let o = fade(t, 0.55, 1)
        // One catch can hold several records; it gets one label, two lines.
        var byCatch: [(record: YearWrapped.Record, words: [String])] = []
        func add(_ r: YearWrapped.Record?, _ text: (Double) -> String) {
            guard let r else { return }
            if let k = byCatch.firstIndex(where: {
                $0.record.light == r.light && $0.record.altitudeMeters == r.altitudeMeters
                    && $0.record.groundMeters == r.groundMeters
            }) {
                byCatch[k].words.append(text(r.value))
            } else {
                byCatch.append((r, [text(r.value)]))
            }
        }
        add(w.highest) { "HIGHEST \(units.altitude.format(meters: $0))" }
        add(w.farthest) { "FARTHEST \(whole(units.distance, $0))" }
        add(w.fastest) { "FASTEST \(units.speed.format(mps: $0))" }

        var taken: [CGRect] = []
        for item in byCatch {
            let p = CGPoint(x: v.x(item.record.groundMeters), y: v.y(item.record.altitudeMeters))
            let light = w.lights[item.record.light]
            if v.point(light) != p {
                // The same plane on another day: its light is elsewhere.
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)),
                         with: .color(WrappedInk.light(light.rarity).opacity(o)))
            }
            let text = ctx.resolve(mono(item.words.joined(separator: "\n"), 11, Brand.Color.textPrimary.opacity(o)))
            let size = text.measure(in: CGSize(width: 220, height: 80))
            // Try above, below, then further down until nothing overlaps.
            let left = min(max(rect.minX + 4, p.x - size.width / 2), rect.maxX - size.width)
            var box = CGRect(x: left, y: p.y - size.height - 13, width: size.width, height: size.height)
            if taken.contains(where: { $0.insetBy(dx: -4, dy: -3).intersects(box) }) {
                box.origin.y = p.y + 13
            }
            var tries = 0
            while tries < 8, taken.contains(where: { $0.insetBy(dx: -4, dy: -3).intersects(box) }) {
                box.origin.y += size.height + 5
                tries += 1
            }
            taken.append(box)
            ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)),
                       with: .color(Brand.Color.textPrimary.opacity(0.9 * o)), lineWidth: 1.2)
            // Dark plate, so lights behind the words don't break them up.
            ctx.fill(Path(roundedRect: box.insetBy(dx: -5, dy: -3), cornerRadius: 4),
                     with: .color(Color(hex: 0x081226).opacity(0.82 * o)))
            ctx.draw(text, in: box)
        }
    }

    private static func label(_ ctx: inout GraphicsContext, _ s: String, near p: CGPoint, in rect: CGRect,
                              color: Color) {
        let text = ctx.resolve(mono(s, 12, color))
        let size = text.measure(in: CGSize(width: 100, height: 30))
        let right = p.x + 9 + size.width < rect.maxX
        // Off to one side and a little low: the routes leave the point itself.
        let box = CGRect(x: right ? p.x + 9 : p.x - 9 - size.width, y: p.y + 7,
                         width: size.width, height: size.height)
        ctx.fill(Path(roundedRect: box.insetBy(dx: -3, dy: -1), cornerRadius: 3),
                 with: .color(Color(hex: 0x081226).opacity(0.7)))
        ctx.draw(text, in: box)
    }

    // MARK: The chart

    static func dome(_ ctx: inout GraphicsContext, _ d: WrappedDome, directions: Bool,
                     lines: [(YearWrapped.SkyPoint, YearWrapped.SkyPoint)], t: Double) {
        let line = WrappedInk.line
        let full = CGRect(x: d.center.x - d.radius, y: d.center.y - d.radius, width: d.radius * 2, height: d.radius * 2)
        let o = fade(t, 0, 0.5)
        ctx.fill(Path(ellipseIn: full), with: .radialGradient(
            Gradient(colors: [Color(hex: 0x050A1A).opacity(0.85 * o), Color(hex: 0x0A1530).opacity(0.62 * o)]),
            center: d.center, startRadius: 0, endRadius: d.radius))
        for k in directions ? [1, 2, 3] : [3] {
            let r = d.radius * CGFloat(k) / 3
            ctx.stroke(Path(ellipseIn: CGRect(x: d.center.x - r, y: d.center.y - r, width: r * 2, height: r * 2)),
                       with: .color(line.opacity((k == 3 ? 0.65 : 0.16) * o)), lineWidth: k == 3 ? 1.2 * d.scale : 0.8)
        }
        guard directions else { return }
        // Compass graduations around the horizon.
        for deg in stride(from: 0, to: 360, by: 10) {
            let a = CGFloat(deg) * .pi / 180
            let long = deg % 90 == 0
            let inner = d.radius - (long ? 9 : 4) * d.scale
            var tick = Path()
            tick.move(to: CGPoint(x: d.center.x + sin(a) * inner, y: d.center.y - cos(a) * inner))
            tick.addLine(to: CGPoint(x: d.center.x + sin(a) * d.radius, y: d.center.y - cos(a) * d.radius))
            ctx.stroke(tick, with: .color(line.opacity((long ? 0.9 : 0.4) * o)), lineWidth: d.scale)
        }
        for (s, deg) in [("N", 0.0), ("E", 90), ("S", 180), ("W", 270)] {
            let a = CGFloat(deg) * .pi / 180
            let r = d.radius - 18 * d.scale
            ctx.draw(mono(s, 11 * d.scale, WrappedInk.label.opacity(o)),
                     at: CGPoint(x: d.center.x + sin(a) * r, y: d.center.y - cos(a) * r))
        }
        let reach = fade(t, 0.35, 1) * Double(lines.count)
        var path = Path()
        for (k, pair) in lines.enumerated() where Double(k) < reach {
            let a = d.point(pair.0), b = d.point(pair.1)
            let f = CGFloat(min(1, reach - Double(k)))
            path.move(to: a)
            path.addLine(to: CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
        }
        ctx.stroke(path, with: .color(constellationInk.opacity(0.75)), lineWidth: 1.1 * d.scale)
    }

    static let constellationInk = Color(hex: 0xF2A97C)
}

// MARK: - The live sky

struct WrappedSkyView: View {
    let sky: WrappedSky
    let move: WrappedMove
    var units: DisplayUnits = UnitPreferences.shared.units
    /// A still frame: Reduce Motion, and tests.
    var still = false
    /// Covered by the share sheet, or busy drawing the poster.
    var paused = false
    /// The lights have landed. Twinkling needs far fewer frames than flying.
    @State private var landed = false

    var body: some View {
        Group {
            if still {
                Canvas { ctx, _ in paint(&ctx, elapsed: 60, twinkle: nil) }
            } else {
                TimelineView(.animation(minimumInterval: landed && move.page != .routes ? 1 / 20 : 1 / 60, paused: paused)) { time in
                    Canvas { ctx, _ in
                        paint(&ctx, elapsed: time.date.timeIntervalSince(move.start),
                              twinkle: time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000))
                    }
                }
            }
        }
        .task(id: move.start) {
            landed = false
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { landed = true }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func paint(_ ctx: inout GraphicsContext, elapsed: Double, twinkle: Double?) {
        // The old page's instrument leaves fast, the new one draws itself in
        // as the lights arrive.
        if let old = move.previous, elapsed < 0.3 {
            var c = ctx
            c.opacity = max(0, 1 - elapsed / 0.3)
            WrappedPainter.instrument(&c, old, sky, t: 1, units: units)
        }
        let t = min(1, max(0, (elapsed - 0.45) / 1.4))
        if t > 0 { WrappedPainter.instrument(&ctx, move.page, sky, t: t, units: units) }
        var spots = still ? sky.spots(move.page, drift: 0) : move.spots(sky, elapsed: elapsed)
        if let twinkle {
            // Barely, where they are packed: a flickering number looks broken.
            let depth = WrappedPainter.isPacked(move.page, count: spots.count) ? 0.04 : 0.14
            for j in spots.indices {
                let l = sky.wrapped.lights[sky.shown[j]]
                spots[j].a *= CGFloat(1 - depth + depth * sin(twinkle * (0.7 + l.seedA * 1.6) + l.seedB * 40))
            }
        }
        WrappedPainter.lights(&ctx, spots, tiers: sky.tiers,
                              packed: WrappedPainter.isPacked(move.page, count: spots.count))
        // Words the lights must not cover go on last.
        if move.page == .records, t > 0 { WrappedPainter.records(&ctx, sky, t: t, units: units) }
        if move.page == .routes, t > 0 { WrappedPainter.routeEnds(&ctx, sky, t: t) }
    }
}
