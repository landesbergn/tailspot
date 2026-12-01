//
//  LocalSkyGateTests.swift
//  TailspotTests
//
//  L2 — the localized sky gate. Pins the pure verdict logic (synthetic
//  features, no image fixtures) against the cases the offline corpus
//  validated, plus the screen→tile patch sampling.
//

import Testing
import Foundation
import CoreGraphics
@testable import Tailspot

@Suite("Localized sky gate (L2)")
struct LocalSkyGateTests {

    let gate = LocalSkyGate()

    private func feat(tex: Double, warm: Double = -0.30, lum: Double = 0.60,
                      sky: Double = 0.80) -> LocalSkyFeatures {
        LocalSkyFeatures(patchTexture: tex, patchWarmth: warm, patchLum: lum, skyFraction: sky)
    }

    // MARK: - Verdict logic

    @Test func smoothCoolPatchIsSky() {
        #expect(gate.verdict(feat(tex: 0.002)) == .sky)          // clear blue sky
    }

    @Test func nightSkyIsSky() {
        // Dark, smooth, neutral → sky. Must not re-break night spotting.
        #expect(gate.verdict(feat(tex: 0.005, warm: -0.30, lum: 0.08)) == .sky)
    }

    @Test func cityGlowNightSkyIsNotAnOccluder() {
        // Noah's 2026-11-30 field reading: UPS953 in its bracket, the press
        // refused it. Smooth, just-warm, just above the colour-trust
        // luminance, open sky all around.
        #expect(gate.verdict(feat(tex: 0.0064, warm: 0.101, lum: 0.1224, sky: 0.84)) != .notSky)
        // The guard ends at its luminance bar...
        #expect(gate.verdict(feat(tex: 0.006, warm: 0.15, lum: 0.21, sky: 0.84)) == .notSky)
        // ...needs open sky around the patch (a dim lit wall filling the view)...
        #expect(gate.verdict(feat(tex: 0.006, warm: 0.15, lum: 0.15, sky: 0.15)) == .notSky)
        // ...and a smooth patch (a dim warm-lit facade still blocks).
        #expect(gate.verdict(feat(tex: 0.05, warm: 0.15, lum: 0.15, sky: 0.84)) == .notSky)
    }

    @Test func clearlyClutteredPatchWithSkyAvailableIsOccluded() {
        // Tree / building clutter + clear sky elsewhere in frame → block.
        // 0.12 sits above the `texOccluder` bar (true occluders in the
        // corpus and telemetry read ~0.10+).
        #expect(gate.verdict(feat(tex: 0.12, warm: -0.05, sky: 0.40)) == .notSky)
    }

    @Test func cloudUnderBracketIsNotAnOccluder() {
        // The 2026-07-20 GA-moderation retune: 30 days of enforcing
        // telemetry put the FALSE occluded flags (70% of answered flags
        // overridden with Keep) at texture 0.02–0.09, cool, with sky in
        // frame — cloud/haze under the bracket, not a building. Between
        // `texSmooth` and `texOccluder` the verdict is uncertain (allow).
        #expect(gate.verdict(feat(tex: 0.02, warm: -0.13, sky: 0.63)) == .uncertain)
        #expect(gate.verdict(feat(tex: 0.05, warm: -0.05, sky: 0.40)) == .uncertain)
        #expect(gate.verdict(feat(tex: 0.09, warm: -0.15, sky: 0.60)) == .uncertain)
    }

    @Test func warmLitPatchIsOccluded() {
        // Warm-lit windows / sodium-lit facade → block via warmth even when
        // only moderately textured (John's E175: warm brick).
        #expect(gate.verdict(feat(tex: 0.02, warm: 0.12, lum: 0.40)) == .notSky)
    }

    @Test func darkNeutralIsNeverReadWarm() {
        // Below the colour-trust luminance, warmth is ignored → a dark smooth
        // patch stays sky even with a noisy warm reading.
        #expect(gate.verdict(feat(tex: 0.005, warm: 0.20, lum: 0.05)) == .sky)
    }

    @Test func goldenHourSkyIsNotReadAsWarmOccluder() {
        // 2026-07-04 calibration + 2026-07-20 moderation: outdoor warm light
        // reads 0.045–0.096 (golden hour through warm evening scenes) and
        // must stay sky — the telemetry put real warm-lit occluders at
        // 0.11+. Strongly-warm lit structure (≥ 0.10) still blocks — see
        // warmLitPatchIsOccluded.
        #expect(gate.verdict(feat(tex: 0.006, warm: 0.055, lum: 0.70)) == .sky)
        #expect(gate.verdict(feat(tex: 0.006, warm: 0.08, lum: 0.70)) == .sky)
        #expect(gate.verdict(feat(tex: 0.006, warm: 0.12, lum: 0.70)) == .notSky)
    }

    @Test func nightTexturedPatchFailsOpen() {
        // Near-dark patch: the plane's OWN lights (bright dots on black,
        // centered in the patch) and sensor noise read as texture — a night
        // catch must not block itself. Shadow telemetry showed exactly this:
        // lum ≈ 0.05, textured, sky_fraction ≈ 0.8 → was a would-block.
        #expect(gate.verdict(feat(tex: 0.034, warm: 0.28, lum: 0.06, sky: 0.86)) == .uncertain)
    }

    @Test func texturedButNoSkyAvailableFailsOpen() {
        // Featureless / wall-filling frame: textured patch but no sky reference
        // to contrast against → uncertain (allow). Doctrine: fail open.
        #expect(gate.verdict(feat(tex: 0.05, warm: -0.05, sky: 0.10)) == .uncertain)
    }

    // MARK: - Patch sampling (screen → tile)

    @Test func patchSamplesTheTileUnderTheBracket() {
        // 4×4 grid: left half textured (building), right half smooth (sky).
        // screenSize == bufferSize so the AspectFill mapping is identity.
        let g = 4
        var tex = [Double](repeating: 0, count: g * g)
        let warm = [Double](repeating: -0.30, count: g * g)
        let lum = [Double](repeating: 0.60, count: g * g)
        for y in 0..<g { for x in 0..<g { tex[y * g + x] = x < 2 ? 0.15 : 0.001 } }
        let grid = LocalSkyGrid(grid: g, lum: lum, warmth: warm, texture: tex,
                                bufferSize: CGSize(width: 400, height: 400))
        let size = CGSize(width: 400, height: 400)

        // Bracket on the left (textured) half → block.
        let left = grid.features(atScreenPoint: CGPoint(x: 50, y: 200), screenSize: size)
        #expect(gate.verdict(left) == .notSky)

        // Bracket on the right (smooth) half → sky.
        let right = grid.features(atScreenPoint: CGPoint(x: 350, y: 200), screenSize: size)
        #expect(gate.verdict(right) == .sky)

        // Half the tiles are smooth sky → sky-fraction guard is satisfied.
        #expect(grid.skyFraction() == 0.5)
    }

    @Test func bracketOffScreenEdgeClampsIntoTheGrid() {
        // A bracket mapped outside the buffer clamps to the nearest tile
        // rather than crashing.
        let g = 4
        let tex = [Double](repeating: 0.001, count: g * g)
        let grid = LocalSkyGrid(grid: g, lum: [Double](repeating: 0.6, count: g * g),
                                warmth: [Double](repeating: -0.3, count: g * g),
                                texture: tex, bufferSize: CGSize(width: 400, height: 400))
        let f = grid.features(atScreenPoint: CGPoint(x: -200, y: -200),
                              screenSize: CGSize(width: 400, height: 400))
        #expect(gate.verdict(f) == .sky)
    }
}
