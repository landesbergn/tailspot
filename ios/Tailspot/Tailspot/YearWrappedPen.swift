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

nonisolated enum WrappedFont {
    /// Headlines and big numbers, like the lettering on airport signs.
    static func display(_ size: Double) -> Font { .custom("HelveticaNeue-CondensedBlack", fixedSize: size) }
    static func label(_ size: Double) -> Font { .custom("HelveticaNeue-Bold", fixedSize: size) }
    static func note(_ size: Double) -> Font { .custom("HelveticaNeue-Medium", fixedSize: size) }
    /// Readouts, in the app's own instrument face.
    static func mono(_ size: Double, bold: Bool = true) -> Font {
        .custom(bold ? "B612Mono-Bold" : "B612Mono-Regular", fixedSize: size)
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

    func cloud(_ x: Double, _ y: Double, _ s: Double, _ c: WrappedInk, _ a: Double = 1) {
        var p = Path()
        p.addEllipse(in: CGRect(x: x - 9 * s, y: y - 9 * s, width: 18 * s, height: 18 * s))
        p.addEllipse(in: CGRect(x: x + s, y: y - 18 * s, width: 24 * s, height: 24 * s))
        p.addEllipse(in: CGRect(x: x + 19 * s, y: y - 9 * s, width: 18 * s, height: 18 * s))
        p.addRect(CGRect(x: x - s, y: y - s, width: 30 * s, height: 10 * s))
        g.fill(p, with: .color(c.color(a)))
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
    func text(_ s: String, _ x: Double, _ y: Double, _ font: Font, _ c: WrappedInk, _ align: Align = .left,
              max limit: Double = 0) -> Double {
        draw(Text(verbatim: s).font(font), x, y, c, align, limit)
    }

    /// A readout in the instrument face, with the app's tightened commas.
    @discardableResult
    func text(_ s: String, _ x: Double, _ y: Double, mono size: Double, bold: Bool, _ c: WrappedInk, _ align: Align = .left,
              max limit: Double = 0) -> Double {
        draw(Text(Brand.monoTight(s, size: size)).font(WrappedFont.mono(size, bold: bold)), x, y, c, align, limit)
    }

    private func draw(_ text: Text, _ x: Double, _ y: Double, _ c: WrappedInk, _ align: Align, _ limit: Double) -> Double {
        let r = g.resolve(text.foregroundStyle(c.color()))
        let size = r.measure(in: CGSize(width: 4000, height: 1000))
        let k = limit > 0 && size.width > limit ? limit / size.width : 1
        var at = g
        at.translateBy(x: x, y: y)
        if k != 1 { at.scaleBy(x: k, y: k) }
        let dx = switch align { case .left: 0.0; case .center: -size.width / 2; case .right: -size.width }
        at.draw(r, at: CGPoint(x: dx, y: -r.firstBaseline(in: size)), anchor: .topLeading)
        return size.width * k
    }

    func width(_ s: String, _ font: Font) -> Double {
        g.resolve(Text(verbatim: s).font(font)).measure(in: CGSize(width: 4000, height: 1000)).width
    }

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
