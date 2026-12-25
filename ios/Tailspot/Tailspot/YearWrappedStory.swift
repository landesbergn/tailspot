//
//  YearWrappedStory.swift
//  Tailspot
//
//  What each page of Tailspot Wrapped draws, as a function of the seconds
//  since it opened. Nothing here keeps time or handles touches; the player
//  (YearWrappedView.swift) and the share images (YearWrappedShare.swift)
//  both call `draw`.
//
//  Every page is one thing from flying doing its job: runway numbers rushing
//  past, passport stamps, a contrail that is the running total, a seat map
//  with a seat per day, a cabin window through the busiest hour, terminal
//  signs, an altimeter, a boarding pass. The planes themselves are the
//  user's own cards and photos, never a drawing of one.
//

import SwiftUI
import UIKit

final class WrappedStory {
    typealias Page = YearWrapped.Page
    private typealias M = WrappedMotion
    private typealias F = WrappedFont

    let wrapped: YearWrapped
    let units: DisplayUnits
    let handle: String?
    let media: WrappedMedia
    /// The cards offered, with anything chosen from the full list in front.
    var picks: [YearWrapped.Pick]
    var chosen = 0

    private let calendar: YearWrappedCalendar
    private let shortDays: [String]
    private let months: [String]
    private let hourNames: [String]
    /// Where the pick cards have slid to, in cards.
    private var shown = 0.0
    private var lastPickDraw: Double?
    /// The contrail's path, in artboard points.
    private var trail: [CGPoint] = []

    init(_ wrapped: YearWrapped, units: DisplayUnits, handle: String?, media: WrappedMedia, locale: Locale = .current) {
        self.wrapped = wrapped
        self.units = units
        self.handle = handle
        self.media = media
        picks = wrapped.picks
        calendar = YearWrappedCalendar(year: wrapped.year)
        shortDays = YearWrappedDates.shortDays(calendar, locale: locale)
        months = YearWrappedDates.shortMonths(locale: locale)
        hourNames = (0..<24).map { YearWrappedDates.hour($0, locale: locale) }
        if let first = wrapped.points.first, let last = wrapped.points.last, last.day > first.day {
            trail = Self.flown((0...1200).map { i in
                let u = Double(i) / 1200
                let day = M.mix(Double(first.day), Double(last.day), u)
                return CGPoint(x: 34 + u * 292, y: 704 - total(at: day) / Double(max(1, wrapped.planeCount)) * 424)
            })
        }
    }

    /// The path a plane could fly along a jagged line: evenly spaced points
    /// with the corners rounded, still starting and ending where it did.
    static func flown(_ line: [CGPoint], spacing: Double = 2.5) -> [CGPoint] {
        guard var last = line.first, let end = line.last else { return [] }
        var even = [last]
        for p in line.dropFirst() {
            while true {
                let d = hypot(p.x - last.x, p.y - last.y)
                guard d >= spacing else { break }
                last = CGPoint(x: last.x + (p.x - last.x) * spacing / d, y: last.y + (p.y - last.y) * spacing / d)
                even.append(last)
            }
        }
        even.append(end)
        for _ in 0..<3 {
            var sums = [CGPoint.zero]
            for p in even { sums.append(CGPoint(x: sums.last!.x + p.x, y: sums.last!.y + p.y)) }
            even = even.indices.map { i in
                let r = min(i, even.count - 1 - i, 9), n = Double(2 * r + 1)
                return CGPoint(x: (sums[i + r + 1].x - sums[i - r].x) / n, y: (sums[i + r + 1].y - sums[i - r].y) / n)
            }
        }
        return even
    }

    var pick: YearWrapped.Pick { picks[min(chosen, picks.count - 1)] }

    /// Pages whose background is light enough to need dark marks.
    static func isLight(_ page: Page) -> Bool {
        [.passport, .hours, .signs, .farthest, .pick, .result].contains(page)
    }

    /// When the page has finished saying its piece, and Next appears.
    func length(_ page: Page) -> Double {
        switch page {
        case .runway: 5.2
        case .passport: 0.9 + Double(wrapped.stamps.count) * 0.42
        case .climb: 5.8
        case .seats: 5.2
        case .hours: 5.8
        case .signs: 5.8
        case .highest: climbSeconds + 1.3
        case .fastest: 5
        case .farthest: 6.2
        case .route: 5.8
        case .pick: 1.2
        case .result: 1.6
        case .end: 3
        }
    }

    /// When nothing on the page moves any more, so it can stop being redrawn
    /// (people leave a page up while they talk about it). nil: it never rests.
    func rest(_ page: Page) -> Double? {
        switch page {
        case .runway: 5.8
        case .passport: length(page) + 1.5
        case .seats: 6
        case .signs: 9
        case .farthest: 7.5
        case .route: 6
        case .result: 3
        case .end: 5.5
        case .climb, .hours, .highest, .fastest, .pick: nil
        }
    }

    /// Taps on the phone, in step with what lands on the page.
    func beats(_ page: Page) -> [(at: Double, weight: WrappedThump.Weight)] {
        switch page {
        case .passport: wrapped.stamps.indices.map { (0.83 + Double($0) * 0.42, .light) }
        case .highest: [(0.8 + climbSeconds, .medium)]
        case .farthest: [(5.05, .medium)]
        case .result: [(0.89, .heavy)]
        case .end: [(2.43, .medium)]
        default: []
        }
    }

    // MARK: - Words

    private func n(_ v: Double) -> String { Int(v.rounded()).formatted() }
    private func n(_ v: Int) -> String { v.formatted() }
    private func planes(_ v: Int) -> String { CountCopy.phrase(v, singular: "plane") }
    private func day(_ key: String) -> String { YearWrappedDates.day(key) }

    /// "Boeing 737-800s", "Global Expresses"
    static func plural(_ name: String) -> String {
        guard let last = name.lowercased().last else { return name }
        return name + (last == "s" || last == "x" ? "es" : "s")
    }

    private var feet: Bool { units.altitude == .feet }
    /// Feet, in the user's unit.
    private func altitude(_ ft: Double) -> Double { feet ? ft : ft / 3.28084 }
    private func speed(_ mph: Double) -> Double {
        switch units.speed {
        case .mph: mph
        case .kph: mph * 1.609344
        case .knots: mph / 1.150779
        }
    }
    private func distance(_ mi: Double) -> Double { units.distance == .miles ? mi : mi * 1.609344 }

    private var topFeet: Double { (wrapped.highest?.value ?? 0) * 3.28084 }
    private var topMph: Double { (wrapped.fastest?.value ?? 0) * 2.23694 }
    private var farMiles: Double { (wrapped.farthest?.value ?? 0) / 1609.344 }
    private var routeMiles: Double { (wrapped.longestRoute?.meters ?? 0) / 1609.344 }
    private var busiestHour: Int { wrapped.hours.indices.max { (wrapped.hours[$0], $1) < (wrapped.hours[$1], $0) } ?? 0 }
    private func tenths(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }

    /// When a page is drawn ahead of time, everything on it has come in.
    func warmTime(_ page: Page) -> Double { page == .end ? length(page) : length(page) * 0.75 }

    /// The page's title on one line. The last page draws its own.
    func title(_ page: Page) -> String {
        page == .end ? "My \(String(wrapped.year)) on Tailspot" : headline(page).joined(separator: " ")
    }

    /// The headline, one or two lines.
    func headline(_ page: Page) -> [String] {
        switch page {
        case .runway: []
        case .passport: ["You caught planes", "in \(n(wrapped.placeCount)) places"]
        case .climb: ["Your best day was", day(wrapped.bestDay.dayKey)]
        case .seats: ["You caught planes", "on \(n(wrapped.daysOut)) days"]
        case .hours: ["Your busiest hour", "is \(hourNames[busiestHour])"]
        case .signs:
            ["You caught \(n(wrapped.race?.winner.totals.last ?? 0))", Self.plural(wrapped.race?.winner.name ?? "")]
        case .highest: ["Your highest catch,", "\(n(altitude(topFeet))) \(units.altitude.name.lowercased())"]
        case .fastest: ["Your fastest catch,", "\(n(speed(topMph))) \(units.speed.symbol)"]
        case .farthest: ["Your farthest catch,", "\(tenths(distance(farMiles))) \(units.distance.spokenName) away"]
        case .route: ["You caught a plane", "flying \(n(distance(routeMiles))) \(units.distance.spokenName)"]
        case .pick: ["Pick your catch", "of the year"]
        case .result: ["My Tailspot", "catch of the year"]
        case .end: []
        }
    }

