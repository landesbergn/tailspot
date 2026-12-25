//
//  CatchSharePhotoCard.swift
//  Tailspot
//
//  The "photo" share image (2026-11-29): the user's own catch photo
//  full-bleed on an Instagram canvas, cropped and zoomed so the plane
//  sits mid-frame. It is the in-app version of the hand-made "Caught at
//  Fleet Week" Instagram slides.
//
//  Three separate pieces (2026-12-15, Noah's pick from the design canvas,
//  layout N): the catch (a dark glass tag at the bottom: type, "OPERATOR ·
//  TAIL", ALT / SPD / DIST), the place (a pill centred at the top) and the
//  score (a round seal in the tier colour on the tag's corner: tier name
//  over the points). The tier left the tag's second line for the seal.
//
//  Two sizes (2026-11-30): 4:5 for the grid and 9:16 for a story. A 4:5
//  image posted to a story gets letterboxed or zoomed by Instagram, so the
//  story size is its own render: same tag, lifted clear of the reply bar
//  Instagram draws over the bottom of every story.
//
//  The cyan bracket is not drawn here. `CatchPhotoComposer` already baked
//  it into the saved JPEG around `photoFocus`, so the crop only has to
//  bring that point to the right place on the canvas. A second, drawn
//  bracket would double up on it.
//
//  Only catches with a LOCAL photo get this image: ImageRenderer can't wait
//  on a remote Planespotters download, and a stock photo isn't the user's
//  catch anyway. `CatchSharePhoto.isAvailable` is the gate.
//
//  Rendering notes (ImageRenderer traps):
//   - No materials or glassEffect: neither draws under ImageRenderer. The
//     tag's frosted look is the same photo, blurred and clipped to the
//     tag's shape, under a dark tint, so it reads the same in the image.
//   - The photo is a plain `Image(uiImage:)` with an explicit size and
//     offset, clipped at the canvas, never a fill that relies on a
//     caller's clipShape (fills bled past the frame in earlier share
//     renders).
//

import SwiftUI

