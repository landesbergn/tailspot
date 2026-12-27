//
//  FailureMode.swift
//  Tailspot
//
//  The catch-engine failure taxonomy and its offline scoring. A recorded
//  session carries tap-pin ground truth (the plane the observer actually
//  saw); scoring compares that against what the app's projection /
//  visibility / press membership did, and classifies each divergence into one of
//  the eight failure modes. This is the measurement half of the
//  regression bench — it does not change the engine.
//
//  Scope (plan KTD2): only the modes a pinned replay can prove are scored
//  here — missed, spatial offset, lag, mis-association, and a partial
//  phantom proxy. Ghost (needs an empty-sky report), missing-identity
//  (needs the resolved catch row) and misidentification (no field ground
//  truth) are out of this pass; their cases still exist so the schema is
//  stable. Full phantom (a *catch* on a not-in-view plane) lives in the
//  catch flow, not the replay tick stream — see the note on phantom below.
//

import Foundation
import CoreGraphics

/// The eight failure modes from the origin taxonomy. Stable schema:
/// all eight exist even though only the geometric subset is scored today.
nonisolated enum FailureMode: String, CaseIterable, Sendable, Codable {
    case missedPlane        // 1 · Detection — visible, no catchable label
    case ghostTarget        // 2 · Detection — label on empty sky (deferred)
    case spatialOffset      // 3 · Tracking — label near but off the plane
    case lag                // 4 · Tracking — label trails a moving plane
    case misAssociation     // 5 · Identity — locked the wrong nearby plane
    case misidentification  // 6 · Identity — wrong type/airline (out of reach)
    case missingIdentity    // 7 · Identity — "Unknown operator" (deferred)
    case phantomCapture     // 8 · Validity — engine committed to a plane not in view
}

/// One failure occurrence at one tick.
nonisolated struct FailureModeFinding: Equatable, Sendable {
    let mode: FailureMode
    /// Index into the session's ticks (0-based) — locates the moment.
    let tickIndex: Int
    let timestamp: Date
    /// The aircraft involved: the pinned plane for missed/offset/lag, the
    /// wrongly-targeted plane for mis-association/phantom.
    let icao24: String?
    /// Human-readable ground-truth delta ("78 px off pin"; "ambient
    /// membership excluded def") — the locating detail a diagnosis surfaces.
    let detail: String
}