    /// The whole page for VoiceOver.
    func spoken(_ page: Page) -> String {
        let head = title(page)
        func about(_ r: YearWrapped.CatchRef?) -> String {
            guard let r else { return "." }
            return ". \(r.name)\(r.place.map { ", \($0)" } ?? ""), \(day(r.dayKey))."
        }
        switch page {
        case .runway: return "\(planes(wrapped.planeCount)) caught in \(String(wrapped.year))."
        case .passport:
            return head + ". " + wrapped.stamps.map { "\($0.place), \(planes($0.planes))" }.joined(separator: ". ") + "."
        case .climb: return "\(head), with \(planes(wrapped.bestDay.planes))."
        case .seats:
            let run = wrapped.streak.map { " Your longest run was \($0.days) days in a row, from \(shortDays[$0.first]) to \(shortDays[$0.last])." }
            return "\(head).\(run ?? "")"
        case .hours: return "\(head), with \(planes(wrapped.hours[busiestHour]))."
        case .signs:
            let rest = (wrapped.race?.runners ?? []).dropFirst().prefix(4).map { "\($0.name), \($0.totals.last ?? 0)" }
            return "\(head). Then \(rest.joined(separator: ". "))."
        case .highest: return head + about(wrapped.highest?.ref)
        case .fastest: return head + about(wrapped.fastest?.ref)
        case .farthest: return head + about(wrapped.farthest?.ref)
        case .route:
            guard let r = wrapped.longestRoute else { return head }
            return "\(head), \(r.from.city) to \(r.to.city). \(r.ref.name), flight \(r.flight), \(day(r.ref.dayKey))."
        case .pick: return "\(head). Showing \(chosen + 1) of \(picks.count): \(pick.ref.name), \(pick.reason)."
        case .result: return "\(head): \(pick.ref.name), \(day(pick.ref.dayKey))."
        case .end:
            let cells = statCells.map { "\($0.label.lowercased()) \(self.value($0.value)) \($0.unit)" }.joined(separator: ", ")
            return "Your \(String(wrapped.year)) on Tailspot. \(planes(wrapped.planeCount)). \(cells.isEmpty ? "" : cells + ". ")Catch of the year: \(pick.ref.name)."
        }
    }

    // MARK: - Draw

    /// `clean` leaves out what belongs to the player: the share image of the
    /// same page has the app's name where the buttons were.
    func draw(_ page: Page, _ t: Double, on p: WrappedPen, drag: Double = 0, clean: Bool = false, still: Bool = false) {
        switch page {
        case .runway: runway(p, t)
        case .passport: passport(p, t)
        case .climb: climb(p, t)
        case .seats: seats(p, t)
        case .hours: hours(p, t)
        case .signs: signs(p, t)
        case .highest: highest(p, t)
        case .fastest: fastest(p, t)
        case .farthest: farthest(p, t)
        case .route: route(p, t)
        case .pick: pickPage(p, t, drag: drag, still: still)
        case .result: result(p, t, clean: clean)
        case .end: end(p, t, clean: clean)
        }
        let ink: WrappedInk = switch page {
        case .passport: WrappedInk(0x14323A)
        case .hours: WrappedInk(0x26282C)
        case .farthest: WrappedInk(0x3A1A2C)
        case .signs, .pick, .result: .black
        default: .white
        }
        p.head(headline(page), ink)
    }

    // MARK: Runway

    /// The counts painted along the runway on the way to the total.
    static func milestones(_ n: Int) -> [Int] {
        guard n > 8 else { return Array(1...max(1, n)) }
        let p = Int(pow(10, Double(String(n).count - 1)))
        let lead = Double(n) / Double(p)
        let step = max(1, lead < 2.5 ? p / 5 : lead < 5 ? p / 2 : p)
        return stride(from: step, to: Int((Double(n) * 0.9).rounded(.up)), by: step) + [n]
    }

    private func runway(_ p: WrappedPen, _ t: Double) {
        let marks = Self.milestones(wrapped.planeCount), gap = 640.0, mid = p.H / 2
        let end = Double(marks.count) * gap
        func travelled(_ t: Double) -> Double {
            let u = M.clamp((t - 0.1) / 5.2)
            return end * (u < 0.35 ? 0.99 * u * u / 0.35 : M.mix(0.3465, 1, 1 - pow(1 - (u - 0.35) / 0.65, 3)))
        }
        let s = travelled(t), v = M.clamp((s - travelled(t - 1 / 60)) / 38)

        // Grass, tarmac, tyre marks, edge lines and lights, all sliding by.
        p.ground(WrappedInk(0x4F7F3A))
        var y = p.top - 160 + s.truncatingRemainder(dividingBy: 160)
        while y < p.bottom { p.rect(p.left, y, p.right - p.left, 80, WrappedInk(0x5A8C42)); y += 160 }
        p.rect(16, p.top, p.W - 32, p.bottom - p.top, WrappedInk(0x3B3E43))
        for i in 0..<26 {
            let k = Double(i), len = 260 + M.scatter(k) * 520
            let at = (M.scatter(k + 50) * 2600 + s).truncatingRemainder(dividingBy: 2600) - len
            p.rect((i % 2 == 1 ? 118 : 262) + (M.scatter(k + 9) - 0.5) * 64, at, 3 + M.scatter(k + 3) * 5, len, WrappedInk(0x141518), 0.22)
        }
        for x in [26, p.W - 31] { p.rect(x, p.top, 5, p.bottom - p.top, .paint) }
        y = p.top - 120 + s.truncatingRemainder(dividingBy: 120)
        while y < p.bottom + 120 {
            for x in [10, p.W - 10] { p.dot(x, y, 3.2, WrappedInk(0xFFF6C8)) }
            y += 120
        }

        for k in 0...marks.count {
            let y = mid - Double(k) * gap + s, last = k == marks.count
            if k > 0 {
                for j in 0..<3 {
                    // Below the total they start as far off as they end above it.
                    if last, j == 2 { continue }
                    let yy = y + gap / 2 + Double(j - 1) * 92 + (last ? 74 : 0)
                    if yy > p.top - 60, yy < p.bottom + 60 { p.rect(p.W / 2 - 5, yy - 28 - v * 14, 10, 56 + v * 28, .paint) }
                }
            }
            if last {
                for j in 0..<4 { p.rect(p.W / 2 - 5, y - 330 - Double(j) * 92, 10, 56, .paint) }
                continue
            }
            guard y > p.top - 400, y < p.bottom + 400 else { continue }
            // At speed the numbers smear.
            for b in stride(from: v > 0.25 ? 2 : 0, through: 0, by: -1) {
                p.save()
                p.fade(b > 0 ? 0.22 : 1 - v * 0.25)
                p.digits(k == 0 ? String(wrapped.year) : n(marks[k - 1]), p.W / 2, y - Double(b) * v * 46, 300, 250)
                p.restore()
            }
        }
        if mid + s < p.bottom + 700 {
            for i in 0..<8 { p.rect(48 + Double(i) * 38 + (i > 3 ? 10 : 0), mid + s + 224, 22, 190, .paint) }
        }
        let landing = mid - end + s
        if landing > p.top - 500 {
            p.digits(n(wrapped.planeCount), p.W / 2, landing, wrapped.planeCount > 999 ? 312 : 304, 350)
            p.text("\(wrapped.planeCount == 1 ? "plane" : "planes") caught in \(String(wrapped.year))",
                   p.W / 2, landing + 235, F.display(31), .paint, .center)
        }
    }

    // MARK: Passport

    private static let stampInks = [0x1C4FA1, 0xC22F36, 0x1F7A4D, 0x5B3A8E, 0xB3541E, 0x0F6B7A, 0xA32665, 0x2B2F77]
        .map { WrappedInk(UInt32($0)) }
    private static let stampSpots: [(Double, Double, Double)] = [
        (112, 262, -0.14), (284, 300, 0.1), (108, 400, 0.09), (282, 438, -0.12),
        (112, 540, -0.08), (288, 576, 0.14), (106, 684, 0.12), (280, 716, -0.07),
    ]

    private func passport(_ p: WrappedPen, _ t: Double) {
        let stamps = wrapped.stamps
        p.ground(WrappedInk(0xD5E6E4))
        let paper = WrappedSky.paperFrame
        p.picture(WrappedSky.paper, paper.minX, paper.minY, paper.width, paper.height)
        let few = stamps.count < 4
        for (i, s) in stamps.enumerated() {
            let a = (t - 0.7 - Double(i) * 0.42) / 0.16
            guard a > 0 else { continue }
            let spot = few ? (p.W / 2 + (i > 0 ? 26 : -22), 340 + Double(i) * 180, i > 0 ? 0.1 : -0.12) : Self.stampSpots[i]
            p.save()
            p.move(spot.0, spot.1)
            p.turn(spot.2)
            // Comes down on the page, presses in, and lets go.
            let press = a < 1 ? M.mix(1.45, 0.965, a * a) : M.mix(0.965, 1, M.out((a - 1) / 1.1))
            p.scale(press * (few ? 1.35 : 1))
            p.fade(M.mix(0, 0.88, a))
            stamp(p, shape: i % 4, Self.stampInks[i % 8], "Since \(YearWrappedDates.shortDay(s.firstDayKey))", s.place, planes(s.planes))
            p.restore()
        }
    }

