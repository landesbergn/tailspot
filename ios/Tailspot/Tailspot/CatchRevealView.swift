//
//  CatchRevealView.swift
//  Tailspot
//
//  The catch-reveal moment — the agreed Decision-2 design (minimal +
//  split-flap + photo + score ledger). Ported from the `RevealV3`
//  prototype: every beat is a function of a single normalized clock
//  `t` (0 → 1) through `ss()` smoothsteps. The prototype rendered frames
//  by hand for the GIF mockups; here `TimelineView(.animation)` drives
//  `t` live off a start timestamp, so the same interpolation plays as a
//  real ~60fps animation.
//
//  Reveal cadence is tier-scaled: a common plane settles quickly and
//  quietly, a legendary one takes its time with a tinted bloom. The
//  score ledger counts up from the rarity base, adding a FIRST OF TYPE
//  line when this is a new type for the observer.
//
//  IN-CARD ROUTE BONUS ROUND (game-layer PR3; in-card redesign per Noah
//  2026-07-10). When the catch is guess-eligible, the reveal still plays
//  its full settle first; THEN the ROUTE panel — which rendered masked as
//  a "Where's it headed?" prompt — hosts four airport chips that pop in on
//  the card. Answering resolves the route in place: the tapped chip flashes,
//  the masked panel crossfades to the real route, and a correct call rolls a
//  "25% ROUTE BONUS" line into the ledger with the TOTAL counting up. This
//  replaced the separate pre-reveal `GuessRoundView` cover — the guess and
//  the reveal are now one fluid surface. ContentView threads the question in
//  via `guess` + resolves through `onGuessResolved`; the eligibility/cadence
//  gate (`GuessRoundPlanner` + `GuessScheduler`) is unchanged.
//
//  This replaces the v0 holo-flip `CardReveal` for single catches. The
//  multi-catch path still routes through `MultiCatchReveal`.
//

import SwiftUI
import UIKit
import Accessibility  // AttributedString's announcement-priority attribute
import SwiftData      // the card back's one-off Hangar fetch on turn-over

// MARK: - Reveal animation math (verbatim from the RevealV3 prototype)

func revClamp(_ x: Double, _ lo: Double = 0, _ hi: Double = 1) -> Double { min(max(x, lo), hi) }
/// Smoothstep from `a` to `b`, evaluated at `x`. Returns 0 below `a`,
/// 1 above `b`, eased in between — the prototype's per-element timing.
func ss(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let u = revClamp((x - a) / (b - a))
    return u * u * (3 - 2 * u)
}
private func easeOut(_ x: Double) -> Double { let u = revClamp(x); return 1 - (1 - u) * (1 - u) }

/// The instant the LAST of the reveal's three animation clocks finishes,
/// across whichever anchors are currently set — `start` drives the reveal
/// clock `t` over `duration`, `chipsStart` drives the chip pop `gt` over
/// `chipPopDuration`, `bonusStart` drives the route-bonus count-up `bt` over
/// `bonusCountUpDuration`. Returns nil when no clock has started. `pad`
/// pushes the deadline a hair past every clamp, so the settled frame (drawn
/// through `revealClockDate`) is never a frame short.
/// Pure — unit-tested without a view tree.
nonisolated func revealSettleDeadline(
    start: Date?, chipsStart: Date?, bonusStart: Date?,
    duration: Double, chipPopDuration: Double, bonusCountUpDuration: Double,
    pad: Double = 0.1
) -> Date? {
    [
        start.map { $0.addingTimeInterval(duration + pad) },
        chipsStart.map { $0.addingTimeInterval(chipPopDuration + pad) },
        bonusStart.map { $0.addingTimeInterval(bonusCountUpDuration + pad) },
    ].compactMap { $0 }.max()
}

/// The date the reveal's clocks read. Normally the TimelineView's tick, but
/// a TimelineView that pauses redraws with its LAST tick, not the current
/// date. If the main thread stalled mid-animation that tick is stale, and
/// the card froze there: a bonus round with one readable choice and the rest
/// faded out and untappable (user report, 2026-12-24). So once the clocks
/// have settled, never read earlier than the instant they settled at. A
/// clock started later is past that instant and still runs from zero.
nonisolated func revealClockDate(tick: Date, settledThrough: Date?) -> Date {
    settledThrough.map { max(tick, $0) } ?? tick
}

/// VoiceOver copy for the in-card bonus round (a11y pass, 2026-10-22).
/// Before this, the round was silent: the chips popped in with no
/// announcement and the verdict was never spoken. Pure strings, so the
/// copy is pinned by `BonusRoundAnnouncementTests` without a view tree.
nonisolated enum BonusRoundAnnouncement {
    /// Spoken when the chips pop in, queued behind the settle line.
    /// The prompts end in "?", so a full stop is added only when missing.
    static func popped(prompt: String, choiceCount: Int) -> String {
        let p = prompt.trimmingCharacters(in: .whitespaces)
        let ended = p.last.map { ".?!".contains($0) } ?? true
        return "Bonus round. \(p)\(ended ? "" : ".") \(choiceCount) choices."
    }

    /// Spoken when the round resolves. `answered == false` is a SKIP.
    /// `correctDisplay` is the right chip's on-screen text ("HKG · Hong
    /// Kong"); its middle dot becomes a comma so VoiceOver pauses instead
    /// of reading the separator.
    static func resolved(correct: Bool, answered: Bool, bonus: Int, correctDisplay: String) -> String {
        if correct { return "Correct, plus \(bonus) points." }
        let answer = correctDisplay.replacingOccurrences(of: " · ", with: ", ")
        if !answered { return "Skipped. It was \(answer)." }
        return "Not quite. It was \(answer)."
    }
}

/// When the reveal's Share CTA is live (share-on-reveal, 2026-10-23). Pure,
/// so the gate is pinned by `RevealShareGateTests` without a view tree.
nonisolated enum RevealShareGate {
    /// - settled: the reveal has played out (or was tapped through).
    /// - pipelineFinished: the catch pipeline is done, so the composed
    ///   photo the share image draws exists. Always true off the
    ///   early-shell path (no loader).
    /// - catchSaved: the catch is in the Hangar. The pipeline also
    ///   "finishes" when it errors out, leaving a shell for a catch that
    ///   was never saved, which must not be shared. Always true off the
    ///   early-shell path and for a duplicate (the existing row is saved).
    /// - hasBonusRound: this reveal carries a route/type guess.
    /// - chipsCollapsed: the guess chips have gone away after the answer.
    /// - bonusResolved / voiceOver: under VoiceOver the chips stay up,
    ///   resolved, until the user continues (they never collapse), so a
    ///   resolved round counts as finished there. (If VoiceOver is turned
    ///   off after that, the view collapses the chips then.)
    static func isAvailable(settled: Bool, pipelineFinished: Bool, catchSaved: Bool,
                            hasBonusRound: Bool, chipsCollapsed: Bool,
                            bonusResolved: Bool, voiceOver: Bool) -> Bool {
        guard settled, pipelineFinished, catchSaved else { return false }
        guard hasBonusRound else { return true }
        return chipsCollapsed || (bonusResolved && voiceOver)
    }
}

/// Size of the reveal's callsign-line Share button. Pure, so
/// `RevealShareTests` can pin the hit target without a view tree.
nonisolated enum RevealShareButtonMetrics {
    /// Apple's minimum tappable size.
    static let minHitTarget: CGFloat = 44

    /// The visible disc: 30 pt on the 300 pt reference card, scaled with
    /// the card like every other reveal metric.
    static func disc(scale: CGFloat) -> CGFloat { 30 * scale }

    /// The tappable side: the disc, grown to at least 44 pt.
    static func hitSide(scale: CGFloat) -> CGFloat { max(minHitTarget, disc(scale: scale)) }

    /// The tap rect, in the coordinates of the button's layout frame
    /// (`hitSide` wide, `disc` tall, so the row doesn't grow): exactly
    /// `hitSide` square, reaching equally above and below the disc.
    static func hitRect(scale: CGFloat) -> CGRect {
        let hit = hitSide(scale: scale)
        return CGRect(x: 0, y: -(hit - disc(scale: scale)) / 2, width: hit, height: hit)
    }
}

/// Which taps the reveal card takes itself. Pure so `RevealShareTests`
/// pins it. The card is tap-through (taps reach the dismiss catcher
/// behind) until it holds a live control; then it takes hits, and a tap on
/// its body that no control claims still advances/dismisses, except while
/// the bonus-round chips are up (body taps there do nothing, as before).
nonisolated enum RevealCardTaps {
    static func cardTakesHits(chipsShown: Bool, settled: Bool,
                              hasZoomablePhoto: Bool, shareAvailable: Bool) -> Bool {
        chipsShown || (settled && hasZoomablePhoto) || shareAvailable
    }

    /// `flipped`: once the card is turned over (or turning), a body tap
    /// never continues. The back is for reading, and a stray tap there
    /// must not throw the user out of the reveal.
    static func bodyTapDismisses(chipsShown: Bool, flipped: Bool = false) -> Bool {
        !chipsShown && !flipped
    }

    /// When the card can be turned over (the card back, 2026-10-25): the
    /// same moment Share goes live — settled, pipeline done, catch saved,
    /// bonus chips gone — so nothing about the back competes with the
    /// catch ceremony.
    static func turnOverAvailable(shareAvailable: Bool) -> Bool { shareAvailable }
}

/// What the reveal's card back looks up, decided purely so tests can pin
/// Noah's rule: NOTHING is fetched before the first turn-over (don't delay
/// the catch moment), and it's looked up once.
nonisolated struct CardBackLoadPlan: Equatable, Sendable {
    /// Where the catch row for the back's type facts comes from.
    enum RowSource: Equatable, Sendable {
        /// The loader's own row (the single-catch path).
        case loader
        /// The newest saved catch of this airframe (duplicates, multi-catch).
        case newestByIcao(String)
        /// No row (the ✦ Catch simulator): the back shows less.
        case none
    }
    let row: RowSource
    /// The icao24 to ask Planespotters about; nil = no lookup (the closeup
    /// resolves straight to its fallback).
    let planespottersIcao: String?

    /// nil = fetch nothing: the card hasn't been turned over yet, or the
    /// back has already been loaded.
    static func make(turnedOver: Bool, alreadyLoaded: Bool, loaderHasRow: Bool,
                     liveIcao: String?, loaderIcao: String?) -> CardBackLoadPlan? {
        guard turnedOver, !alreadyLoaded else { return nil }
        let icao = [liveIcao, loaderIcao]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .first { !$0.isEmpty }
        let row: RowSource = loaderHasRow ? .loader : icao.map { .newestByIcao($0) } ?? .none
        return CardBackLoadPlan(row: row, planespottersIcao: icao)
    }
}

/// Split-flap character pool (no vowel-ambiguous I/O, plus digits + dash).
let flapPool = Array("ABCDEFGHJKLMNPQRSTUVWXYZ0123456789-")

/// The reveal's palette — the near-black card ground and the neutral
/// ink/rule tones from the prototype. Tier accent comes from
/// `Rarity.color` so the reveal matches Hangar/badge tiering.
/// INTERNAL (2026-07-05): these tokens — plus FlapRow/wrapName/RevealPhoto/
/// splitUnit/statCell/ledgerRow — are the shared "reveal vocabulary" that
/// `SettledCatchCard` (the Hangar detail screen) renders at rest, so the
/// catch moment and the collection speak one visual language (Direction B).
enum RP {
    static let bg = Color(hex: 0x08090C)
    static let ink = Color(hex: 0xE7EEF5)
    static let muted = Color(hex: 0x8DA0B2)
    /// The quietest ink: ALT/SPD/ROUTE labels, ENTRY #,
    /// a missing stat's "—". Lifted from 0x5F7284 (4.01:1 on `bg`, 3.88:1
    /// on the share card's bgPrimary) to clear the WCAG AA 4.5:1 bar for
    /// small text, same hue (a11y pass, 2026-10-22): 4.74:1 on `bg`, 4.58:1
    /// on bgPrimary, still clearly a step below `muted` (7.4:1).
    /// BrandTests pins both ratios.
    static let faint = Color(hex: 0x6A7E90)
    static let rule = Color(hex: 0x232C38)
    static let gold = Brand.Color.ledgerGold
    static let flapFace = Color(hex: 0x131720)
    static let flapUnsettled = Color(hex: 0x6B7886)
}

/// Shared frame treatment for the live reveal, saved catch, and share render.
/// Rarity lives on the frames and score ledger; flight details use neutral ink.
struct CatchRarityBorder: View {
    let rarity: Rarity
    let cornerRadius: CGFloat
    var emphasis: Double = 0.65

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .strokeBorder(RP.rule, lineWidth: 1)
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(rarity.tint.opacity(emphasis), lineWidth: 1)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct CatchRarityFrame: ViewModifier {
    let rarity: Rarity
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .background {
                RP.bg.overlay(alignment: .top) {
                    LinearGradient(colors: [rarity.tint.opacity(0.09), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 90 * scale)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Brand.Radius.hero))
            .overlay {
                CatchRarityBorder(rarity: rarity, cornerRadius: Brand.Radius.hero)
            }
            .shadow(color: rarity.tint.opacity(0.08), radius: 8 * scale)
    }
}

// MARK: - Split-flap row

struct FlapRow: View {
    let text: String
    let t: Double
    let startT: Double
    let spanT: Double
    let fs: CGFloat
    let cw: CGFloat
    var gap: CGFloat = 2.5
    /// Global index of this row's first character, and the total character
    /// count across all wrapped rows — so the split-flap settle flows
    /// continuously across lines instead of restarting on each line.
    var indexOffset: Int = 0
    var totalCount: Int = 0
    /// Reduce Motion: skip the tumbling random characters and fade the
    /// settled text straight in over the same clock window, so the reveal
    /// ends on the identical settled frame.
    var reduceMotion: Bool = false
    let color: Color

