//
//  HeadingFusion.swift
//  Tailspot
//
//  A smooth, low-lag camera heading: the gyro carries the heading between
//  compass readings, and the compass keeps the gyro from drifting.
//
//  Why. The overlay took its heading straight from `CLHeading`, which
//  iOS delivers only when the heading has moved a whole degree (the
//  default `headingFilter`). Elevation came from 30 Hz gravity, so labels
//  glided up and down but moved sideways in 1° steps: about 7 pt at 1x and
//  35 pt at 5x. The compass also trails a moving phone, so the press
//  snapshot of a plane being followed was taken with a stale heading.
//
//  How. Each CoreMotion sample adds the turn of the camera's bore-sight
//  about the vertical (`headingRateDegPerSec`) to a running gyro yaw. Each compass reading pulls
//  the offset between that yaw and true north toward what the compass
//  says, slowly (`correctionSeconds`), or at once when they disagree by
//  more than `snapDeg` (first fix, a recalibration, a magnetic-to-true
//  switch). In the long run the heading IS the compass; over a second it
//  is the gyro. `LocationManager` hands over every compass reading (no
//  1° filter), so a phone held still keeps being corrected too.
//
//  It also keeps a few seconds of history, so the pose at the instant a
//  photo was exposed can be looked up afterwards (`pose(at:)`): the hand
//  moves between the press and the exposure, and the bracket belongs
//  where the camera was pointing when the picture was taken.
//
//  Pure and nonisolated: every rule is unit-tested with synthetic samples.
//  `MotionManager` owns the one live instance and feeds it on the main
//  thread.
//

import Foundation