    private func stamp(_ p: WrappedPen, shape k: Int, _ c: WrappedInk, _ above: String, _ name: String, _ below: String) {
        let w = 162.0, h = k == 0 ? 112.0 : k == 3 ? 108 : 92
        func outline(_ o: Double) -> Path {
            switch k {
            case 0: return Path(ellipseIn: CGRect(x: -w / 2 - o, y: -h / 2 - o, width: w + 2 * o, height: h + 2 * o))
            case 1: return WrappedPen.round(-w / 2 - o, -h / 2 - o, w + 2 * o, h + 2 * o, 8)
            case 2:
                let q = 22.0
                return WrappedPen.path([(-w / 2 - o + q, -h / 2 - o), (w / 2 + o - q, -h / 2 - o), (w / 2 + o, 0),
                                        (w / 2 + o - q, h / 2 + o), (-w / 2 - o + q, h / 2 + o), (-w / 2 - o, 0)])
            default:
                let r = h / 2 + 14 + o
                return Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
            }
        }
        p.g.stroke(outline(0), with: .color(c.color()), lineWidth: 3.5)
        p.g.stroke(outline(-6), with: .color(c.color()), lineWidth: 1.4)
        p.text(name, 0, 9, F.display(27), c, .center, max: k == 3 ? 108 : k == 2 ? 118 : 132)
        p.text(above, 0, -21, F.label(13), c, .center)
        p.text(below, 0, 30, F.label(13), c, .center)
    }

    // MARK: Contrail

    private static let navy = WrappedInk(0x0B2B57)

    /// The running total between two recorded days, on a curve that never
    /// dips (a cubic with its slopes held to the neighbours').
    private func total(at k: Double) -> Double {
        let c = wrapped.points
        var j = 1
        while j < c.count - 1, Double(c[j].day) < k { j += 1 }
        func slope(_ i: Int) -> Double? {
            guard i >= 1, i < c.count else { return nil }
            return Double(c[i].total - c[i - 1].total) / Double(max(1, c[i].day - c[i - 1].day))
        }
        func tangent(_ i: Int) -> Double {
            switch (slope(i), slope(i + 1)) {
            case let (a?, b?): a * b <= 0 ? 0 : 2 * a * b / (a + b)
            case let (a?, nil): a
            case let (nil, b?): b
            default: 0
            }
        }
        let a = c[j - 1], b = c[j], h = Double(max(1, b.day - a.day)), u = M.clamp((k - Double(a.day)) / h)
        let u2 = u * u, u3 = u2 * u
        return (2 * u3 - 3 * u2 + 1) * Double(a.total) + (u3 - 2 * u2 + u) * h * tangent(j - 1)
            + (-2 * u3 + 3 * u2) * Double(b.total) + (u3 - u2) * h * tangent(j)
    }

    private func climb(_ p: WrappedPen, _ t: Double) {
        p.sky([(0, WrappedInk(0x0C3F8C)), (0.3, WrappedInk(0x1B66BC)), (0.62, WrappedInk(0x3F93DB)), (0.86, WrappedInk(0x7DBCEB)),
               (1, WrappedInk(0xA9D5F3))])
        guard trail.count > 1, let first = wrapped.points.first, let last = wrapped.points.last else { return }
        let a0 = Double(first.day), a1 = Double(last.day), u = M.inOut((t - 0.4) / 4.4)
        func X(_ k: Double) -> Double { 34 + (k - a0) / (a1 - a0) * 292 }
        /// Where on the path a day falls.
        func place(_ k: Double) -> Int { trail.firstIndex { $0.x >= X(k) - 0.01 } ?? trail.count - 1 }
        // High wisps, then clouds that are nearer, whiter and quicker the
        // lower they sit. They keep below the trail, which is white too.
        for (x, y, w, tilt) in [(250.0, 236.0, 150.0, -0.10), (30, 300, 120, -0.07), (120, 262, 90, -0.12)] {
            p.wisp(x - t * 1.5, y, w, tilt, 0.16)
        }
        for (i, c) in [(270.0, 520.0, 1.7, 0.45), (420, 584, 2.6, 0.6), (180, 640, 2.0, 0.7), (330, 694, 4.2, 0.95)].enumerated() {
            let span = p.right - p.left + 260, x = (c.0 - p.left + 200 - t * (2 + Double(i) * 2)).truncatingRemainder(dividingBy: span)
            p.cloud((x < 0 ? x + span : x) + p.left - 200, c.1, c.2, c.3, kind: i)
        }
        // The bank the plane climbed out of.
        for (i, c) in [(-70.0, 838.0, 4.6), (110, 852, 5.4), (285, 842, 4.8), (0, 880, 6.5), (210, 884, 6.5)].enumerated() {
            p.cloud(c.0 - sin(t * 0.12 + Double(i)) * 5, c.1, c.2, kind: i + 1)
        }
        for s in calendar.monthStarts where Double(s) > a0 && Double(s) < a1 {
            p.line([(X(Double(s)), 738), (X(Double(s)), 746)], Self.navy, 1.4, 0.5, cap: .butt)
        }
        let now = M.mix(a0, a1, u)
        // Between two points of the path, so the plane glides.
        let x = X(now), upper = max(1, place(now)), p0 = trail[upper - 1], p1 = trail[upper]
        let part = p1.x > p0.x ? M.clamp((x - p0.x) / (p1.x - p0.x)) : 1
        let tip = (M.mix(p0.x, p1.x, part), M.mix(p0.y, p1.y, part))
        func heading(_ i: Int) -> Double {
            let a = trail[max(0, i - 3)], b = trail[min(trail.count - 1, i + 3)]
            return atan2(b.y - a.y, b.x - a.x)
        }
        let ang = heading(upper)
        // Two trails, wider the older they are, starting just behind the tail.
        // Each is one filled shape: hundreds of short strokes would show
        // their joins and take longer to draw.
        let newest = upper - 7
        if newest > 1 {
            for side in [-1.0, 1.0] {
                var over: [CGPoint] = [], under: [CGPoint] = []
                for i in stride(from: 0, through: newest, by: 2) {
                    let age = Double(upper - i) / Double(trail.count), an = heading(i), half = 1.3 + age * 2.25
                    let o = side * (7 + 2.5 * age), nx = -sin(an), ny = cos(an)
                    over.append(CGPoint(x: trail[i].x + nx * (o + half), y: trail[i].y + ny * (o + half)))
                    under.append(CGPoint(x: trail[i].x + nx * (o - half), y: trail[i].y + ny * (o - half)))
                }
                var ribbon = Path()
                ribbon.addLines(over + under.reversed())
                ribbon.closeSubpath()
                p.fill(ribbon, .white)
            }
        }
        let bob = u >= 1 ? sin(t * 2.2) * 1.6 : 0
        p.icon("airplane", tip.0 + cos(ang) * 8, tip.1 + sin(ang) * 8 + bob, 50, .white, turn: ang)

        let lx = M.clamp(tip.0 - 6, 86, p.W - 86), landed = M.clamp((t - 4.9) / 0.3), shown = M.clamp((t - 0.6) / 0.3)
        if shown > 0 {
            p.save()
            p.fade(shown)
            p.save()
            p.fade(1 - landed)
            p.text(shortDays[min(shortDays.count - 1, max(0, Int(now.rounded())))], lx, tip.1 - 66, F.label(15), .white, .center)
            p.restore()
            p.text(planes(max(1, Int(total(at: now).rounded()))), lx, tip.1 - 38, F.display(27), .white, .center)
            p.restore()
        }

        // The best day, called out on the trail.
        let best = wrapped.bestDay, spot = trail[place(Double(best.day))], bx = spot.x, by = spot.y, a = M.out((t - 5.1) / 0.45)
        if a > 0 {
            let s = "\(n(best.planes)) in one day", tw = p.width(s, F.display(22)) + 26
            let onLeft = bx > 190, x0 = onLeft ? bx - 32 - tw : bx + 32, y = by + (1 - a) * 14
            let e = onLeft ? x0 + tw - 1 : x0 + 1
            p.save()
            p.fade(a)
            p.box(x0, y - 22, tw, 44, 8, .yellow)
            p.poly([(e, y - 10), (bx + (onLeft ? -13 : 13), by), (e, y + 10)], .yellow)
            p.text(s, x0 + tw / 2, y + 8, F.display(22), .black, .center)
            p.restore()
        }
        let mids = zip(months, calendar.monthStarts).map { ($0, Double($1) + 15) }.filter { $0.1 >= a0 + 2 && $0.1 <= a1 + 8 }
        for (i, m) in mids.enumerated() where mids.count < 9 || i % 2 == 0 {
            p.text(m.0, M.clamp(X(m.1), 36, p.W - 34), 767, F.label(14), Self.navy, .center)
        }
    }

    // MARK: Seat map

