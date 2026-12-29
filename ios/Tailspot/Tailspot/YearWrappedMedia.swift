//
//  YearWrappedMedia.swift
//  Tailspot
//
//  The user's own pictures in Tailspot Wrapped: their catch cards, drawn
//  offscreen once each, with the photo cropped in close.
//
//  A catch photo is a whole phone screen of sky with a plane a few dozen
//  pixels across, which vanishes on a card two inches wide. So the crop is
//  tight around the plane, found again with the app's airplane detector
//  (never the main thread: loading it takes seconds). The lock-on brackets
//  burned into the photo fall outside a crop that tight, so fresh ones are
//  drawn on it. The saved photo itself is never changed.
//

import SwiftUI
import SwiftData
import UIKit
import os

// MARK: - Photo crop

nonisolated enum WrappedPhotoCrop {
    /// The card's photo slot at 300 pt wide, times three.
    static let output = CGSize(width: 792, height: 504)
    static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("wrapped-photos", isDirectory: true)

    struct Result: Sendable {
        let url: URL
        /// Whether the detector saw a plane in the photo.
        let foundPlane: Bool
    }

    /// Where to cut, in photo pixels, and whether the cut leaves the burned-in
    /// brackets outside. The cut is sized for the smallest ones in any photo:
    /// 110 pt, from test builds of 2026-12-27 to 29, on a screen the photo's
    /// width covers 479 pt of on an iPhone 16 and 538 pt on a Pro Max. Inside
    /// the strokes those leave 0.22 to 0.19 of the width. Every other photo
    /// has 125 or 140 pt brackets, which fall further out.
    static func rect(photo: CGSize, focus: CGPoint, plane: CGRect?) -> (rect: CGRect, needsBrackets: Bool) {
        let ratio = output.height / output.width
        let inside = photo.width * 0.19
        // Nothing found: the brackets were put on the plane when it was
        // caught, so stay close to their middle.
        var width = photo.width * 0.18, center = focus, brackets = true
        if let plane {
            center = CGPoint(x: plane.midX, y: plane.midY)
            let wanted = max(plane.width, plane.height / ratio) * 2.6
            width = min(inside, max(photo.width * 0.12, wanted))
            // A plane that nearly fills the brackets keeps the old ones.
            if max(plane.width, plane.height / ratio) * 1.25 > inside {
                width = max(photo.width * 0.42, max(plane.width, plane.height / ratio) * 1.3)
                brackets = false
            }
        }
        width = min(width, photo.width, photo.height / ratio)
        let height = width * ratio
        let x = min(max(0, center.x - width / 2), photo.width - width)
        let y = min(max(0, center.y - height / 2), photo.height - height)
        return (CGRect(x: x, y: y, width: width, height: height), brackets)
    }

    /// Finds the plane by the bracket, looking close first (small planes) and
    /// then wider (one that overflows the first look). The oldest photos have
    /// no bracket position, so those are searched from the middle out.
    private static func plane(in image: CGImage, near focus: CGPoint, shares: [CGFloat]) -> CGRect? {
        guard let detector = AirplaneDetector.shared else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        var best: CGRect?
        for share in shares {
            let look = AirplaneDetector.cropRect(center: focus, side: size.width * share, in: size)
            func away(_ r: CGRect) -> CGFloat { hypot(r.midX - focus.x, r.midY - focus.y) }
            best = detector.detect(in: image, cropRect: look).filter { $0.confidence > 0.4 }.map(\.rect).min { away($0) < away($1) } ?? best
            if let best, max(best.width, best.height) < look.width * 0.8 { return best }
        }
        return best
    }

    /// The oldest photos were saved sideways with a note saying which way is up.
    private static func upright(_ image: UIImage) -> CGImage? {
        guard image.imageOrientation != .up else { return image.cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    @concurrent
    static func make(_ source: URL, focus: CGPoint?) async -> Result? {
        guard let loaded = UIImage(contentsOfFile: source.path),
              let image = upright(loaded) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        let at = CGPoint(x: (focus?.x ?? 0.5) * size.width, y: (focus?.y ?? 0.5) * size.height)
        let plane = Self.plane(in: image, near: at, shares: focus == nil ? [0.6, 1] : [0.29, 0.6])
        let cut = focus == nil && plane == nil
            ? (rect: rect(photo: size, focus: at, plane: CGRect(origin: at, size: size)).rect, needsBrackets: false)
            : rect(photo: size, focus: at, plane: plane)
        guard let piece = image.cropping(to: cut.rect) else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let jpeg = UIGraphicsImageRenderer(size: output, format: format).jpegData(withCompressionQuality: 0.9) { ctx in
            ctx.cgContext.interpolationQuality = .high
            UIImage(cgImage: piece).draw(in: CGRect(origin: .zero, size: output))
            guard cut.needsBrackets else { return }
            // Around the plane, which a crop at the photo's edge puts off centre.
            let mid = plane.map { CGPoint(x: $0.midX, y: $0.midY) } ?? at
            let x = (mid.x - cut.rect.minX) / cut.rect.width * output.width
            let y = (mid.y - cut.rect.minY) / cut.rect.height * output.height
            let box = output.height * 0.62, arm = box * 0.26
            let path = UIBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            for sx in [-1.0, 1] {
                for sy in [-1.0, 1] {
                    let c = CGPoint(x: x + sx * box / 2, y: y + sy * box / 2)
                    path.move(to: CGPoint(x: c.x, y: c.y - sy * arm))
                    path.addLine(to: c)
                    path.addLine(to: CGPoint(x: c.x - sx * arm, y: c.y))
                }
            }
            for (color, width) in [(UIColor(red: 5 / 255, green: 8 / 255, blue: 16 / 255, alpha: 1), 13.0),
                                   (UIColor(red: 0, green: 212 / 255, blue: 1, alpha: 1), 7)] {
                color.setStroke()
                path.lineWidth = width
                path.stroke()
            }
        }
        // A new name each time: the photo cache keys on the path.
        let url = folder.appendingPathComponent("\(UUID().uuidString).jpg")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try jpeg.write(to: url)
        } catch { return nil }
        return Result(url: url, foundPlane: plane != nil)
    }

    static func cleanUp() { try? FileManager.default.removeItem(at: folder) }
}

// MARK: - Cards

@MainActor @Observable
final class WrappedMedia {
    private struct Item {
        let card: UIImage
        /// For the pages that show it small: shrinking the large one on every
        /// frame would shimmer as it slides.
        let small: UIImage
        let crop: UIImage?
        let foundPlane: Bool
    }

    /// Goes up with each card, so a screen that isn't animating redraws.
    private(set) var version = 0
    @ObservationIgnored private var items: [PersistentIdentifier: Item] = [:]
    @ObservationIgnored private(set) var appIcon: UIImage?

    /// The card to draw `width` points wide.
    func card(_ ref: YearWrapped.CatchRef, width: Double = 300) -> UIImage? {
        width > 200 ? items[ref.id]?.card : items[ref.id]?.small
    }
    func crop(_ ref: YearWrapped.CatchRef) -> UIImage? { items[ref.id]?.crop }
    func foundPlane(_ ref: YearWrapped.CatchRef) -> Bool { items[ref.id]?.foundPlane ?? false }

    /// What the pages draw besides cards, ready before the first one moves.
    func warm() async {
        WrappedPen.warmIcons()
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let names = primary?["CFBundleIconFiles"] as? [String] ?? []
        if let icon = names.last.flatMap({ UIImage(named: $0) }) ?? UIImage(named: "AppIcon") {
            appIcon = await Self.ready(icon, width: 180)
        }
        await Self.warmSky()
    }

    @concurrent private static func warmSky() async { _ = (WrappedSky.clouds, WrappedSky.paper) }

    /// A plain bitmap at the size it is shown. A picture straight from a
    /// renderer or a file is unpacked the first time it is drawn, on the main
    /// thread, in the middle of whatever is moving.
    @concurrent private static func ready(_ image: UIImage, width: CGFloat) async -> UIImage {
        let size = CGSize(width: width, height: (width * image.size.height / max(1, image.size.width)).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        let plain = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.interpolationQuality = .high
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return await plain.byPreparingForDisplay() ?? plain
    }

    /// Makes the cards for `refs`, in order. The photos are cropped off the
    /// main thread, but drawing a card has to happen on it and can cost
    /// several frames, so each one waits for `quiet`.
    func load(_ refs: [YearWrapped.CatchRef], from context: ModelContext, quiet: () async -> Void = {}) async {
        for ref in refs where items[ref.id] == nil {
            guard !Task.isCancelled else { return }
            let id = ref.id
            var one = FetchDescriptor<Catch>(predicate: #Predicate { $0.persistentModelID == id })
            one.fetchLimit = 1
            // Deleted since the numbers were worked out: the page falls back
            // to a plain card with the name.
            guard let file = (try? context.fetch(one))?.first.map({ ($0.photoFilename, $0.photoFocus) }) else { continue }
            var photo: WrappedPhotoCrop.Result?
            if let source = file.0.flatMap({ CatchPhotoStore.url(forFilename: $0) }) {
                photo = await WrappedPhotoCrop.make(source, focus: file.1)
                if let photo { await RevealPhoto.preloadDecoded(url: photo.url) }
            }
            await quiet()
            guard !Task.isCancelled else { return }
            // Fetched again: the row can go away during the wait.
            guard let c = (try? context.fetch(one))?.first else { continue }
            let first = c.firstOfTypeShown(local: ref.firstOfType)
            let plane = CardPlane.settled(
                c, photoURL: photo?.url, photoFocus: photo == nil ? nil : CGPoint(x: 0.5, y: 0.5),
                rarity: c.resolvedRarity, type: c.resolvedType, isFirstOfType: first)
            let renderer = ImageRenderer(
                content: SettledCatchCard(plane: plane, isFirstOfType: first, width: 300)
                    .environment(\.replayMaskingDisabled, true)
                    .environment(\.dynamicTypeSize, .large)
                    .environment(\.colorScheme, .dark))
            renderer.scale = 3
            if let card = renderer.uiImage {
                items[id] = Item(card: await Self.ready(card, width: 900), small: await Self.ready(card, width: 480),
                                 crop: photo.flatMap { RevealPhoto.cachedDecode(url: $0.url) },
                                 foundPlane: photo?.foundPlane ?? false)
                version += 1
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }
}