nonisolated struct HeadingFusion: Sendable {

    /// A camera pose: where the rear camera pointed.
    struct Pose: Equatable, Sendable {
        var headingDeg: Double          // 0..<360, true north
        var cameraElevationDeg: Double  // above the horizon
        var rollDeg: Double             // about the bore-sight
    }

    /// How fast the compass corrects the gyro: after this long, about 63%
    /// of a disagreement is gone. Long enough to ride out compass jitter
    /// and its lag behind a pan, short enough that a real compass change
    /// (walking past a car) is followed within a couple of seconds.
    static let correctionSeconds: TimeInterval = 0.7
    /// A disagreement this large is not drift: take the compass at once.
    static let snapDeg: Double = 20
    /// ...unless the phone is turning faster than this. The compass
    /// trails a fast pan by a quarter second or so, which at 80°/s is a
    /// 20° gap all by itself; snapping to it would yank the labels
    /// backwards in the middle of following a plane. During a fast turn a
    /// large gap is corrected gradually like a small one, and the snap
    /// happens once the phone slows if the gap is still there.
    static let maxSnapTurnRateDegPerSec: Double = 25
    /// While turning that fast, a compass reading counts for this share
    /// of its usual weight: the compass is at its least trustworthy then
    /// (it trails), and the gyro is good for the second or two a pan
    /// lasts. At full weight a pan dragged the heading halfway back to
    /// the trailing compass within half a second.
    static let fastTurnGainScale: Double = 0.2
    /// A gap this long between motion samples (app in the background,
    /// updates stopped) means the gyro yaw missed some turning: the next
    /// compass reading is taken whole.
    static let maxMotionGapSeconds: TimeInterval = 0.5
    /// How much history `pose(at:)` can reach back.
    static let historySeconds: TimeInterval = 5
    /// `pose(at:)` answers for times this far outside the history (the
    /// newest sample is always a few milliseconds old).
    static let lookupSlackSeconds: TimeInterval = 0.1
    /// The smallest share of a disagreement one compass reading removes,
    /// so a fast stream of readings still converges.
    static let minCorrectionGain: Double = 0.05

    private struct Entry: Sendable {
        var t: TimeInterval
        var yawDeg: Double     // integrated gyro yaw, unwrapped, arbitrary zero
        var gx: Double, gy: Double, gz: Double
    }

    private var history: [Entry] = []
    private var lastRateDegPerSec: Double = 0
    /// True-north heading = gyro yaw + this.
    private var offsetDeg: Double = 0
    private var synced = false
    private var lastCompassT: TimeInterval?

    /// The fused heading now, 0..<360; nil until both a motion sample and
    /// a compass reading have arrived.
    var headingDeg: Double? {
        guard synced, let last = history.last else { return nil }
        return Self.wrap360(last.yawDeg + offsetDeg)
    }

    /// One CoreMotion sample: `t` is `CMDeviceMotion.timestamp` (seconds
    /// since boot), the rotation rate is rad/s about the device axes, and
    /// gravity is the device-frame gravity vector (any magnitude).
    mutating func addMotion(
        t: TimeInterval,
        rotationX: Double, rotationY: Double, rotationZ: Double,
        gravityX: Double, gravityY: Double, gravityZ: Double
    ) {
        let rate = Self.headingRateDegPerSec(
            rotationX: rotationX, rotationY: rotationY, rotationZ: rotationZ,
            gravityX: gravityX, gravityY: gravityY, gravityZ: gravityZ)
        var yaw = history.last?.yawDeg ?? 0
        if let last = history.last {
            let dt = t - last.t
            guard dt > 0 else { return }   // out-of-order or repeated sample
            if dt > Self.maxMotionGapSeconds {
                // Turning during the gap went unseen.
                synced = false
                history.removeAll(keepingCapacity: true)
            } else {
                yaw += (rate + lastRateDegPerSec) / 2 * dt   // trapezoid
            }
        }
        lastRateDegPerSec = rate
        history.append(Entry(t: t, yawDeg: yaw, gx: gravityX, gy: gravityY, gz: gravityZ))
        if let first = history.first, t - first.t > Self.historySeconds * 1.5 {
            history.removeAll { t - $0.t > Self.historySeconds }
        }
    }

    /// How fast the camera's heading is changing, degrees a second.
    ///
    /// Heading rises clockwise seen from above, which is a right-handed
    /// turn about the DOWN axis, so the plain answer is the rotation's
    /// component along gravity (`w·d`). That is exact for a pan, but it
    /// also counts part of a ROLL about the bore-sight when the camera
    /// points up (sin(elevation) of it), and a roll does not move where
    /// the camera points. The projection treats heading as the
    /// bore-sight's azimuth, so that is what is integrated:
    /// `[w·d + (w·b)·sin e] / cos² e`, with `b` the bore-sight (the
    /// device's -z) and `e` the camera elevation. Near the zenith the
    /// bore-sight has no azimuth (the divisor goes to zero), so past
    /// `maxBoresightElevationSin` the plain form is used.
    static func headingRateDegPerSec(
        rotationX: Double, rotationY: Double, rotationZ: Double,
        gravityX: Double, gravityY: Double, gravityZ: Double
    ) -> Double {
        let mag = (gravityX * gravityX + gravityY * gravityY + gravityZ * gravityZ).squareRoot()
        guard mag > 0 else { return 0 }
        let aboutDown = (rotationX * gravityX + rotationY * gravityY + rotationZ * gravityZ) / mag
        let sinE = max(-1, min(1, gravityZ / mag))       // camera elevation
        guard abs(sinE) <= maxBoresightElevationSin else { return aboutDown * 180 / .pi }
        let aboutBoresight = -rotationZ
        return (aboutDown + aboutBoresight * sinE) / (1 - sinE * sinE) * 180 / .pi
    }

    /// sin(70°): steeper than this the plain about-vertical rate is used.
    static let maxBoresightElevationSin: Double = 0.9397

    /// One compass reading (true heading, degrees), at `t` seconds since
    /// boot.
    mutating func addCompass(headingDeg: Double, t: TimeInterval) {
        guard let last = history.last, headingDeg.isFinite else { return }
        let error = Self.wrap180(headingDeg - (last.yawDeg + offsetDeg))
        let turningFast = abs(lastRateDegPerSec) > Self.maxSnapTurnRateDegPerSec
        if !synced || (abs(error) > Self.snapDeg && !turningFast) {
            offsetDeg += error
            synced = true
        } else {
            let dt = max(0, t - (lastCompassT ?? t))
            var gain = max(Self.minCorrectionGain, 1 - exp(-dt / Self.correctionSeconds))
            if turningFast { gain *= Self.fastTurnGainScale }
            offsetDeg += gain * error
        }
        offsetDeg = Self.wrap180(offsetDeg)
        lastCompassT = t
    }

    /// The camera pose at `t` (seconds since boot), interpolated from the
    /// history. nil when there is no fused heading yet or `t` is outside
    /// what the history covers: the caller keeps the pose it already has.
    func pose(at t: TimeInterval) -> Pose? {
        guard synced, let first = history.first, let last = history.last,
              t >= first.t - Self.lookupSlackSeconds,
              t <= last.t + Self.lookupSlackSeconds else { return nil }
        let entry: Entry
        if t <= first.t {
            entry = first
        } else if t >= last.t {
            entry = last
        } else {
            // Newest samples are the ones asked about: scan from the end.
            var hi = history.count - 1
            while hi > 0, history[hi - 1].t > t { hi -= 1 }
            let a = history[hi - 1], b = history[hi]
            let f = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
            entry = Entry(
                t: t,
                yawDeg: a.yawDeg + (b.yawDeg - a.yawDeg) * f,
                gx: a.gx + (b.gx - a.gx) * f,
                gy: a.gy + (b.gy - a.gy) * f,
                gz: a.gz + (b.gz - a.gz) * f
            )
        }
        return Pose(
            headingDeg: Self.wrap360(entry.yawDeg + offsetDeg),
            cameraElevationDeg: MotionManager.cameraElevationDeg(
                gravityX: entry.gx, gravityY: entry.gy, gravityZ: entry.gz),
            rollDeg: Geo.rollDeg(gravityX: entry.gx, gravityY: entry.gy, gravityZ: entry.gz)
        )
    }

    /// Forget everything (motion updates stopped).
    mutating func reset() {
        history.removeAll(keepingCapacity: true)
        lastRateDegPerSec = 0
        synced = false
        lastCompassT = nil
    }

    /// Wrap to -180..<180.
    static func wrap180(_ deg: Double) -> Double {
        var d = deg.truncatingRemainder(dividingBy: 360)
        if d >= 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    /// Wrap to 0..<360.
    static func wrap360(_ deg: Double) -> Double {
        let d = deg.truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }
}