    /// A row is a week and a seat is a day, Sunday to Saturday.
    private func seats(_ p: WrappedPen, _ t: Double) {
        p.ground(WrappedInk(0xE8543F))
        let y0 = 290.0, rh = 10.0, sw = 25.0, sh = 8.1, cx = 198.0
        func col(_ i: Int) -> Double { cx - 109 + Double(i) * 28 + (i > 1 ? 11 : 0) + (i > 4 ? 11 : 0) + 12.5 }
        func row(_ d: Int) -> Double { y0 + Double((d + calendar.firstWeekday) / 7) * rh }
        p.save()
        p.move(0, (1 - M.out(t / 0.7)) * 90)
        var hull = Path()
        hull.move(to: CGPoint(x: cx - 122, y: p.bottom + 40))
        hull.addLine(to: CGPoint(x: cx - 122, y: 356))
        hull.addCurve(to: CGPoint(x: cx, y: 213), control1: CGPoint(x: cx - 122, y: 250), control2: CGPoint(x: cx - 88, y: 214))
        hull.addCurve(to: CGPoint(x: cx + 122, y: 356), control1: CGPoint(x: cx + 88, y: 214), control2: CGPoint(x: cx + 122, y: 250))
        hull.addLine(to: CGPoint(x: cx + 122, y: p.bottom + 40))
        p.fill(hull, WrappedInk(0xFBFAF6))
        var glass = Path()
        glass.move(to: CGPoint(x: cx - 38, y: 239))
        glass.addQuadCurve(to: CGPoint(x: cx + 38, y: 239), control: CGPoint(x: cx, y: 221))
        glass.addLine(to: CGPoint(x: cx + 32, y: 249))
        glass.addQuadCurve(to: CGPoint(x: cx - 32, y: 249), control: CGPoint(x: cx, y: 235))
        p.fill(glass, WrappedInk(0x37506B))
        for (i, c) in "SMTWTFS".enumerated() { p.text(String(c), col(i), y0 - 9, F.label(13), WrappedInk(0x6B6A66), .center) }

        let filled = (t - 0.6) / 3.4 * Double(calendar.dayCount), hi = M.out((t - 4.3) / 0.5)
        let shade = [WrappedInk(0xE3E0D8), WrappedInk(0x8DB9E6), WrappedInk(0x2F6FB5), WrappedInk(0x0F2F57)]
        // Seats that are standing still are drawn together, by colour.
        var still: [Int: Path] = [:]
        for d in 0..<calendar.dayCount {
            let count = wrapped.dayCounts[d] ?? 0, a = M.clamp((filled - Double(d)) / 10)
            let run = hi > 0 && wrapped.streak.map { d >= $0.first && d <= $0.last } == true
            let tone = count > 0 && a > 0 ? (count >= wrapped.dayShades[1] ? 3 : count >= wrapped.dayShades[0] ? 2 : 1) : 0
            let pop = tone > 0 && a < 1 ? 1 + sin(a * .pi) * 0.5 : 1
            let seat = WrappedPen.round(col((d + calendar.firstWeekday) % 7) - sw / 2 * pop, row(d) - sh / 2 * pop, sw * pop, sh * pop, 2.6)
            if run || pop != 1 {
                p.fill(seat, run ? shade[tone].mixed(WrappedInk(0xFFB400), hi) : shade[tone])
            } else {
                still[tone, default: Path()].addPath(seat)
            }
        }
        for (tone, path) in still { p.fill(path, shade[tone]) }
        for (m, s) in zip(months, calendar.monthStarts) { p.text(m, 66, row(s) + (s > 0 ? 9 : 4), F.label(13), .white, .right, max: 40) }
        if hi > 0, let s = wrapped.streak {
            let a = row(s.first), b = row(s.last), mid = min(738, (a + b) / 2), x = (cx + 128 + p.W) / 2
            p.save()
            p.fade(hi)
            p.line([(cx + 116, a - 3), (cx + 128, a - 3), (cx + 128, b + 3), (cx + 116, b + 3)], .white, 2.5, cap: .butt)
            p.text(n(s.days), x, mid, F.display(32), .yellow, .center)
            p.text("days", x, mid + 18, F.label(14), .white, .center)
            p.text("in a row", x, mid + 35, F.label(14), .white, .center)
            p.restore()
        }
        p.restore()
        p.text("Each seat is a day. Darker means more planes.", 24, 199, F.label(15), .white, max: 345)
    }

    // MARK: Cabin window

    private static let daySky: [(Double, WrappedInk)] = [
        (0, 0x0C1433), (4.5, 0x16224F), (6, 0xE58F78), (7.5, 0x9FD0F2), (10, 0x58A9E8), (16, 0x3F97DE), (17.4, 0x8CC3EA),
        (18.2, 0xF8C98B), (19.5, 0xF07F48), (20.6, 0x7A4A8C), (21.5, 0x1D2558), (24, 0x0C1433),
    ].map { ($0.0, WrappedInk($0.1)) }

    private func hours(_ p: WrappedPen, _ t: Double) {
        let ink = WrappedInk(0x26282C), counts = wrapped.hours, peak = busiestHour, most = Double(max(1, counts[peak]))
        p.ground(WrappedInk(0xE9E6DF))
        p.band(512, WrappedInk(0xDEDAD1), to: 515)
        let open = M.spring((t - 0.35) * 0.9, 0.62, 8), sweep = M.soft((t - 0.9) / 3.3) * 24
        let settle = M.inOut((t - 4.35) / 0.9)
        let hr = sweep < 24 ? sweep : M.mix(24, Double(peak) + 0.5, settle)
        let cx = p.W / 2, x = cx - 98, y = 204.0, w = 196.0, h = 280.0
        p.box(x - 15, y - 10, w + 30, h + 30, 104, WrappedInk(0xCFCABF))
        p.box(x - 15, y - 15, w + 30, h + 30, 104, WrappedInk(0xFAF9F5))
        p.box(x - 2, y - 2, w + 4, h + 4, 90, WrappedInk(0xC4BFB3))
        p.save()
        p.clip(WrappedPen.round(x, y, w, h, 88))
        let sky = WrappedInk.ramp(Self.daySky, hr), night = M.clamp(max(5.6 - hr, hr - 20) / 1.2)
        p.rect(x, y, w, h, sky)
        if night > 0 {
            p.save()
            p.fade(night)
            for k in 0..<26 { p.rect(x + M.scatter(Double(k)) * w, y + M.scatter(Double(k) + 40) * h * 0.7, 2, 2, .white) }
            let mx = cx + (hr > 12 ? hr - 24 : hr) * 16
            p.dot(mx, y + 92, 17, WrappedInk(0xF3ECD0))
            p.dot(mx + 8, y + 86, 15, sky)
            p.restore()
        }
        let sun = (hr - 6) / 13.3
        if sun > -0.05, sun < 1.06 {
            p.dot(x + w * M.mix(0.12, 0.88, sun), y + h - 52 - sin(M.clamp(sun) * .pi) * 178, 23,
                  sun < 0.12 || sun > 0.86 ? WrappedInk(0xFFD48A) : WrappedInk(0xFFF3B8))
        }
        for (a, b, c, v) in [(0.0, 0.62, 1.8, 16.0), (120, 0.44, 1.2, 10), (190, 0.74, 1.5, 22)] {
            p.cloud(x + (a + t * v).truncatingRemainder(dividingBy: w + 130) - 100, y + h * b, c, 0.9 * (1 - night * 0.85), kind: Int(c * 5))
        }
        var hills: [(Double, Double)] = [(x, y + h)]
        for k in stride(from: 0.0, through: w + 6, by: 6) { hills.append((x + k, y + h - 34 - sin(k / 31) * 9 - sin(k / 13) * 3)) }
        hills.append((x + w, y + h))
        p.poly(hills, WrappedInk(0x3C6B4A).mixed(WrappedInk(0x0B1124), night))
        // The blind goes up.
        let blind = y + h - h * M.clamp(open, 0, 1.02)
        p.rect(x, y - 2, w, blind - y + 2, WrappedInk(0xF4F2EC))
        p.rect(x, blind - 14, w, 14, WrappedInk(0xD9D5CA))
        p.box(cx - 24, blind - 10, 48, 5, 2.5, WrappedInk(0xA9A498))
        p.restore()

        let bx = 30.0, bw = (p.W - 60) / 24, by = 742.0, bh = 166.0
        for i in 0..<24 {
            let v = Double(counts[i]) / most * bh * M.out((sweep - Double(i)) / 1.4), tall = max(v, 2)
            let bar = Path(roundedRect: CGRect(x: bx + Double(i) * bw + 1.2, y: by - tall, width: bw - 2.4, height: tall),
                           cornerRadii: .init(topLeading: 2.5, topTrailing: 2.5))
            p.fill(bar, WrappedInk.ramp(Self.daySky, Double(i) + 0.5))
        }
        if sweep < 24, t > 0.9 {
            p.rect(bx + sweep * bw - 1, by - bh - 8, 2, bh + 8, ink)
            p.text(hourNames[Int(sweep) % 24], M.clamp(bx + sweep * bw, 46, p.W - 46), by - bh - 16, F.label(15), ink, .center)
        }
        if settle > 0 {
            p.save()
            p.fade(settle)
            p.text(planes(counts[peak]), M.clamp(bx + (Double(peak) + 0.5) * bw, 70, p.W - 70), by - bh - 12, F.display(24), ink, .center)
            p.restore()
        }
        for i in [0, 6, 12, 18] {
            p.text(i == 0 ? "Midnight" : i == 12 ? "Noon" : hourNames[i], bx + Double(i) * bw + (i > 0 ? bw / 2 : 0), by + 22,
                   F.label(14), ink, i > 0 ? .center : .left)
        }
    }

    // MARK: Terminal signs

