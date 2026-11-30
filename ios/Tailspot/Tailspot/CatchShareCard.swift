//
//  CatchShareCard.swift
//  Tailspot
//
//  The share artboard — rendered to an Image via ImageRenderer and handed
//  to ShareLink, so a friend receives a clean card instead of a manual
//  screenshot. Surfaced from CatchDetailView (the share pill) and, since
//  2026-10-23, the catch reveal's Share CTA (single and multi-catch).
//
//  Since Direction B (2026-07-05) the artboard IS the settled reveal card
//  — `SettledCatchCard`, the same view the Hangar detail frames — wrapped
//  in minimal brand chrome (wordmark above, "CAUGHT ON TAILSPOT ·
//  tailspot.app" below).
//  One card design across catch, Hangar, and share.
//
//  ImageRenderer is synchronous and can't wait on AsyncImage, so only the
//  LOCAL capture photo renders into a share (RevealPhoto loads file URLs
//  synchronously); remote Planespotters heroes fall back to the card's sky
//  placeholder — same behavior as the pre-B share card.
//
//  Share FORMATS (2026-10-05): the natural artboard is ~1:1.85, which
//  Instagram's feed crops and other targets letterbox. `ShareFormat` adds
//  two fixed canvases, chosen by DESTINATION in `CatchShareSheet` (the
//  Spotify / Strava pattern: people pick where to post, the app picks the
//  shape). Post is 4:5, the tallest shape the Instagram feed shows
//  uncropped, using a compact layout built from the same reveal atoms.
//  Story is 9:16: the artboard as a transparent "sticker" over a blurred
//  catch photo — the same two layers `InstagramStories` hands to
//  Instagram's own story editor when direct sharing is configured.
//  The photo-forward 4:5 image (2026-11-29) lives in
//  CatchSharePhotoCard.swift and renders on the same Post canvas.
//

import SwiftUI

struct CatchShareCard: View {
    let plane: CardPlane
    /// false renders on a clear background — the story sticker, which
    /// sits on a blurred photo instead of the flat app background.
    var opaque: Bool = true

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "airplane")
                    .foregroundStyle(Brand.Color.cyan)
                    .font(.system(size: 15, weight: .semibold))
                Text("TAILSPOT")
                    .font(Brand.Font.mono(size: 14, weight: .bold))
                    .tracking(3)
                    .foregroundStyle(Brand.Color.textPrimary)
                Spacer()
                Circle().fill(plane.rarity.tint).frame(width: 6, height: 6)
                Text(plane.rarity.label.uppercased())
                    .font(Brand.Font.mono(size: 11, weight: .semibold))
                    .tracking(2)
                    .foregroundStyle(plane.rarity.tint)
            }
            .padding(.horizontal, 4)
            .modifier(StickerLegibility(enabled: !opaque))

            SettledCatchCard(
                plane: plane,
                isFirstOfType: plane.isFirstOfType,
                width: 320
            )

            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Brand.Color.cyan)
                CatchShare.footerLabel(tracking: 1.5, size: 10)
                    .font(Brand.Font.mono(size: 10, weight: .semibold))
                    .accessibilityLabel(CatchShare.footerText)
                    // Tertiary grey disappears on a bright sky backdrop.
                    .foregroundStyle(opaque ? Brand.Color.textTertiary : Brand.Color.textSecondary)
            }
            .modifier(StickerLegibility(enabled: !opaque))
        }
        .padding(20)
        .frame(width: 360)
        .background(opaque ? Brand.Color.bgPrimary : Color.clear)
    }
}

/// Soft shadow under the sticker's header and footer, which sit directly
/// on the photo backdrop instead of the dark card.
private struct StickerLegibility: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        content.shadow(color: .black.opacity(enabled ? 0.55 : 0), radius: 4, y: 1)
    }
}

// MARK: - Render helper

enum CatchShare {
    /// App Store listing link that rides along with every shared card —
    /// the catch share is the app's only organic install loop, and a card
    /// image alone gives the recipient no path to install. Campaign form
    /// and attribution rationale: AppStoreListing.swift.
    static let storeURL = AppStoreListing.url(campaign: "Tailspot Catch Share")

    /// The footer printed on every rendered share image. Story, Post, Copy
    /// and Save send the image with no text, so without the address in the
    /// pixels a catch seen on Instagram (or a re-posted save) has no way
    /// back to the app. Lowercase because that's how people type a URL.
    static let footerText = footerLead + footerURL
    static let footerLead = "CAUGHT ON TAILSPOT · "
    static let footerURL = "tailspot.app"

