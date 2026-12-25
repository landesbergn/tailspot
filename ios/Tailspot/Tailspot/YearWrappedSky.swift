//
//  YearWrappedSky.swift
//  Tailspot
//
//  The clouds in Tailspot Wrapped. Each is built once from a couple of dozen
//  puffs, lit from above, into a picture; pages then only move the picture.
//

import SwiftUI
import UIKit

nonisolated enum WrappedSky {
    /// Points of a cloud picture, before `WrappedPen.cloud` scales it.
    static let size = CGSize(width: 240, height: 120)
    static let kinds = 5

    /// Built on first use, off the main thread when the story opens.
    static let clouds: [UIImage] = (0..<kinds).map(cumulus)

    /// Passport paper: wavy lines in two inks. A picture, because hundreds of
    /// curve points a frame is most of what that page would cost.
    static let paperFrame = CGRect(x: -62, y: -62, width: 517, height: 976)
    static let paper: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: paperFrame.size, format: format).image { ctx in
            let c = ctx.cgContext
            c.setFillColor(CGColor(srgbRed: 0xD5 / 255, green: 0xE6 / 255, blue: 0xE4 / 255, alpha: 1))
            c.fill(CGRect(origin: .zero, size: paperFrame.size))
            c.translateBy(x: -paperFrame.minX, y: -paperFrame.minY)
            c.setLineWidth(0.8)
            for k in -3..<37 {
                let kk = Double(k)
                c.addLines(between: stride(from: -70.0, through: 464, by: 4).map {
                    CGPoint(x: $0, y: kk * 27 - 40 + sin($0 / 38 + kk * 0.55) * 17 + sin($0 / 13 + kk) * 3)
                })
                c.setStrokeColor(k % 2 == 0 ? CGColor(srgbRed: 0xC4 / 255, green: 0x5C / 255, blue: 0x6E / 255, alpha: 0.2)
                                 : CGColor(srgbRed: 0x2F / 255, green: 0x7D / 255, blue: 0x8C / 255, alpha: 0.28))
                c.strokePath()
            }
        }
    }()

    /// A fair-weather cumulus: a flat base, a heaped top, white where the sun
    /// catches it and blue-grey underneath.
    private static func cumulus(_ kind: Int) -> UIImage {
        let seed = Double(kind) * 100 + 7
        func r(_ i: Int) -> CGFloat { CGFloat(WrappedMotion.scatter(seed + Double(i))) }
        let base: CGFloat = 96, peak = 0.3 + r(1) * 0.4
        // Big puffs along the base, then smaller ones heaped on them.
        var puffs: [(x: CGFloat, y: CGFloat, r: CGFloat)] = []
        for i in 0..<9 {
            let u = (CGFloat(i) + 0.5) / 9
            let heap = max(0.25, 1 - abs(u - peak) / (u < peak ? peak : 1 - peak) * 0.85)
            let radius = 11 + heap * 17 + r(i + 10) * 6
            puffs.append((24 + u * 192, base - radius * 0.72, radius))
        }
        for i in 0..<12 {
            let under = puffs[1 + Int(r(i + 40) * 6.99)]
            let radius = under.r * (0.45 + r(i + 60) * 0.35)
            puffs.append((under.x + (r(i + 80) - 0.5) * under.r * 1.5, under.y - under.r * (0.45 + r(i + 100) * 0.4), radius))
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let c = ctx.cgContext, space = CGColorSpaceCreateDeviceRGB()
            func ink(_ hex: UInt32, _ a: CGFloat) -> CGColor {
                CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                        blue: CGFloat(hex & 0xFF) / 255, alpha: a)
            }
            func ball(_ at: CGPoint, _ radius: CGFloat, _ colors: [CGColor], _ stops: [CGFloat]) {
                guard let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops) else { return }
                c.drawRadialGradient(g, startCenter: at, startRadius: 0, endCenter: at, endRadius: radius, options: [])
            }
            // The base is cut flat, with a soft edge from the puffs above it.
            c.clip(to: CGRect(x: 0, y: 0, width: size.width, height: base + 3))
            // Shade first, back to front, then the lit side of each puff.
            for p in puffs {
                ball(CGPoint(x: p.x, y: p.y), p.r, [ink(0xC3D9EE, 1), ink(0xC3D9EE, 1), ink(0xC3D9EE, 0)], [0, 0.86, 1])
            }
            for p in puffs.sorted(by: { $0.y > $1.y }) {
                ball(CGPoint(x: p.x - p.r * 0.1, y: p.y - p.r * 0.16), p.r * 0.9,
                     [ink(0xFFFFFF, 1), ink(0xFFFFFF, 0.85), ink(0xFFFFFF, 0)], [0, 0.45, 1])
            }
            // Shadow gathers along the flat underside.
            c.setBlendMode(.sourceAtop)
            if let g = CGGradient(colorsSpace: space, colors: [ink(0xA9C6E2, 0), ink(0xA9C6E2, 0.85)] as CFArray, locations: [0, 1]) {
                c.drawLinearGradient(g, start: CGPoint(x: 0, y: base - 30), end: CGPoint(x: 0, y: base + 3), options: [])
            }
        }
        return image.preparingForDisplay() ?? image
    }
}