/// Pure crop geometry for the share photo: scale the photo to cover the
/// canvas, zoom in only as far as needed (up to `maxAutoZoom`) to bring the
/// plane to `target`, then slide it there without exposing an edge.
/// `nonisolated`, so it's unit-tested without a view tree.
nonisolated enum CatchSharePhotoLayout {
    /// Where the plane lands on the canvas (normalized): centred
    /// horizontally and in the open sky between the top edge and the tag,
    /// like the Fleet Week slides. 0.37 rather than the slides' ~0.46.
    /// Replaying the crop over 252 real catch photos: 0.44 left the lower
    /// half of the bracket under the tag on 1 in 5 catches and 0.40 showed
    /// the whole bracket on 98%. The score seal (2026-12-15) then rose
    /// above the tag's corner and covered the bracket's bottom-right
    /// corner on 1 in 10 at 0.40; at 0.37 one of the 252 touches it and
    /// the whole bracket still shows on 98% (the rest are planes within
    /// ~10% of a side edge or in the bottom quarter, which no crop can
    /// clear).
    static let target = CGPoint(x: 0.5, y: 0.37)

    /// The tag's top edge, as a fraction of canvas height, never sits
    /// higher than this for a one-line type name (it renders at 0.631).
    /// Everything above is open photo. Pinned against the rendered pixels
    /// by CatchSharePhotoTests.
    static let tagClearance: CGFloat = 0.62

    /// Story size: empty canvas kept under the footer, as a fraction of
    /// canvas height. Instagram covers roughly the bottom 250 px of a
    /// 1920 px story with the reply bar (and the top 250 px with the
    /// account row), so the tag sits above that band.
    static let storyBottomInset: CGFloat = 0.14

    /// Story size: the tag's top edge is never higher than this (it
    /// renders at 0.60), and the plane lands midway between the account
    /// row and the tag. Pinned by CatchSharePhotoTests like the 4:5 pair.
    static let storyTagClearance: CGFloat = 0.59
    static let storyTarget = CGPoint(x: 0.5, y: 0.37)

    /// Story size zooms further than the feed's 1.6. A portrait photo
    /// fills a 9:16 canvas exactly, so a plane low in the photo can only
    /// rise above the tag by zooming; at 1.6, three of the 252 real
    /// catches sat under the tag, at 2.0 one does (a plane in the bottom
    /// fifth of the photo).
    static let storyMaxAutoZoom: CGFloat = 2.0

    static func maxAutoZoom(for format: ShareFormat) -> CGFloat {
        format == .story ? storyMaxAutoZoom : maxAutoZoom
    }

    /// `.story` gets the story numbers; the feed shapes share the 4:5 ones.
    static func target(for format: ShareFormat) -> CGPoint {
        format == .story ? storyTarget : target
    }

    static func tagClearance(for format: ShareFormat) -> CGFloat {
        format == .story ? storyTagClearance : tagClearance
    }

    /// How far the score seal may rise above `tagClearance`, as a fraction
    /// of canvas WIDTH (the card is laid out in width units). The seal
    /// hangs from the type name's last line, so a two-line name grows the
    /// tag up around it instead of lifting it further. It renders 8.1
    /// units above a one-line tag; pinned by CatchSharePhotoTests.
    static let sealRise: CGFloat = 0.09

    /// Top edge of the place pill, as a fraction of canvas height. On a
    /// story it sits under the account row Instagram draws over the top
    /// 250 px of 1920.
    static let placeTop: CGFloat = 0.053
    static let storyPlaceTop: CGFloat = 0.14

    static func placeTop(for format: ShareFormat) -> CGFloat {
        (format == .story ? storyPlaceTop : placeTop) * format.canvas.height
    }

    /// Bottom edge of the place pill (it is 6.7 units tall).
    static func placeBottom(for format: ShareFormat) -> CGFloat {
        placeTop(for: format) + 6.7 * format.canvas.width / 100
    }

    static func bottomInset(for format: ShareFormat) -> CGFloat {
        format == .story ? storyBottomInset * format.canvas.height : 0
    }

    /// How far past plain aspect-fill the crop may zoom to centre an
    /// off-centre plane. A portrait photo fills the canvas width exactly,
    /// so without some zoom a plane off to one side can't move at all.
    /// Capped so a plane at the very edge doesn't crop the photo to a
    /// sliver (1.6 matches `FocusFill`).
    static let maxAutoZoom: CGFloat = 1.6

    /// The crop for one share size.
    static func layout(imageSize: CGSize, focus: CGPoint?,
                       format: ShareFormat) -> FocusFill.Layout {
        layout(imageSize: imageSize, canvas: format.canvas, focus: focus,
               target: target(for: format), maxZoom: maxAutoZoom(for: format))
    }

    /// `focus` nil (a pre-focus catch) centre-crops the photo.
    static func layout(imageSize: CGSize, canvas: CGSize,
                       focus: CGPoint?, target: CGPoint = target,
                       maxZoom: CGFloat = maxAutoZoom) -> FocusFill.Layout {
        guard imageSize.width > 0, imageSize.height > 0,
              canvas.width > 0, canvas.height > 0
        else { return FocusFill.Layout(size: canvas, origin: .zero) }
        let fill = max(canvas.width / imageSize.width,
                       canvas.height / imageSize.height)
        let f = focus ?? CGPoint(x: 0.5, y: 0.5)
        let t = focus == nil ? CGPoint(x: 0.5, y: 0.5) : target
        // The scaled photo must reach `t` × canvas to the left of the focus
        // and (1 − t) × canvas to its right (same for top and bottom).
        let fx = max(0.001, min(0.999, f.x))
        let fy = max(0.001, min(0.999, f.y))
        let needX = max(t.x * canvas.width / (fx * imageSize.width),
                        (1 - t.x) * canvas.width / ((1 - fx) * imageSize.width))
        let needY = max(t.y * canvas.height / (fy * imageSize.height),
                        (1 - t.y) * canvas.height / ((1 - fy) * imageSize.height))
        let s = min(fill * maxZoom, max(fill, needX, needY))
        let size = CGSize(width: imageSize.width * s, height: imageSize.height * s)
        let x = min(0, max(canvas.width - size.width, t.x * canvas.width - f.x * size.width))
        let y = min(0, max(canvas.height - size.height, t.y * canvas.height - f.y * size.height))
        return FocusFill.Layout(size: size, origin: CGPoint(x: x, y: y))
    }
}