    var body: some View {
        let chars = Array(text)
        let total = totalCount > 0 ? totalCount : chars.count
        let n = max(1, total - 1)
        // Reduce-Motion fade progress across the row's settle window (guard
        // spanT == 0 — SettledCatchCard renders the rested frame directly).
        let fade = spanT > 0 ? ss(startT, startT + spanT, t) : 1
        HStack(spacing: gap) {
            ForEach(Array(chars.enumerated()), id: \.offset) { i, ch in
                let isSettled = reduceMotion
                    || t >= startT + (Double(indexOffset + i) / Double(n)) * spanT
                let shown: Character = ch == " "
                    ? " "
                    : (isSettled ? ch : flapPool[abs(Int(t * 42) + i * 5) % flapPool.count])
                ZStack {
                    RoundedRectangle(cornerRadius: 3).fill(RP.flapFace)
                    RoundedRectangle(cornerRadius: 3).stroke(RP.rule, lineWidth: 1)
                    Rectangle().fill(.black.opacity(0.45)).frame(height: 1)
                    Text(String(shown))
                        .font(.system(size: fs, weight: .bold, design: .monospaced))
                        .foregroundColor(isSettled ? color : RP.flapUnsettled)
                        .opacity(reduceMotion ? fade : 1)
                }
                .frame(width: ch == " " ? cw * 0.45 : cw, height: fs * 1.5)
                .opacity(ch == " " ? 0 : 1)
            }
        }
        // One element per row, labelled with the settled text — without this
        // VoiceOver walks the per-character cells and spells the name out
        // letter by letter (every FlapRow host inherits the fix).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(text))
    }
}

/// One wrapped line of the split-flap name. `id` is the global character
/// offset of the line's first character (unique across lines).
struct FlapLine: Identifiable { let id: Int; let text: String }

/// Greedy word-wrap for the split-flap name: break on spaces; hard-break a
/// single word longer than `perLine`. Keeps each line within the budget so
/// cells stay legible (wrap) instead of shrinking to fit everything on one line.
func wrapName(_ s: String, perLine: Int) -> [String] {
    let limit = max(1, perLine)
    var lines: [String] = []
    var cur = ""
    for w in s.split(separator: " ").map(String.init) {
        var word = w
        while word.count > limit {                       // hard-break over-long words
            if !cur.isEmpty { lines.append(cur); cur = "" }
            let idx = word.index(word.startIndex, offsetBy: limit)
            lines.append(String(word[..<idx]))
            word = String(word[idx...])
        }
        if cur.isEmpty {
            cur = word
        } else if cur.count + 1 + word.count <= limit {
            cur += " " + word
        } else {
            lines.append(cur); cur = word
        }
    }
    if !cur.isEmpty { lines.append(cur) }
    return lines.isEmpty ? [s] : lines
}

// MARK: - Photo hero (real catch photo, else the sky placeholder)

struct RevealPhoto: View {
    let url: URL?
    /// Where the plane sits in the photo (normalized 0…1, top-left origin —
    /// `Catch.photoFocus`). Non-nil → the aspect-fill crop centers on the
    /// plane instead of the frame center, clamped so no edge ever shows.
    /// nil (pre-focus catches, Planespotters photos) → plain center fill.
    var focus: CGPoint? = nil
    /// Tap-time viewfinder freeze-frame (early reveal shell only): shown
    /// while `url` has nothing to decode, so the slot opens on the ACTUAL
    /// scene and the composed photo swap-in reads as the shot sharpening
    /// into place. nil everywhere outside the shell (Hangar, shares).
    var provisional: UIImage? = nil
    /// True while the catch pipeline is still in flight (early shell). With
    /// no `provisional` to show (camera denied), the slot renders a quiet
    /// dark panel instead of `SkyPlaceholder` — the illustration reads as
    /// content, wrong for a loading beat (Noah, 2026-08-13); it stays the
    /// PERMANENT photo-less treatment only.
    var loading: Bool = false

    /// Decoded-image cache, keyed by file path. `UIImage(contentsOfFile:)`
    /// synchronously decodes a full ~12 MP catch JPEG on the main thread —
    /// and `body` re-runs it on every structural change (chip pop, collapse)
    /// and once per ImageRenderer pass for shares. The decode MUST stay
    /// synchronous (ImageRenderer can't await a `.task`/async load — it'd
    /// snapshot an empty frame, like the AsyncImage branch below), so instead
    /// we decode once and reuse. Catch photos are immutable files → no
    /// invalidation needed; NSCache evicts on its own under memory pressure.
    /// Small `countLimit` because these are full-size images.
    /// `nonisolated(unsafe)` so `preloadDecoded` can seed it from off the
    /// main actor — safe because NSCache is documented thread-safe.
    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 8
        return c
    }()

    /// Decode + prepare a just-saved catch photo OFF the main thread and
    /// seed the cache, so the early reveal shell's photo swap-in is a cache
    /// hit instead of a ~12 MP main-thread decode mid-flap-animation. The
    /// catch pipeline calls this from its detached compose task.
    nonisolated static func preloadDecoded(url: URL) async {
        let key = url.path as NSString
        guard cache.object(forKey: key) == nil,
              let image = UIImage(contentsOfFile: url.path) else { return }
        let prepared = await image.byPreparingForDisplay() ?? image
        cache.setObject(prepared, forKey: key)
    }

    /// Cache-checked synchronous decode. nil (no file at `path`, e.g. a
    /// remote URL) falls through to the AsyncImage / placeholder branches,
    /// exactly as the raw `UIImage(contentsOfFile:)` did. Static (and
    /// non-private) so CatchPhotoViewer opens on the SAME decoded bitmap
    /// the card hero already holds — a cache hit, no loading beat.
    static func cachedDecode(url: URL) -> UIImage? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    var body: some View {
        if let image = url.flatMap({ Self.cachedDecode(url: $0) }) {
            // Both paths clip HERE: the fill overflow isn't reliably caught
            // by the caller's clipShape under ImageRenderer (share renders
            // showed the oversize image bleeding past the card).
            Group {
                if let focus {
                    GeometryReader { geo in
                        let layout = FocusFill.layout(
                            imageSize: image.size, frameSize: geo.size, focus: focus
                        )
                        Image(uiImage: image)
                            .resizable()
                            .frame(width: layout.size.width, height: layout.size.height)
                            .offset(x: layout.origin.x, y: layout.origin.y)
                    }
                    .clipped()
                } else {
                    Color.clear
                        .overlay(
                            Image(uiImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        )
                        .clipped()
                }
            }
            // PRIVACY: a local file URL here is always the user's own catch
            // JPEG — mask it from PostHog session replay. The mask redacts
            // only this photo's rect, so the surrounding card chrome still
            // records. NOT inert under ImageRenderer (it injects platform
            // views that render as the yellow no-entry placeholder), so the
            // share render disables it via \.replayMaskingDisabled — see
            // CatchPhotoReplayMask.swift. The remote branch below is a
            // Planespotters stock photo of the airframe (public imagery,
            // not user content) — left visible.
            .catchPhotoReplayMask()
        } else if let url, !url.isFileURL {
            // Remote hero (Planespotters thumbnail on catches with no local
            // photo). AsyncImage can't be waited on by ImageRenderer, so
            // share renders show the placeholder — same as the old share
            // card, which also skipped remote photos.
            AsyncImage(url: url) { img in
                img.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                SkyPlaceholder()
            }
        } else if let provisional {
            // The user's own camera content — replay-masked like the local
            // catch photo above. (Never reached by share renders: those only
            // render settled cards, whose photo comes through `url`.)
            Color.clear
                .overlay(
                    Image(uiImage: provisional)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                )
                .clipped()
                .catchPhotoReplayMask()
        } else if loading {
            PhotoLoadingPlaceholder()
        } else {
            SkyPlaceholder()
        }
    }
}

/// Quiet dark slot while the catch photo is in flight and no viewfinder
/// frame was available (camera denied — the only way to reach this).
/// Deliberately mute chrome, not content: card-ground tones, a hairline
/// rule, nothing figurative.
private struct PhotoLoadingPlaceholder: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x121826), Color(hex: 0x0B0F18)],
                startPoint: .top, endPoint: .bottom
            )
            RoundedRectangle(cornerRadius: 1)
                .fill(RP.rule)
                .frame(width: 28, height: 2)
        }
    }
}

/// Pure aspect-fill-around-a-focus-point math: scale the image to cover
/// `frameSize` (identical scale to `.fill`), then slide it so `focus` lands
/// as close to the frame center as the image edges allow. `origin` is the
/// image's top-left offset within the frame (always ≤ 0 on the overflowing
/// axis). `nonisolated` — pure geometry, unit-tested without a view tree.
nonisolated enum FocusFill {
    struct Layout: Equatable {
        let size: CGSize
        let origin: CGPoint
    }

    /// How far past plain aspect-fill the crop may zoom to bring an
    /// edge-of-frame plane toward center. The hero slot is short and wide,
    /// so at pure fill a plane in the outer ~top/bottom band pins to the
    /// edge (it can't slide far enough without exposing background). Zooming
    /// in a little grows the overflow so the focus point can reach center;
    /// capped so an extreme-edge plane doesn't crop the photo to a sliver.
    /// Center-band planes need no zoom, so they're unaffected.
    static let maxCenteringZoom: CGFloat = 1.6

    static func layout(imageSize: CGSize, frameSize: CGSize, focus: CGPoint) -> Layout {
        guard imageSize.width > 0, imageSize.height > 0,
              frameSize.width > 0, frameSize.height > 0
        else { return Layout(size: frameSize, origin: .zero) }
        let fill = max(frameSize.width / imageSize.width,
                       frameSize.height / imageSize.height)
        // Scale needed for the focus point to reach the frame center on each
        // axis: the scaled image must extend at least half a frame past the
        // focus on the tighter side (`min(focus, 1−focus)`). Take the larger
        // requirement, floored at fill and capped at the zoom limit.
        let marginX = max(0.001, min(focus.x, 1 - focus.x))
        let marginY = max(0.001, min(focus.y, 1 - focus.y))
        let needX = frameSize.width / (2 * marginX * imageSize.width)
        let needY = frameSize.height / (2 * marginY * imageSize.height)
        let s = min(fill * maxCenteringZoom, max(fill, needX, needY))
        let size = CGSize(width: imageSize.width * s, height: imageSize.height * s)
        // Ideal: focus point at the frame center. Clamp between "image's
        // trailing edge flush with the frame" and "leading edge flush" so
        // the fill never exposes background.
        let x = min(0, max(frameSize.width - size.width,
                           frameSize.width / 2 - focus.x * size.width))
        let y = min(0, max(frameSize.height - size.height,
                           frameSize.height / 2 - focus.y * size.height))
        return Layout(size: size, origin: CGPoint(x: x, y: y))
    }
}

/// The prototype's stylized sky — a banking silhouette over a gradient.
/// Stands in until a real catch photo exists (and for fabricated catches).
private struct SkyPlaceholder: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x163A6B), Color(hex: 0x4F86C4), Color(hex: 0xBCDCF2)],
                startPoint: .top, endPoint: .bottom
            )
            RadialGradient(
                colors: [Color(hex: 0xFFF3D6, alpha: 0.85), .clear],
                center: UnitPoint(x: 0.8, y: 0.2), startRadius: 1, endRadius: 120
            )
            Ellipse().fill(.white.opacity(0.45)).frame(width: 110, height: 26).offset(x: -78, y: 44)
            Ellipse().fill(.white.opacity(0.30)).frame(width: 150, height: 30).offset(x: 56, y: 56)
            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.6)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: 96, height: 3).rotationEffect(.degrees(-16)).offset(x: -26, y: -16)
            Image(systemName: "airplane")
                .font(.system(size: 28))
                .foregroundColor(.black.opacity(0.72))
                .rotationEffect(.degrees(22)).offset(x: 28, y: -14)
            LinearGradient(colors: [.clear, .black.opacity(0.18)], startPoint: .center, endPoint: .bottom)
        }
    }
}

// MARK: - Data + ledger cells

/// Splits a pre-formatted value like "36,745 ft" into ("36,745", "ft") so the
/// unit can render smaller + tinted. Splits on the last space; no space → no unit.
func splitUnit(_ s: String?) -> (value: String, unit: String?) {
    guard let s, !s.isEmpty else { return ("—", nil) }
    if let r = s.range(of: " ", options: .backwards) {
        return (String(s[..<r.lowerBound]), String(s[r.upperBound...]))
    }
    return (s, nil)
}

