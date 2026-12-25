//
//  TailCardView.swift
//  Tailspot
//
//  The one clean "caught tail" card, shared across the Hangar. A photo
//  thumbnail plus a varied three-line stack so the feed doesn't read as a
//  repeating template. The Recent feed opts in (`showPoints`) to the rich
//  variant, which speaks the REVEAL's design language (CatchRevealView,
//  2026-07-04): cyan callsign · airline, then the make/model promoted to
//  the hero line (the card's echo of the reveal's split-flap name), then
//  the reveal's ROUTE vocabulary — mono ICAO codes with a rarity-tinted
//  arrow (HND → SFO) · short date — falling back to the quiet
//  date · location when the catch carries no route. The trailing readout
//  is the FULL display total — base plus the first-of-type / correct-guess
//  bonuses the server awarded (mock round 2026-08-24) — over a tiny
//  "base +bonus" micro-ledger in the same tint (the reveal ledger
//  compressed to one line; bonus-less rows keep the quiet PTS caption),
//  with the chevron kept beside it so the row still reads as tappable
//  (2026-12 UI audit; the score used to replace it). First-of-type rows cap the model line with a
//  gold sparkle — the collection milestone sits on the thing it's about.
//  The Sets view leaves `showPoints` off and renders the compact two-line
//  card (no model — every row in a set shares it — and no points). Three
//  hues carry meaning (cyan = callsign; the rarity tint = the whole score
//  column + route arrow; ledger gold = first-of-type only); all other
//  text is greys. No type pills. Used by the Recent feed
//  (HangarRecentView) and the model-detail screen (SetsScreen). Taps into
//  the full CatchDetailView.
//

import SwiftUI

struct TailCard: View {
    let row: HangarRow
    /// Render the rich Recent-feed variant: adds the make/model line and the
    /// rarity-tinted point value (`basePoints`) as a trailing readout. Off by
    /// default — the Sets view leaves it off and shows the compact card, since
    /// every catch in a set shares a model and a rarity (both would be redundant).
    var showPoints: Bool = false
    /// The displayed catch was the device's first of its typecode — caps
    /// the make/model line with the gold sparkle and adds the +50% share
    /// to the trailing total. Precomputed by the caller (HangarRecentView
    /// derives it once per feed via `HangarGrouping.firstOfTypeRowIDs`)
    /// because the card only sees its own row, not the whole Hangar.
    /// Meaningful only with `showPoints`; the Sets view leaves both off.
    var isFirstOfType: Bool = false

    private var photoURL: URL? {
        // `fileURL`, not `url`: no file-exists check on the main thread per
        // row render. A missing file just decodes to nil (placeholder).
        row.mostRecent.photoFilename.flatMap { CatchPhotoStore.fileURL(forFilename: $0) }
    }

    /// Dimmed middle-dot used between fields on a line. `.footnote` is
    /// exactly the old fixed 13 pt at the default setting, and scales.
    private var separator: some View {
        Text("·").font(.footnote).foregroundStyle(Brand.Color.textTertiary)
    }

    /// Scaled metrics for the row sizes with no exact built-in text style
    /// (14 hero / 20 points / 9 PTS caption / 10 breakdown) — identical at
    /// the default setting, scaling with the user's text size like the
    /// styled text.
    @ScaledMetric(relativeTo: .subheadline) private var modelFontSize: CGFloat = 14
    @ScaledMetric(relativeTo: .title3) private var pointsFontSize: CGFloat = 20
    @ScaledMetric(relativeTo: .caption2) private var ptsCaptionSize: CGFloat = 9
    @ScaledMetric(relativeTo: .caption2) private var breakdownFontSize: CGFloat = 10
    /// Switches the rich card to its stacked layout at accessibility sizes.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The reveal's route row, list-sized: mono ICAO codes in secondary ink
    /// with the arrow in the rarity tint (CatchRevealView's `routeCell`
    /// vocabulary). One-sided routes render one code (or `→ CODE` for a
    /// destination-only filing) — never a dangling arrow.
    @ViewBuilder
    private func routeLine(origin: String?, dest: String?, tint: Color) -> some View {
        let codeFont = Brand.Font.mono(size: 13, weight: .semibold, relativeTo: .footnote)
        HStack(spacing: 5) {
            if let origin {
                Text(origin).font(codeFont).foregroundStyle(Brand.Color.textSecondary)
                if let dest {
                    Text("→").font(Brand.Font.mono(size: 12, weight: .semibold, relativeTo: .caption)).foregroundStyle(tint)
                    Text(dest).font(codeFont).foregroundStyle(Brand.Color.textSecondary)
                }
            } else if let dest {
                Text("→").font(Brand.Font.mono(size: 12, weight: .semibold, relativeTo: .caption)).foregroundStyle(tint)
                Text(dest).font(codeFont).foregroundStyle(Brand.Color.textSecondary)
            }
        }
        .fixedSize()
    }

