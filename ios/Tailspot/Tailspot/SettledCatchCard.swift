//
//  SettledCatchCard.swift
//  Tailspot
//
//  The reveal card AT REST — Direction B ("the settled reveal", Noah's pick
//  2026-07-05): whatever the catch moment showed is exactly what the Hangar
//  detail screen frames later. Same photo hero, split-flap name (settled,
//  never animating), tier line, ALT/SPD + full-width ROUTE data section
//  (ALT/SPD/DIST on one row when there's no route),
//  and the score ledger — built from the SAME atoms the reveal animates
//  (RP palette, FlapRow at t=1, statCell/ledgerRow, RevealPhoto), so the
//  two screens cannot drift apart in vocabulary.
//
//  Differences from the animated reveal, all deliberate:
//   - No entry number (the historical entry position isn't stored).
//   - No duplicate branch (the Hangar shows one row per airframe).
//   - The ledger shows the SERVER'S total once it has answered, with the
//     breakdown lines fitted to it (`PointsLedger`, ServerScore.swift);
//     before that, the phone's own derivation. FIRST OF TYPE is the fact
//     passed in (the server's flag when it has one).
//
//  Same as the reveal: TOTAL (and the rule above it) shows only when the
//  ledger has two or more lines to add up. One line is drawn at TOTAL's
//  size under its own label ("COMMON +10") with no TOTAL (2026-12-25).
//

import SwiftUI

/// One `PointsLedger` line in the reveal's ledger vocabulary: the tier name
/// for the base, gold for the collection bonuses, muted for a guess (the
/// reveal's own colors and labels).
///
/// `sole` is for a ledger with only this line: it is drawn as the big
/// bottom line (TOTAL's size, ink label, points in the tier accent) under
/// its own label, and the caller leaves TOTAL out.
func pointsLedgerRow(_ line: PointsLedger.Line, rarity: Rarity, caughtAt: Date?,
                     accent: Color, scale: CGFloat, sole: Bool = false) -> some View {
    let label: String
    let color: Color
    switch line.kind {
    case .base: label = rarity.label.uppercased(); color = accent
    case .firstOfType: label = "FIRST OF TYPE"; color = RP.gold
    case .multiCatch(let size): label = ScoringBonuses.multiCatchLabel(pressSize: size); color = RP.gold
    case .notable: label = "NOTABLE PLANE"; color = RP.gold
    case .guess(let kind):
        label = ScoringBonuses.guessLabel(kind: kind, caughtAt: caughtAt ?? Date())
        color = RP.muted
    }
    return ledgerRow(label, "+\(line.points)", sole ? accent : color, 1, scale: scale, big: sole)
}

struct SettledCatchCard: View {
    let plane: CardPlane
    /// Whether THIS catch was the first of its typecode when caught —
    /// computed historically by the caller (earliest caughtAt wins).
    let isFirstOfType: Bool
    /// Card width in points; every internal metric scales off it exactly
    /// like the reveal (the prototype's sizes were tuned for 300 pt).
    let width: CGFloat
    /// Hero tap action, supplied by the caller because it differs by hero
    /// kind. Planespotters TOS (licensing review 2026-07-11): when the hero
    /// is a Planespotters photo, the THUMBNAIL itself must link back to the
    /// photo's Planespotters page — the caption below the card alone isn't
    /// enough. For the user's own catch photo, CatchDetailView opens the
    /// full-res pinch-zoom viewer (CatchPhotoViewer) instead. nil — the
    /// placeholder or the share/ImageRenderer path — keeps the hero inert.
    var onPhotoTap: (() -> Void)? = nil
    /// VoiceOver label for the hero button when `onPhotoTap` is set — must
    /// name the action, which the caller decides (link-out vs. viewer).
    var photoTapAccessibilityLabel: String = "View photo on Planespotters.net"
    /// Photos-style zoom transition (HeroZoomSource): when set, the hero
    /// publishes its frame to this model and a pinch starting on it grows
    /// the photo out of the card toward full screen (the owning screen
    /// hosts the matching HeroZoomOverlay). nil (share renders, screens
    /// without the overlay) keeps the hero a plain framed photo.
    var heroZoom: HeroZoomModel? = nil
    /// When the catch happened, shown as a timestamp under the callsign
    /// (CatchDetailView, 2026-10-26 — it replaced the CAUGHT block that
    /// floated under the card). nil (the share card) leaves it out.
    var caughtAt: Date? = nil
    /// The Hangar detail screen sets this (2026-11-22): when the card is
    /// offered more height than it needs, the photo takes it, up to square,
    /// and everything under the photo keeps its size. Off (the share cards
    /// and every fixed render), the card is exactly what it was.
    var fillsHeight: Bool = false

    /// The ledger: the server's total and the lines that add up to it once
    /// the server has answered, else the phone's own sum (ServerScore.swift).
    private var ledger: PointsLedger { plane.ledger(isFirstOfType: isFirstOfType) }

    @Environment(\.cardSwipeGuard) private var swipeGuard

