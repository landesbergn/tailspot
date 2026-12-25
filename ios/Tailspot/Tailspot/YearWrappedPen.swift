//
//  YearWrappedPen.swift
//  Tailspot
//
//  Drawing helpers for Tailspot Wrapped. Every page is drawn on one fixed
//  artboard, 393 × 852 (an iPhone 16), and scaled to the phone. A phone of
//  another shape sees the artboard centred, with the page's colours running
//  on to its edges (`left`…`right`, `top`…`bottom`).
//
//  Explain-as-we-go: SwiftUI's `Canvas` hands over a `GraphicsContext`, a
//  value you draw into. Copying it and changing the copy (moving, rotating,
//  clipping, fading) leaves the original alone, so `save` keeps a copy and
//  `restore` puts it back. The pen is a class so the page code can pass it
//  around without `inout` everywhere.
//

import SwiftUI
import UIKit
import CoreText

// MARK: - Colour and motion

/// A colour whose parts can be mixed. The story's own palette: signage
/// yellow, runway white, near-black ink (see the artboard note in Brand.swift).
nonisolated struct WrappedInk: Equatable, Sendable {
    var r, g, b: Double

    init(_ hex: UInt32) {
        r = Double(hex >> 16 & 0xFF) / 255
        g = Double(hex >> 8 & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    private init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    func color(_ alpha: Double = 1) -> Color { Color(.sRGB, red: r, green: g, blue: b, opacity: alpha) }

    func mixed(_ o: WrappedInk, _ t: Double) -> WrappedInk {
        let k = min(1, max(0, t))
        return WrappedInk(r: r + (o.r - r) * k, g: g + (o.g - g) * k, b: b + (o.b - b) * k)
    }

    /// The colour at `x` along a list of stops.
    static func ramp(_ stops: [(Double, WrappedInk)], _ x: Double) -> WrappedInk {
        var i = 1
        while i < stops.count - 1, stops[i].0 < x { i += 1 }
        let (a, b) = (stops[i - 1], stops[i])
        return a.1.mixed(b.1, (x - a.0) / (b.0 - a.0))
    }

    static let black = WrappedInk(0x17181B)
    static let white = WrappedInk(0xFFFFFF)
    static let paint = WrappedInk(0xF6F5F0)
    static let yellow = WrappedInk(0xFFD21F)
    static let cyan = WrappedInk(0x00D4FF)
    static let halo = WrappedInk(0x050810)
    static let gold = WrappedInk(0xFBBF24)
}

nonisolated enum WrappedMotion {
    static func clamp(_ x: Double, _ a: Double = 0, _ b: Double = 1) -> Double { min(b, max(a, x)) }
    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    /// Ease out.
    static func out(_ t: Double) -> Double { 1 - pow(1 - clamp(t), 3) }
    /// Ease in and out.
    static func inOut(_ t: Double) -> Double {
        let t = clamp(t)
        return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }
    /// Eases in and out more gently, for long moves that should mostly run at
    /// one pace: no lurch at the start, no dead stop at the end.
    static func soft(_ t: Double) -> Double {
        let t = clamp(t), e = 0.24, v = 1 / (1 - e)
        if t < e { return v * t * t / (2 * e) }
        if t > 1 - e { return 1 - v * (1 - t) * (1 - t) / (2 * e) }
        return v * (t - e / 2)
    }
    static func spring(_ t: Double, _ z: Double = 0.42, _ w: Double = 11) -> Double {
        guard t > 0 else { return 0 }
        let d = w * (1 - z * z).squareRoot()
        return 1 - exp(-z * w * t) * (cos(d * t) + z / (1 - z * z).squareRoot() * sin(d * t))
    }
    /// A steady 0..<1 value per index, for scatter that never moves.
    static func scatter(_ i: Double) -> Double {
        let x = sin(i * 127.1 + 311.7) * 43758.5453
        return x - x.rounded(.down)
    }
}

// MARK: - Type

/// One typeface at one size: as outlines for the pages, or as a `Font` for
/// the buttons around them.
nonisolated struct WrappedFace: Hashable, Sendable {
    let name: String
    let size: Double
    /// Closes up after commas and points, for the wide-set instrument face
    /// (the same tightening as `Brand.monoTight`).
    var tight = false

    var font: Font { .custom(name, fixedSize: size) }
}

nonisolated enum WrappedFont {
    /// Headlines and big numbers, like the lettering on airport signs.
    static func display(_ size: Double) -> WrappedFace { .init(name: "HelveticaNeue-CondensedBlack", size: size) }
    static func label(_ size: Double) -> WrappedFace { .init(name: "HelveticaNeue-Bold", size: size) }
    static func note(_ size: Double) -> WrappedFace { .init(name: "HelveticaNeue-Medium", size: size) }
    /// Readouts, in the app's own instrument face.
    static func mono(_ size: Double, bold: Bool = true) -> WrappedFace {
        .init(name: bold ? "B612Mono-Bold" : "B612Mono-Regular", size: size, tight: true)
    }
}

/// Lines of text as outlines, baseline at zero.
///
/// `GraphicsContext` draws text by snapping each letter to whole pixels, so
/// on anything that moves, turns or grows the letters jump about against
/// each other. An outline has no pixels to snap to. Laying a line out is
/// also the slow part of drawing it, and this does it once per line.
enum WrappedLines {
    struct Line { let path: Path; let width: Double }
    private struct Key: Hashable { let text: String; let face: WrappedFace }
    private static var known: [Key: Line] = [:]
    private static var fonts: [WrappedFace: CTFont] = [:]

    static func line(_ s: String, _ face: WrappedFace) -> Line {
        let key = Key(text: s, face: face)
        if let hit = known[key] { return hit }
        // Counters make a new line for every number they pass.
        if known.count > 900 { known.removeAll(keepingCapacity: true) }
        let made = outline(s, face)
        known[key] = made
        return made
    }

    private static func outline(_ s: String, _ face: WrappedFace) -> Line {
        let font = fonts[face] ?? CTFontCreateWithName(face.name as CFString, face.size, nil)
        fonts[face] = font
        let text = NSMutableAttributedString(string: s, attributes: [.init(kCTFontAttributeName as String): font])
        if face.tight {
            for (i, unit) in s.utf16.enumerated() where unit == 0x2C || unit == 0x2E {
                text.addAttribute(.init(kCTKernAttributeName as String), value: -0.3 * face.size, range: NSRange(location: i, length: 1))
            }
        }
        let line = CTLineCreateWithAttributedString(text), out = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), at = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &at)
            // The run's own font: a place name can be in a script the face lacks.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let used = attributes[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font
            for i in 0..<count {
                let place = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: at[i].x, ty: -at[i].y)
                if let glyph = CTFontCreatePathForGlyph(used, glyphs[i], nil) { out.addPath(glyph, transform: place) }
            }
        }
        return Line(path: Path(out), width: CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}

