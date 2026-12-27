//
//  CatchMembership.swift
//  Tailspot
//
//  The frame-is-the-catch selection rules (2026-08-28 redesign; decision
//  record in docs/plans/2026-08-28-feat-frame-is-the-catch.md). Pointing the
//  camera IS the aim: there is no catch zone, no lock zone, and no pin —
//  a press catches the planes the user can plausibly see on frame,
//  capped at `maxCatchTargets`.
//
//  Membership ranking (D3·2, all inputs computed per frame by the view):
//    1. bright tier only — a plane must be `.full` visibility tier (the
//       "you can likely see this" band) OR user-asserted (tap-rescue /
//       faint-tier promotion: an explicit "there's a plane here").
//    2. confidently-occluded demotes — a non-asserted plane whose bracket
//       patch reads `.notSky` (building / tree under it) is out. A user
//       assertion beats the grid: the camera can misread, the user can't
//       be argued with about what they see.
//    3. asserted planes are guaranteed a slot, before any size ranking.
//    4. larger apparent size (arcminutes — angular, so zoom never
//       reorders the ranking) wins the remaining slots.
//    5. take `maxCatchTargets`.
//
//  Skipped planes (2026-12-12, reopening D7): the user can tap a lit plane
//  to keep it out of the press, and tap it again to bring it back. A
//  skipped plane is never a member, whatever its tier, and frees its slot
//  for the next-ranked plane. This is the one piece of selection the model
//  has: it only ever REMOVES a plane the rules chose, so "lit = in the
//  press" still holds. See `resolveLabelTap`.
//
//  The chosen set is FROZEN at the shutter press: catch-time vision
//  (the per-target photo snap) moves brackets and feeds the gates, but
//  never edits membership — the shown planes are the caught planes.
//

import Foundation
import CoreGraphics

/// Max planes one press can catch (D3·2, Noah 2026-08-28). Also the cap
/// the multi reveal fans, so the two can't disagree.
nonisolated let maxCatchTargets = 3

/// One on-frame plane considered for press membership — the minimal
/// facts `chooseCatchMembers` needs, extracted so the rule is
/// unit-testable without building full observations (the
/// `classifyEmptySkyTapNearest` precedent).
nonisolated struct MembershipCandidate: Equatable, Sendable {
    let icao24: String
    /// Apparent angular size — the size-ranking key.
    let arcmin: Double
    /// `.full` visibility tier (bright label). Faint-tier planes are in
    /// the data but NOT in the press unless asserted.
    let isFullTier: Bool
    /// User-asserted (tap-rescue or faint-tier promotion): guaranteed a
    /// slot, and exempt from the occlusion demote.
    let isAsserted: Bool
    /// The local sky gate read a confident `.notSky` under this plane's
    /// bracket (building/tree). Demotes non-asserted planes out of
    /// membership; never flips the press off for planes in open sky.
    let isOccluded: Bool
    /// The user tapped this plane out of the press. Out of membership
    /// until they tap it back or the skip expires.
    var isSkipped: Bool = false
}

/// The press membership for one frame: the ranked chosen set (≤
/// `maxCatchTargets`) and the eligible-but-unchosen overflow (only ever
/// non-empty when more than `maxCatchTargets` bright planes share the
/// frame — the label layer steps overflow planes down so the ×N badge
/// always equals the full-bright count).
nonisolated struct CatchMembership: Equatable, Sendable {
    let chosen: [String]
    let overflow: [String]

    static let empty = CatchMembership(chosen: [], overflow: [])
}

/// Rank the frame's candidates into the press membership. Pure;
/// deterministic for equal inputs (ties break by icao24 so a frame of
/// identical specks can't flicker its chosen set between frames).
nonisolated func chooseCatchMembers(
    _ candidates: [MembershipCandidate],
    maxCount: Int = maxCatchTargets
) -> CatchMembership {
    guard maxCount > 0 else { return .empty }
    let eligible = candidates.filter {
        !$0.isSkipped && ($0.isAsserted || ($0.isFullTier && !$0.isOccluded))
    }
    let ranked = eligible.sorted { a, b in
        if a.isAsserted != b.isAsserted { return a.isAsserted }
        if a.arcmin != b.arcmin { return a.arcmin > b.arcmin }
        return a.icao24 < b.icao24
    }
    let chosen = ranked.prefix(maxCount).map(\.icao24)
    let overflow = ranked.dropFirst(maxCount).map(\.icao24)
    return CatchMembership(chosen: chosen, overflow: overflow)
}