    var body: some View {
        let accent = plane.rarity.tint
        let scale = width / 300
        let hPad = 22 * scale
        let avail = Double(width - 2 * hPad)

        // Split-flap sizing — identical math to the reveal, settled at t=1.
        let model = (plane.model ?? "UNKNOWN AIRCRAFT").uppercased()
        let flapGap = 2.5 * scale
        let maxCW = 17.5 * scale
        let minCW = 12.0 * scale
        let perLine = max(6, Int((avail + Double(flapGap)) / Double(minCW + flapGap)))
        let nameLines = model.count <= perLine ? [model] : wrapName(model, perLine: perLine)
        let longestLine = nameLines.map(\.count).max() ?? model.count
        let cwFit = CGFloat((avail - Double(flapGap) * Double(max(0, longestLine - 1))) / Double(max(1, longestLine)))
        let cw = min(maxCW, max(minCW, cwFit))
        let fs = min(15 * scale, cw * 0.86)
        let totalFlapChars = nameLines.reduce(0) { $0 + $1.count }
        let flapLines: [FlapLine] = {
            var acc = 0
            return nameLines.map { line in
                let l = FlapLine(id: acc, text: line); acc += line.count; return l
            }
        }()

        let hero = heroView(scale: scale, accent: accent)
        let details = detailsView(scale: scale, accent: accent, flapLines: flapLines,
                                  fs: fs, cw: cw, flapGap: flapGap,
                                  totalFlapChars: totalFlapChars)

        return VStack(alignment: .leading, spacing: 0) {
            Group {
                if let onPhotoTap {
                    // Same pixels, wrapped in a plain button so the thumbnail
                    // itself performs the caller's tap action — the
                    // Planespotters photo page (TOS: "the thumbnail linked
                    // back to the original page") or the catch-photo viewer.
                    // A swipe that started on the photo turns the card
                    // instead (see `CardSwipeGuard`).
                    Button {
                        guard swipeGuard?.swallowsTap != true else { return }
                        onPhotoTap()
                    } label: { hero }
                        .buttonStyle(.plain)
                        .accessibilityLabel(photoTapAccessibilityLabel)
                        // The caption is drawn on the photo, inside this
                        // button, so say it here.
                        .accessibilityValue(plane.notable?.accessibilityText ?? "")
                } else {
                    hero
                }
            }
            .padding(18 * scale)

            if fillsHeight {
                // At its designed size while the photo can still give way;
                // past the photo's floor the whole block scales down
                // together, to 88% at most (CardPhotoFill.swift).
                details.shrinksToFit(width: width, minScale: CardPhotoFill.minTextScale)
            } else {
                details
            }
        }
        .frame(width: width)
        .reportsCardFrame(.card)
        .modifier(CatchRarityFrame(rarity: plane.rarity, scale: scale))
    }