    private func signs(_ p: WrappedPen, _ t: Double) {
        guard let race = wrapped.race else { return }
        terminal(p)
        let runners = race.runners, last = race.winner.totals.count - 1
        // Start once there is a race to watch.
        let start = (0...last).first { i in runners.count { $0.totals[i] > 0 } >= min(5, runners.count) } ?? 0
        let q0 = Double(start) / Double(max(1, last)), at = M.mix(q0, 1, M.soft((t - 1) / 4))
        func value(_ r: YearWrapped.Race.Runner, _ q: Double) -> Double {
            let f = M.clamp(q) * Double(last), i = min(max(0, last - 1), Int(f))
            return last == 0 ? Double(r.totals[0]) : M.mix(Double(r.totals[i]), Double(r.totals[i + 1]), f - Double(i))
        }
        func ranks(_ q: Double) -> [Int] {
            let v = runners.map { value($0, q) }
            var out = [Int](repeating: 0, count: v.count)
            for (r, i) in v.indices.sorted(by: { (v[$1], $0) < (v[$0], $1) }).enumerated() { out[i] = r }
            return out
        }
        // Averaging the last few moments' ranks makes a sign slide past its
        // neighbour instead of jumping.
        var place = [Double](repeating: 0, count: runners.count)
        for k in 0..<13 {
            let back = (Double(k) / 12 - 1) * 0.05 * (at < 1 ? 1 : 1 - M.clamp((t - 5) / 0.25))
            for (i, r) in ranks(at + back).enumerated() { place[i] += Double(r) / 13 }
        }
        let most = max(1, runners.map { value($0, at) }.max() ?? 1)
        let top = 288.0, hh = 76.0, gap = 11.0, w = p.W - 32, square = hh - 6
        let sway = t > 0.3 ? sin((t - 0.3) * 4) * exp(-(t - 0.3) * 0.9) * 7 : 0
        let rows = min(5, runners.count)
        p.save()
        p.clip(Path(CGRect(x: p.left, y: 194, width: p.right - p.left, height: p.bottom)))
        p.move(sway, (1 - M.spring(t - 0.2, 0.55, 8)) * -420)
        for x in [44, p.W - 48] { p.rect(x - 2, 194, 4, 30, WrappedInk(0x4B5358)) }
        for x in [50.0, 110] { p.rect(x - 2, 270, 4, top + Double(rows - 1) * (hh + gap) - 270, WrappedInk(0x4B5358)) }
        let shadow = WrappedInk(0x283238)
        p.box(20, 218, w, 56, 6, shadow, 0.2)
        p.box(16, 212, w, 56, 6, .black)
        p.icon("airplane.departure", 46, 240, 36, .yellow)
        p.text("Most caught", 76, 247, F.label(19), .yellow)
        let day = Int(M.mix(Double(race.firstDay), Double(race.lastDay), at).rounded())
        p.text("By \(shortDays[min(day, shortDays.count - 1)])", p.W - 30, 246, F.label(17), .white, .right)
        let order = place.indices.sorted { (place[$0], $0) < (place[$1], $1) }
        for (pos, i) in order.enumerated().reversed() where pos < 5 {
            let v = value(runners[i], at), y = top + place[i] * (hh + gap)
            guard v >= 0.5 else { continue }
            p.box(20, y + 6, w, hh, 6, shadow, 0.22)
            p.save()
            p.clip(WrappedPen.round(16, y, w, hh, 6))
            p.rect(16, y, w, hh, WrappedInk(0xFBF6DC))
            p.rect(16 + square, y, (w - square) * v / most, hh, .yellow)
            p.rect(16, y, square, hh, .black)
            p.restore()
            p.text(String(pos + 1), 16 + square / 2, y + 54, F.display(46), .yellow, .center)
            let number = p.text(n(v), p.W - 32, y + 51, F.display(38), .black, .right)
            p.text(runners[i].name, 16 + hh + 8, y + 45, F.label(20), .black, max: p.W - 32 - number - 12 - (16 + hh + 8))
        }
        p.restore()
    }

    /// The hall the signs hang in: a slatted ceiling and a plain wall, so
    /// the signs are the only thing to look at.
    private func terminal(_ p: WrappedPen) {
        p.ground(WrappedInk(0xD3DBDF))
        p.band(p.top, WrappedInk(0xAAB6BD), to: 196)
        for i in -3...10 { p.rect(Double(i) * 56 - 8, p.top, 4, 196 - p.top, WrappedInk(0x9CA9B1)) }
        p.band(186, WrappedInk(0xF7FBFD), to: 194)
    }

    // MARK: Highest

    private var climbSeconds: Double { M.mix(3, 6.4, M.clamp(topFeet / 45_000)) }

    /// Something of a known height to pass on the way up.
    private struct Landmark {
        let feet: Double
        let name: String
        let x: Double
        /// How far the label sits above the top.
        var lift: Double = 0
        /// Draws it with its top at `y`.
        let draw: (WrappedPen, _ y: Double, _ t: Double) -> Void
    }

    private static func mountain(_ p: WrappedPen, _ x: Double, _ y: Double, _ height: Double, _ c: UInt32,
                                 _ body: [(Double, Double)], snow: [(Double, Double)]) {
        p.fadeDown(WrappedPen.path(body.map { (x + $0.0, y + $0.1) }), WrappedInk(c), from: y, to: y + height)
        p.poly(snow.map { ($0.0, y + $0.1) }, .white)
    }

    private static let landmarks: [Landmark] = {
        let pale = WrappedInk(0xE9EEF2)
        return [
            Landmark(feet: 1083, name: "Eiffel Tower", x: 152) { p, y, _ in
                let h = 1083 * 0.05
                p.poly([(151, y), (153, y), (155, y + h * 0.45), (160, y + h * 0.72), (172, y + h + 34), (162, y + h + 34),
                        (156, y + h * 0.84), (148, y + h * 0.84), (142, y + h + 34), (132, y + h + 34), (144, y + h * 0.72),
                        (149, y + h * 0.45)], pale)
                p.rect(143, y + h * 0.7, 18, 3, pale)
                p.rect(147, y + h * 0.43, 10, 2.4, pale)
            },
            Landmark(feet: 2717, name: "Burj Khalifa", x: 322) { p, y, _ in
                let h = 2717 * 0.05 + 40
                p.poly([(321.4, y), (322.6, y), (324, y + 26), (327, y + 27), (327, y + 50), (331, y + 51), (331, y + 78),
                        (336, y + 79), (336, y + 108), (342, y + 109), (342, y + h), (302, y + h), (302, y + 96), (308, y + 95),
                        (308, y + 66), (313, y + 65), (313, y + 40), (318, y + 39), (320, y + 24)], pale)
            },
            Landmark(feet: 5280, name: "Denver", x: 152, lift: 40) { p, y, _ in
                for (x, w, h) in [(104.0, 13.0, 14.0), (118, 11, 28), (130, 15, 20), (146, 12, 38), (159, 10, 25), (170, 16, 13), (187, 11, 19)] {
                    p.rect(x, y - h, w, h + 0.5, pale)
                }
                p.fadeDown(WrappedPen.path([(94, y), (206, y), (214, y + 90), (84, y + 90)]), pale, from: y, to: y + 90)
            },
            Landmark(feet: 12_389, name: "Mount Fuji", x: 318) { p, y, _ in
                mountain(p, 318, y, 190, 0x7E9ECD,
                         [(-14, 0), (14, 0), (40, 44), (84, 104), (160, 190), (-160, 190), (-84, 104), (-40, 44)],
                         snow: [(304, 0), (332, 0), (352, 34), (342, 30), (334, 42), (322, 31), (312, 44), (302, 31), (292, 40), (284, 34)])
            },
            Landmark(feet: 19_341, name: "Kilimanjaro", x: 182) { p, y, _ in
                mountain(p, 182, y, 150, 0x84A4D0,
                         [(-46, 2), (-30, 0), (34, 1), (50, 5), (92, 46), (150, 92), (214, 150), (-150, 150), (-104, 70), (-70, 26)],
                         snow: [(136, 2), (152, 0), (216, 1), (232, 5), (250, 22), (234, 16), (220, 26), (204, 13), (188, 22), (170, 12),
                                (154, 24), (140, 14), (118, 20)])
            },
            Landmark(feet: 29_032, name: "Mount Everest", x: 318) { p, y, _ in
                mountain(p, 332, y, 400, 0x96B0D4,
                         [(0, 0), (22, 44), (56, 92), (120, 170), (120, 400), (-174, 400), (-124, 290), (-78, 166), (-34, 70)],
                         snow: [(332, 0), (354, 44), (379, 80), (356, 70), (340, 92), (320, 66), (286, 92), (298, 70)])
            },
            Landmark(feet: 37_000, name: "Highest bird\non record", x: 324) { p, y, t in
                p.icon("bird.fill", 324, y + 18, 40, .white, turn: sin(t * 3) * 0.06)
            },
        ]
    }()