// MARK: - What the frame shows, and what a press would catch

/// The planes that get a label and can be caught: the ambient filter's, plus
/// a tapped-in plane (`asserted`) and the legacy rule's tap-reveal. Nothing
/// at all while the camera is confidently not pointed at sky (`suppressed`).
/// Grounded planes are never let in by a tap. The one owner of this rule:
/// the labels, the 1 Hz ticks and the metadata prefetch all read it.
@MainActor
func interactivePlanes(
    _ observed: [ObservedAircraft],
    suppressed: Bool,
    asserted: [String: Date] = [:],
    revealedIcao: String? = nil
) -> [ObservedAircraft] {
    guard !suppressed else { return [] }
    return observed.filter {
        $0.isLikelyVisibleToObserver
            || (!$0.grounded && asserted[$0.aircraft.icao24] != nil)
            // Legacy mode's tap-reveal (frame mode never sets it).
            || (!$0.grounded && $0.aircraft.icao24 == revealedIcao)
    }
}

/// The frame rule's candidates: every visible plane that projects onto the
/// frame. `isOccluded` is asked about a plane's screen point, and never for
/// an asserted plane (the user said it is there).
@MainActor
func membershipCandidates(
    visible: [ObservedAircraft],
    onScreenPositions: [String: CGPoint],
    asserted: [String: Date],
    skipped: [String: Date],
    isOccluded: (CGPoint) -> Bool
) -> [MembershipCandidate] {
    visible.compactMap { obs in
        let icao = obs.aircraft.icao24
        guard let pos = onScreenPositions[icao] else { return nil }
        let isAsserted = asserted[icao] != nil
        return MembershipCandidate(
            icao24: icao,
            arcmin: obs.apparentSizeArcminutes,
            isFullTier: obs.visibilityTier == .full,
            isAsserted: isAsserted,
            isOccluded: !isAsserted && isOccluded(pos),
            isSkipped: skipped[icao] != nil
        )
    }
}

/// Snapshot of the catch options visible to the user on the
/// current frame — used to drive the capture button's appearance
/// and payload. Computed at 30 Hz inside the TimelineView by
/// `resolveFrameSelection` so the button stays in sync without any
/// extra plumbing.
///
/// - `.disabled` when a press would catch nothing (button greyed).
/// - `.single(icao)` when it would catch one plane.
/// - `.multi(icaos)` when it would catch two or more; the button
///   shows a magenta `×N` corner badge.
/// Frame mode fills it from the press membership; legacy mode from
/// the pin / lone plane / catch zone (`legacyCaptureMode`).
nonisolated enum CaptureMode: Equatable {
    case disabled
    case single(String)        // icao24
    case multi([String])       // icao24 list

    /// The mode for a chosen set of planes.
    init(icaos: [String]) {
        switch icaos.count {
        case 0:  self = .disabled
        case 1:  self = .single(icaos[0])
        default: self = .multi(icaos)
        }
    }

    /// The target icao24 list this mode resolves to (empty when disabled).
    var icaos: [String] {
        switch self {
        case .disabled:        return []
        case .single(let i):   return [i]
        case .multi(let list): return list
        }
    }
}

// MARK: - Press hold (button steadiness)

/// Keeps the press from flickering (2026-11-13, Noah's field report: the
/// ×2 badge dropped to a single catch just as he tapped). The per-frame
/// rules re-decide membership 30 times a second, and a plane sitting on a
/// threshold (the edge of the sky grid's building check, the bright/faint
/// band, a size rank swap, the shipped rule's zone edge) pops in and out.
/// A plane that was in the press stays in it for `holdSeconds` after the
/// rules last chose it, as long as it is still on screen.
///
/// What it never does: add a plane the rules have not chosen, keep one
/// that has left the frame (it would not be in the photo), or grow the
/// press past `maxCount`. Joining is immediate; only leaving is delayed.
///
/// A reference type on purpose: the selection runs inside the AR
/// TimelineView body, which must not write @State. Like `LockOnEngine`,
/// this is a small idempotent state machine ticked from that spot.
final class PressHold {
    static let holdSeconds: TimeInterval = 0.6

