//
//  LaunchTiming.swift
//  Tailspot
//
//  How long a cold launch takes to reach the camera, measured on the
//  device and reported once per process as `launch_timing` (plus a log
//  line). It exists because launch cost grows with the Hangar and the
//  biggest Hangars belong to testers, not to the Simulator: the event
//  carries the catch count, so "is launch slow for big collections?" is a
//  PostHog query instead of a guess.
//
//  Two spans, both from the start of `TailspotApp.init`:
//   • `init_ms`: the App initializer (store open, SDK setup).
//   • `camera_ms`: until the camera screen's first task runs, which is
//     right after its first frame.
//

import Foundation
import os

@MainActor
enum LaunchTiming {
    private static var started: ContinuousClock.Instant?
    private static var initMs: Int?
    private static var reported = false

    /// Onboarding is on screen: the time to the camera is then the time the
    /// user spent reading, not a launch time, so this launch reports nothing.
    static func onboardingShown() { reported = true }

    static func appInitBegan() { started = ContinuousClock.now }

    static func appInitEnded() {
        guard let started else { return }
        initMs = milliseconds(since: started)
    }

    /// Call from the camera screen's first task. Later calls do nothing.
    static func cameraAppeared(catchCount: Int) {
        guard !reported, let started else { return }
        reported = true
        let cameraMs = milliseconds(since: started)
        Log.metrics.notice("Launch: init \(initMs ?? -1, privacy: .public) ms, camera \(cameraMs, privacy: .public) ms, \(catchCount, privacy: .public) catches")
        Analytics.capture("launch_timing", [
            "init_ms": .int(initMs ?? -1),
            "camera_ms": .int(cameraMs),
            "catch_count": .int(catchCount),
        ])
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        return Int(d.components.seconds) * 1000 + Int(d.components.attoseconds / 1_000_000_000_000_000)
    }
}