    private func highest(_ p: WrappedPen, _ t: Double) {
        guard let record = wrapped.highest else { return }
        let goal = topFeet, seconds = climbSeconds, done = 0.4 + seconds
        let q = M.clamp((t - 0.4) / seconds), a = goal * M.soft(q)
        let perFoot = 0.05, py = 404.0
        func Y(_ v: Double) -> Double { py + (a - v) * perFoot }
        p.ground(WrappedInk.ramp([(0, WrappedInk(0x4A9BE0)), (12_000, WrappedInk(0x3B8AD6)), (28_000, WrappedInk(0x2468B8)),
                                  (40_000, WrappedInk(0x143F86)), (52_000, WrappedInk(0x0B1F4D))], a))
        let end = t > done - 0.1 ? M.clamp((t - done + 0.1) / 0.4) : 0
        if a > 30_000 {
            let bright = M.clamp((a - 30_000) / 14_000) * 0.9
            var stars = Path()
            for i in 0..<56 {
                let k = Double(i)
                stars.addRect(CGRect(x: M.mix(p.left, p.right, M.scatter(k + 70)),
                                     y: (M.scatter(k) * p.H + a * 0.006).truncatingRemainder(dividingBy: p.H), width: 1.8, height: 1.8))
            }
            p.fill(stars, .white, bright)
        }
        for mark in Self.landmarks.reversed() {
            let y = Y(mark.feet)
            guard mark.feet <= goal - 250, y < p.bottom + 60, y > 120 else { continue }
            let fade = M.clamp((y - mark.lift - 232) / 36) * (y > py + 60 ? 1 - end : 1)
            guard fade > 0 else { continue }
            p.save()
            p.fade(fade)
            mark.draw(p, y, t)
            for (i, line) in mark.name.split(separator: "\n").reversed().enumerated() {
                p.text(String(line), mark.x, y - mark.lift - 28 - Double(i) * 18, F.label(15), .white, .center)
            }
            p.text("\(n(altitude(mark.feet))) \(units.altitude.symbol)", mark.x, y - mark.lift - 10, F.label(15), .white, .center)
            p.restore()
        }
        let ground = Y(0)
        if ground < p.bottom + 120 {
            func hills(_ c: UInt32, _ y: (Double) -> Double) {
                var line: [(Double, Double)] = [(p.left, p.bottom + 900)]
                for x in stride(from: p.left, through: p.right + 8, by: 8) { line.append((x, y(x))) }
                line.append((p.right + 8, p.bottom + 900))
                p.poly(line, WrappedInk(c))
            }
            hills(0x4F8F5A) { ground + 22 - sin($0 / 60) * 16 - sin($0 / 23) * 4 }
            hills(0x3D7547) { ground + 92 - sin($0 / 44 + 2) * 18 }
        }
        for (v, x, s) in [(4100.0, 320.0, 1.8), (7600, 150, 2.4), (9600, 320, 1.5), (15_800, 320, 2), (16_800, 130, 1.4), (23_600, 140, 1.8), (25_200, 300, 1.1)] {
            let y = Y(v), see = M.clamp((y - 215) / 50) * (1 - end * 0.75)
            if y < p.bottom + 40, see > 0 { p.cloud(x + sin(v) * 10 - t * 4, y, s, 0.9 * see, kind: Int(v / 100)) }
        }

        // The altimeter tape, in the user's unit.
        p.save()
        p.clip(Path(CGRect(x: p.left, y: 196, width: 84 - p.left, height: p.bottom - 196)))
        p.rect(p.left, 196, 84 - p.left, p.bottom - 196, WrappedInk(0x080E1E), 0.62)
        let step = feet ? 200.0 : 50, perUnit = feet ? 1 : 3.28084
        var v = max(0, ((a - 10_400) / perUnit / step).rounded(.down) * step)
        while v * perUnit < a + 6000 {
            let y = Y(v * perUnit), major = Int((v / step).rounded()) % 5 == 0
            p.rect(major ? 64 : 72, y - 1, major ? 20 : 12, 2, .white)
            if major { p.text(n(v), 58, y + 5, mono: 12, bold: true, .white, .right) }
            v += step
        }
        p.restore()
        p.icon("airplane", 238, py + sin(t * 2) * 1.5, 62, .white, turn: -0.06 - (1 - M.clamp((t - done + 0.3) / 0.6)) * 0.42)
        lock(p, 238, py, t - done - 0.1, from: 170, to: 92)
        let flag = WrappedPen.path([(p.left - 4, py - 21), (100, py - 21), (114, py), (100, py + 21), (p.left - 4, py + 21)])
        p.fill(flag, .halo)
        p.g.stroke(flag, with: .color(.white), lineWidth: 2)
        p.text(n(altitude(a)), 98, py + 7, mono: 18, bold: true, .white, .right)
        recordCard(p, record.ref, t - done - 0.3, .white, 632, x: 104, width: 160)
    }

    /// The brackets closing on a point.
    private func lock(_ p: WrappedPen, _ x: Double, _ y: Double, _ t: Double, from: Double, to: Double, width: Double = 3.4) {
        let a = M.clamp(t / 0.35)
        guard a > 0 else { return }
        p.save()
        p.fade(a)
        p.brackets(x, y, M.mix(from, to, M.out(a)), width: width)
        p.restore()
    }

    /// The card of a record, sliding in from the right, with its name beside it.
    private func recordCard(_ p: WrappedPen, _ ref: YearWrapped.CatchRef, _ t: Double, _ ink: WrappedInk, _ y: Double,
                            x: Double, width: Double) {
        guard t > 0 else { return }
        // A card grows with the lines on it: keep it between what is above
        // and the Next button.
        let shape = media.card(ref).map { $0.size.height / $0.size.width } ?? 1.5
        let cw = min(width, 258 / shape), tall = cw * shape
        let cx = p.W - 17 - cw / 2
        let y = min(max(y, 510 + tall / 2), 770 - tall / 2)
        card(p, ref, cx + (1 - M.spring(t, 0.62, 8)) * 260, y, cw, turn: 0.045)
        p.save()
        p.fade(t / 0.4)
        let w = cx - cw / 2 - x - 14, lines = Self.wrap(ref.name) { p.width($0, F.display(20)) <= w }
        for (i, l) in lines.enumerated() { p.text(l, x, y - 26 + Double(i) * 22, F.display(20), ink, max: w) }
        var below = y - 24 + Double(lines.count) * 22
        if let place = ref.place { p.text(place, x, below, F.note(15), ink, max: w); below += 20 }
        p.text(day(ref.dayKey), x, below, F.note(15), ink, max: w)
        p.restore()
    }

    /// Splits a name over as few lines as fit, three at most.
    static func wrap(_ name: String, fits: (String) -> Bool) -> [String] {
        var lines: [String] = []
        for word in name.split(separator: " ").map(String.init) {
            if let last = lines.last, fits("\(last) \(word)") || lines.count == 3 {
                lines[lines.count - 1] = "\(last) \(word)"
            } else {
                lines.append(word)
            }
        }
        return lines
    }

    /// The user's card, or a plain one with its name while it is being made.
    private func card(_ p: WrappedPen, _ ref: YearWrapped.CatchRef, _ cx: Double, _ cy: Double, _ w: Double, turn: Double) {
        if let image = media.card(ref, width: w) {
            p.card(image, cx, cy, w, turn: turn)
            return
        }
        let h = w * 1.5
        p.save()
        p.move(cx, cy)
        p.turn(turn)
        p.box(-w / 2 + w * 0.02, -h / 2 + w * 0.045, w, h, w * 0.0867, WrappedInk(0x000000), 0.32)
        p.box(-w / 2, -h / 2, w, h, w * 0.0867, WrappedInk(0x0A0E1A))
        p.text(ref.name, 0, 0, F.label(w * 0.08), .white, .center, max: w * 0.84)
        p.restore()
    }

    // MARK: Fastest

    private func fastest(_ p: WrappedPen, _ t: Double) {
        guard let record = wrapped.fastest else { return }
        let V = topMph, barrier = V >= 400, scale = barrier ? max(767, V) : max(V, 375), track = p.W - 48
        p.ground(WrappedInk(0xE23F5B))
        let u = M.clamp((t - 0.6) / 3.4), e = 1 - pow(1 - u, 2.2)
        for i in 0..<20 {
            let k = Double(i), rush = 500 + M.scatter(k) * 900
            let x = p.right + 200 - (M.scatter(k + 30) * 900 + t * rush * (u < 1 ? 1 : 0.35)).truncatingRemainder(dividingBy: p.right - p.left + 500)
            p.rect(x, 512 + M.scatter(k + 60) * 330, 70 + M.scatter(k) * 130, 2 + M.scatter(k + 8) * 2, .white, 0.13)
        }
        let lanes: [(String, Double, String, Double)] = [
            ("Fastest human", 28, "figure.run", 18), ("Car on the highway", 65, "car.side.fill", 34),
            ("Falcon in a dive", 200, "bird.fill", 22), ("Fastest train ever", 375, "train.side.front.car", 38),
            (record.ref.name, V, "airplane", 33),
        ]
        let top = barrier ? 222.0 : 206, gap = 56.0
        if barrier {
            let x = 24 + 767 / scale * track - 1
            p.line([(x, top - 6), (x, top + 5 * gap - 4)], .white, 2, dash: [5, 6], cap: .butt)
            p.text("Speed of sound, \(n(speed(767))) \(units.speed.symbol)", p.W - 24, top - 13, F.label(14), .white, .right)
        }
        for (i, lane) in lanes.enumerated() {
            let mine = i == 4, y = top + Double(i) * gap, reach = 24 + lane.1 / scale * track * e, by = y + 48, w = lane.3
            let c: WrappedInk = mine ? .yellow : .white, h = WrappedPen.iconRatio(lane.2) * w
            p.rect(24, by, track, 3, WrappedInk(0x780A22), 0.35)
            p.rect(24, by - 1, max(0, reach - 24), 5, c)
            p.icon(lane.2, max(24 + w / 2, reach - w / 2), by - 2 - h / 2 - (i == 2 ? 2 : 0), w, c)
            p.text(lane.0, 24, y + 14, F.label(15), c, max: 230)
            p.text("\(n(speed(lane.1 * e))) \(units.speed.symbol)", barrier ? p.W - 35 : p.W - 24, y + 15, F.display(19), c, .right)
        }
        recordCard(p, record.ref, t - 4.2, .white, 634, x: 24, width: 160)
    }