    /// When the rules last chose each plane.
    private var lastChosen: [String: Date] = [:]

    /// The steadied press as of the last `steady` call: what the labels
    /// show lit right now. The tap handler reads it to tell a lit plane
    /// from one stepped down past the cap.
    private(set) var current: [String] = []

    /// The steadied press for this frame: `raw` (the rules' choice, in rank
    /// order) plus recently chosen planes still `onScreen`, newest first,
    /// up to `maxCount`.
    func steady(
        raw: [String],
        onScreen: Set<String>,
        now: Date,
        maxCount: Int = maxCatchTargets,
        excluding: Set<String> = []
    ) -> [String] {
        for icao in raw { lastChosen[icao] = now }
        // A skipped plane leaves at once: the hold exists to stop flicker
        // on a threshold, and a tap is not a threshold.
        lastChosen = lastChosen.filter { icao, at in
            onScreen.contains(icao) && now.timeIntervalSince(at) <= Self.holdSeconds
                && now >= at && !excluding.contains(icao)
        }
        var result = Array(raw.prefix(maxCount))
        defer { current = result }
        guard result.count < maxCount else { return result }
        let held = lastChosen
            .filter { !raw.contains($0.key) }
            .sorted { a, b in
                a.value != b.value ? a.value > b.value : a.key < b.key
            }
            .map(\.key)
        result.append(contentsOf: held.prefix(maxCount - result.count))
        return result
    }

    /// Forget everything (catch-mode switch, a pin).
    func reset() { lastChosen.removeAll(); current = [] }
}

// MARK: - Label taps (skip / restore)

/// What a tap on or near a labeled plane does under frame-is-the-catch.
nonisolated enum LabelTapOutcome: Equatable, Sendable {
    /// A faint plane becomes lit and gets a guaranteed slot (unchanged).
    case promote
    /// A lit plane leaves the press.
    case skip
    /// A skipped plane comes back.
    case restore
    /// A plane the user tapped in is tapped out again. `thenSkip` is true
    /// when the rules would light it anyway (bright tier), so removing the
    /// assertion alone would look like the tap did nothing.
    case unassert(thenSkip: Bool)
    /// Nothing happens; `reason` is for telemetry.
    case ignored(reason: String)

    /// Telemetry name.
    var name: String {
        switch self {
        case .promote: return "promote"
        case .skip: return "skip"
        case .restore: return "restore"
        case .unassert(let thenSkip): return thenSkip ? "unassert_skip" : "unassert"
        case .ignored(let reason): return "ignored_\(reason)"
        }
    }
}

/// How close to a label's centre a tap must land to take a lit plane OUT
/// of the press (screen points, not zoom-scaled: the bracket is drawn at
/// a fixed size). Roughly the bracket box plus its pill. Promoting a
/// faint plane and restoring a skipped one keep the wider, zoom-scaled
/// hit radius: adding back is cheap to undo, and a moving plane is a
/// small target.
nonisolated let labelSkipTapRadius: CGFloat = 70

/// The tap rule for a labeled plane (2026-12-12). One gesture flips a
/// plane in or out of the press:
///   skipped → restore; faint and not tapped in → promote; then, only for
///   a tap inside the bracket: tapped in → tapped out, lit → skip.
/// A plane stepped down past the cap, and a near miss on a lit plane,
/// stay no-ops. Pure, so the whole table is unit-tested.
nonisolated func resolveLabelTap(
    isSkipped: Bool,
    isAsserted: Bool,
    isFullTier: Bool,
    isFaintTier: Bool,
    isInPress: Bool,
    insideBracket: Bool
) -> LabelTapOutcome {
    if isSkipped { return .restore }
    if isFaintTier && !isAsserted { return .promote }
    guard insideBracket else { return .ignored(reason: "near_miss") }
    if isAsserted { return .unassert(thenSkip: isFullTier) }
    if isInPress { return .skip }
    return .ignored(reason: "not_in_press")
}