    /// The footer as drawn: the caps half tracked out, the lowercase URL
    /// left at normal spacing (letterspaced lowercase reads as gappy
    /// "t a i l s p o t"). Interpolating one `Text` inside another keeps
    /// each part's own styling in a single line of text.
    static func footerLabel(tracking: CGFloat, size: CGFloat) -> Text {
        // `monoTight` pulls the ".com"-style dot's empty half-cell in, so
        // the URL reads "tailspot.app", not "tailspot. app".
        Text("\(Text(footerLead).tracking(tracking))\(Text(Brand.monoTight(footerURL, size: size)))")
    }

    /// Share-sheet preview title ("Caught UAL2476 · Boeing 737-900 on
    /// Tailspot"), also the first line of `shareMessage`. Shared by the
    /// detail pill and the reveal so both send the same words. `callsign`
    /// is whatever identifies the plane (callsign, else hex id); with
    /// neither a callsign nor a model it still reads as a sentence.
    static func shareText(callsign: String?, model: String?) -> String {
        let cs = clean(callsign)
        let md = clean(model)
        switch (cs, md) {
        case let (c?, m?): return "Caught \(c) · \(m) on Tailspot"
        case let (c?, nil): return "Caught \(c) on Tailspot"
        case let (nil, m?): return "Caught \(m) on Tailspot"
        case (nil, nil): return "Caught a plane on Tailspot"
        }
    }

    /// How the share copy names a plane: its callsign, else its hex id
    /// (uppercased, as the Hangar detail shows it), else nil. One rule for
    /// every share path, so a callsign-less catch says the same words from
    /// the reveal, the multi-catch reveal, and the detail screen.
    static func identifier(for plane: CardPlane) -> String? {
        clean(plane.callsign) ?? clean(plane.icao24)?.uppercased()
    }

    /// `shareText(callsign:model:)` for a card, naming it via `identifier`.
    static func shareText(for plane: CardPlane) -> String {
        shareText(callsign: identifier(for: plane), model: plane.model)
    }

    /// Trims spaces AND newlines (the detail screen's `trimmedNonEmpty`
    /// rule); nil when nothing is left.
    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// Text that accompanies the shared card image. The link sits
    /// MID-SENTENCE deliberately: Messages inflates a URL that stands alone
    /// (or ends the message) into a full rich-preview bubble, and stacked
    /// under the card image that crowded the whole canvas (Noah's device
    /// pass, 2026-08-25). Words on BOTH sides keep it a plain tappable link
    /// in one short text bubble: card + one line, no preview card.
    static func shareMessage(shareText: String) -> String {
        "\(shareText) — get the app at \(storeURL.absoluteString) and start spotting."
    }

    /// The full share card at its natural height (the split-flap name can
    /// wrap to a second line) — the "More" destination's image. MainActor
    /// because ImageRenderer renders a live SwiftUI view.
    /// `\.replayMaskingDisabled` drops the session-replay photo
    /// mask from this OFFSCREEN tree: ImageRenderer draws the mask's hidden
    /// UIKit tag views as a yellow no-entry placeholder over the hero (the
    /// "photo mask on shared cards" bug), and these pixels never appear on
    /// screen, so replay can't capture them anyway — no privacy loss. See
    /// CatchPhotoReplayMask.swift.
    @MainActor
    static func uiImage(for plane: CardPlane) -> UIImage? {
        let renderer = ImageRenderer(
            content: CatchShareCard(plane: plane)
                .environment(\.replayMaskingDisabled, true)
        )
        renderer.scale = 3
        return renderer.uiImage
    }

    /// The artboard on a transparent background, for stories. Instagram's
    /// story editor takes it as the movable sticker layer.
    @MainActor
    static func stickerImage(for plane: CardPlane) -> UIImage? {
        let renderer = ImageRenderer(
            content: CatchShareCard(plane: plane, opaque: false)
                .environment(\.replayMaskingDisabled, true)
        )
        renderer.scale = 3
        renderer.isOpaque = false
        return renderer.uiImage
    }

    /// The 9:16 backdrop behind a story sticker, in the chosen style
    /// (default: the blurred catch photo when there is one, else the glow).
    @MainActor
    static func storyBackgroundImage(for plane: CardPlane,
                                     backdrop: StoryBackdrop? = nil) -> UIImage? {
        render(CatchShareStoryBackground(plane: plane,
                                         backdrop: backdrop ?? .default(for: plane)),
               format: .story)
    }