/// The words on the photo card's tag, kept apart from the view so the
/// mapping is testable.
nonisolated enum CatchSharePhotoText {
    /// The big type line: the model in caps, or "UNKNOWN AIRCRAFT".
    static func title(model: String?) -> String {
        let m = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (m.isEmpty ? "Unknown aircraft" : m).uppercased()
    }

    /// "SOUTHWEST AIRLINES · N8675A"; whichever half is known when the
    /// other isn't, nil when neither is (the line is then left out).
    static func subtitle(carrier: String?, registration: String?) -> String? {
        let parts = [operatorName(carrier), tail(registration)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The operator half in caps, nil when unknown. Drawn apart from the
    /// tail so a long name truncates and the tail always shows.
    static func operatorName(_ carrier: String?) -> String? {
        caps(carrier)
    }

    /// The tail number in caps, nil when the catch has none.
    static func tail(_ registration: String?) -> String? {
        caps(registration)
    }

    /// The place pill's words ("SAN FRANCISCO, CA"), nil when the catch
    /// has no place yet (the pill is then left out).
    static func place(_ placeName: String?) -> String? {
        caps(placeName)
    }

    /// The seal's number: "+500". No "PTS": the plus sign and the tier
    /// name above it say what it is.
    static func score(points: Int) -> String {
        "+\(points)"
    }

    private static func caps(_ s: String?) -> String? {
        let c = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return c.isEmpty ? nil : c.uppercased()
    }
}

/// The photo share image, 4:5 (`.post`) or 9:16 (`.story`). See the file
/// header.
struct CatchSharePhotoCard: View {
    let plane: CardPlane
    let photo: UIImage
    var format: ShareFormat = .post

    private var canvas: CGSize { format.canvas }
    /// The Fleet Week slides are laid out in 1080-wide CSS units; every
    /// canvas is 360 pt wide, so one slide "cqw" (1% of width) is 3.6 pt.
    private static let cqw: CGFloat = ShareFormat.post.canvas.width / 100

    private static let tagInk = Color(hex: 0x11151F)
    private static let statLabel = Color(hex: 0xA0B0C0)
    private static let rule = Color(hex: 0x262C3A)
    private static let scrim = Color(hex: 0x050810)

    var body: some View {
        let layout = CatchSharePhotoLayout.layout(imageSize: photo.size,
                                                  focus: plane.photoFocus, format: format)
        ZStack(alignment: .bottom) {
            photoLayer(layout, blur: 0)
            // Darkens the top and bottom edges so the brand and the tag
            // read over a bright sky (the slides' `.bleed::after` gradient).
            LinearGradient(stops: [
                .init(color: Self.scrim.opacity(0.55), location: 0),
                .init(color: .clear, location: 0.26),
                .init(color: .clear, location: 0.58),
                .init(color: Self.scrim.opacity(0.85), location: 1),
            ], startPoint: .top, endPoint: .bottom)

            VStack(spacing: 0) {
                tag(layout)
                footer
                    .frame(height: 8 * Self.cqw)
            }
            .padding(.horizontal, 8 * Self.cqw)
            .padding(.bottom, CatchSharePhotoLayout.bottomInset(for: format))
        }
        .frame(width: canvas.width, height: canvas.height)
        .overlay(alignment: .top) {
            if let place = CatchSharePhotoText.place(plane.placeName) {
                placePill(place)
                    .padding(.top, CatchSharePhotoLayout.placeTop(for: format))
            }
        }
        .clipped()
        .coordinateSpace(.named(Self.space))
        .background(Brand.Color.bgPrimary)
    }

    private static let space = "sharePhotoCanvas"

    /// The photo at its crop. Drawn twice: sharp as the backdrop, and
    /// blurred inside the tag (offset back into canvas space) for the
    /// frosted-glass look ImageRenderer can't get from a material.
    private func photoLayer(_ layout: FocusFill.Layout, blur: CGFloat,
                            shift: CGPoint = .zero) -> some View {
        // A canvas-sized box with the photo overlaid at its crop, so the
        // oversized photo never decides the layout's size.
        Color.clear
            .frame(width: canvas.width, height: canvas.height)
            .overlay(alignment: .topLeading) {
                Image(uiImage: photo)
                    .resizable()
                    .frame(width: layout.size.width, height: layout.size.height)
                    .offset(x: layout.origin.x - shift.x, y: layout.origin.y - shift.y)
            }
            .clipped()
            .blur(radius: blur, opaque: blur > 0)
    }

    /// Seal diameter and how far its right edge sits in from the tag's.
    private static let sealSize: CGFloat = 19.4 * cqw
    private static let sealInset: CGFloat = 3.3 * cqw
    private static let tagPadH: CGFloat = 5 * cqw

    private func tag(_ layout: FocusFill.Layout) -> some View {
        let u = Self.cqw
        let shape = RoundedRectangle(cornerRadius: 4.4 * u, style: .continuous)
        return VStack(alignment: .leading, spacing: 1.6 * u) {
            // The seal takes a quarter of the name's width. A mid-length
            // name ("BOEING 737 MAX 8") drops a size to stay on one line
            // before it wraps, since a second line lifts the tag toward
            // the bracket.
            ViewThatFits(in: .horizontal) {
                title(size: 6.2 * u).lineLimit(1)
                title(size: 5.0 * u).lineLimit(1)
                title(size: 6.2 * u).lineLimit(2).minimumScaleFactor(0.6)
            }
                // Room for the seal beside the name.
                .padding(.trailing, Self.sealSize + Self.sealInset - Self.tagPadH + 0.8 * u)
                .frame(maxWidth: .infinity, alignment: .leading)
                // The seal hangs from the name's LAST line: a one-line name
                // leaves it riding the tag's top edge; a two-line name
                // grows the tag up around it, so it never climbs further
                // toward the bracket (`CatchSharePhotoLayout.sealRise`).
                .overlay(alignment: .bottomTrailing) {
                    seal.offset(x: Self.tagPadH - Self.sealInset, y: -0.5 * u)
                }
            if CatchSharePhotoText.subtitle(carrier: plane.carrier,
                                            registration: plane.registration) != nil {
                subtitle
                    .font(.system(size: 3.3 * u, weight: .regular, design: .monospaced))
                    .tracking(0.12 * 3.3 * u)
                    .foregroundStyle(Self.statLabel)
                    .lineLimit(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(CatchSharePhotoText.subtitle(
                        carrier: plane.carrier, registration: plane.registration) ?? "")
            }
            Rectangle().fill(Self.rule).frame(height: 0.3 * u)
                .padding(.top, 1.6 * u)
            HStack(alignment: .top, spacing: 6 * u) {
                stat("ALT", plane.altText)
                stat("SPD", plane.speedText)
                stat("DIST", plane.distText)
            }
            .padding(.top, 1.4 * u)
        }
        .padding(.vertical, 4.4 * u)
        .padding(.horizontal, Self.tagPadH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { geo in
                let origin = geo.frame(in: .named(Self.space)).origin
                photoLayer(layout, blur: 5, shift: origin)
                    .overlay(Self.tagInk.opacity(0.82))
                    .frame(width: geo.size.width, height: geo.size.height,
                           alignment: .topLeading)
            }
            .clipShape(shape)
            // The border is part of the background so the seal, which
            // overlaps the tag's edge, draws over it.
            .overlay(shape.strokeBorder(Brand.Color.cyan.opacity(0.35), lineWidth: 0.35 * u))
        }
        .accessibilityElement(children: .combine)
    }

    private func title(size: CGFloat) -> some View {
        Text(CatchSharePhotoText.title(model: plane.model))
            .font(.system(size: size, weight: .bold, design: .monospaced))
            .tracking(0.04 * size)
            .foregroundStyle(.white)
    }

    /// "OPERATOR · TAIL": the operator truncates, the tail never does.
    private var subtitle: some View {
        let op = CatchSharePhotoText.operatorName(plane.carrier)
        let tail = CatchSharePhotoText.tail(plane.registration)
        return HStack(spacing: 0) {
            if let op { Text(op).truncationMode(.tail) }
            if op != nil, tail != nil { Text(" · ").fixedSize() }
            if let tail {
                Text(tail).fontWeight(.bold).foregroundStyle(.white).fixedSize()
            }
        }
    }

    /// The score: tier name over the points, on a disc in the tier colour
    /// with a dark ring, like a stamp.
    private var seal: some View {
        let u = Self.cqw
        let points = CatchSharePhotoText.score(points: plane.ledger().total)
        return ZStack {
            Circle().fill(plane.rarity.tint)
            Circle().strokeBorder(Self.tagInk, lineWidth: 0.67 * u).padding(0.35 * u)
            VStack(spacing: 0.3 * u) {
                Text(plane.rarity.label)
                    .font(.system(size: 2.35 * u, weight: .bold, design: .monospaced))
                    .tracking(0.13 * u)
                Text(points)
                    .font(.system(size: 5.3 * u, weight: .bold, design: .monospaced))
            }
            .foregroundStyle(Self.tagInk)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            // Inside the ring, at the height of the tier line's chord.
            .frame(width: Self.sealSize - 4 * u)
        }
        .frame(width: Self.sealSize, height: Self.sealSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(plane.rarity.label), \(points) points")
    }

    /// Where the catch was made, centred at the top over the scrim. A long
    /// name is cut with an ellipsis; the pill never reaches the margins.
    private func placePill(_ place: String) -> some View {
        let u = Self.cqw
        return HStack(spacing: 1.2 * u) {
            MapPinShape()
                .fill(Brand.Color.cyan, style: FillStyle(eoFill: true))
                .frame(width: 2.1 * u, height: 2.8 * u)
            Text(place)
                .font(.system(size: 2.7 * u, weight: .bold, design: .monospaced))
                .tracking(0.3 * u)
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 2.4 * u)
        .frame(height: 6.7 * u)
        .background(Capsule().fill(Self.tagInk.opacity(0.82)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.3 * u))
        .frame(maxWidth: canvas.width - 16 * u)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(place)
    }

    private func stat(_ label: String, _ raw: String?) -> some View {
        let u = Self.cqw
        let parts = splitUnit(raw)
        return VStack(alignment: .leading, spacing: 0.8 * u) {
            Text(label)
                .font(.system(size: 2.6 * u, weight: .regular, design: .monospaced))
                .tracking(0.1 * 2.6 * u)
                .foregroundStyle(Self.statLabel)
            HStack(alignment: .firstTextBaseline, spacing: 0.8 * u) {
                Text(parts.value)
                    .font(.system(size: 4.6 * u, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                if let unit = parts.unit {
                    Text(unit)
                        .font(.system(size: 2.8 * u, weight: .bold, design: .monospaced))
                        .foregroundStyle(Self.statLabel)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The small Tailspot mark under the tag. Images go to Instagram with
    /// no text, so the address has to be in the pixels (`CatchShare.footerText`).
    private var footer: some View {
        HStack(spacing: 5) {
            Image(systemName: "airplane")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Brand.Color.cyan)
            CatchShare.footerLabel(tracking: 1.5, size: 8.5)
                .font(Brand.Font.mono(fixedSize: 8.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .accessibilityLabel(CatchShare.footerText)
        }
        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
    }
}

/// A map pin: a round head with a hole, tapering to a point. Drawn rather
/// than taken from SF Symbols so it renders the same under ImageRenderer
/// at any size. Fill with `eoFill` for the hole.
private struct MapPinShape: Shape {
    func path(in rect: CGRect) -> Path {
        let r = rect.width / 2
        let c = CGPoint(x: rect.midX, y: rect.minY + r)
        var p = Path()
        // Over the top from lower-left to lower-right, then down to the tip.
        p.addArc(center: c, radius: r, startAngle: .degrees(150), endAngle: .degrees(30),
                 clockwise: false)
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        p.addEllipse(in: CGRect(x: c.x - r * 0.36, y: c.y - r * 0.36,
                                width: r * 0.72, height: r * 0.72))
        return p
    }
}

/// Gate and render helper for the photo share image.
enum CatchSharePhoto {
    /// The catch's own photo, when it has one on disk.
    @MainActor
    static func photo(for plane: CardPlane) -> UIImage? {
        StoryBackdrop.localPhoto(for: plane)
    }

    /// Cheap check (no decode) so the share sheet can decide its pages in
    /// init: the catch's photo is a file that exists.
    static func isAvailable(for plane: CardPlane) -> Bool {
        guard let url = plane.photoURL, url.isFileURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// 1080×1350 px (`.post`) or 1080×1920 px (`.story`), or nil without
    /// a local photo.
    @MainActor
    static func uiImage(for plane: CardPlane, format: ShareFormat = .post) -> UIImage? {
        guard let photo = photo(for: plane) else { return nil }
        let renderer = ImageRenderer(
            content: CatchSharePhotoCard(plane: plane, photo: photo, format: format)
                .environment(\.replayMaskingDisabled, true)
        )
        renderer.scale = 3
        return renderer.uiImage
    }
}