/// The digits of the runway numbers as outlines, so they can be stretched the
/// way runway paint is and stay sharp.
nonisolated enum WrappedDigits {
    struct Glyph: Sendable { let path: Path; let advance: CGFloat }

    static let size: CGFloat = 200
    /// Height of a zero at `size`.
    static let height: CGFloat = glyph("0").path.boundingRect.height

    private static let table: [Character: Glyph] = {
        var out: [Character: Glyph] = [:]
        let font = CTFontCreateWithName("HelveticaNeue-CondensedBlack" as CFString, size, nil)
        for ch in "0123456789,.\u{2019}'\u{202F}\u{00A0} " {
            var units = Array(String(ch).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            guard CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) else { continue }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advance, 1)
            var flip = CGAffineTransform(scaleX: 1, y: -1)
            let path = CTFontCreatePathForGlyph(font, glyphs[0], &flip)
            out[ch] = Glyph(path: path.map { Path($0) } ?? Path(), advance: advance.width)
        }
        return out
    }()

    /// Counts follow the phone's number setting, so a digit can arrive as "٧".
    /// The font only has 0-9: draw that one instead of nothing.
    static func glyph(_ c: Character) -> Glyph {
        let latin = c.wholeNumberValue.flatMap { (0...9).contains($0) ? Character(String($0)) : nil }
        // French groups with a thin space the font doesn't have: leave a gap,
        // not a comma, which would read as a decimal.
        if c.isWhitespace { return Glyph(path: Path(), advance: 40) }
        return table[latin ?? c] ?? table[","] ?? Glyph(path: Path(), advance: 40)
    }
}