/// Whole-session failure scoring.
nonisolated struct FailureModeReport: Equatable, Sendable {
    let findings: [FailureModeFinding]

    var isClean: Bool { findings.isEmpty }
    var modesFired: Set<FailureMode> { Set(findings.map(\.mode)) }
    func findings(for mode: FailureMode) -> [FailureModeFinding] {
        findings.filter { $0.mode == mode }
    }

    /// A compact, localized summary — the surface the #1 data-usefulness bar
    /// is judged against. Names each mode, the tick it occurred at, the
    /// plane, and the ground-truth delta, so a reader (or Claude) can jump to
    /// the failing moment without re-deriving context. Deterministic: no
    /// timestamps or locale-sensitive formatting, so the text is stable
    /// across runs.
    func diagnose() -> String {
        guard !findings.isEmpty else { return "No failure modes scored." }
        var lines: [String] = []
        let modes = FailureMode.allCases.filter { modesFired.contains($0) }
        lines.append("Failure modes: \(modes.count) (\(modes.map(\.rawValue).joined(separator: ", ")))")
        for mode in modes {
            let fs = findings(for: mode)
            lines.append("  \(mode.rawValue) — \(fs.count) finding\(fs.count == 1 ? "" : "s")")
            for f in fs {
                lines.append("    t#\(f.tickIndex)  \(f.icao24 ?? "—")  \(f.detail)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Scoring tuning

/// Thresholds for the geometric modes. Defaults are starting points;
/// tune against the pin recordings in `FieldReplays/` — do not change
/// without new pin-protocol data (mirrors the `ADSBManager` visibility
/// constants convention of documenting the field basis inline).
nonisolated enum FailureModeThresholds {
    /// A pinned plane whose projected label sits farther than this from
    /// the tap point is "off the plane" (mode 3). The live bracket box
    /// was 56–140 pt, so ~60 pt reads as clearly not on it.
    static let offsetPx: CGFloat = 60
    /// Tick-over-tick offset growth above this reads as temporal lag
    /// (mode 4) rather than a static offset.
    static let lagGrowthPx: CGFloat = 20
}

// MARK: - Analyzer scoring

@MainActor
extension ReplayAnalyzer {
    /// Score a recorded session against the geometric failure modes. Runs
    /// the standard analysis, then walks the same timestamp-ordered events
    /// to recover per-tick pin state, and compares ground truth (the pin)
    /// against app behavior per tick.
    func scoreFailureModes(_ events: [ReplayEvent]) -> FailureModeReport {
        let report = analyze(events)
        let pinStates = Self.pinStatePerTick(events)

        var findings: [FailureModeFinding] = []
        // Per-icao previous offset, for lag detection across pinned ticks.
        var lastOffset: [String: CGFloat] = [:]

        for (i, tick) in report.ticks.enumerated() {
            let pin = i < pinStates.count ? pinStates[i] : nil
            let visible = Set(tick.aircraft.filter(\.isVisible).map(\.icao24))

            // Phantom (8): the press membership chose an icao that isn't
            // visible AND isn't the user's own assertion (the pin) — a
            // structural invariant of `chooseCatchMembers`, kept as a
            // tripwire. Still a partial proxy — the live app's true phantom
            // is a catch on a not-in-view plane, which lives in the catch
            // flow, not the tick stream.
            for chosen in tick.chosenIcaos
            where !visible.contains(chosen) && chosen != pin?.icao {
                findings.append(.init(mode: .phantomCapture, tickIndex: i,
                    timestamp: tick.timestamp, icao24: chosen,
                    detail: "membership chose \(chosen), which is not visible"))
            }

            guard let pin else {
                lastOffset.removeAll()   // pin cleared → restart lag history
                continue
            }

            let pinned = tick.aircraft.first { $0.icao24 == pin.icao }

            // Missed (1): the pinned plane is in the data but the app filtered
            // it below the visibility tier — the user saw it, the app didn't.
            if let pinned, !pinned.isVisible {
                findings.append(.init(mode: .missedPlane, tickIndex: i,
                    timestamp: tick.timestamp, icao24: pin.icao,
                    detail: String(format: "pinned %@ not visible (%.1f km @ %+.1f°)",
                                   pin.icao, pinned.slantDistanceMeters / 1000, pinned.elevationDeg)))
            }

            // Offset (3) + Lag (4): the pinned plane is visible and projected,
            // and the pin carries a tap point to compare against.
            if let pinned, pinned.isVisible, let pos = pinned.screenPosition,
               let px = pin.x, let py = pin.y {
                let offset = hypot(pos.x - CGFloat(px), pos.y - CGFloat(py))
                if offset > FailureModeThresholds.offsetPx {
                    findings.append(.init(mode: .spatialOffset, tickIndex: i,
                        timestamp: tick.timestamp, icao24: pin.icao,
                        detail: String(format: "%.0f px off pin", offset)))
                    if let prev = lastOffset[pin.icao],
                       offset - prev > FailureModeThresholds.lagGrowthPx {
                        findings.append(.init(mode: .lag, tickIndex: i,
                            timestamp: tick.timestamp, icao24: pin.icao,
                            detail: String(format: "offset grew %.0f→%.0f px", prev, offset)))
                    }
                }
                lastOffset[pin.icao] = offset
            }

            // Mis-association (5): the pinned plane (ground truth — the
            // observer testified they saw it) is full-tier and on frame,
            // yet the AMBIENT membership — what the app would choose
            // without the user's tap — excluded it: an unaided press at
            // this tick would not have caught the plane the user was
            // looking at (crowded out by the size ranking). The asserted
            // membership always contains the pin by construction, so the
            // counterfactual is the comparable, not `chosenIcaos`. A
            // faint-tier pin is excluded on purpose (tap-promotion working
            // as designed, not a failure).
            if let pinned, pinned.isFullTier, pinned.screenPosition != nil,
               !tick.ambientChosenIcaos.contains(pin.icao) {
                findings.append(.init(mode: .misAssociation, tickIndex: i,
                    timestamp: tick.timestamp, icao24: pin.icao,
                    detail: "ambient membership excluded \(pin.icao); chose \(tick.ambientChosenIcaos.joined(separator: ","))"))
            }
        }

        // Missed (1), from empty-taps: when the visibility filter hides a
        // plane, the user can't tap-pin it — the tap lands on "empty" sky and
        // the app records an `empty-tap` whose own diagnosis says `filtered`
        // (in data, hidden tier). That frustrated tap is the purest missed
        // signal we have — the user pointed AT a plane and the app showed
        // nothing — and the pin-derived pass above can never see it (no pin
        // exists). Score each such tap as a missed plane at the tick that was
        // on screen when it fired. This is what lets the bench auto-diagnose
        // the FDX1268 class instead of waiting for someone to notice on a walk.
        findings.append(contentsOf: Self.emptyTapMissedFindings(events, report: report,
                                                                 alreadyMissed: findings))

        return FailureModeReport(findings: findings)
    }

    /// Missed-plane findings derived from `empty-tap` events with
    /// `reason == "filtered"` (or `"filtered-precise"`). Aligns each tap to the tick on screen when it
    /// fired (the latest tick at or before the tap), and only scores it if the
    /// named plane is genuinely present-but-hidden in that tick's analysis —
    /// so the finding tracks the CURRENT engine behavior (fix the filter and
    /// the finding clears; that's the regression contract). De-dupes against
    /// pin-derived misses for the same (tick, icao).
    private static func emptyTapMissedFindings(
        _ events: [ReplayEvent], report: ReplayReport,
        alreadyMissed: [FailureModeFinding]
    ) -> [FailureModeFinding] {
        let tickTimes = report.ticks.map(\.timestamp)
        guard !tickTimes.isEmpty else { return [] }
        var seen = Set(alreadyMissed.filter { $0.mode == .missedPlane }
            .map { "\($0.tickIndex)|\($0.icao24 ?? "")" })
        var out: [FailureModeFinding] = []
        let ordered = events.sorted { $0.timestamp < $1.timestamp }
        for case .emptyTap(let tap) in ordered {
            // "filtered-precise" (2026-09-05) is the same miss — a hidden
            // plane the user was pointing at — that a precise tap rescued.
            guard tap.reason == "filtered" || tap.reason == "filtered-precise",
                  let icao = tap.nearestIcao24 else { continue }
            let ti = tickIndex(at: tap.timestamp, in: tickTimes)
            guard let ar = report.ticks[ti].aircraft.first(where: { $0.icao24 == icao }),
                  !ar.isVisible else { continue }
            let key = "\(ti)|\(icao)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            out.append(.init(mode: .missedPlane, tickIndex: ti,
                timestamp: report.ticks[ti].timestamp, icao24: icao,
                detail: String(format: "empty-tap on filtered %@ (%.1f km @ %+.1f°)",
                               icao, ar.slantDistanceMeters / 1000, ar.elevationDeg)))
        }
        return out
    }

    /// Index of the tick on screen at `time`: the last tick at or before it,
    /// or tick 0 for a tap that fired before the first tick. `times` is
    /// ascending (analyze emits ticks in timestamp order).
    private static func tickIndex(at time: Date, in times: [Date]) -> Int {
        var idx = 0
        for (i, t) in times.enumerated() where t <= time { idx = i }
        return idx
    }

    /// The pinned icao + tap point active at each tick, in tick order.
    /// Walks events in the same timestamp order `analyze` uses, so index i
    /// aligns with `report.ticks[i]`.
    private static func pinStatePerTick(_ events: [ReplayEvent]) -> [(icao: String, x: Double?, y: Double?)?] {
        let ordered = events.sorted { $0.timestamp < $1.timestamp }
        var current: (icao: String, x: Double?, y: Double?)?
        var perTick: [(icao: String, x: Double?, y: Double?)?] = []
        for event in ordered {
            switch event {
            case .tapPin(let p): current = (p.icao24, p.x, p.y)
            case .unpin:         current = nil
            case .tick:          perTick.append(current)
            default:             break
            }
        }
        return perTick
    }

}