    /// Render the share card on a fixed social canvas. Pixel size is exactly
    /// `format.pixelSize` (canvas points × 3), so the image drops into the
    /// Instagram feed or a story without a crop. Story composes the sticker
    /// (rendered first, then scaled to fit) over its backdrop, so a long
    /// wrapped name can never overflow the 9:16 frame.
    @MainActor
    static func uiImage(for plane: CardPlane, format: ShareFormat) -> UIImage? {
        switch format {
        case .post, .square:
            return render(CatchShareCompactCard(plane: plane, format: format), format: format)
        case .story:
            guard let sticker = stickerImage(for: plane) else { return nil }
            return storyImage(for: plane, sticker: sticker)
        }
    }

    /// Story canvas from an already-rendered sticker, so the share sheet
    /// can reuse one sticker render for both the direct Instagram path and
    /// this flattened fallback.
    @MainActor
    static func storyImage(for plane: CardPlane, sticker: UIImage,
                           backdrop: StoryBackdrop? = nil) -> UIImage? {
        render(CatchShareStoryCanvas(plane: plane, sticker: sticker,
                                     backdrop: backdrop ?? .default(for: plane)),
               format: .story)
    }

    @MainActor
    private static func render(_ view: some View, format: ShareFormat) -> UIImage? {
        let renderer = ImageRenderer(
            content: view
                .frame(width: format.canvas.width, height: format.canvas.height)
                .environment(\.replayMaskingDisabled, true)
        )
        renderer.scale = 3
        return renderer.uiImage
    }
}

// MARK: - Social formats

/// The fixed-size canvases behind the share destinations. Canvases are in
/// points at a 360 pt width; the render scale of 3 makes every format
/// 1080 px wide, Instagram's native width, so nothing is resampled on upload.
nonisolated enum ShareFormat: String, CaseIterable, Sendable {
    /// 4:5, the Instagram feed's tallest uncropped shape. The profile
    /// grid's 3:4 thumbnail trims ~11 pt off each side, inside the card's
    /// 18 pt margin, so nothing important is cut.
    case post
    /// 1:1, the shape that survives everywhere else (X, Threads, WhatsApp,
    /// a square grid) without a crop.
    case square
    /// 9:16, stories and reels.
    case story

    var canvas: CGSize {
        switch self {
        case .post: CGSize(width: 360, height: 450)
        case .square: CGSize(width: 360, height: 360)
        case .story: CGSize(width: 360, height: 640)
        }
    }

    /// Rendered size at the share scale (3×): 1080×1350 / 1080×1080 / 1080×1920.
    var pixelSize: CGSize { CGSize(width: canvas.width * 3, height: canvas.height * 3) }
}

/// 4:5 feed-post layout. The settled card is too tall for this shape, so
/// this keeps its vocabulary (rarity frame, photo hero, split-flap name,
/// identity row, stat cells) and drops the ledger to a single points total.
/// The hero is the flexible element: it takes whatever height the text
/// leaves, so the photo gets every spare point of the canvas.
struct CatchShareCompactCard: View {
    let plane: CardPlane
    /// `.post` (4:5) or `.square` (1:1); the hero absorbs the difference.
    var format: ShareFormat = .post

    /// Inset from the rarity frame to everything inside it.
    private static let inner: CGFloat = 12
    /// Concentric with the frame (hero radius minus the inset), so the
    /// photo's corners follow the frame's instead of pinching inside it.
    private static let heroRadius: CGFloat = Brand.Radius.hero - inner

    private var points: Int {
        let base = plane.rarity.basePoints
        let bonus = plane.isFirstOfType ? ScoringBonuses.firstOfTypeBonus(base: base) : 0
        let notable = plane.notable != nil ? ScoringBonuses.notableBonus(base: base) : 0
        return base + bonus + notable
            + ScoringBonuses.multiCatchBonus(base: base, pressSize: plane.pressSize)
    }

    var body: some View {
        let accent = plane.rarity.tint
        let canvas = format.canvas
        let outerPad: CGFloat = 18
        let cardWidth = canvas.width - 2 * outerPad
        // Stats and type are tuned for the 300 pt prototype, like the
        // settled card; 0.9 keeps the three-up stat row legible at 324 pt.
        let scale: CGFloat = 0.9
        let inner = Self.inner

        VStack(spacing: 10) {
            header(accent: accent)

            VStack(alignment: .leading, spacing: 9) {
                hero(accent: accent)
                    .frame(maxHeight: .infinity)

                flapName(width: cardWidth - 2 * inner)

                // Baseline, not center: the big "+75" would otherwise sit
                // lower than the callsign text beside it.
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    identityRow(callsign: plane.callsign, carrier: plane.carrier,
                                rarity: plane.rarity, scale: scale)
                    Spacer(minLength: 4)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("+\(points)")
                            .font(.system(size: 20, weight: .bold, design: .monospaced))
                            .foregroundColor(accent)
                        Text("PTS")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(RP.muted)
                    }
                    .fixedSize()
                }

                Rectangle().fill(RP.rule).frame(height: 1)

                statsRow(scale: scale, accent: accent)
            }
            .padding(inner)
            .frame(width: cardWidth)
            .frame(maxHeight: .infinity)
            .modifier(CatchRarityFrame(rarity: plane.rarity, scale: 1))