// MARK: - Pen

final class WrappedPen {
    enum Align { case left, center, right }

    static let size = CGSize(width: 393, height: 852)

    var g: GraphicsContext
    private var saved: [GraphicsContext] = []
    let left, right, top, bottom: Double

    var W: Double { 393 }
    var H: Double { 852 }

    init(_ context: GraphicsContext, size: CGSize, artboard: CGSize = WrappedPen.size) {
        g = context
        let k = max(0.01, min(size.width / artboard.width, size.height / artboard.height))
        g.translateBy(x: (size.width - artboard.width * k) / 2, y: (size.height - artboard.height * k) / 2)
        g.scaleBy(x: k, y: k)
        let bx = (size.width / k - artboard.width) / 2, by = (size.height / k - artboard.height) / 2
        // A point past the edge, so no seam shows after rounding.
        left = -bx - 1; right = artboard.width + bx + 1; top = -by - 1; bottom = artboard.height + by + 1
    }

    func save() { saved.append(g) }
    func restore() { if let last = saved.popLast() { g = last } }
    func fade(_ a: Double) { g.opacity *= WrappedMotion.clamp(a) }
    func move(_ x: Double, _ y: Double) { g.translateBy(x: x, y: y) }
    func turn(_ radians: Double) { g.rotate(by: .radians(radians)) }
    func scale(_ x: Double, _ y: Double? = nil) { g.scaleBy(x: x, y: y ?? x) }
    func clip(_ p: Path) { g.clip(to: p) }

    // MARK: Shapes