    var body: some View {
        let c = row.mostRecent
        let reg = c.registration?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let callsign = Callsign.clean(c.callsign)
        // Lead with the flight callsign (e.g. SWA4244) — the identifier Noah
        // wants — not the opaque N-registration. Fall back to the registration,
        // then the hex id, only when there's no callsign.
        let tailNumber = callsign ?? reg ?? row.icao24.uppercased()
        // Resolve the airline from the callsign when no operator was recorded;
        // GA-format callsigns fall back to "Private".
        let airline = Airlines.operatorLabel(operatorName: c.operatorName, callsign: c.callsign)
        let place = c.placeName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        // Canonical "Boeing 737-800" from the typecode (falls back to the
        // cleaned make/model strings); nil for older typeless rows, which
        // simply hide the make/model line.
        let model = AircraftNaming.canonical(
            typecode: c.typecode, manufacturer: c.manufacturer, model: c.model
        ).displayName
        // The full display total: the server's total once it has answered
        // (with its tier, flags and guess verdict), else the phone's own
        // derivation (ServerScore.swift). `base` is nil when the server's
        // total can't be split into lines the phone knows; the row then
        // shows the total alone.
        let ledger = c.pointsLedger(localFirstOfType: isFirstOfType)
        let base = ledger.base
        // The star, the name line and the bonus all come from the catch
        // shown, so they always appear together.
        let notable = c.notableInfo
        let points = (total: ledger.total, bonus: ledger.bonus)

        // One spoken line for the whole row — otherwise VoiceOver walks the
        // fragments and reads the "·" separators as "middle dot" and the
        // route arrow as "right arrow".
        let a11yLabel: String = {
            var parts = [tailNumber, airline]
            if let notable { parts.append(notable.accessibilityText) }
            if showPoints, let model { parts.append(model) }
            // On screen the tier is only a color (score column + route
            // arrow), so say it. Recent feed only: in the compact Sets
            // variant every row shares the set's tier.
            if showPoints { parts.append(row.rarity.label.capitalized) }
            if showPoints, c.displayOrigin != nil || c.displayDest != nil {
                switch (c.displayOrigin, c.displayDest) {
                case let (o?, d?): parts.append("route \(o) to \(d)")
                case let (o?, nil): parts.append("from \(o)")
                case let (nil, d?): parts.append("to \(d)")
                default: break
                }
            } else if let place {
                parts.append(place)
            }
            parts.append(c.caughtAt.formatted(date: .abbreviated, time: .omitted))
            if showPoints {
                if isFirstOfType { parts.append("first of type") }
                parts.append(
                    points.bonus > 0
                        ? "\(points.total) points, \(base ?? 0) base plus \(points.bonus) bonus"
                        : "\(points.total) points"
                )
            }
            return parts.joined(separator: ", ")
        }()

        // Crop toward the plane (Catch.photoFocus), same as the big card —
        // not a plain center-crop that hides an edge-of-frame plane. Decoded
        // at thumbnail size off the main actor (FocusThumbnail).
        let thumbnail = FocusThumbnail(url: photoURL, focus: c.photoFocus, side: 76)
            .clipShape(RoundedRectangle(cornerRadius: Brand.Radius.row))

        let info = VStack(alignment: .leading, spacing: 5) {
            // Line 1 — cyan callsign · airline. The callsign is the lead
            // identifier (never truncated); a long airline tail-truncates.
            HStack(spacing: 6) {
                Text(tailNumber)
                    .font(Brand.Font.mono(size: 15, weight: .bold, relativeTo: .subheadline))
                    .foregroundStyle(Brand.Color.cyan)
                    .fixedSize()
                    .layoutPriority(1)
                separator
                Text(airline)
                    .font(.footnote)
                    .foregroundStyle(Brand.Color.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            // Notable rows only: the name (or category) on its own line.
            // Line 1 has no room for it beside the callsign and airline
            // ("Golden State Warriors" cut to "Golden..."), and a line of
            // its own also sets the few notable rows apart in the feed.
            // The solid gold star leads that line (Noah, 2026-11-24), so
            // the callsign column stays aligned with every other row. The
            // first-of-type sparkle is ringed and on the model line, so a
            // row carrying both shows two different marks.
            if let notable {
                HStack(spacing: 5) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10, weight: .bold))
                        .fixedSize()
                    Text(notable.shortText)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(Brand.Color.ledgerGold)
            }

            // Line 2 — make/model as the card's HERO line (the reveal
            // makes the name the payoff; the feed card echoes it in
            // primary ink). Recent feed only, and only when a name
            // resolves.
            if showPoints, let model {
                // Baseline-aligned so the sparkle trails the FIRST line of
                // a wrapped name instead of floating between the two.
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    // Up to two lines, with a touch of shrink before
                    // the ellipsis: about 8% of catches have names past
                    // one line ("Bombardier BD-100 Challenger 350",
                    // "Lockheed Martin C-130J Super Hercules"), which
                    // used to clip on every iPhone width. The points
                    // column stays `fixedSize`, so the name wraps
                    // instead of squeezing the score.
                    Text(model)
                        .font(.system(size: modelFontSize, weight: .semibold))
                        .foregroundStyle(Brand.Color.textPrimary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.9)
                        .truncationMode(.tail)
                    // First-of-type sparkle — the collection milestone
                    // sits on the model it commemorates (C+ mock round,
                    // 2026-08-24). Ledger gold means "first" and nothing
                    // else on this card; the score column stays in the
                    // rarity tint.
                    if isFirstOfType {
                        Image(systemName: "sparkle")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Brand.Color.ledgerGold)
                            .frame(width: 15, height: 15)
                            .background(Brand.Color.ledgerGold.opacity(0.13), in: Circle())
                            .overlay(
                                Circle().strokeBorder(
                                    Brand.Color.ledgerGold.opacity(0.35), lineWidth: 1
                                )
                            )
                            // `alignmentGuide` says which point of this view
                            // lines up with the text's first baseline: a
                            // spot 4 pt below the disc's center, which
                            // centers the disc on the line's x-height.
                            .alignmentGuide(.firstTextBaseline) { d in
                                d[VerticalAlignment.center] + 4
                            }
                    }
                }
            }