    /// Everything under the photo: name, callsign line, stats, route, ledger.
    private func detailsView(scale: CGFloat, accent: Color, flapLines: [FlapLine],
                             fs: CGFloat, cw: CGFloat, flapGap: CGFloat,
                             totalFlapChars: Int) -> some View {
        let hPad = 22 * scale
        return VStack(alignment: .leading, spacing: 11 * scale) {
                VStack(alignment: .leading, spacing: 4 * scale) {
                    ForEach(flapLines) { fl in
                        // t=1 / spanT=0 → every cell settled; the flap frame
                        // stays (that's the vocabulary), the motion doesn't.
                        FlapRow(text: fl.text, t: 1, startT: 0, spanT: 0,
                                fs: fs, cw: cw, gap: flapGap,
                                indexOffset: fl.id, totalCount: totalFlapChars, color: RP.ink)
                    }
                }
                // The wrapped flap lines read as one name (FlapRow flattens
                // its own cells, but each line is still a separate fragment
                // — and this hero is the persistent Hangar detail view, hit
                // on every visit, not a one-shot reveal).
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(plane.model ?? "Unknown aircraft"))

                VStack(alignment: .leading, spacing: 5 * scale) {
                    identityRow(callsign: plane.callsign, carrier: plane.carrier,
                                rarity: plane.rarity, scale: scale)
                    if let caughtAt {
                        Text(caughtAt.formatted(date: .abbreviated, time: .shortened).uppercased())
                            .font(.system(size: 10.5 * scale, weight: .medium, design: .monospaced))
                            .tracking(1)
                            .foregroundStyle(RP.faint)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .accessibilityLabel("Caught \(caughtAt.formatted(date: .long, time: .shortened))")
                    }
                }

                Rectangle().fill(RP.rule).frame(height: 1)

                dataSection(scale: scale, accent: accent)

                VStack(spacing: 8 * scale) {
                    Rectangle().fill(RP.rule).frame(height: 1).padding(.top, 4 * scale)
                    let fitted = ledger
                    // One line that is the whole total: nothing to add up,
                    // so it is the big line and there is no TOTAL. (A lone
                    // line that does not equal the server's total keeps
                    // TOTAL, so the card never hides the real figure.)
                    if fitted.lines.count == 1, let only = fitted.lines.first,
                       only.points == fitted.total {
                        pointsLedgerRow(only, rarity: plane.rarity, caughtAt: plane.caughtAt,
                                        accent: accent, scale: scale, sole: true)
                    } else {
                        ForEach(Array(fitted.lines.enumerated()), id: \.offset) { _, line in
                            pointsLedgerRow(line, rarity: plane.rarity, caughtAt: plane.caughtAt,
                                            accent: accent, scale: scale)
                        }
                        Rectangle().fill(RP.rule).frame(height: 1)
                        ledgerRow("TOTAL", "+\(fitted.total)", accent, 1, scale: scale, big: true)
                    }
                }
            }
            .padding(.horizontal, hPad)
            .padding(.bottom, 22 * scale)
            // Everything below the hero reads as one card (name, tier,
            // stats, route, ledger). The hero stays OUTSIDE the combine so
            // its Planespotters link remains an actionable element.
            .accessibilityElement(children: .combine)
    }

    /// The photo hero — its own function, not inline in `body`, both to
    /// keep the card's expression under the type-check budget (the
    /// ContentView lesson) and because the zoom-seam branch reads better
    /// named. The branch is structural but `heroZoom` is fixed for a
    /// given screen (detail passes a model, share renders never do), so
    /// no live card ever flips identity.
    @ViewBuilder
    private func heroView(scale: CGFloat, accent: Color) -> some View {
        let photoHeight = 168 * scale
        let base = RevealPhoto(url: plane.photoURL, focus: plane.photoFocus)
            // With `fillsHeight` the photo takes spare height (up to square)
            // and gives height back when the card is too tall for its
            // screen (down to `CardPhotoFill.minHeight`).
            .frame(minHeight: fillsHeight
                       ? CardPhotoFill.minHeight(base: photoHeight) : photoHeight,
                   maxHeight: fillsHeight
                       ? CardPhotoFill.maxHeight(cardWidth: width, base: photoHeight)
                       : photoHeight)
            .frame(maxWidth: .infinity)
            .reportsCardFrame(.photo)
            // The notable caption rides the photo's bottom edge.
            .overlay(alignment: .bottom) {
                if let notable = plane.notable {
                    NotablePlate(notable: notable, scale: scale)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Brand.Radius.card))
        Group {
            if let heroZoom {
                base.modifier(HeroZoomSource(
                    model: heroZoom,
                    // Only the user's own local photo morphs — remote
                    // (Planespotters) heroes keep pinch off via url: nil.
                    url: plane.photoURL.flatMap { $0.isFileURL ? $0 : nil },
                    focus: plane.photoFocus,
                    enabled: true,
                    rarity: plane.rarity))
            } else {
                base
            }
        }
        .overlay(
            CatchRarityBorder(rarity: plane.rarity,
                              cornerRadius: Brand.Radius.card, emphasis: 0.55)
        )
    }

    // ALT / SPD two-column row, then a rule and the full-width ROUTE row
    // (display codes — IATA preferred upstream — neutral arrow, city subline).
    // No route → DIST takes the full-width second row (never a cramped third
    // column; same layout as the reveal's dataSection). ALT and SPD both
    // missing → no row of dashes: DIST stands alone, or with a route takes
    // ALT's cell in row one (`statRow`, shared with the reveal).
    @ViewBuilder
    private func dataSection(scale: CGFloat, accent: Color) -> some View {
        let hasRoute = (plane.originIcao ?? plane.destIcao) != nil
        let hasAltSpd = !isBlankStat(plane.altText) || !isBlankStat(plane.speedText)
        VStack(alignment: .leading, spacing: 12 * scale) {
            if hasAltSpd || hasRoute {
                statRow(alt: plane.altText, speed: plane.speedText, dist: plane.distText,
                        scale: scale, accent: accent)
                Rectangle().fill(RP.rule).frame(height: 1)
            }
            if hasRoute {
                routeCell(scale: scale, accent: accent)
            } else {
                statCell("DIST", plane.distText, scale: scale, accent: accent)
            }
        }
    }

    private func routeCell(scale: CGFloat, accent: Color) -> some View {
        let codeFont = Font.system(size: 21 * scale, weight: .semibold, design: .monospaced)
        let arrowFont = Font.system(size: 16 * scale, weight: .semibold, design: .monospaced)
        return VStack(alignment: .leading, spacing: 3 * scale) {
            Text("ROUTE")
                .font(.system(size: 9.5 * scale, weight: .semibold, design: .monospaced))
                .tracking(1.5).foregroundColor(RP.faint)
            HStack(alignment: .firstTextBaseline, spacing: 8 * scale) {
                if let o = plane.originIcao {
                    Text(o).font(codeFont).foregroundColor(RP.ink)
                    if let d = plane.destIcao {
                        Text("→").font(arrowFont).foregroundStyle(RP.muted)
                        Text(d).font(codeFont).foregroundColor(RP.ink)
                    }
                } else if let d = plane.destIcao {
                    Text("→").font(arrowFont).foregroundStyle(RP.muted)
                    Text(d).font(codeFont).foregroundColor(RP.ink)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .reportsCardFrame(.routeCodes)
            routeCityLine(origin: plane.originName, dest: plane.destName, scale: scale)
        }
    }
}