    // MARK: Farthest

    /// The side view, drawn to scale: the ground, the height and the line of
    /// sight all use the same number of points per mile.
    private func farthest(_ p: WrappedPen, _ t: Double) {
        guard let record = wrapped.farthest else { return }
        let V = max(0.05, farMiles), alt = min(V, max(0, (record.altitudeMeters ?? 0) / 1609.344))
        let z = M.inOut((t - 0.6) / 3.4), gy = 452.0, ox = 40.0
        let px = min(300 / M.mix(min(1.2, V), V, z), 190 / max(0.01, alt))
        p.ground(WrappedInk(0xFFB56B))
        p.band(270, WrappedInk(0xFF9A5C))
        p.band(364, WrappedInk(0xF27D5A))
        p.dot(300, gy - 16, 44, WrappedInk(0xFFE3A6))
        for (c, tall, often, phase) in [(0xC55A57, 1.05, 0.42, 1.0), (0x8D3F52, 0.5, 0.9, 4)] {
            var ridge: [(Double, Double)] = [(p.left, gy + 4)]
            for x in stride(from: p.left, through: p.right + 3, by: 3) {
                let m = (x - ox) / px
                ridge.append((x, gy - max(0, (sin(m * often + phase) + sin(m * often * 2.7 + phase * 2) * 0.45 + 0.35) * tall * min(px, 90))))
            }
            ridge.append((p.right + 3, gy + 4))
            p.poly(ridge, WrappedInk(UInt32(c)))
        }
        p.band(gy, WrappedInk(0x4A2438))
        let unit = distance(1), perUnit = px / unit, step = [0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50].first { $0 * perUnit >= 54 } ?? 100
        var m = 0.0
        while ox + m * perUnit <= p.right {
            let x = ox + m * perUnit
            p.rect(x - 1, gy, 2, 12, WrappedInk(0xFFD9B0))
            p.text(m == 0 ? "You" : "\((m * 10).rounded() / 10 == m.rounded() ? n(m) : tenths(m)) \(units.distance.symbol)",
                   x, gy + 30, F.label(14), WrappedInk(0xFFE9D2), .center)
            m += step
        }
        let X = ox + max(0, V * V - alt * alt).squareRoot() * px, Yp = gy - 14 - alt * px
        if t > 4.1 {
            let l = M.out((t - 4.1) / 0.7), sight = [(ox, gy - 18), (M.mix(ox, X, l), M.mix(gy - 18, Yp, l))]
            p.line(sight, .halo, 5)
            p.line(sight, .cyan, 2.6)
            lock(p, X, Yp, t - 4.75, from: 110, to: 54, width: 3)
        }
        if t > 3.2 {
            p.save()
            p.fade((t - 3.2) / 0.4)
            p.icon("airplane", X, Yp, 34, .white, turn: -0.05)
            p.restore()
        }
        p.icon("iphone.gen3", ox, gy - 19, 19, .white)
        recordCard(p, record.ref, t - 4.9, .white, 640, x: 24, width: 160)
    }

    // MARK: Longest route

    private func route(_ p: WrappedPen, _ t: Double) {
        guard let r = wrapped.longestRoute else { return }
        let blue = WrappedInk(0x1C5FD0), slot = 210.0
        p.ground(blue)
        for i in -2..<12 {
            let k = Double(i) * 70
            p.poly([(-60 + k, p.bottom), (40 + k, 196), (74 + k, 196), (-26 + k, p.bottom)], WrappedInk(0x1A56BD))
        }
        // The pass feeds out of the slot.
        let x = 30.0, w = p.W - 60, h = 560.0
        let y = slot + 8 - h * (1 - M.inOut((t - 0.4) / 1.7))
        p.box(18, slot - 10, p.W - 36, 20, 10, WrappedInk(0x0D3A86))
        p.save()
        p.clip(Path(CGRect(x: p.left, y: slot, width: p.right - p.left, height: p.bottom)))
        p.box(x + 6, y + 8, w, h, 18, WrappedInk(0x061842), 0.35)
        p.box(x, y, w, h, 18, WrappedInk(0xFDFCF8))
        p.save()
        p.clip(WrappedPen.round(x, y, w, h, 18))
        p.rect(x, y, w, 56, .yellow)
        p.restore()
        p.text(r.flight, x + 22, y + 36, F.display(23), .black)
        p.text(YearWrappedDates.fullDay(r.ref.dayKey), x + w - 22, y + 36, F.label(15), .black, .right)
        p.text(r.from.code, x + 22, y + 150, F.display(76), .black, max: 132)
        p.text(r.to.code, x + w - 22, y + 150, F.display(76), .black, .right, max: 132)
        p.text(r.from.city, x + 22, y + 176, F.label(15), .black, max: 135)
        p.text(r.to.city, x + w - 22, y + 176, F.label(15), .black, .right, max: 135)

        let u = M.inOut((t - 2.4) / 2.4), ax = x + 48, bx = x + w - 48, ay = y + 300
        func arc(_ q: Double) -> (Double, Double) { (M.mix(ax, bx, q), ay - sin(q * .pi) * 78) }
        p.line(stride(from: 0, through: 1.001, by: 0.02).map(arc), WrappedInk(0xA9ACB2), 3, dash: [2, 8])
        if u > 0 { p.line(stride(from: 0, through: u, by: 0.01).map(arc), blue, 4) }
        for q in [0.0, 1] { p.dot(arc(q).0, arc(q).1, 6, .black) }
        let c = arc(u), f = arc(min(1, u + 0.01)), b = arc(max(0, u - 0.01))
        p.icon("airplane", c.0, c.1, 40, .black, turn: atan2(f.1 - b.1, f.0 - b.0))
        p.text("\(n(distance(routeMiles) * u)) \(units.distance.spokenName)", x + w / 2, y + 296, F.display(28), .black, .center, max: 168)

        for (i, cell) in [("Plane", r.ref.name), ("You caught it in", r.ref.place ?? "")].enumerated() where !cell.1.isEmpty {
            let cellX = i > 0 ? x + w / 2 + 10 : x + 22
            p.text(cell.0, cellX, y + 356, F.note(13), WrappedInk(0x5C5F66))
            p.text(cell.1, cellX, y + 378, F.label(16), .black, max: w / 2 - 34)
        }
        p.line([(x + 16, y + 412), (x + w - 16, y + 412)], WrappedInk(0xC9C6BD), 2, dash: [6, 7], cap: .butt)
        for s in [x, x + w] { p.dot(s, y + 412, 11, blue) }
        if wrapped.routeCount > 1 {
            p.text("One of \(n(wrapped.routeCount)) routes you caught", x + 22, y + 446, F.label(15), .black)
        }
        var bar = x + 22, i = 0.0
        while bar < x + w - 24 {
            let q = 1 + (M.scatter(i) * 4).rounded(.down)
            p.rect(bar, y + 466, q, 64, .black)
            bar += q + 1.5 + (M.scatter(i + 90) * 4).rounded(.down)
            i += 1
        }
        p.restore()
    }

    // MARK: Catch of the year

    private func pickPage(_ p: WrappedPen, _ t: Double, drag: Double, still: Bool) {
        p.sky([(0, WrappedInk(0x9CCDF0)), (0.6, WrappedInk(0xC6E4F7)), (1, WrappedInk(0xE4F3FB))])
        p.cloud(20, 262, 2.4, 0.75, kind: 1)
        p.cloud(290, 668, 3, 0.9, kind: 3)

        // The row glides to the chosen card, at the same pace at any frame rate.
        let step = M.clamp(t - (lastPickDraw ?? t), 0, 0.1)
        lastPickDraw = t
        shown = still ? Double(chosen) : shown + (Double(chosen) - shown) * (1 - exp(-13 * step))
        let pos = shown - drag / 250
        for i in picks.indices.sorted(by: { abs(Double($0) - pos) > abs(Double($1) - pos) }) {
            let o = Double(i) - pos, off = abs(o), a = M.out((t - 0.25 - Double(min(i, 5)) * 0.09) / 0.5)
            guard a > 0, off <= 2.4 else { continue }
            p.save()
            p.fade(a * M.mix(1, 0.5, M.clamp(off)))
            card(p, picks[i].ref, p.W / 2 + o * 262 + (1 - a) * 260, 452, 268 * M.mix(1, 0.82, M.clamp(off)), turn: o * 0.045 + (1 - a) * 0.3)
            p.restore()
        }
        let near = Int(M.clamp(pos.rounded(), 0, Double(picks.count - 1)))
        p.save()
        p.fade(M.clamp((t - 0.8) / 0.3) * (1 - M.clamp(abs(pos - pos.rounded()) * 3)))
        let why = picks[near].reason, tw = p.width(why, F.label(16)) + 28
        p.box(p.W / 2 - tw / 2, 211, tw, 34, 8, .yellow)
        p.text(why, p.W / 2, 234, F.label(16), .black, .center)
        p.restore()
        for i in picks.indices {
            p.dot(p.W / 2 + (Double(i) - Double(picks.count - 1) / 2) * 16, 716, 3.6, .black, i == near ? 1 : 0.25)
        }
    }