// MARK: - Catch-time bracket assignment (D4·2)

/// One per-target snap attempt at catch time: the press-pose predicted
/// screen point the ring search was anchored on, and the detector's
/// snapped point (nil = no detection / search couldn't run).
nonisolated struct TargetSnap: Equatable, Sendable {
    let icao24: String
    let predicted: CGPoint
    let snapped: CGPoint?
    /// False for a snap from the sky-speck fallback stage. Detector snaps
    /// are assigned first, so a speck snap can never take a detection
    /// away from the target the detector found it for.
    var fromDetector: Bool = true
}

/// Two accepted snap points closer than this (screen points) are treated
/// as the same physical detection — a ring search anchored on plane A
/// can lock onto nearby plane B's pixels when the compass has drifted.
/// ~60 pt is well inside one bracket box (96–140 pt), so genuinely
/// separate planes never collide.
nonisolated let snapConflictSeparation: CGFloat = 60

/// Enforce unique assignment across per-target snaps (D4·2): no
/// detection may serve two brackets. Snaps are accepted best-correction-
/// first (smallest predicted→snapped distance = the most trustworthy
/// lock), detector snaps before speck-stage snaps; a later snap landing
/// within `minSeparation` of an accepted point loses its detection and
/// falls back to geometry (snapped → nil).
/// Returns the resolved snaps in the input's order.
nonisolated func resolveSnapConflicts(
    _ snaps: [TargetSnap],
    minSeparation: CGFloat = snapConflictSeparation
) -> [TargetSnap] {
    var accepted: [(icao24: String, point: CGPoint)] = []
    // Best correction first; ties break by icao24 for determinism.
    let order = snaps
        .compactMap { snap -> (TargetSnap, CGFloat)? in
            guard let s = snap.snapped else { return nil }
            return (snap, hypot(s.x - snap.predicted.x, s.y - snap.predicted.y))
        }
        .sorted { a, b in
            if a.0.fromDetector != b.0.fromDetector { return a.0.fromDetector }
            if a.1 != b.1 { return a.1 < b.1 }
            return a.0.icao24 < b.0.icao24
        }
    var demoted: Set<String> = []
    for (snap, _) in order {
        guard let point = snap.snapped else { continue }
        let collides = accepted.contains {
            hypot($0.point.x - point.x, $0.point.y - point.y) < minSeparation
        }
        if collides {
            demoted.insert(snap.icao24)
        } else {
            accepted.append((snap.icao24, point))
        }
    }
    return snaps.map { snap in
        demoted.contains(snap.icao24)
            ? TargetSnap(icao24: snap.icao24, predicted: snap.predicted, snapped: nil,
                         fromDetector: snap.fromDetector)
            : snap
    }
}

/// Where a target's photo bracket goes once snaps are resolved, and the
/// `catch_photo_snap` outcome. The snap wins; without one the geometric
/// prediction is used while it is on screen. A prediction outside the frame
/// gets NO bracket (nil): baking a clipped one at the frame edge points at
/// nothing and reads as a bug (2026-07-08 ACA708 field photo).
nonisolated func bracketPlacement(
    for snap: TargetSnap, screenSize: CGSize
) -> (position: CGPoint?, outcome: String) {
    if let snapped = snap.snapped { return (snapped, "snapped") }
    if CGRect(origin: .zero, size: screenSize).contains(snap.predicted) {
        return (snap.predicted, "fallback")
    }
    return (nil, "offframe")
}

// MARK: - Capture diagnostics candidates

/// One on-frame plane with the geometry the capture diagnostics record —
/// kept from the pre-redesign selection layer purely as a diagnostics
/// data carrier (`CatchCaptureDiagnostics.Alternative` is built from it).
nonisolated struct CatchCandidate: Equatable, Sendable {
    let icao24: String
    let offsetDeg: Double        // angular separation from the view axis
    let offsetPx: CGFloat        // screen-pixel separation from screen center
    let arcmin: Double           // apparent angular size
    let slantMeters: Double
}