            // Line 3 — the reveal's ROUTE vocabulary when the catch
            // carries one (mono airport codes — IATA preferred, ICAO
            // fallback — rarity-tinted arrow, short date), else the
            // quiet date · location. Reveal rule: a one-sided route
            // never dangles an arrow at "—".
            let origin = c.displayOrigin
            let dest = c.displayDest
            if showPoints, origin != nil || dest != nil {
                HStack(spacing: 6) {
                    routeLine(origin: origin, dest: dest, tint: row.rarity.textTint)
                    separator
                    Text(c.caughtAt.formatted(.dateTime.month().day())).fixedSize()
                        .font(.footnote)
                        .foregroundStyle(Brand.Color.textTertiary)
                }
            } else {
                HStack(spacing: 6) {
                    Text(c.caughtAt.formatted(.dateTime.month().day().year())).fixedSize()
                    separator
                    Text(place ?? "Location unknown").lineLimit(1).truncationMode(.tail)
                }
                .font(.footnote)
                .foregroundStyle(Brand.Color.textTertiary)
            }
        }

        // Decorative: the card is one VoiceOver element with its own label
        // (set at the bottom of `body`), so the chevron is never read.
        let chevron = Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Brand.Color.textTertiary.opacity(0.6))

        let score = Group {
            if showPoints {
                // Trailing score readout — the FULL display total over a
                // "base +bonus" micro-ledger, BOTH in the rarity tint (one
                // color family per row; the "+" alone separates earned-
                // from-base — C+ mock round, 2026-08-24). Bonus-less rows
                // keep the quiet PTS caption, so plain catches stay plain.
                // Vertically centered, with the chevron beside it: the row
                // is a tappable NavigationLink (the itemized ledger lives
                // one tap away in CatchDetailView) and the score alone gave
                // no sign of that. String() keeps the total ungrouped.
                HStack(spacing: 8) {
                    VStack(alignment: .trailing, spacing: -1) {
                        Text(String(points.total))
                            .font(Brand.Font.mono(size: pointsFontSize, weight: .bold))
                            .foregroundStyle(row.rarity.tint)
                            .monospacedDigit()
                        if points.bonus > 0 {
                            // 10 pt text, so it takes the small-text shade
                            // (`textTint`: epic's frame violet is under 4.5:1
                            // on this card). The 20 pt total above is large
                            // text and keeps the frame `tint`.
                            Text("\(base ?? 0) +\(points.bonus)")
                                .font(Brand.Font.mono(size: breakdownFontSize, weight: .semibold))
                                .foregroundStyle(row.rarity.textTint)
                                .monospacedDigit()
                        } else {
                            Text("PTS")
                                .font(.system(size: ptsCaptionSize, weight: .heavy))
                                .tracking(1.5)
                                .foregroundStyle(Brand.Color.textTertiary)
                        }
                    }
                    .fixedSize()
                    chevron
                }
            } else {
                chevron
            }
        }

        // At the accessibility text sizes the one-row layout can't fit: the
        // callsign, route codes, and score are fixed-width readouts, and
        // together they ran past the card's edge (the model name was squeezed
        // to nothing). There the score moves up beside the thumbnail and the
        // text gets the card's full width below. The `let` views above are
        // plain values, so both layouts reuse them.
        return Group {
            if showPoints, dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        thumbnail
                        Spacer(minLength: 8)
                        score
                    }
                    info
                }
            } else {
                HStack(spacing: 12) {
                    thumbnail
                    info
                    Spacer(minLength: 8)
                    score
                }
            }
        }
        .padding(12)
        .background(Brand.Color.bgElevated, in: .rect(cornerRadius: Brand.Radius.card))
        .overlay(
            RoundedRectangle(cornerRadius: Brand.Radius.card)
                .strokeBorder(Brand.Color.textPrimary.opacity(0.06), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(a11yLabel))
    }
}

/// Calm placeholder for a photo area when no capture photo exists.
struct SlotPlaceholder: View {
    var body: some View {
        ZStack {
            Brand.Color.bgSurface
            Image(systemName: "airplane")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Brand.Color.textTertiary.opacity(0.5))
                .rotationEffect(.degrees(-45))
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