            footer
        }
        .padding(.horizontal, outerPad)
        .padding(.vertical, 14)
        .frame(width: canvas.width, height: canvas.height)
        .background(Brand.Color.bgPrimary)
    }

    private func header(accent: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "airplane")
                .foregroundStyle(Brand.Color.cyan)
                .font(.system(size: 13, weight: .semibold))
            Text("TAILSPOT")
                .font(Brand.Font.mono(size: 12, weight: .bold))
                .tracking(3)
                .foregroundStyle(Brand.Color.textPrimary)
            Spacer()
            Circle().fill(accent).frame(width: 6, height: 6)
            Text(plane.rarity.label.uppercased())
                .font(Brand.Font.mono(size: 10, weight: .semibold))
                .tracking(2)
                .foregroundStyle(accent)
        }
        // The card's inner inset, so the logo and rarity line up with the
        // photo's edges below instead of floating between them.
        .padding(.horizontal, Self.inner)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 10))
                .foregroundStyle(Brand.Color.cyan)
            CatchShare.footerLabel(tracking: 1.5, size: 9)
                .font(Brand.Font.mono(size: 9, weight: .semibold))
                .accessibilityLabel(CatchShare.footerText)
                .foregroundStyle(Brand.Color.textTertiary)
        }
    }

    /// Photo hero with the FIRST OF TYPE badge riding its corner (the
    /// ledger line it replaces).
    private func hero(accent: Color) -> some View {
        RevealPhoto(url: plane.photoURL, focus: plane.photoFocus)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The notable caption rides the photo's bottom edge.
            .overlay(alignment: .bottom) {
                // One stack, so the badge clears the caption whether it
                // takes one line or two.
                VStack(alignment: .leading, spacing: 0) {
                    if plane.isFirstOfType { firstOfTypeBadge.padding(8) }
                    if let notable = plane.notable {
                        NotablePlate(notable: notable, scale: 0.9)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.heroRadius))
            .overlay(
                CatchRarityBorder(rarity: plane.rarity,
                                  cornerRadius: Self.heroRadius, emphasis: 0.55)
            )
    }

    private var firstOfTypeBadge: some View {
        Text("FIRST OF TYPE")
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .tracking(1.2)
            .foregroundColor(RP.bg)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(RP.gold, in: .rect(cornerRadius: Brand.Radius.chip))
    }

    /// Settled split-flap name, capped at two lines — a third line would
    /// eat into the hero, so anything past two lines is folded into the
    /// second and the cells shrink to fit. Cells grow (up to `maxCW`) to
    /// run the name across the card's width, so it squares up with the
    /// points and stats instead of stopping short.
    private func flapName(width: CGFloat) -> some View {
        let model = (plane.model ?? "UNKNOWN AIRCRAFT").uppercased()
        let gap: CGFloat = 2
        let maxCW: CGFloat = 20
        let minCW: CGFloat = 9
        let perLine = max(6, Int((width + gap) / (11 + gap)))
        var lines = model.count <= perLine ? [model] : wrapName(model, perLine: perLine)
        if lines.count > 2 {
            lines = [lines[0], lines[1...].joined(separator: " ")]
        }
        let longest = CGFloat(lines.map(\.count).max() ?? model.count)
        let cwFit = (width - gap * max(0, longest - 1)) / max(1, longest)
        let cw = min(maxCW, max(minCW, cwFit))
        let fs = min(17, cw * 0.86)
        let total = lines.reduce(0) { $0 + $1.count }
        var offset = 0
        let flapLines: [FlapLine] = lines.map { line in
            defer { offset += line.count }
            return FlapLine(id: offset, text: line)
        }
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(flapLines) { fl in
                FlapRow(text: fl.text, t: 1, startT: 0, spanT: 0,
                        fs: fs, cw: cw, gap: gap,
                        indexOffset: fl.id, totalCount: total, color: RP.ink)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(plane.model ?? "Unknown aircraft"))
    }

    /// ALT · SPD · ROUTE (or DIST when there's no route) in one row.
    private func statsRow(scale: CGFloat, accent: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            statCell("ALT", plane.altText, scale: scale, accent: accent)
                .frame(maxWidth: .infinity, alignment: .leading)
            statCell("SPD", plane.speedText, scale: scale, accent: accent)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let route = routeText {
                VStack(alignment: .leading, spacing: 3 * scale) {
                    Text("ROUTE")
                        .font(.system(size: 9.5 * scale, weight: .semibold, design: .monospaced))
                        .tracking(1.5).foregroundColor(RP.faint)
                    // Codes in ink, a smaller muted arrow between them, so
                    // "SUU → PHIK" reads as two airports like the story card.
                    // One Text (interpolated parts), not an HStack, so the
                    // whole route shrinks as a unit instead of each code
                    // scaling or truncating on its own.
                    Text("\(Text(plane.originIcao ?? ""))\(Text("\u{2009}→\u{2009}").font(.system(size: 15 * scale, weight: .regular, design: .monospaced)).foregroundColor(RP.muted).baselineOffset(1.5 * scale))\(Text(plane.destIcao ?? ""))")
                    .font(.system(size: 21 * scale, weight: .semibold, design: .monospaced))
                    .foregroundColor(RP.ink)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(route))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                statCell("DIST", plane.distText, scale: scale, accent: accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// "SFO→HNL", "SFO→", or "→HNL"; nil when the catch has no route.
    private var routeText: String? {
        switch (plane.originIcao, plane.destIcao) {
        case let (o?, d?): "\(o)→\(d)"
        case let (o?, nil): "\(o)→"
        case let (nil, d?): "→\(d)"
        case (nil, nil): nil
        }
    }
}

/// The story backdrop styles the share sheet offers (Spotify's tap-to-
/// change-background, 2026-10-07).
nonisolated enum StoryBackdrop: String, CaseIterable, Sendable {
    /// The user's own catch photo, blurred and darkened.
    case photo
    /// A soft glow in the rarity's colour.
    case glow
    /// The app's flat dark background.
    case dark

    var label: String {
        switch self {
        case .photo: "Photo"
        case .glow: "Glow"
        case .dark: "Dark"
        }
    }

    /// The catch photo when this catch has a local one (remote
    /// Planespotters heroes can't load inside ImageRenderer).
    @MainActor
    static func localPhoto(for plane: CardPlane) -> UIImage? {
        guard let url = plane.photoURL, url.isFileURL else { return nil }
        return RevealPhoto.cachedDecode(url: url)
    }

    /// Styles that can render for this catch: no Photo without a photo.
    @MainActor
    static func available(for plane: CardPlane) -> [StoryBackdrop] {
        localPhoto(for: plane) == nil ? [.glow, .dark] : allCases
    }

    @MainActor
    static func `default`(for plane: CardPlane) -> StoryBackdrop {
        available(for: plane)[0]
    }
}

/// 9:16 backdrop in one of the `StoryBackdrop` styles. `.photo` without a
/// local photo falls back to the glow.
struct CatchShareStoryBackground: View {
    let plane: CardPlane
    var backdrop: StoryBackdrop = .photo

    var body: some View {
        ZStack {
            Brand.Color.bgPrimary
            switch backdrop {
            case .photo:
                if let photo = StoryBackdrop.localPhoto(for: plane) {
                    Color.clear
                        .overlay(Image(uiImage: photo).resizable().scaledToFill())
                        .clipped()
                        .blur(radius: 22, opaque: true)
                        .overlay(Color.black.opacity(0.3))
                } else {
                    glow
                }
            case .glow:
                glow
            case .dark:
                EmptyView()
            }
        }
    }

    private var glow: some View {
        RadialGradient(colors: [plane.rarity.tint.opacity(0.14), .clear],
                       center: .center, startRadius: 10, endRadius: 340)
    }
}

/// 9:16 canvas: the transparent artboard sticker, scaled to fit and
/// centered over the story backdrop.
struct CatchShareStoryCanvas: View {
    let plane: CardPlane
    let sticker: UIImage
    var backdrop: StoryBackdrop = .photo

    var body: some View {
        ZStack {
            CatchShareStoryBackground(plane: plane, backdrop: backdrop)
            Image(uiImage: sticker)
                .resizable()
                .scaledToFit()
                .padding(.horizontal, 12)
                .padding(.vertical, 48)
        }
    }
}