/// Every visible plane that projects onto the frame, with the geometry
/// the capture diagnostics need, sorted by pixel offset from screen
/// center. The frame is the zone (no radius cap) — membership itself is
/// `chooseCatchMembers`; this exists only so a mis-catch row records
/// what else was on frame at the press.
@MainActor
func frameDiagCandidates(
    in observed: [ObservedAircraft],
    phoneHeadingDeg: Double,
    cameraElevationDeg: Double,
    rollDeg: Double = 0,
    screenSize: CGSize,
    hfovDeg: Double = 56,
    vfovDeg: Double = 72
) -> [CatchCandidate] {
    let center = CGPoint(x: screenSize.width / 2, y: screenSize.height / 2)
    let basis = Geo.cameraBasis(
        headingDeg: phoneHeadingDeg, cameraElevationDeg: cameraElevationDeg, rollDeg: rollDeg
    )
    var out: [CatchCandidate] = []
    for obs in observed where obs.isLikelyVisibleToObserver {
        guard let pos = obs.screenPosition(
            basis: basis, in: screenSize, hfovDeg: hfovDeg, vfovDeg: vfovDeg
        ) else { continue }
        let dx = pos.x - center.x, dy = pos.y - center.y
        let v = Geo.cameraFrameVector(
            targetBearingDeg: obs.bearingDeg, targetElevationDeg: obs.elevationDeg, basis: basis
        )
        let offDeg = v.z <= 0 ? 180.0 : atan2((v.x*v.x + v.y*v.y).squareRoot(), v.z) * 180 / .pi
        out.append(CatchCandidate(
            icao24: obs.aircraft.icao24, offsetDeg: offDeg,
            offsetPx: (dx*dx + dy*dy).squareRoot(),
            arcmin: obs.apparentSizeArcminutes, slantMeters: obs.slantDistanceMeters
        ))
    }
    return out.sorted { $0.offsetPx < $1.offsetPx }
}

// MARK: - Tap hit-testing

/// Returns the icao24 of the visible aircraft whose projected screen
/// position is closest to a reference point — by default the screen
/// center — provided it falls within `lockZoneRadius` of that point.
/// Nil otherwise.
///
/// Survives the frame-is-the-catch redesign as the TAP hit-test (which
/// labeled plane is under the finger); only the legacy catch rule still
/// uses it for targeting (the plane nearest screen center).
///
/// `hfovDeg` / `vfovDeg` should reflect the camera's *effective* FOV —
/// i.e., base FOV / current zoom factor — so the projection math
/// matches what's on screen. `lockZoneRadius` stays in pixels (it's
/// a UI affordance, not an angular tolerance).
@MainActor
func closestTargetIcao24(
    in observed: [ObservedAircraft],
    at point: CGPoint? = nil,
    phoneHeadingDeg: Double,
    cameraElevationDeg: Double,
    rollDeg: Double = 0,
    screenSize: CGSize,
    hfovDeg: Double = 56,
    vfovDeg: Double = 72,
    lockZoneRadius: CGFloat = 80,
    alsoHitTesting: Set<String> = []
) -> String? {
    let anchor = point ?? CGPoint(x: screenSize.width / 2, y: screenSize.height / 2)
    // Build the camera basis once and reuse — keeps hit-test geometry
    // identical to the label projection (same pose, same basis).
    let basis = Geo.cameraBasis(
        headingDeg: phoneHeadingDeg, cameraElevationDeg: cameraElevationDeg, rollDeg: rollDeg
    )

    var bestIcao: String? = nil
    var bestDist: CGFloat = .infinity

    // `alsoHitTesting`: planes that draw a label although the filter hides
    // them (a tapped-in rescue). Without it a tap on such a label would
    // miss and re-run the empty-sky rescue on the same plane, so it could
    // never be tapped out again.
    for obs in observed
    where obs.isLikelyVisibleToObserver || alsoHitTesting.contains(obs.aircraft.icao24) {
        guard let pos = obs.screenPosition(
            basis: basis,
            in: screenSize,
            hfovDeg: hfovDeg,
            vfovDeg: vfovDeg
        ) else { continue }

        let dx = pos.x - anchor.x
        let dy = pos.y - anchor.y
        let dist = (dx*dx + dy*dy).squareRoot()
        if dist <= lockZoneRadius && dist < bestDist {
            bestDist = dist
            bestIcao = obs.aircraft.icao24
        }
    }

    return bestIcao
}