    /// Moves the row by a finished drag, so letting go carries on from there.
    func settle(drag: Double) { shown -= drag / 250 }

    private func result(_ p: WrappedPen, _ t: Double, clean: Bool) {
        let a = (t - 0.75) / 0.14, jolt = a > 1 && a < 3 ? sin((a - 1) / 2 * .pi) * 3 : 0
        p.ground(.yellow)
        for i in -4..<8 {
            let k = Double(i) * 110
            p.poly([(k, p.bottom), (k + 380, p.top), (k + 435, p.top), (k + 55, p.bottom)], WrappedInk(0xFFC60A))
        }
        p.save()
        p.move(0, jolt)
        card(p, pick.ref, p.W / 2, 466, M.mix(258, 280, M.spring(t, 0.6, 9)), turn: -0.03 * M.out(t / 0.5))
        if a > 0 {
            p.save()
            p.move(322, 262)
            p.turn(0.2)
            p.scale(M.mix(2.3, 1, pow(M.clamp(a), 2)))
            p.fade(a)
            p.poly((0..<40).map { i in
                let r = i % 2 == 1 ? 54.0 : 49, at = Double(i) / 20 * .pi
                return (cos(at) * r, sin(at) * r)
            }, WrappedInk(0xD3202F))
            p.text(String(wrapped.year), 0, 13.5, F.display(38), .white, .center)
            p.restore()
        }
        p.restore()
        if clean { signature(p, 758, .black) }
    }

    /// The app's icon, tagline and address.
    private func signature(_ p: WrappedPen, _ y: Double, _ ink: WrappedInk, _ k: Double = 1) {
        let line = "Catch real planes with your iPhone", z = 46 * k
        let x = p.W / 2 - (p.width(line, F.label(17 * k)) + z + 12) / 2
        if let icon = media.appIcon {
            p.save()
            p.clip(WrappedPen.round(x, y - z / 2, z, z, z * 0.23))
            p.picture(icon, x, y - z / 2, z, z)
            p.restore()
        }
        p.text(line, x + z + 12, y - 3 * k, F.label(17 * k), ink)
        p.text("tailspot.app", x + z + 12, y + 18 * k, F.label(17 * k), ink)
    }

    // MARK: The year as a bag tag

    private struct StatCell { let label: String; let value: Double; let unit: String }

    private var statCells: [StatCell] {
        var out: [StatCell] = []
        if wrapped.highest != nil { out.append(.init(label: "Highest", value: altitude(topFeet).rounded(), unit: units.altitude.symbol)) }
        if wrapped.fastest != nil { out.append(.init(label: "Fastest", value: speed(topMph).rounded(), unit: units.speed.symbol)) }
        if wrapped.farthest != nil {
            out.append(.init(label: "Farthest", value: (distance(farMiles) * 10).rounded() / 10, unit: units.distance.symbol))
        }
        if wrapped.longestRoute != nil {
            out.append(.init(label: "Longest route", value: distance(routeMiles).rounded(), unit: units.distance.symbol))
        }
        return out
    }

    private func value(_ v: Double) -> String { v == v.rounded() ? n(v) : tenths(v) }

    private func end(_ p: WrappedPen, _ t: Double, clean: Bool) {
        let ground = WrappedInk(0xE8543F), paper = WrappedInk(0xFDFCF8), grey = WrappedInk(0x5C5F66)
        p.ground(ground)
        p.text(title(.end), clean ? p.W / 2 : 24, clean ? 126 : 122, F.display(clean ? 36 : 32), .white,
               clean ? .center : .left, max: clean ? 340 : 290)

        let cells = statCells, rows = Double((cells.count + 1) / 2)
        // From the top of the tag: the band, the count, the records, the catch.
        let w = 326.0, band = 90.0, records = 310.0, panel = records + (rows > 0 ? rows * 56 + 18 : 0), tall = 102.0
        // A year with fewer records has a shorter tag, nearer the middle.
        let h = panel + tall + 20, y = (clean ? 153.0 : 163) + (562 - h) * 0.35

        // It drops in and swings from its hole until it hangs, a little
        // crooked. The hole is left of the middle by half of what that tilt
        // moves the bottom to the right.
        let eye = 26.0, tilt = 0.035
        let drop = M.out((t - 0.1) / 0.55), swing = 0.1 * exp(-max(0, t - 0.4) * 1.7) * cos((t - 0.4) * 5.2)
        p.save()
        p.move(p.W / 2 - (h - eye) * tilt / 2, y + eye - (1 - drop) * 760)
        p.turn(swing - tilt)
        p.move(-w / 2, -eye)
        // Cut corners at the top, and a hole that goes right through, shadow
        // and all.
        let cut = 40.0
        var tag = Path()
        tag.move(to: CGPoint(x: w / 2, y: 0))
        for (a, b, r) in [((w - cut, 0.0), (w, cut), 10.0), ((w, cut), (w, h), 10), ((w, h), (0, h), 18), ((0, h), (0, cut), 18),
                          ((0, cut), (cut, 0), 10), ((cut, 0), (w / 2, 0), 10)] {
            tag.addArc(tangent1End: CGPoint(x: a.0, y: a.1), tangent2End: CGPoint(x: b.0, y: b.1), radius: r)
        }
        tag.closeSubpath()
        tag.addEllipse(in: CGRect(x: w / 2 - 10, y: eye - 10, width: 20, height: 20))
        p.g.fill(tag.offsetBy(dx: 0, dy: 11), with: .color(WrappedInk(0x7A1F12).color(0.38)), style: FillStyle(eoFill: true))
        let crop = media.crop(pick.ref)
        // The catch lands late. Its photo is drawn from the start, under the
        // tag, so that its first draw doesn't cost a frame then.
        if t < 2.5, let crop { p.picture(crop, 19, panel + 9, 134, 84) }
        // One fill, so no paper shows round the edge of the band.
        p.g.fill(tag, with: .linearGradient(Gradient(stops: [
            .init(color: WrappedInk.black.color(), location: (band + 2) / h), .init(color: paper.color(), location: (band + 2) / h),
        ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h)), style: FillStyle(eoFill: true))
        // The gradient's own step is jagged on a tilted tag.
        p.rect(0, band, w, 4, paper)
        p.g.stroke(Path(ellipseIn: CGRect(x: w / 2 - 13, y: eye - 13, width: 26, height: 26)), with: .color(paper.color()), lineWidth: 6)

        let year = p.text(String(wrapped.year), w - 20, 73, F.display(29), .yellow, .right)
        p.text(handle.map { "@" + $0 } ?? "Tailspot", 20, 73, F.display(29), .white, max: w - 40 - year - 16)

        p.rolling(n(wrapped.planeCount), w / 2, 179, w - 40, 130, .black, on: paper, t - 0.6)
        p.text(wrapped.planeCount == 1 ? "real plane caught" : "real planes caught", w / 2, 284, F.display(27), .black, .center)

        // The labels are printed on the tag; the records come in after it.
        if rows > 0 { p.line([(20, records - 6), (w - 20, records - 6)], WrappedInk(0xC9C6BD), 2, dash: [6, 5], cap: .butt) }
        for (i, cell) in cells.enumerated() {
            let a = M.out((t - 1.1 - Double(i) * 0.14) / 0.45)
            let cx = i % 2 == 0 ? 20 : w / 2 + 10, cy = records + Double(i / 2) * 56
            p.text(cell.label, cx, cy + 20, F.label(14), grey)
            p.save()
            p.fade(a)
            p.text("\(value(cell.value)) \(cell.unit)", cx, cy + 45 + (1 - a) * 8, F.display(26), .black, max: w / 2 - 30)
            p.restore()
        }

        // The catch of the year, stuck on last.
        let on = M.clamp((t - 2.25) / 0.18)
        if on > 0 {
            p.save()
            p.move(w / 2, panel + tall / 2)
            p.scale(M.mix(1.2, 1, on * on))
            p.fade(on)
            p.move(-w / 2, -panel - tall / 2)
            p.box(20, panel, w - 40, tall, 12, .yellow)
            if let crop {
                p.save()
                p.clip(WrappedPen.round(29, panel + 9, 114, 84, 6))
                p.picture(crop, 19, panel + 9, 134, 84)
                p.restore()
            }
            let from = crop == nil ? 36.0 : 155, wide = w - 30 - from
            func lines(_ size: Double) -> [String] { Self.wrap(pick.ref.name) { p.width($0, F.display(size)) <= wide } }
            // The larger size only fits two lines.
            let size = crop == nil && lines(28).count < 3 ? 28.0 : 23, name = lines(size)
            var at = panel + (tall - 18 - Double(name.count) * size) / 2
            p.text("Catch of the year", from, at + 11, F.label(14), .black, max: wide)
            at += 18
            for l in name {
                p.text(l, from, at + size * 0.83, F.display(size), .black, max: wide)
                at += size
            }
            p.restore()
        }
        p.restore()
        if clean { signature(p, 764, .white) }
    }
}