    func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ c: WrappedInk, _ a: Double = 1) {
        g.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(c.color(a)))
    }

    /// A band across the whole phone, from `y` down (to `to`, or the bottom).
    func band(_ y: Double, _ c: WrappedInk, to: Double? = nil) {
        rect(left, y, right - left, (to ?? bottom) - y, c)
    }

    func ground(_ c: WrappedInk) { band(top, c) }

    static func round(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> Path {
        Path(roundedRect: CGRect(x: x, y: y, width: max(0, w), height: max(0, h)), cornerRadius: r, style: .continuous)
    }

    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ c: WrappedInk, _ a: Double = 1) {
        g.fill(Self.round(x, y, w, h, r), with: .color(c.color(a)))
    }

    func dot(_ x: Double, _ y: Double, _ r: Double, _ c: WrappedInk, _ a: Double = 1) {
        g.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(c.color(a)))
    }

    static func path(_ points: [(Double, Double)], closed: Bool = true) -> Path {
        var p = Path()
        p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        if closed { p.closeSubpath() }
        return p
    }

    func poly(_ points: [(Double, Double)], _ c: WrappedInk, _ a: Double = 1) {
        g.fill(Self.path(points), with: .color(c.color(a)))
    }

    func fill(_ p: Path, _ c: WrappedInk, _ a: Double = 1) { g.fill(p, with: .color(c.color(a))) }

    /// Fades down from `c` to nothing between two heights.
    func fadeDown(_ p: Path, _ c: WrappedInk, from y0: Double, to y1: Double) {
        g.fill(p, with: .linearGradient(Gradient(colors: [c.color(), c.color(0)]),
                                        startPoint: CGPoint(x: 0, y: y0), endPoint: CGPoint(x: 0, y: y1)))
    }

    func line(_ points: [(Double, Double)], _ c: WrappedInk, _ width: Double, _ a: Double = 1, dash: [CGFloat] = [],
              cap: CGLineCap = .round) {
        g.stroke(Self.path(points, closed: false), with: .color(c.color(a)),
                 style: StrokeStyle(lineWidth: width, lineCap: cap, lineJoin: .round, dash: dash))
    }

    /// A cloud about 46 × 27 points at `s` = 1, its left end and base near a point.
    func cloud(_ x: Double, _ y: Double, _ s: Double, _ a: Double = 1, kind: Int = 0) {
        guard a > 0 else { return }
        let k = s * 56 / WrappedSky.size.width
        var at = g
        at.opacity *= a
        at.draw(Image(uiImage: WrappedSky.clouds[kind % WrappedSky.kinds]),
                in: CGRect(x: x - 14 * s, y: y + 9 * s - 98 * k, width: WrappedSky.size.width * k, height: WrappedSky.size.height * k))
    }

    /// A streak of high cirrus: a long, thin, feathered lens.
    func wisp(_ x: Double, _ y: Double, _ w: Double, _ tilt: Double, _ a: Double) {
        for (k, h, dy) in [(1.0, 5.0, 0.0), (0.7, 3.0, -7.0), (0.55, 3.4, 8.0)] {
            var lens = Path()
            let l = w * k
            lens.move(to: CGPoint(x: -l / 2, y: dy))
            lens.addQuadCurve(to: CGPoint(x: l / 2, y: dy), control: CGPoint(x: l * 0.1, y: dy - h))
            lens.addQuadCurve(to: CGPoint(x: -l / 2, y: dy), control: CGPoint(x: l * 0.1, y: dy + h))
            var at = g
            at.translateBy(x: x + w / 2, y: y)
            at.rotate(by: .radians(tilt))
            at.fill(lens, with: .linearGradient(Gradient(colors: [WrappedInk.white.color(0), WrappedInk.white.color(a * 1.6), WrappedInk.white.color(0)]),
                                                startPoint: CGPoint(x: -l / 2, y: 0), endPoint: CGPoint(x: l / 2, y: 0)))
        }
    }

    /// The whole page in one sweep of colour, top to bottom.
    func sky(_ stops: [(Double, WrappedInk)]) {
        g.fill(Path(CGRect(x: left, y: top, width: right - left, height: bottom - top)), with: .linearGradient(
            Gradient(stops: stops.map { .init(color: $0.1.color(), location: $0.0) }),
            startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom)))
    }

    /// The app's lock-on brackets, `w` × `h` around a point.
    func brackets(_ x: Double, _ y: Double, _ w: Double, _ h: Double? = nil, arm: Double? = nil, width: Double = 3.4) {
        let h = h ?? w, l = arm ?? w * 0.28
        var p = Path()
        for sx in [-1.0, 1.0] {
            for sy in [-1.0, 1.0] {
                p.move(to: CGPoint(x: x + sx * w / 2, y: y + sy * (h / 2 - l)))
                p.addLine(to: CGPoint(x: x + sx * w / 2, y: y + sy * h / 2))
                p.addLine(to: CGPoint(x: x + sx * (w / 2 - l), y: y + sy * h / 2))
            }
        }
        for (c, extra) in [(WrappedInk.halo, 3.0), (.cyan, 0)] {
            g.stroke(p, with: .color(c.color()),
                     style: StrokeStyle(lineWidth: width + extra, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: Text

    /// Draws one line with its baseline at `y`, squeezed evenly to fit `max`.
    @discardableResult
    func text(_ s: String, _ x: Double, _ y: Double, _ face: WrappedFace, _ c: WrappedInk, _ align: Align = .left,
              max limit: Double = 0) -> Double {
        let line = WrappedLines.line(s, face)
        let k = limit > 0 && line.width > limit ? limit / line.width : 1, w = line.width * k
        var at = g
        at.translateBy(x: x - (align == .left ? 0 : align == .center ? w / 2 : w), y: y)
        if k != 1 { at.scaleBy(x: k, y: k) }
        at.fill(line.path, with: .color(c.color()))
        return w
    }

    /// A readout in the instrument face, with the app's tightened commas.
    @discardableResult
    func text(_ s: String, _ x: Double, _ y: Double, mono size: Double, bold: Bool, _ c: WrappedInk, _ align: Align = .left,
              max limit: Double = 0) -> Double {
        text(s, x, y, WrappedFont.mono(size, bold: bold), c, align, max: limit)
    }

    func width(_ s: String, _ face: WrappedFace) -> Double { WrappedLines.line(s, face).width }

    /// The page's headline. The first line leaves room for the close button.
    func head(_ lines: [String], _ c: WrappedInk) {
        let size = 46.0
        var k = 1.0
        for (i, l) in lines.enumerated() {
            k = min(k, (i == 0 ? 298 : 345) / Swift.max(1, width(l, WrappedFont.display(size))))
        }
        for (i, l) in lines.enumerated() {
            text(l, 24, 128 + Double(i) * size * 0.98, WrappedFont.display(size * k), c)
        }
    }

    /// Runway numbers, stretched to `w` × `h` around a point. The separator
    /// keeps its own shape, or it would turn into a pole.
    func digits(_ s: String, _ cx: Double, _ cy: Double, _ w: Double, _ h: Double, _ c: WrappedInk = .paint) {
        let gap: (Character) -> Bool = { !$0.isNumber }
        let widths = s.map { gap($0) ? 34 : Double(WrappedDigits.glyph($0).advance) }
        let tall = Double(WrappedDigits.height)
        let sx = min(w / widths.reduce(0, +), h / tall * 0.62), sy = h / tall
        var x = cx - widths.reduce(0, +) * sx / 2
        for (ch, cw) in zip(s, widths) {
            let glyph = WrappedDigits.glyph(ch)
            let t: CGAffineTransform
            if gap(ch) {
                let k = min(0.62, sx * 1.05)
                t = CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: x + cw * sx / 2 - glyph.advance * k / 2, ty: cy + h / 2)
            } else {
                t = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: x, ty: cy + h / 2)
            }
            fill(glyph.path.applying(t), c)
            x += cw * sx
        }
    }

    /// A count that rolls into place digit by digit, like a counter's
    /// wheels. Every digit keeps its place from the start, so nothing shifts
    /// as it turns. Shaped like the headlines when it fits, and only as
    /// narrow as it has to be when it doesn't.
    func rolling(_ s: String, _ cx: Double, _ cy: Double, _ w: Double, _ h: Double, _ c: WrappedInk, on paper: WrappedInk, _ t: Double) {
        let chars = Array(s), sy = h / Double(WrappedDigits.height)
        let widths = chars.map { $0.isNumber ? Double(WrappedDigits.glyph($0).advance) : 34 }
        let whole = widths.reduce(0, +), sx = min(w / max(1, whole), sy), pitch = h * 1.25
        // Right-hand wheels stop later. Never as much as half a digit per
        // frame, or they would seem to flicker in place instead of rolling.
        func seconds(_ i: Int) -> Double { 1.15 + Double(min(i, 5)) * 0.08 }
        let window = CGRect(x: cx - w / 2 - 4, y: cy - h * 0.55, width: w + 8, height: h * 1.1)
        var x = cx - whole * sx / 2
        save()
        clip(Path(window))
        var marks: [(Path, Double)] = []
        for (i, ch) in chars.enumerated() {
            let cw = widths[i] * sx, glyph = WrappedDigits.glyph(ch)
            if let digit = ch.wholeNumberValue {
                let turns = digit + (i == 0 ? 0 : 10)
                let at = (1 - cos(.pi * WrappedMotion.clamp(t / seconds(i)))) / 2 * Double(turns)
                for k in Int(at)...(Int(at) + 1) where k <= turns {
                    let y = cy + h / 2 + (Double(k) - at) * pitch
                    fill(WrappedDigits.glyph(Character(String(k % 10))).path
                        .applying(CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: x, ty: y)), c)
                }
            } else {
                let k = min(0.45, sx * 0.78)
                marks.append((glyph.path.applying(CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: x + cw / 2 - glyph.advance * k / 2, ty: cy + h / 2)),
                              WrappedMotion.clamp((t - 0.8) / 0.3)))
            }
            x += cw
        }
        restore()
        // The wheels curve away above and below while they turn. A point
        // wider than the window, or its cut edge shows as a hairline.
        let turning = WrappedMotion.clamp(min(t / 0.2, (seconds(chars.count - 1) - t) / 0.35))
        if turning > 0 {
            g.fill(Path(window.insetBy(dx: -1, dy: -1)), with: .linearGradient(Gradient(stops: [
                .init(color: paper.color(turning), location: 0), .init(color: paper.color(0), location: 0.24),
                .init(color: paper.color(0), location: 0.76), .init(color: paper.color(turning), location: 1),
            ]), startPoint: CGPoint(x: 0, y: window.minY), endPoint: CGPoint(x: 0, y: window.maxY)))
        }
        // Outside the window: a comma hangs below the line.
        for (path, a) in marks { fill(path, c, a) }
    }

    // MARK: Pictures

    private struct Icon { let image: Image; let ratio: Double }
    private static var icons: [String: Icon] = [:]

    /// An SF Symbol, `w` wide, centred on a point.
    func icon(_ name: String, _ x: Double, _ y: Double, _ w: Double, _ c: WrappedInk = .white, turn: Double = 0) {
        guard let i = Self.icon(name, c) else { return }
        var at = g
        at.translateBy(x: x, y: y)
        at.rotate(by: .radians(turn))
        let h = w * i.ratio
        at.draw(i.image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
    }

    /// Makes the symbols the pages use ahead of time: the first use of one
    /// draws it at full size, which costs a frame.
    static func warmIcons() {
        for name in ["airplane", "airplane.departure", "figure.run", "car.side.fill", "bird.fill", "train.side.front.car", "iphone.gen3"] {
            for c in [WrappedInk.white, .yellow, .black] { _ = icon(name, c) }
        }
    }

    static func iconRatio(_ name: String) -> Double { icon(name, .white)?.ratio ?? 1 }

    private static func icon(_ name: String, _ c: WrappedInk) -> Icon? {
        let key = "\(name)|\(c.r)|\(c.g)|\(c.b)"
        if let known = icons[key] { return known }
        let tint = UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
        guard let symbol = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 90, weight: .bold))?
            .withTintColor(tint, renderingMode: .alwaysOriginal) else { return nil }
        let bitmap = UIGraphicsImageRenderer(size: symbol.size).image { _ in symbol.draw(at: .zero) }
        let icon = Icon(image: Image(uiImage: bitmap), ratio: symbol.size.height / symbol.size.width)
        icons[key] = icon
        return icon
    }

    func picture(_ image: UIImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        g.draw(Image(uiImage: image), in: CGRect(x: x, y: y, width: w, height: h))
    }

    /// One of the user's catch cards, centred on a point, with a soft shadow.
    func card(_ image: UIImage?, _ cx: Double, _ cy: Double, _ w: Double, turn: Double = 0) {
        guard let image, image.size.width > 0 else { return }
        let h = w * image.size.height / image.size.width
        save()
        move(cx, cy)
        self.turn(turn)
        box(-w / 2 + w * 0.02, -h / 2 + w * 0.045, w, h, w * 0.0867, WrappedInk(0x000000), 0.32)
        picture(image, -w / 2, -h / 2, w, h)
        restore()
    }
}