/// A labelled stat — big monospaced value with a smaller neutral unit suffix.
/// A missing value draws a quiet "—" at the unit size in the faintest ink
/// (beauty pass 2026-10-31), not a full-size readout dash.
func statCell(_ label: String, _ raw: String?, scale: CGFloat, accent: Color) -> some View {
    let parts = splitUnit(raw)
    let missing = isBlankStat(raw)
    return VStack(alignment: .leading, spacing: 3 * scale) {
        Text(label)
            .font(.system(size: 9.5 * scale, weight: .semibold, design: .monospaced))
            .tracking(1.5).foregroundColor(RP.faint)
        HStack(alignment: .firstTextBaseline, spacing: 4 * scale) {
            Text(parts.value)
                .font(.system(size: (missing ? 12 : 21) * scale, weight: .semibold, design: .monospaced))
                .foregroundColor(missing ? RP.faint : RP.ink)
            if let unit = parts.unit {
                Text(unit)
                    .font(.system(size: 12 * scale, weight: .medium, design: .monospaced))
                    .foregroundStyle(RP.muted)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .reportsCardFrame(label == "ALT" ? .altValue : label == "DIST" ? .distValue : nil)
    }
}

/// True when a pre-formatted stat has nothing to show (nil or empty) —
/// the same test `splitUnit` uses to fall back to "—".
func isBlankStat(_ s: String?) -> Bool { s?.isEmpty ?? true }

/// The top stat row both the reveal and `SettledCatchCard` open their data
/// section with, so the two cards lay out missing data the same way:
///  - ALT and SPD as two columns (DIST never joins as a cramped third:
///    with no route it gets the full-width row below).
///  - ALT and SPD both missing → no row of dashes; DIST takes the left
///    cell and the right half stays empty.
/// `.firstTextBaseline` lines the cells up on their labels, so a short
/// "—" cell doesn't drift off-centre next to a full readout.
@ViewBuilder
func statRow(alt: String?, speed: String?, dist: String?,
             scale: CGFloat, accent: Color) -> some View {
    let hasAltSpd = !isBlankStat(alt) || !isBlankStat(speed)
    HStack(alignment: .firstTextBaseline, spacing: 14 * scale) {
        if hasAltSpd {
            statCell("ALT", alt, scale: scale, accent: accent)
                .frame(maxWidth: .infinity, alignment: .leading)
            statCell("SPD", speed, scale: scale, accent: accent)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            statCell("DIST", dist, scale: scale, accent: accent)
                .frame(maxWidth: .infinity, alignment: .leading)
            // An empty right column, so DIST sits in the left half like ALT.
            Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
        }
    }
}

/// The city names under a ROUTE cell's codes ("San Francisco → Hong Kong"),
/// shared by the reveal and `SettledCatchCard`. Nothing when neither name
/// is known. `ViewThatFits` renders the first child that fits the width
/// it's offered: both names in full (`fixedSize` stops them truncating),
/// else the same line with each name tail-truncated ("San Franci…").
@ViewBuilder
func routeCityLine(origin: String?, dest: String?, scale: CGFloat) -> some View {
    if origin != nil || dest != nil {
        ViewThatFits(in: .horizontal) {
            routeCityPair(origin: origin, dest: dest, scale: scale)
                .fixedSize(horizontal: true, vertical: false)
            routeCityPair(origin: origin, dest: dest, scale: scale)
        }
        .font(.system(size: 12 * scale))
        .foregroundColor(RP.muted)
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

/// One "Origin → Dest" line. A one-sided route shows just the known name,
/// with the arrow before a lone destination (matches the code line above).
private func routeCityPair(origin: String?, dest: String?, scale: CGFloat) -> some View {
    // The arrow never gives up width; only the names truncate.
    let arrow = Text("→").foregroundColor(RP.faint).fixedSize()
    return HStack(spacing: 5 * scale) {
        if let on = origin {
            Text(on)
            if let dn = dest {
                arrow
                Text(dn)
            }
        } else if let dn = dest {
            arrow
            Text(dn)
        }
    }
}

/// The identity row under the split-flap name — tier-accent dot, then
/// "FLIGHT · CARRIER" in ink (2026-08-12: the rarity WORD moved out of this
/// row; the tier still shows as the dot's tint and as the ledger's base
/// line). Shared by the reveal and `SettledCatchCard` so the catch moment
/// and the Hangar detail render the identical row. Falls back to
/// "UNIDENTIFIED FLIGHT" in muted ink when the catch has neither a callsign
/// nor a carrier, so the row never renders as a lone dot (it used to fall
/// back to the rarity word, which repeated the ledger line just below).
///
/// A duplicate catch is not stamped here: the ledger says it, once
/// ("ALREADY IN HANGAR +0").
func identityRow(callsign: String?, carrier: String?, rarity: Rarity,
                 scale: CGFloat) -> some View {
    let parts = [callsign, carrier]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
        .filter { !$0.isEmpty }
    return HStack(spacing: 7 * scale) {
        Circle().fill(rarity.tint).frame(width: 6 * scale, height: 6 * scale)
        if parts.isEmpty {
            Text("UNIDENTIFIED FLIGHT")
                .font(.system(size: 11 * scale, weight: .semibold, design: .monospaced))
                .tracking(1).foregroundStyle(RP.muted)
                .lineLimit(1).minimumScaleFactor(0.7)
        } else {
            Text(parts.joined(separator: " · "))
                .font(.system(size: 11 * scale, weight: .semibold, design: .monospaced))
                .tracking(1).foregroundColor(RP.ink)
                .lineLimit(1).minimumScaleFactor(0.7)
                .reportsCardFrame(.callsign)
        }
    }
}

/// One ledger line. Line-item labels use the card's label voice (mono
/// semibold, tracked 1.5, like ALT/SPD/ROUTE) in the row's tint; the `big`
/// line stays heavy ink. Every surface calls its total "TOTAL".
///
/// The `big` line is the ledger's bottom line: "TOTAL" when there are two
/// or more lines to add up. A ledger with one line has nothing to add up,
/// so that line is the big line under its own label ("COMMON +10",
/// "ALREADY IN HANGAR +0") and there is no TOTAL (2026-12-25).
func ledgerRow(_ label: String, _ amount: String, _ color: Color, _ opacity: Double, scale: CGFloat, big: Bool = false) -> some View {
    HStack {
        Text(label)
            .font(.system(size: (big ? 12 : 10) * scale, weight: big ? .heavy : .semibold, design: .monospaced))
            .tracking(1.5)
            .foregroundColor(big ? RP.ink : color)
            .lineLimit(1).minimumScaleFactor(0.7)
            // The reveal's big line changes its label (tier name to
            // "TOTAL") when a second line arrives: fade, don't snap.
            .contentTransition(.opacity)
        Spacer(minLength: 8 * scale)
        Text(amount)
            .font(.system(size: (big ? 24 : 13) * scale, weight: big ? .bold : .semibold, design: .monospaced))
            .foregroundColor(color)
    }
    .opacity(opacity)
}

/// Bonus-round question and chip labels. The card is a fixed artboard, but
/// these are things the player reads and taps, so they follow the reader's
/// type settings: Dynamic Type scales them (anchored to `.body`; callers cap
/// it at `largestSize` so a city name still fits its chip), and Bold Text
/// steps the weight up one notch, which a custom-size system font doesn't
/// do on its own (see `BrandDisplayFontModifier`).
struct GuessRoundFont: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    var design: Font.Design = .default

    static let largestSize = DynamicTypeSize.xxxLarge

    @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1
    @Environment(\.legibilityWeight) private var legibilityWeight

    func body(content: Content) -> some View {
        content.font(.system(size: size * typeScale,
                             weight: legibilityWeight == .bold ? Self.bolder(weight) : weight,
                             design: design))
    }

    static func bolder(_ weight: Font.Weight) -> Font.Weight {
        switch weight {
        case .ultraLight, .thin, .light: return .medium
        case .regular: return .semibold
        case .medium, .semibold: return .bold
        case .bold: return .heavy
        default: return .black
        }
    }
}

// MARK: - CatchRevealView

/// Offers its single child `height`, whatever the parent offers, and takes
/// the size the child comes back with. Each catch-card screen wraps its card
/// column in one to offer the height the card should fill
/// (CardPhotoFill.swift): the photo is the only part of the card that
/// stretches or gives way, so the card fills that height when it can and
/// is its own shortest when it cannot. One layout pass, no measured state.
nonisolated struct ProposedHeightLayout: Layout {
    var height: CGFloat

    private func offer(width: CGFloat?) -> ProposedViewSize {
        ProposedViewSize(width: width, height: height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(offer(width: proposal.width)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                              proposal: offer(width: bounds.width))
    }
}

struct CatchRevealView: View {
    let plane: CardPlane
    /// "ENTRY #N" — caller passes the count of unique icao24 after the catch.
    let entryNumber: Int
    let onDismiss: () -> Void
    let onViewInHangar: () -> Void
    var isDuplicate: Bool = false

    /// In-card ROUTE BONUS ROUND (game-layer PR3; in-card redesign per Noah
    /// 2026-07-10). Non-nil → after the reveal settles, the ROUTE panel renders
    /// MASKED and 4 airport chips pop in on the card; answering resolves the
    /// route in place. nil → a plain reveal (the common no-round path). Only a
    /// fresh single catch is ever handed one (ContentView + GuessScheduler gate).
    var guess: GuessRoundQuestion? = nil
    /// Fired once when the chips pop in (ContentView stamps the "shown" time +
    /// fires `guess_round_shown`). The elapsed clock for `_answered`/`_skipped`
    /// starts here, not at reveal-present, so it reflects the actual deliberation.
    var onGuessShown: (() -> Void)? = nil
    /// Fired once when the round resolves: a tapped answer (`answeredValue` = the
    /// chip's wire value, `correct` = local verdict) or SKIP / dismiss-mid-chips
    /// (`answeredValue == nil`, `correct == false`). ContentView freezes the
    /// outcome onto the row + fires `guess_round_answered`/`_skipped`.
    var onGuessResolved: ((_ answeredValue: String?, _ correct: Bool) -> Void)? = nil

    /// The current day-streak AFTER this catch, or nil to render no streak
    /// stamp in the card's entry row (streak below threshold, multi reveals,
    /// ✦ Catch simulator, snapshots). Duplicates carry it too — a re-catch
    /// earns no points but still keeps the streak alive, and the stamp says so.
    var streakDays: Int? = nil

    /// The DEBUG ✦ Catch simulated reveal (`PendingReveal.isSimulated`):
    /// Share still works, but sends no share analytics.
    var isSimulated: Bool = false

    /// Early-shell conduit (capture-lag work, 2026-08-13). Non-nil when the
    /// reveal presented as a loading shell at tap time: the pipeline swaps
    /// in the finished `plane` snapshot (photo, healed route), the persisted
    /// `row`, and any bonus-round `guess` as they land. nil on every settled
    /// path (multi/duplicate fallbacks, ✦ Catch simulator, snapshots) —
    /// then `livePlane`/`liveGuess` collapse to the immutable inputs.
    var loader: RevealLoader? = nil

    /// Set when this reveal is one plane of a multi-catch run
    /// (`MultiCatchReveal` plays each plane's reveal in turn, 2026-10-31).
    /// The exits then move through the run instead of leaving it: Continue
    /// becomes "Next plane" (or "See the total" on the last plane), View in
    /// Hangar becomes "Skip to total" before the last plane, and `reveal_dismissed` stays quiet
    /// (the run is one moment, not N dismissals). nil = a standalone reveal.
    var sequence: RevealSequence? = nil

    struct RevealSequence: Equatable {
        /// 0-based position of this plane in the run.
        let index: Int
        let count: Int
        var isLast: Bool { index >= count - 1 }
    }

    /// What the card actually renders: the loader's evolving snapshot when
    /// attached, else the immutable presentation value.
    private var livePlane: CardPlane { loader?.plane ?? plane }

    /// `livePlane` for the share sheet. The place is reverse-geocoded after
    /// the catch is saved, so it usually lands on the row a moment after
    /// the reveal's snapshot was built; the photo share image prints it.
    private var sharePlane: CardPlane {
        var p = livePlane
        // No loader (a duplicate, the multi-catch run, the settled flow):
        // the saved row for this airframe has it.
        if p.placeName == nil {
            p.placeName = loader?.row?.placeName ?? backRow?.placeName
                ?? p.icao24.flatMap { newestCatch(icao24: $0) }?.placeName
        }
        return p
    }
    /// The bonus-round question, whether threaded at presentation (`guess`)
    /// or delivered late by the pipeline (`loader`).
    private var liveGuess: GuessRoundQuestion? { guess ?? loader?.guess }
    /// The streak stamp's day count, whether threaded at presentation or
    /// delivered late through the shell's loader.
    private var liveStreakDays: Int? { loader?.streakDays ?? streakDays }
    /// The early shell is up and the pipeline hasn't delivered yet.
    private var stillLoading: Bool { loader.map { !$0.pipelineFinished } ?? false }

    /// Everything the pipeline delivers after the card is already on screen
    /// (route, photo, first-of-type, streak, and with them Share and the
    /// turn-over). Watched as one value so they land as ONE animated change
    /// instead of popping in, which read as glitchy on the device.
    private struct LateLanding: Equatable {
        var plane: CardPlane
        var streakDays: Int?
        var finished: Bool
    }
    private var lateLanding: LateLanding {
        LateLanding(plane: livePlane, streakDays: liveStreakDays, finished: !stillLoading)
    }

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    #if DEBUG
    /// Snapshot/visual-pass seam — `accessibilityReduceMotion` is a read-only
    /// environment key, so the render harness forces it here instead.
    /// nil (production) = follow the system setting.
    var _reduceMotionOverride: Bool? = nil
    private var reduceMotion: Bool { _reduceMotionOverride ?? systemReduceMotion }
    #else
    private var reduceMotion: Bool { systemReduceMotion }
    #endif

    /// True while VoiceOver is running. The bonus round's chips normally
    /// collapse on a ~1 s timer after the answer; under VoiceOver that
    /// yanked focus off the chip the user just tapped, so they stay up
    /// (resolved and disabled) until the user continues. Read only inside
    /// `scheduleCollapse`, never in the card's modifier chain.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    /// Animation clock anchor. nil until `onAppear`; `t` is 0 until set.
    @State private var start: Date?
    /// Photos-style zoom transition for the composed catch photo — pinch
    /// or tap on the settled hero grows it to full screen (see the
    /// hit-testing gate in `layout` — before the settle, a photo tap
    /// still skips the animation).
    @State private var heroZoom = HeroZoomModel()

    /// Flips true once the reveal has played out (or the user taps to skip),
    /// gating the dismiss CTAs and the success haptic.
    @State private var settled = false

    /// When the reveal first appeared, for `reveal_dismissed`'s dwell.
    /// Separate from `start`, which a skip-tap rewinds.
    @State private var appearedAt: Date?

    /// Pauses the reveal's `TimelineView` once every animation clock has
    /// clamped. `TimelineView(.animation)` ticks at the display's native rate
    /// (up to 120 Hz) for as long as it's mounted — so without this it keeps
    /// rebuilding the whole card tree (word-wrap, split-flap rows, ledger)
    /// every frame while the user just reads the card or plays the guess
    /// round, even though the layout is static. Any clock (re)starting flips
    /// it back to false so the count-up / chip pop / bonus count-up still
    /// animate. (Mirrors TrophyRecapView's settled gate.)
    @State private var animationSettled = false
    /// When the clocks last settled; see `revealClockDate`.
    @State private var settledThrough: Date?
    /// The pending "pause the clocks" task, re-armed on every clock restart.
    /// Cancelling the prior one first is load-bearing: a later clock must not
    /// be frozen mid-animation by an earlier clock's settle task firing.
    @State private var settleTask: Task<Void, Never>?

    // MARK: In-card bonus round state

    /// Chip lifecycle: `.hidden` during the reveal, `.shown` once the round pops
    /// in (chips interactive), `.collapsed` after the answer settles (chips gone,
    /// full route + any bonus line remain).
    @State private var chipsPhase: ChipsPhase = .hidden
    /// Clock anchor for the staggered chip pop-in. Set when chips first show.
    @State private var chipsStart: Date?
    /// The resolved outcome — nil while prompting, set once on tap / skip /
    /// dismiss-mid-chips. Drives the chip flash, the masked→real route crossfade,
    /// and (on a correct call) the bonus ledger line + count-up.
    @State private var resolution: GuessResolution?
    /// Clock anchor for the correct-answer bonus count-up (route bonus rolling
    /// into the TOTAL). nil unless the answer was correct.
    @State private var bonusStart: Date?
    /// Latches on the first resolve so the round resolves exactly once.
    @State private var guessResolved = false
    /// Once-only guard so `onGuessShown` fires a single time.
    @State private var guessShownFired = false
    /// The share sheet opened from the callsign line's Share button.
    @State private var showShareSheet = false
    /// Sensory-feedback triggers — counters so repeats can't collapse.
    @State private var successBeat = 0
    @State private var missBeat = 0

    // MARK: Card back (2026-10-25)

    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    /// Which face of the card is up. FlipCard toggles it on a swipe too, so
    /// side effects hang off `onChange(of: cardFlipped)`.
    @State private var cardFlipped = false
    /// A turn to the back reported once its closeup resolves
    /// (`CardTurnAnalytics.sendsImmediately`).
    @State private var pendingTurnReport = false
    /// Latches on the first turn-over: NOTHING on the back is looked up or
    /// fetched before then (Noah: don't delay the catch moment).
    @State private var didLoadBack = false
    @State private var backTypeInfo: TypeInfo?
    @State private var backHistory: TypeHistory?
    @State private var backRegistration: String?
    /// The catch row the back was loaded from, so `catch_card_turned` can
    /// say which catch it was (`catch_uuid`).
    @State private var backRow: Catch?
    @State private var backPlanespotters: PlanePhoto?
    @State private var backPlanespottersResolved = false
    @State private var backSummary: WikipediaSummary?
    @State private var backSummaryLoading = false

    enum ChipsPhase { case hidden, shown, collapsed }

    /// A resolved bonus-round outcome. `answeredValue == nil` ⇒ SKIP / dismiss.
    struct GuessResolution: Equatable {
        let answeredValue: String?
        let correct: Bool
    }

    /// The immutable per-frame description of the bonus round the card renders —
    /// mapped from the `@State` above (live) or built directly (snapshots). Keeps
    /// `card` a pure function of its clocks + this value so any beat renders as a
    /// static frame for the visual-pass harness.
    struct GuessRender: Equatable {
        let question: GuessRoundQuestion
        /// nil ⇒ prompting (masked route); non-nil ⇒ resolved (real route shows).
        let resolution: GuessResolution?
        /// Chips present in the card's layout (popped in, not yet collapsed).
        let chipsInLayout: Bool
        /// Stagger clock for the chip pop-in (0 → 1). 1 = fully popped.
        let popClock: Double
    }

    /// How long the correct-answer bonus count-up takes.
    private let bonusCountUpDuration: Double = 0.6
    /// How long the staggered chip pop-in takes.
    private var chipPopDuration: Double { reduceMotion ? 0.25 : 0.6 }

    /// Tier-scaled wall-clock for the whole reveal.
    private var duration: Double {
        switch livePlane.rarity {
        case .common:    return 1.7
        case .uncommon:  return 1.9
        case .rare:      return 2.2
        case .epic:      return 2.6
        case .legendary: return 3.2
        }
    }

    /// The composed catch photo's file URL once the pipeline has delivered
    /// it — the tap-to-zoom subject. Remote (Planespotters) heroes and the
    /// provisional freeze-frame never zoom.
    private var zoomablePhotoURL: URL? {
        livePlane.photoURL.flatMap { $0.isFileURL ? $0 : nil }
    }


    private var base: Int { livePlane.rarity.basePoints }
    private var firstOfTypeBonus: Int {
        // Fraction via ScoringBonuses (pinned to scoring-bonuses.json by the
        // parity test) — never a local literal, so the ledger can't drift
        // from the server's award.
        livePlane.isFirstOfType && !isDuplicate ? ScoringBonuses.firstOfTypeBonus(base: base) : 0
    }
    /// The route bonus a correct in-card guess earns — derived live off the base
    /// like `firstOfTypeBonus`, so it re-tiers on read. Route-only per Noah.
    /// The defaulted `caughtAt:` (now) is correct here BY CONSTRUCTION: the
    /// reveal only ever shows a catch being made right now, which is always
    /// post-cutover — hence the hardcoded "25%" ledger labels below.
    private var routeBonus: Int {
        isDuplicate ? 0 : ScoringBonuses.guessBonus(base: base, kind: .route)
    }
    /// Pre-frozen guess bonus for the LEGACY (no live round) path only: a plane
    /// whose row already recorded a correct guess (e.g. a re-render). With a live
    /// `guess` payload the count-up drives the bonus instead, so this is 0.
    private var frozenGuessBonus: Int {
        guard liveGuess == nil, livePlane.guessKind != nil, !isDuplicate else { return 0 }
        return livePlane.guessBonusPoints
    }
    /// The target the reveal's own count-up climbs to — base + first-of-type +
    /// any pre-frozen bonus. The LIVE route bonus is deliberately excluded: it
    /// counts up separately (on `bonusStart`) once the player answers correctly.
    private var revealTargetTotal: Int {
        isDuplicate ? 0 : base + firstOfTypeBonus + frozenGuessBonus + multiCatchBonus + notableBonus
    }
    /// The notable-airframe bonus (scoring v11): +50% of base when the
    /// server flags this plane. 0 for an ordinary plane or a duplicate.
    private var notableBonus: Int {
        livePlane.notable != nil && !isDuplicate ? ScoringBonuses.notableBonus(base: base) : 0
    }
    /// The multi-catch bonus this plane earns as one of a press of two or
    /// more fresh planes (scoring v10). 0 for a lone catch or a duplicate.
    private var multiCatchBonus: Int {
        isDuplicate ? 0 : ScoringBonuses.multiCatchBonus(base: base, pressSize: livePlane.pressSize)
    }

    var body: some View {
        GeometryReader { geo in
            let width = min(geo.size.width - 28, 420)
            ZStack {
                RP.bg.ignoresSafeArea()

                // Full-screen dismiss / skip catcher, BELOW the card and CTA.
                // The card normally has hit-testing off so taps on it fall
                // through to here; while the bonus-round chips are up the card
                // captures taps instead (so the chips + SKIP work) and only
                // margin taps reach this catcher. The CTA buttons sit above and
                // capture their own taps.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { advanceOrDismiss() }
                    .ignoresSafeArea()

                // Paused once all three clocks settle (see `animationSettled`);
                // any clock restarting un-pauses it. The pausing transition
                // redraws with a possibly stale tick, so the clocks read
                // `revealClockDate`, and since t/bt/gt all clamp, that redraw
                // is the settled frame.
                TimelineView(.animation(paused: animationSettled)) { context in
                    let now = revealClockDate(tick: context.date, settledThrough: settledThrough)
                    let t = start.map { revClamp(now.timeIntervalSince($0) / duration) } ?? 0
                    let bt = bonusStart.map { revClamp(now.timeIntervalSince($0) / bonusCountUpDuration) } ?? 0
                    let gt = chipsStart.map { revClamp(now.timeIntervalSince($0) / chipPopDuration) }
                        ?? (chipsPhase == .shown ? 1 : 0)
                    layout(t: t, bt: bt, gt: gt, width: width, height: geo.size.height)
                }

                // Morph layer for the hero's zoom transition — above the
                // card and the CTA row, so the growing photo passes over
                // both on its way to full screen.
                HeroZoomOverlay(model: heroZoom)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                start = Date()
                if appearedAt == nil { appearedAt = start }
            }
            .task {
                try? await Task.sleep(for: .seconds(duration))
                withAnimation(.easeOut(duration: 0.3)) { settled = true }
            }
            // Pop the bonus round the moment the reveal settles — whether it
            // settled naturally or the user tapped to skip the animation.
            // The settle is also the one VoiceOver beat that matters: the
            // flap animation carries no accessible content, so announce the
            // result here (model, tier, points) or the payoff is silent.
            .onChange(of: settled) { _, isSettled in
                if isSettled {
                    popBonusRoundIfEligible()
                    AccessibilityNotification.Announcement(settleAnnouncement).post()
                }
            }
            // Re-arm the TimelineView pause whenever any clock (re)starts: the
            // initial reveal (`start`), the chip pop-in (`chipsStart`), and the
            // correct-answer bonus count-up (`bonusStart`).
            .onChange(of: start) { _, _ in rearmAnimationSettle() }
            .onChange(of: chipsStart) { _, _ in rearmAnimationSettle() }
            .onChange(of: bonusStart) { _, _ in rearmAnimationSettle() }
            // Early-shell path: the pipeline usually delivers the bonus-round
            // question before the reveal settles (the settle handler above
            // pops it), but on a slow network it can land after — pop late
            // rather than never. Bool proxy because the question isn't
            // Equatable; `popBonusRoundIfEligible` guards re-entry.
            .onChange(of: liveGuess != nil) { _, hasGuess in
                if hasGuess, settled { popBonusRoundIfEligible() }
            }
            .onDisappear { settleTask?.cancel() }
            .onChange(of: cardFlipped) { _, flipped in
                if flipped { loadBackIfNeeded() }
                if pendingTurnReport { sendTurnReport(flipped: true) }
                if CardTurnAnalytics.sendsImmediately(flipped: flipped, closeup: backModel.closeup) {
                    sendTurnReport(flipped: flipped)
                } else {
                    pendingTurnReport = true
                }
            }
            .onChange(of: backModel.closeup) { _, closeup in
                if pendingTurnReport, closeup != .loading { sendTurnReport(flipped: true) }
            }
            .sensoryFeedback(.success, trigger: settled)
            .onAppear {
                heroZoom.onCommit = { method in
                    Analytics.capture("catch_photo_viewer_opened",
                                      ["source": .string("reveal"), "method": .string(method)])
                }
            }
            .sensoryFeedback(.success, trigger: successBeat)
            .sensoryFeedback(.error, trigger: missBeat)
            // The same sheet the Hangar detail's share pill opens. Presented
            // from inside this full-screen cover, so it slides up over the
            // reveal and dismissing it lands back on the settled card.
            .sheet(isPresented: $showShareSheet) {
                CatchShareSheet(plane: sharePlane,
                                shareText: shareText,
                                shareMessage: CatchShare.shareMessage(shareText: shareText),
                                hasCatchPhoto: hasCatchPhoto,
                                source: shareSource,
                                analyticsMuted: isSimulated)
            }
            // Under VoiceOver a resolved round's chips stay up (see
            // `scheduleCollapse`). If VoiceOver is then turned off, collapse
            // them now, or they'd stay up and Share would never appear.
            .onChange(of: voiceOverEnabled) { _, isOn in
                if !isOn, guessResolved, chipsPhase == .shown {
                    scheduleCollapse(correct: resolution?.correct ?? false)
                }
            }
        }
    }

    // MARK: - Share

    /// Only the user's own composed photo renders into a share image.
    private var hasCatchPhoto: Bool { zoomablePhotoURL != nil }

    /// Same words as the Hangar detail's share: callsign, else the hex id,
    /// plus the card's model name.
    private var shareText: String { CatchShare.shareText(for: livePlane) }

    /// Settled, photo in, and no bonus round on screen.
    private var shareAvailable: Bool {
        RevealShareGate.isAvailable(
            settled: settled,
            pipelineFinished: loader?.pipelineFinished ?? true,
            catchSaved: loader.map { $0.row != nil || isDuplicate } ?? true,
            hasBonusRound: liveGuess != nil,
            chipsCollapsed: chipsPhase == .collapsed,
            bonusResolved: guessResolved,
            voiceOver: voiceOverEnabled)
    }

    /// A page of a multi-catch run still reports as the multi reveal.
    private var shareSource: CatchShareAnalytics.Source {
        sequence == nil ? .reveal : .multiReveal
    }

    private func openShare() {
        guard shareAvailable else { return }
        CatchShareAnalytics(plane: livePlane, hasCatchPhoto: hasCatchPhoto, source: shareSource,
                            muted: isSimulated)
            .sheetOpened()
        showShareSheet = true
    }

    // MARK: - Card back

    /// What the back renders, from the @State the first turn-over fills.
    private var backModel: CardBackModel {
        CardBackModel(
            modelName: livePlane.model ?? "Unknown aircraft",
            registration: backRegistration,
            rarity: livePlane.rarity,
            closeup: .resolve(planespotters: backPlanespotters,
                              lookupDone: backPlanespottersResolved,
                              typePhoto: backTypeInfo?.photo),
            typeInfo: backTypeInfo,
            history: backHistory,
            summary: backSummary,
            summaryLoading: backSummaryLoading,
            notable: livePlane.notable
        )
    }

    /// Everything the back needs, looked up once on the FIRST turn-over and
    /// never before (the reveal has no Hangar query of its own, and nothing
    /// may slow the catch moment). The catch row comes from the loader, else
    /// the newest saved catch of this airframe (duplicates, the multi path);
    /// the ✦ Catch simulator usually has neither and shows less.
    private func loadBackIfNeeded() {
        guard let plan = CardBackLoadPlan.make(
            turnedOver: cardFlipped, alreadyLoaded: didLoadBack,
            loaderHasRow: loader?.row != nil,
            liveIcao: livePlane.icao24, loaderIcao: loader?.row?.icao24
        ) else { return }
        didLoadBack = true
        let row: Catch?
        switch plan.row {
        case .loader: row = loader?.row
        case .newestByIcao(let icao): row = newestCatch(icao24: icao)
        case .none: row = nil
        }
        backRow = row
        if let row {
            backRegistration = row.registration
            backTypeInfo = TypeInfoStore.info(for: row)
            // The whole-Hangar fetch + TypeHistory pass is the expensive part
            // (thousands of rows for a power user). It runs on the main
            // actor, so it waits until the ~0.55 s flip has finished instead
            // of hitching its first frames; YOU AND THIS TYPE appears when
            // it's ready, like the Wikipedia summary does.
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                let all = (try? modelContext.fetch(FetchDescriptor<Catch>())) ?? [row]
                let history = TypeHistory.compute(for: row, in: all)
                withAnimation(.easeInOut(duration: 0.25)) { backHistory = history }
            }
        }
        if let icao = plan.planespottersIcao {
            Task {
                let photo = await PlanespottersClient.shared.photo(for: icao)
                withAnimation(.easeInOut(duration: 0.25)) {
                    backPlanespotters = photo
                    backPlanespottersResolved = true
                }
            }
        } else {
            backPlanespottersResolved = true
        }
        if let title = backTypeInfo?.wikipediaTitle {
            backSummaryLoading = true
            Task {
                let fetched = await WikipediaSummaryClient.shared.summary(forTitle: title)
                withAnimation(.easeInOut(duration: 0.25)) {
                    backSummary = fetched
                    backSummaryLoading = false
                }
            }
        }
    }

    private func sendTurnReport(flipped: Bool) {
        pendingTurnReport = false
        CardTurnAnalytics.capture(source: .reveal, flipped: flipped,
                                  closeup: backModel.closeup,
                                  hasTypeInfo: backTypeInfo != nil,
                                  // With a loader, only its own row: before it
                                  // lands (an early-shell turn) `backRow` may be
                                  // an older catch of the same airframe, so the
                                  // uuid is left off rather than misattributed.
                                  rows: [loader == nil ? backRow : loader?.row].compactMap { $0 },
                                  icao24: livePlane.icao24,
                                  muted: isSimulated)
    }

    private func newestCatch(icao24: String) -> Catch? {
        var d = FetchDescriptor<Catch>(predicate: #Predicate { $0.icao24 == icao24 },
                                       sortBy: [SortDescriptor(\.caughtAt, order: .reverse)])
        d.fetchLimit = 1
        return (try? modelContext.fetch(d))?.first
    }

    /// Card stacked ABOVE the CTA so the "Continue / View in Hangar"
    /// row is always a reserved strip below the card — never overlapped by a
    /// tall (wrapped-name) card, which is what happened when the card was
    /// free-centered in the full screen and the CTA was pinned to the bottom.
    /// The card's frame fills the space above the CTA and centers its content;
    /// card taps fall through (hit-testing off) to the dismiss catcher behind,
    /// while the CTA captures its own taps.
    ///
    /// The card region SCROLLS (`revealColumn`) since 2026-09-06: on an iPhone
    /// SE (375×667, 647 pt safe area) a three-line name + ledger makes the card
    /// ~624 pt, and card + CTA (~71 pt) overflowed the column. The overflow
    /// spilled off the BOTTOM (the GeometryReader top-aligns its child), so the
    /// CTA was entirely off-screen and a TestFlight tester had "no way to
    /// proceed". Pinning the CTA below a scroll view keeps it on screen for
    /// every card height; on a tall phone nothing changes (the card still
    /// centers, the scroll view never engages).
    @ViewBuilder
    private func layout(t: Double, bt: Double, gt: Double, width: CGFloat, height: CGFloat) -> some View {
        // Map the live bonus-round @State into the immutable per-frame render.
        let render: GuessRender? = liveGuess.map {
            GuessRender(question: $0,
                        resolution: resolution,
                        chipsInLayout: chipsPhase == .shown,
                        popClock: gt)
        }
        revealColumn(height: height, card: {
            // While the chips are up the card holds real controls, so its
            // children must stay exposed to VoiceOver (FlapRow flattens the
            // name itself); at rest the card collapses to a single element
            // with the full result read in one pass. Both states flow through
            // the SAME modifier chain (dynamic arguments, no if/else) — a
            // branch here would give the two states different structural
            // identities and SwiftUI would rebuild the card subtree when the
            // chips pop, resetting the ledger count-up mid-ceremony.
            //
            // The card turns over (2026-10-25): FlipCard is ALWAYS here, with
            // swipe-to-flip gated by `enabled` rather than an if/else, for the
            // same structural-identity reason. Everything below this comment
            // down to `back:` is the FRONT, exactly as before.
            FlipCard(isFlipped: $cardFlipped,
                     enabled: RevealCardTaps.turnOverAvailable(shareAvailable: shareAvailable)) {
                card(t: t, bt: bt, width: width, render: render, shareVisible: shareAvailable)
                    // Once the card takes hits (below), a tap on its body that no
                    // control claims (Share, photo zoom, chips) would otherwise
                    // be swallowed, so it does what the catcher behind would:
                    // continue. Child controls win over this parent gesture.
                    .contentShape(Rectangle())
                    // `onCardTap`: a swipe that turns the card mustn't also
                    // end the reveal.
                    .onCardTap {
                        if RevealCardTaps.bodyTapDismisses(chipsShown: chipsPhase == .shown,
                                                           flipped: cardFlipped) {
                            advanceOrDismiss()
                        }
                    }
                    .accessibilityElement(children: render?.chipsInLayout == true
                                                    ? .contain : .ignore)
                    .accessibilityLabel(render?.chipsInLayout == true
                                        ? Text("Catch result")
                                        : Text(cardAccessibilityLabel))
                    // The card is normally tap-through (taps fall to the dismiss
                    // catcher behind). While the chips are up it must capture taps
                    // so the chips + SKIP are interactive; and once the reveal has
                    // settled with a composed photo, the hero's tap-to-zoom gesture
                    // needs hits too. Either way only ATTACHED gestures capture —
                    // margin/chrome taps still fall through to the catcher and
                    // dismiss (or skip-then-dismiss).
                    // The callsign-line Share button needs hits once it's live too;
                    // the body-tap gesture above keeps tap-to-continue working.
                    .allowsHitTesting(RevealCardTaps.cardTakesHits(
                        chipsShown: chipsPhase == .shown, settled: settled,
                        hasZoomablePhoto: zoomablePhotoURL != nil, shareAvailable: shareAvailable))
                    // At rest the card is ONE VoiceOver element (`.ignore` above),
                    // which hides the Share button inside it, so Share is offered
                    // as a named action on that element while it's live. (About
                    // this plane is FlipCard's own control under the card.)
                    .accessibilityActions {
                        if shareAvailable {
                            Button("Share this catch", action: openShare)
                        }
                    }
            } back: {
                CatchCardBack(model: backModel, width: width,
                              onOpenURL: { openURL($0) })
                    // Swallow body taps: without this a tap on the back's
                    // empty space would fall through to the dismiss catcher
                    // behind and end the reveal. Its buttons still win.
                    .contentShape(Rectangle())
                    .onTapGesture {}
            }
            // The late pipeline data lands as one smooth change (see
            // `lateLanding`). Scoped by value, so the ceremony's own
            // frame-by-frame updates aren't animated.
            .animation(.smooth(duration: 0.45), value: lateLanding)
        }, cta: {
            // The streak lives INSIDE the card (the entry-stamp row) since
            // 2026-08-26 — as a free line here it crowded the card's outline
            // on tall cards (the spacers collapse) and packed against the CTA.
            // With the strip below the card down to just the CTA, give that
            // row real minimum air on both sides.
            ctaRow()
                .opacity(settled ? 1 : 0)
                .allowsHitTesting(settled)
        })
    }

    /// Vertical padding of the CTA strip, plus its ~19 pt text line — the
    /// fallback viewport estimate for the first layout pass, before
    /// `onGeometryChange` reports the real scroll-viewport height. The
    /// 14 pt "Continue" (back-controls pass, 2026-10-30) is ~4 pt taller
    /// than the old 11 pt line, so the padding gave back 2 pt a side and
    /// the strip, and therefore the card, kept its height.
    private static let ctaStripPadding: (top: CGFloat, bottom: CGFloat) = (24, 28)
    private static let ctaStripEstimate: CGFloat = ctaStripPadding.top + 19 + ctaStripPadding.bottom

    /// The air left above the card and below its turn-over row when the
    /// photo grows to fill the viewport. Internal for `CardFillLayoutTests`.
    static let fillMargin: CGFloat = 8

    /// Measured height of the scroll viewport above the CTA strip; nil until
    /// the first layout pass reports it. It is the scroll content's MINIMUM
    /// height, so a card that fits centers exactly as it did in the fixed
    /// column and only a taller card scrolls.
    @State private var cardViewportHeight: CGFloat?
    /// Whether the card is taller than that viewport (it scrolls). Only
    /// then does the scroll view clip; see `.scrollClipDisabled` below.
    @State private var cardOverflowsViewport = false

    /// The reveal's column: a scrollable card region with the CTA pinned below.
    /// The dismiss/skip catcher lives in the scroll content's BACKGROUND, so
    /// the hit-testing contract is unchanged — taps on the margins, and card
    /// taps while the card is tap-through, reach it; while the card captures
    /// (chips up / settled photo) only its attached controls fire. The
    /// full-screen catcher in `body` still covers the CTA strip's own margins.
    /// Shared by the live `layout` and the DEBUG `_snapshotScreen` so the
    /// visual-pass renders can't drift from the device layout. `scrolls:
    /// false` is the snapshot's mirror: ImageRenderer cannot draw UIScrollView-
    /// backed content (the card came out blank), so the render substitutes a
    /// top-aligned, clipped frame — exactly what the scroll viewport shows at
    /// rest, overflow cut at the bottom edge.
    private func revealColumn<Card: View, CTA: View>(
        height: CGFloat,
        scrolls: Bool = true,
        @ViewBuilder card: () -> Card,
        @ViewBuilder cta: () -> CTA
    ) -> some View {
        let viewport = cardViewportHeight ?? max(0, height - Self.ctaStripEstimate)
        // The card is offered the viewport's height less a small margin top
        // and bottom (2026-11-22, CardPhotoFill.swift). The photo is the only
        // part of it that takes or gives height (see `card`), so a short
        // card grows its photo until the card and its turn-over row fill
        // the space, a tall one shrinks its photo until they fit, and one
        // too tall even then lays out at its shortest and scrolls.
        //
        // Around it, a min-height frame centers a card that stops short of
        // the viewport (the photo reached square). No padding or Spacers
        // here: under the scroll view's unbounded proposal even
        // `Spacer(minLength: 0)` reports 8 pt, a phantom scroll where a card
        // just fits.
        //
        // (Until 2026-11-22 the card was offered ZERO height here, to keep
        // the squeezed text the first reveal happened to ship with. Noah
        // retired that: the text is at its designed size now, see `card`.)
        let content = ProposedHeightLayout(height: max(0, viewport - 2 * Self.fillMargin)) { card() }
            .frame(maxWidth: .infinity)
            .frame(minHeight: viewport)
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { advanceOrDismiss() }
            }
        return VStack(spacing: 0) {
            Group {
                if scrolls {
                    ScrollView(.vertical) { content }
                        // No rubber-banding when the card fits — the tall-phone
                        // reveal must feel exactly as fixed as before the scroll view.
                        .scrollBounceBehavior(.basedOnSize)
                        // Mid-turn, perspective makes the card's near edge
                        // taller than the card, and the scroll view sliced it
                        // off flat (Noah's recording, 2026-10-27). When the
                        // card fits there is nothing scrolled away to leak,
                        // so let it draw past the edges; a card that scrolls
                        // (SE) keeps the clip.
                        .onScrollGeometryChange(for: Bool.self) { geo in
                            geo.contentSize.height > geo.containerSize.height + 0.5
                        } action: { _, overflows in cardOverflowsViewport = overflows }
                        .scrollClipDisabled(!cardOverflowsViewport)
                } else {
                    // ImageRenderer mirror (it draws UIScrollView content
                    // blank): the same content, cut to a CONCRETE viewport
                    // frame, top-aligned — what the scroll view shows at rest.
                    // Concrete on purpose: a flexible `maxHeight` frame adopts
                    // an oversized child instead of clamping it.
                    content
                        .frame(height: viewport, alignment: .top)
                        .clipped()
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardViewportHeight = $0 }
            cta()
                .padding(.top, Self.ctaStripPadding.top)
                .padding(.bottom, Self.ctaStripPadding.bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The points ledger at the foot of the card.
    ///
    /// The big bottom line is always there. With two or more lines to add
    /// up, the lines sit above a rule and the big line is "TOTAL". With one
    /// line there is nothing to add up, so the big line IS that line: the
    /// tier name and its points, or "ALREADY IN HANGAR +0" for a duplicate
    /// (the only place the card says so).
    ///
    /// A second line can arrive after the card has settled: a correct
    /// bonus-round answer, or first-of-type landing with the finished catch.
    /// The big line keeps its place in the view tree across that change
    /// (only its label and number change), so it slides down as the lines
    /// fade in above it, inside the animation that set the answer. The card
    /// ends at the height a two-line card always had; it starts one line and
    /// a rule shorter.
    @ViewBuilder
    private func ledgerSection(t: Double, bt: Double, scale: CGFloat, accent: Color,
                               render: GuessRender?, total: Int) -> some View {
        // The route-guess bonus. In the live in-card round it shows ONLY on
        // a correct call and fades in with the count-up (`bt`); the legacy
        // re-render path uses the pre-frozen amount. Label locked to
        // "<pct> ROUTE BONUS" (Noah 2026-07-09; 25% since 2026-08-12).
        let liveRouteBonus = render?.resolution?.correct == true && routeBonus > 0
        let frozenRouteBonus = render == nil && frozenGuessBonus > 0
        let lineCount = isDuplicate ? 1
            : 1 + [firstOfTypeBonus > 0, multiCatchBonus > 0, notableBonus > 0,
                   liveRouteBonus || frozenRouteBonus].filter { $0 }.count
        let addsUp = lineCount > 1
        VStack(spacing: 8 * scale) {
            Rectangle().fill(RP.rule).frame(height: 1).padding(.top, 4 * scale)
            if addsUp {
                ledgerRow(livePlane.rarity.label.uppercased(), "+\(base)", accent, ss(0.78, 0.86, t), scale: scale)
                if firstOfTypeBonus > 0 {
                    ledgerRow("FIRST OF TYPE", "+\(firstOfTypeBonus)", RP.gold, ss(0.82, 0.9, t), scale: scale)
                }
                if multiCatchBonus > 0 {
                    ledgerRow(ScoringBonuses.multiCatchLabel(pressSize: livePlane.pressSize),
                              "+\(multiCatchBonus)", RP.gold, ss(0.83, 0.91, t), scale: scale)
                }
                if notableBonus > 0 {
                    ledgerRow("NOTABLE PLANE", "+\(notableBonus)", RP.gold, ss(0.83, 0.91, t), scale: scale)
                }
                if liveRouteBonus {
                    ledgerRow("25% ROUTE BONUS", "+\(routeBonus)", RP.muted, ss(0.0, 0.4, bt), scale: scale)
                } else if frozenRouteBonus {
                    ledgerRow("25% ROUTE BONUS", "+\(frozenGuessBonus)", RP.muted, ss(0.83, 0.91, t), scale: scale)
                }
                Rectangle().fill(RP.rule).frame(height: 1)
            }
            // A lone line fades in from 0.82, when the count-up starts, so
            // it never shows a "+0" it is about to count away from (the
            // lines above start at 0.78, TOTAL at 0.84). A duplicate's +0
            // is the real figure and takes the same window.
            ledgerRow(isDuplicate ? "ALREADY IN HANGAR"
                          : addsUp ? "TOTAL" : livePlane.rarity.label.uppercased(),
                      "+\(total)", isDuplicate ? RP.muted : accent,
                      addsUp ? ss(0.84, 0.92, t) : ss(0.82, 0.9, t), scale: scale, big: true)
        }
    }

    /// "🔥 N DAY STREAK" — the card-footer form, sharing the entry-stamp row
    /// opposite ENTRY #N. This supersedes the free-floating prose line (Noah,
    /// 2026-08-26: between the card and the CTA it squished on tall cards —
    /// the spacers collapse — leaving three cramped centered lines). In the
    /// ledger it speaks the card's mono-caps readout voice, one step brighter
    /// (muted vs. the stamp's faint) so the reward still leads the row.
    private func streakStamp(days: Int, scale: CGFloat) -> some View {
        HStack(spacing: 5 * scale) {
            Image(systemName: "flame.fill")
                .font(.system(size: 9.5 * scale, weight: .semibold))
                .foregroundStyle(Brand.Color.alertCaution)
                // flame.fill's ink sits high in its layout box, so plain
                // centring leaves it a hair above the text — same nudge as
                // the Profile card's flame, scaled to this glyph size.
                .offset(y: 0.5 * scale)
                .accessibilityHidden(true)
            Text("\(days) DAY STREAK")
                .font(.system(size: 9 * scale, weight: .semibold, design: .monospaced))
                .tracking(1.5).foregroundColor(RP.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(days) day streak")
    }

    // MARK: - VoiceOver copy

    /// Announced once when the reveal settles (see `.onChange(of: settled)`).
    private var settleAnnouncement: String {
        let model = livePlane.model ?? "Unknown aircraft"
        if isDuplicate {
            var parts = ["Caught \(model)", livePlane.rarity.label, "already in hangar, no points"]
            if let days = liveStreakDays { parts.append("\(days) day streak") }
            return parts.joined(separator: ", ")
        }
        var parts = ["Caught \(model)", livePlane.rarity.label]
        if firstOfTypeBonus > 0 { parts.append("first of type") }
        if multiCatchBonus > 0 {
            parts.append(ScoringBonuses.multiCatchLabel(pressSize: livePlane.pressSize).lowercased())
        }
        if let notable = livePlane.notable { parts.append(notable.accessibilityText) }
        parts.append("\(revealTargetTotal) points")
        if let days = liveStreakDays { parts.append("\(days) day streak") }
        return parts.joined(separator: ", ")
    }

    /// The settled card, read as one element (model + tier + stats + route +
    /// total). Mirrors what's on screen at rest — the live bonus (if earned)
    /// is folded into the total the same way the ledger shows it.
    private var cardAccessibilityLabel: String {
        var parts = [livePlane.model ?? "Unknown aircraft", livePlane.rarity.label]
        if isDuplicate { parts.append("already in hangar, no points") }
        if let alt = livePlane.altText { parts.append("altitude \(alt)") }
        if let spd = livePlane.speedText { parts.append("speed \(spd)") }
        if let o = livePlane.originIcao, let d = livePlane.destIcao {
            parts.append("route \(o) to \(d)")
        } else if let o = livePlane.originIcao {
            parts.append("from \(o)")
        } else if let d = livePlane.destIcao {
            parts.append("to \(d)")
        }
        if !isDuplicate {
            let bonus = (resolution?.correct == true) ? routeBonus : 0
            parts.append("\(revealTargetTotal + bonus) points")
        }
        if let days = liveStreakDays { parts.append("\(days) day streak") }
        parts.append("entry number \(entryNumber)")
        return parts.joined(separator: ", ")
    }

    private func advanceOrDismiss() {
        if settled {
            // A margin tap while the (unanswered) chips are up counts as a skip.
            resolveAsSkipIfNeeded()
            reportDismiss(.tapAnywhere)
            onDismiss()
        } else {
            // Skip the animation straight to its final frame.
            start = Date().addingTimeInterval(-duration)
            withAnimation(.easeOut(duration: 0.25)) { settled = true }
        }
    }

    /// Un-pause the reveal's TimelineView and schedule it to re-pause once the
    /// currently-running clocks have all clamped. Called on every clock
    /// (re)start; cancelling the prior task first ensures an earlier clock's
    /// pending pause can't fire while a later clock is still animating.
    private func rearmAnimationSettle() {
        animationSettled = false
        settleTask?.cancel()
        guard let deadline = revealSettleDeadline(
            start: start, chipsStart: chipsStart, bonusStart: bonusStart,
            duration: duration, chipPopDuration: chipPopDuration,
            bonusCountUpDuration: bonusCountUpDuration
        ) else { return }
        settleTask = Task { @MainActor in
            let delay = deadline.timeIntervalSinceNow
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            settledThrough = max(deadline, Date())
            animationSettled = true
        }
    }

    // MARK: - Bonus-round lifecycle

    /// Pops the chips in ~0.2 s after the reveal settles (guarded to once). Fires
    /// `onGuessShown` so ContentView stamps the deliberation clock + telemetry.
    private func popBonusRoundIfEligible() {
        guard liveGuess != nil, chipsPhase == .hidden else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.2))
            guard chipsPhase == .hidden, resolution == nil else { return }
            chipsStart = Date()
            withAnimation(reduceMotion ? .easeOut(duration: 0.25)
                                       : .spring(response: 0.42, dampingFraction: 0.72)) {
                chipsPhase = .shown
            }
            if let q = liveGuess {
                // LOW priority queues this behind the settle announcement
                // posted 0.2 s earlier (model, tier, points) instead of
                // cutting it off mid-sentence.
                announce(BonusRoundAnnouncement.popped(prompt: q.prompt,
                                                       choiceCount: q.options.count),
                         priority: .low)
            }
            if !guessShownFired {
                guessShownFired = true
                onGuessShown?()
            }
        }
    }

    /// Posts a VoiceOver announcement at a speech priority. An
    /// `AttributedString` carries the priority as an accessibility
    /// attribute: `.low` waits for current speech to finish, `.default`
    /// interrupts it. A no-op when VoiceOver is off.
    private func announce(
        _ text: String,
        priority: AttributeScopes.AccessibilityAttributes.AnnouncementPriorityAttribute.AnnouncementPriority = .default
    ) {
        var message = AttributedString(text)
        message.accessibilitySpeechAnnouncementPriority = priority
        AccessibilityNotification.Announcement(message).post()
    }

    /// Speaks the verdict once the round resolves (tap or SKIP).
    private func announceResolution(_ q: GuessRoundQuestion, answered: Bool, correct: Bool) {
        let display = q.options.first { $0.value == q.correctValue }?.display ?? q.correctValue
        announce(BonusRoundAnnouncement.resolved(correct: correct, answered: answered,
                                                 bonus: routeBonus, correctDisplay: display))
    }

    /// Tap on a chip — lock the set, flash the verdict, crossfade to the real
    /// route, and (if correct) roll the bonus into the TOTAL. Resolves once.
    private func tapChip(_ option: GuessOptions.Option) {
        guard let q = liveGuess, !guessResolved else { return }
        guessResolved = true
        let correct = option.value == q.correctValue
        withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                                   : .spring(response: 0.35, dampingFraction: 0.7)) {
            resolution = GuessResolution(answeredValue: option.value, correct: correct)
        }
        if correct { bonusStart = Date(); successBeat += 1 } else { missBeat += 1 }
        onGuessResolved?(option.value, correct)
        announceResolution(q, answered: true, correct: correct)
        scheduleCollapse(correct: correct)
    }

    /// Quiet SKIP — resolve with no answer (no flash, no bonus line), then the
    /// route reveals and the chips collapse like a wrong-minus-flash.
    private func skipBonusRound() {
        guard let q = liveGuess, !guessResolved else { return }
        guessResolved = true
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .easeOut(duration: 0.3)) {
            resolution = GuessResolution(answeredValue: nil, correct: false)
        }
        onGuessResolved?(nil, false)
        announceResolution(q, answered: false, correct: false)
        scheduleCollapse(correct: false)
    }

    /// After the verdict registers (a miss lingers a touch less than a correct
    /// call's count-up), collapse the chips away — the settled card with the full
    /// route (+ bonus line if earned) is what remains.
    ///
    /// Not under VoiceOver: there the chips stay up, resolved and disabled,
    /// with the verdict marks on them, until the user continues (the CTA and
    /// margin taps still dismiss). Collapsing them pulled focus off the chip
    /// the user had just tapped. This is a decision about WHEN to change
    /// `chipsPhase`, so the card's `.contain`/`.ignore` modifier chain is
    /// untouched (see the warning in `layout`).
    private func scheduleCollapse(correct: Bool) {
        guard !voiceOverEnabled else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(correct ? 1.15 : 0.95))
            withAnimation(reduceMotion ? .easeOut(duration: 0.25)
                                       : .easeInOut(duration: 0.4)) {
                chipsPhase = .collapsed
            }
        }
    }

    /// Dismissing (CTA / margin tap) while the chips are still up counts as a
    /// SKIP: resolve first (freeze nothing — a nil answer), then let the caller
    /// dismiss. No collapse animation — we're leaving the reveal.
    private func resolveAsSkipIfNeeded() {
        guard liveGuess != nil, !guessResolved else { return }
        guessResolved = true
        resolution = GuessResolution(answeredValue: nil, correct: false)
        onGuessResolved?(nil, false)
    }

    #if DEBUG
    /// Renders the FULL reveal (card + CTA over the background) at a fixed
    /// final state and concrete screen size — used by the snapshot / visual-
    /// pass test (`RevealSnapshotTests`). Renders the whole screen, not just
    /// the card, so card↔CTA spacing/overlap is visible. Uses a CONCRETE
    /// `.frame(width:height:)` (not the device `layout`'s greedy
    /// `maxHeight: .infinity`) because ImageRenderer double-renders greedy
    /// frames — a snapshot-only artifact, not a device behavior. DEBUG-only.
    @MainActor func _snapshotScreen(
        width: CGFloat, size: CGSize, guessState: GuessSnapshotState? = nil
    ) -> some View {
        revealColumn(height: size.height, scrolls: false, card: {
            // FlipCard's turn row under the card, as on device (hidden, but
            // laid out, while the chips are up).
            VStack(spacing: 0) {
                card(t: 1.0, bt: guessState?.bt ?? 0, width: width, render: guessState?.render,
                     shareVisible: guessState?.render.chipsInLayout != true)
                CardTurnRow(flipped: false, scale: width / 300) {}
                    .opacity(guessState?.render.chipsInLayout == true ? 0 : 1)
            }
        }, cta: {
            // Settled-state chrome, mirrored from `layout` (which gates it
            // on the live `settled` flag this static render never flips).
            // The streak renders inside the card's entry-stamp row. Share
            // (on the card's callsign line) hides while the bonus-round
            // chips are up, as on device.
            ctaRow()
        })
        .frame(width: size.width, height: size.height)
        .background(RP.bg)
    }

    /// A static bonus-round beat for the visual-pass harness: the immutable
    /// render + the count-up clock value to freeze the TOTAL at.
    struct GuessSnapshotState {
        let render: GuessRender
        let bt: Double
    }
    #endif

    // The card itself, fully parameterized by the reveal clock `t`, the bonus
    // count-up clock `bt`, and the immutable bonus-round `render` (nil = plain
    // reveal). Keeping it pure of `@State` lets any beat render as a static frame.
    private func card(t: Double, bt: Double, width: CGFloat, render: GuessRender?,
                      shareVisible: Bool) -> some View {
        let accent = livePlane.rarity.tint
        // The prototype's absolute sizes were tuned for a 300pt-wide card.
        // Scale every metric off the real card width so it reads full-size
        // (and not vertically cramped) on a phone instead of postage-stamp.
        let scale = width / 300
        let hPad = 22 * scale
        let avail = Double(width - 2 * hPad)
        let line = ss(0.5, 0.7, t)
        // While the four chips occupy the card, the photo hero shrinks so the
        // whole round + ledger clears the safe area (Dynamic Island eats the
        // top); it restores to full height once the chips collapse, so the
        // settled card matches a plain reveal. The change rides the chip
        // pop/collapse animation, reading as the card making room then restoring.
        // 152, not the settled card's 168 (2026-10-27): the turn-over row
        // under the card needs that room on a 6.1" phone with a three-line
        // name (`RevealShortScreenTests`).
        let photoHeight = ((render?.chipsInLayout ?? false) ? 100.0 : 152.0) * scale
        // The photo is the one part of the card that takes spare height
        // (2026-11-22): up to square when the reveal column offers the card
        // more room than it needs. Not while the chips are up: that card is
        // as short as it can be made. Both states go through the same frame
        // modifier, so the chips' pop and collapse still animate one height.
        let photoMaxHeight = (render?.chipsInLayout ?? false)
            ? photoHeight : CardPhotoFill.maxHeight(cardWidth: width, base: photoHeight)
        // And the one part that gives height back when the card is too tall
        // for the viewport (three-line name, several ledger rows): down to
        // the height it already takes while the chips are up, never below.
        // (60% of 152 is 91, under that, so the chip height is the floor.)
        let photoMinHeight = (render?.chipsInLayout ?? false)
            ? photoHeight : min(photoHeight, max(100 * scale, CardPhotoFill.minHeight(base: photoHeight)))
        // The reveal's own count-up climbs to the pre-bonus total; a correct
        // in-card guess then rolls its route bonus in on the separate `bt` clock.
        let revealCount = Int((Double(revealTargetTotal) * easeOut(ss(0.82, 0.96, t))).rounded())
        let liveBonus = (render?.resolution?.correct == true) ? routeBonus : 0
        let bonusCount = Int((Double(liveBonus) * easeOut(bt)).rounded())
        let total = revealCount + bonusCount

        // Split-flap sizing: keep cells legible. If the name won't fit on one
        // line at the floor cell size, WRAP it across lines rather than shrink
        // the flaps to dust.
        let model = (livePlane.model ?? "UNKNOWN AIRCRAFT").uppercased()
        let flapGap = 2.5 * scale
        let maxCW = 17.5 * scale
        let minCW = 12.0 * scale
        // Most chars that fit on a line before cells would drop below the floor.
        let perLine = max(6, Int((avail + Double(flapGap)) / Double(minCW + flapGap)))
        let nameLines = model.count <= perLine ? [model] : wrapName(model, perLine: perLine)
        let longestLine = nameLines.map(\.count).max() ?? model.count
        // Largest uniform cell that fits the longest wrapped line.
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

        return ZStack {
            VStack(alignment: .leading, spacing: 0) {
                RevealPhoto(url: livePlane.photoURL, focus: livePlane.photoFocus,
                            provisional: loader?.provisionalPhoto,
                            loading: loader.map { !$0.pipelineFinished } ?? false)
                    .frame(minHeight: photoMinHeight, maxHeight: photoMaxHeight)
                    .frame(maxWidth: .infinity)
                    .reportsCardFrame(.photo)
                    // The notable caption: who this plane is, on the
                    // photo's bottom edge, revealed with the identity line
                    // (the AR label only showed a star).
                    .overlay(alignment: .bottom) {
                        if let notable = livePlane.notable {
                            NotablePlate(notable: notable, scale: scale)
                                .opacity(ss(0.6, 0.74, t))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Brand.Radius.card))
                    // Zoom-transition source: publishes the hero's frame and
                    // owns the opening pinch. Enabled under the same gate as
                    // tap-to-zoom (settled + composed photo), so a pinch
                    // mid-animation neither scales nor opens; the hit-testing
                    // gate below is already open in every enabled state.
                    .modifier(HeroZoomSource(model: heroZoom,
                                             url: zoomablePhotoURL,
                                             focus: livePlane.photoFocus,
                                             enabled: settled,
                                             rarity: livePlane.rarity))
                    .overlay(
                        CatchRarityBorder(rarity: livePlane.rarity,
                                          cornerRadius: Brand.Radius.card, emphasis: 0.55)
                    )
                    // Tap-to-zoom: the settled hero opens the full-res viewer
                    // instead of falling through to the dismiss catcher. The
                    // guard mirrors the card's hit-testing gate — before the
                    // settle (hit-testing off) a photo tap skips the animation
                    // like any other tap.
                    .onCardTap {
                        guard settled, let url = zoomablePhotoURL else { return }
                        heroZoom.openByTap(url: url, focus: livePlane.photoFocus)
                    }
                    .opacity(ss(0.0, 0.18, t))
                    .padding(18 * scale)

                VStack(alignment: .leading, spacing: 11 * scale) {
                    VStack(alignment: .leading, spacing: 4 * scale) {
                        ForEach(flapLines) { fl in
                            FlapRow(text: fl.text, t: t, startT: 0.24, spanT: 0.36,
                                    fs: fs, cw: cw, gap: flapGap,
                                    indexOffset: fl.id, totalCount: totalFlapChars,
                                    reduceMotion: reduceMotion, color: RP.ink)
                        }
                    }

                    // Share sits at the trailing end of the callsign line:
                    // on the card, so it's in view on every phone (the SE
                    // card scrolls, so a footer button would be below the
                    // fold), in neutral chrome so the tier stays the
                    // card's only colour. A long "CALLSIGN · OPERATOR"
                    // shrinks (identityRow's minimumScaleFactor) before
                    // it reaches the button.
                    HStack(spacing: 8 * scale) {
                        identityRow(callsign: livePlane.callsign, carrier: livePlane.carrier,
                                    rarity: livePlane.rarity, scale: scale)
                            .opacity(ss(0.56, 0.7, t))
                        Spacer(minLength: 0)
                        shareButton(scale: scale, visible: shareVisible)
                    }

                    Rectangle().fill(RP.rule).frame(width: CGFloat(avail) * line, height: 1)

                    dataSection(t: t, scale: scale, accent: accent, render: render)

                    // The bonus round — chips pop in below the route section
                    // once the reveal settles, and collapse away after the answer.
                    if let render, render.chipsInLayout {
                        routeBonusChips(render: render, scale: scale)
                            // Card spacing 11 + this -3 + the chips' own 2
                            // = 10 from the question to the first chip.
                            .padding(.top, -3 * scale)
                            .transition(.opacity)
                    }

                    ledgerSection(t: t, bt: bt, scale: scale, accent: accent,
                                  render: render, total: total)

                    // Entry stamp — streak left, entry number right — hidden
                    // while the chips occupy the card, so the round has room;
                    // it returns once they collapse. (About this plane sits
                    // under the card since 2026-10-28; see `FlipCard`.)
                    if !(render?.chipsInLayout ?? false) {
                        HStack {
                            if let days = liveStreakDays {
                                streakStamp(days: days, scale: scale)
                            }
                            Spacer()
                            Text("ENTRY #\(entryNumber)")
                                .font(.system(size: 9 * scale, weight: .semibold, design: .monospaced))
                                .tracking(1.5).foregroundColor(RP.faint)
                        }
                        .opacity(ss(0.9, 1.0, t))
                        .padding(.top, 2 * scale)
                    }
                }
                .padding(.horizontal, hPad)
                // 16, not 22 (2026-10-28): the turn row under the card
                // needs the room on a 6.1" phone.
                .padding(.bottom, 16 * scale)
                // Everything under the photo is at its designed size (times
                // the card's width scale) while the photo can still give
                // way; past the photo's floor the whole block scales down
                // together, to 88% at most (CardPhotoFill.swift). Not while
                // the chips are up: that card keeps full-size, tappable
                // chips and scrolls, as it always has.
                .shrinksToFit(width: width,
                              minScale: (render?.chipsInLayout ?? false) ? 1 : CardPhotoFill.minTextScale)
            }
            .frame(width: width)
            .reportsCardFrame(.card)
            .modifier(CatchRarityFrame(rarity: livePlane.rarity, scale: scale))
        }
        // Tier bloom behind the card — modest for rare, cinematic for
        // legendary. A background, so it is the card's size: as a flexible
        // sibling in the stack above it would take the whole height the card
        // is offered, including the part the card leaves empty.
        .background {
            if livePlane.rarity.ordinal >= Rarity.epic.ordinal {
                RadialGradient(colors: [accent.opacity(0.22), .clear],
                               center: .center, startRadius: 1, endRadius: Double(width) * 0.9)
                    .opacity(ss(0.0, 0.4, t) * (livePlane.rarity == .legendary ? 1.0 : 0.6))
                    .blur(radius: 8)
            }
        }
    }

    // ALT / SPD as a two-column top row, then (when there's route data) a
    // rule and a full-width ROUTE row: big ICAO codes with a neutral arrow and
    // the human-readable city names underneath. No route → DIST takes that
    // full-width second row: never a cramped third column, and the card keeps
    // one height from the saving shell to the finished catch. With ALT and SPD
    // both missing there's no row of dashes: DIST stands alone, or (with a
    // route) takes ALT's cell in row one (`statRow`, shared with
    // SettledCatchCard).
    //
    // With a bonus round in play, the route slot renders MASKED (the question
    // prompt) while prompting and CROSSFADES to the real route once resolved.
    @ViewBuilder
    private func dataSection(t: Double, scale: CGFloat, accent: Color, render: GuessRender?) -> some View {
        let hasRoute = (livePlane.originIcao ?? livePlane.destIcao) != nil
        let hasAltSpd = !isBlankStat(livePlane.altText) || !isBlankStat(livePlane.speedText)
        // No route and nothing for row one: the DIST row below stands alone.
        let showsRowOne = hasAltSpd || hasRoute
        VStack(alignment: .leading, spacing: 12 * scale) {
            if showsRowOne {
                statRow(alt: livePlane.altText, speed: livePlane.speedText,
                        dist: livePlane.distText,
                        scale: scale, accent: accent)
                    .opacity(ss(0.6, 0.76, t))
                Rectangle().fill(RP.rule).frame(height: 1)
            } else if stillLoading {
                // Nothing for row one YET, but a route may land with the
                // finished snapshot: hold row one's height (invisible) so
                // its arrival doesn't push the card down mid-reveal.
                VStack(alignment: .leading, spacing: 12 * scale) {
                    statRow(alt: livePlane.altText, speed: livePlane.speedText,
                            dist: livePlane.distText, scale: scale, accent: accent)
                    Rectangle().frame(height: 1)
                }
                .hidden()
                .accessibilityHidden(true)
            }
            Group {
                if let render {
                    // ZStack crossfade: the question and the real route
                    // share one slot and fade across on the answer.
                    ZStack(alignment: .leading) {
                        maskedRoutePrompt(question: render.question, scale: scale)
                            .opacity(render.resolution == nil ? 1 : 0)
                        realRouteOrDist(hasRoute: hasRoute, scale: scale, accent: accent)
                            // While the question is up the hidden route
                            // doesn't hold the slot open (it's taller), so
                            // the chips sit 10 pt under the question. The
                            // slot grows to the route as it fades in on the
                            // answer (Noah, 2026-11-28).
                            .frame(maxHeight: render.resolution == nil ? 0 : nil, alignment: .top)
                            .opacity(render.resolution == nil ? 0 : 1)
                    }
                } else {
                    realRouteOrDist(hasRoute: hasRoute, scale: scale, accent: accent)
                        // While the catch is still saving, the shell has no
                        // route yet (it lands with the finished snapshot), so
                        // DIST holds the taller ROUTE row's height: the card
                        // doesn't grow when the route arrives (Noah's device
                        // recording, 2026-10-26). 58 × scale = the ROUTE
                        // cell's label + codes + city line.
                        .frame(minHeight: stillLoading ? 58 * scale : nil, alignment: .topLeading)
                }
            }
            .opacity(ss(0.66, 0.82, t))
        }
    }

    @ViewBuilder
    private func realRouteOrDist(hasRoute: Bool, scale: CGFloat, accent: Color) -> some View {
        if hasRoute {
            routeCell(scale: scale, accent: accent)
        } else {
            statCell("DIST", livePlane.distText, scale: scale, accent: accent)
        }
    }

    /// The masked ROUTE slot during the bonus round: a gold mono eyebrow +
    /// the question in system prose (it's addressed to the player, not a
    /// readout), occupying the same slot the real route will crossfade into.
    private func maskedRoutePrompt(question: GuessRoundQuestion, scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            Text("BONUS ROUND · +25%")
                .font(.system(size: 9.5 * scale, weight: .bold, design: .monospaced))
                .tracking(1.5).foregroundColor(RP.gold)
            Text(question.prompt)
                .modifier(GuessRoundFont(size: 16 * scale, weight: .medium))
                .dynamicTypeSize(...GuessRoundFont.largestSize)
                .foregroundColor(RP.ink)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(2).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func routeCell(scale: CGFloat, accent: Color) -> some View {
        // Only draw the arrow + second endpoint when BOTH exist — a one-sided
        // route (origin known, destination not filed yet) shows just the one
        // code, never a dangling "→ —".
        let codeFont = Font.system(size: 21 * scale, weight: .semibold, design: .monospaced)
        let arrowFont = Font.system(size: 16 * scale, weight: .semibold, design: .monospaced)
        return VStack(alignment: .leading, spacing: 3 * scale) {
            Text("ROUTE")
                .font(.system(size: 9.5 * scale, weight: .semibold, design: .monospaced))
                .tracking(1.5).foregroundColor(RP.faint)
            HStack(alignment: .firstTextBaseline, spacing: 8 * scale) {
                if let o = livePlane.originIcao {
                    Text(o).font(codeFont).foregroundColor(RP.ink)
                    if let d = livePlane.destIcao {
                        Text("→").font(arrowFont).foregroundStyle(RP.muted)
                        Text(d).font(codeFont).foregroundColor(RP.ink)
                    }
                } else if let d = livePlane.destIcao {
                    Text("→").font(arrowFont).foregroundStyle(RP.muted)
                    Text(d).font(codeFont).foregroundColor(RP.ink)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .reportsCardFrame(.routeCodes)
            routeCityLine(origin: livePlane.originName, dest: livePlane.destName, scale: scale)
        }
    }

    /// "Continue · View in Hangar ›". Share lives on the card's callsign
    /// line (`shareButton`), not here: as a third text link in this row it
    /// was easy to miss.
    ///
    /// Back-controls pass (2026-10-30): this used to read "tap to continue"
    /// at 11 pt in the faintest ink, beside a brighter rarity-tinted Hangar
    /// link, so the common exit was the hardest thing on screen to see. Now
    /// Continue is the bright one and the Hangar link steps down. Kept as a
    /// text row rather than a full-width button so the card keeps its
    /// height on an SE; `reveal_dismissed` tells us if that's enough.
    private func ctaRow() -> some View {
        HStack(spacing: 22) {
            // A real Button (not a bare tap gesture) so VoiceOver/Switch
            // Control get a dismiss control; the inset contentShape grows the
            // text to a ≥44 pt hit area without moving the layout.
            Button(action: { resolveAsSkipIfNeeded(); reportDismiss(.continue); onDismiss() }) {
                // Buttons are prose: system text styles, not mono (beauty
                // pass 2026-10-31), so the exits don't read as readouts.
                Text(sequence.map { $0.isLast ? "See the total" : "Next plane" } ?? "Continue")
                    // 15 pt semibold: prose like the button beside it, one
                    // weight step up; 17 pt cost the tall-phone reveal its fit.
                    .font(Brand.Font.body.weight(.semibold))
                    .foregroundColor(RP.ink)
                    .contentShape(Rectangle().inset(by: -16))
            }
            .buttonStyle(.plain)
            Button(action: { resolveAsSkipIfNeeded(); reportDismiss(.viewInHangar); onViewInHangar() }) {
                Text(sequence?.isLast == false ? "Skip to total ›" : "View in Hangar ›")
                    .font(Brand.Font.body)  // .subheadline, 15
                    .foregroundColor(RP.muted)
                    .contentShape(Rectangle().inset(by: -16))
            }
            .buttonStyle(.plain)
        }
        // Prose grows with Dynamic Type, but this row sits under a fixed-size
        // card: past xxxLarge the two labels ran edge to edge on an SE.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func reportDismiss(_ method: RevealDismissAnalytics.Method) {
        // Inside a multi-catch run each step is a page turn, not a dismiss.
        guard sequence == nil else { return }
        RevealDismissAnalytics.capture(method: method, appearedAt: appearedAt, muted: isSimulated)
    }

    // MARK: - Share button

    /// Round icon button at the end of the callsign line. Neutral card
    /// chrome (secondary-text icon on an elevated disc with the card's rule
    /// hairline), not the tier accent. While Share is unavailable it stays
    /// in the layout at zero opacity, so nothing shifts when it fades in.
    /// The disc scales with the card (30 pt on a 300 pt card); the tappable
    /// frame is at least 44 × 44 pt regardless.
    private func shareButton(scale: CGFloat, visible: Bool) -> some View {
        let disc = RevealShareButtonMetrics.disc(scale: scale)
        let hit = RevealShareButtonMetrics.hitSide(scale: scale)
        return Button(action: openShare) {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 13 * scale, weight: .semibold))
                .foregroundStyle(Brand.Color.textSecondary)
                // The glyph's arrow makes it sit low in its box; lift it to
                // look centred in the disc.
                .offset(y: -1 * scale)
                .frame(width: disc, height: disc)
                .background(Circle().fill(Brand.Color.bgElevated))
                .overlay(Circle().strokeBorder(RP.rule, lineWidth: 1))
                .frame(width: hit, height: disc)
                .contentShape(Path(RevealShareButtonMetrics.hitRect(scale: scale)))
        }
        .buttonStyle(.plain)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .accessibilityLabel("Share this catch")
        .animation(.easeOut(duration: 0.25), value: visible)
    }

    // MARK: - Bonus-round chips

    /// The 4 airport chips (staggered pop-in via `render.popClock`) + a quiet
    /// Skip. Chip styling matches the onboarding elevated + cyan-hairline look
    /// (code + city in one mono line; Noah kept it over a split code/city
    /// chip, 2026-10-31); resolving flips the tapped chip green/red and
    /// highlights the right answer.
    private func routeBonusChips(render: GuessRender, scale: CGFloat) -> some View {
        VStack(spacing: 6 * scale) {
            ForEach(Array(render.question.options.enumerated()), id: \.element.value) { idx, option in
                let pop = chipPop(idx: idx, gt: render.popClock)
                answerChip(option, render: render, scale: scale)
                    .opacity(min(1, pop))
                    // Reduce Motion: plain fade, no scale pop.
                    .scaleEffect(reduceMotion ? 1 : 0.82 + 0.18 * pop, anchor: .center)
            }
            // Skip retires the instant the player commits. The inset grows
            // the ~25 pt padded label to a ≥44 pt hit area (HIG minimum)
            // without changing what's drawn. A button, so prose (footnote).
            Button(action: skipBonusRound) {
                Text("Skip")
                    .font(Brand.Font.cardSubtitle)  // .footnote, 13
                    .foregroundStyle(RP.muted)
                    .padding(.vertical, 6 * scale)
                    .padding(.horizontal, 18 * scale)
                    .contentShape(Rectangle().inset(by: -10))
            }
            .buttonStyle(.plain)
            .disabled(render.resolution != nil)
            .opacity(render.resolution == nil ? min(1, chipPop(idx: render.question.options.count, gt: render.popClock)) : 0)
        }
        .padding(.top, 2 * scale)
    }

    private func answerChip(_ option: GuessOptions.Option, render: GuessRender, scale: CGFloat) -> some View {
        let state = chipState(for: option.value, render: render)
        return Button {
            tapChip(option)
        } label: {
            HStack(spacing: 8 * scale) {
                Text(option.display)
                    .modifier(GuessRoundFont(size: 14 * scale, weight: .regular, design: .monospaced))
                    .dynamicTypeSize(...GuessRoundFont.largestSize)
                    .foregroundStyle(state.textColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                switch state {
                case .correct:
                    Image(systemName: "checkmark")
                        .font(.system(size: 12 * scale, weight: .bold))
                        .foregroundStyle(Brand.Color.alertNormal)
                        .accessibilityLabel("Correct")
                case .wrong:
                    Image(systemName: "xmark")
                        .font(.system(size: 12 * scale, weight: .bold))
                        .foregroundStyle(Brand.Color.alertWarning)
                        .accessibilityLabel("Incorrect")
                case .idle, .dimmed:
                    EmptyView()
                }
            }
            .padding(.horizontal, 14 * scale)
            .padding(.vertical, 10 * scale)
            // HIG tap target: on the smallest cards (SE) the scaled label +
            // padding comes to ~42.5 pt, so floor every chip at 44.
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(state.background, in: .rect(cornerRadius: 11 * scale))
            .overlay(
                RoundedRectangle(cornerRadius: 11 * scale)
                    .strokeBorder(state.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(render.resolution != nil)
    }

    private enum ChipState {
        case idle       // prompting: tappable
        case correct    // resolved: the right answer (green)
        case wrong      // resolved: the tapped wrong answer (red)
        case dimmed     // resolved: an untaken chip (or any chip on SKIP)

        var background: Color {
            switch self {
            case .idle:    return Brand.Color.bgElevated
            case .correct: return Brand.Color.alertNormal.opacity(0.15)
            case .wrong:   return Brand.Color.alertWarning.opacity(0.15)
            case .dimmed:  return Brand.Color.bgElevated.opacity(0.5)
            }
        }
        var border: Color {
            switch self {
            case .idle:    return Brand.Color.cyan.opacity(0.20)
            case .correct: return Brand.Color.alertNormal
            case .wrong:   return Brand.Color.alertWarning
            case .dimmed:  return Brand.Color.cyan.opacity(0.06)
            }
        }
        var textColor: Color {
            switch self {
            case .idle, .correct, .wrong: return Brand.Color.textPrimary
            case .dimmed:                 return Brand.Color.textTertiary
            }
        }
    }

    private func chipState(for value: String, render: GuessRender) -> ChipState {
        guard let res = render.resolution else { return .idle }
        // SKIP / dismiss (no answer) collapses quietly — no green/red flash.
        if res.answeredValue == nil { return .dimmed }
        if value == render.question.correctValue { return .correct }
        if value == res.answeredValue { return .wrong }
        return .dimmed
    }

    /// Staggered pop-in: chip `idx` starts a beat after the one before it and
    /// springs to full with a slight overshoot. Reduced-motion → a plain fade,
    /// no stagger.
    private func chipPop(idx: Int, gt: Double) -> Double {
        if reduceMotion { return ss(0, 1, gt) }
        let start = Double(idx) * 0.07
        return easeOutBack(ss(start, start + 0.42, gt))
    }

    /// easeOutBack — overshoots slightly past 1 before settling, for the springy
    /// chip pop. Callers clamp opacity to ≤ 1; the scale keeps the overshoot.
    private func easeOutBack(_ x: Double) -> Double {
        let u = revClamp(x)
        let c1 = 1.70158
        let c3 = c1 + 1
        return 1 + c3 * pow(u - 1, 3) + c1 * pow(u - 1, 2)
    }
}
