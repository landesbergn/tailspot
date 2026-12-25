//
//  DetectorLoadOffMainTests.swift
//  TailspotTests
//
//  The detector model load must never run on the thread that builds the
//  camera screen. On 1.3.1 (build 138) it did, and iOS killed a launch on a
//  phone where the load took too long (scene-create watchdog, main thread in
//  `AirplaneDetector.init()`).
//

import Foundation
import os
import Testing
@testable import Tailspot

@Suite("Detector load stays off the main thread")
@MainActor
struct DetectorLoadOffMainTests {

    /// Records, for each time the pipeline asks for the detector, whether
    /// the request came on the main thread. Returns nil, so no model loads.
    private func recordingSource(
        _ calls: OSAllocatedUnfairLock<[Bool]>
    ) -> @Sendable () -> AirplaneDetector? {
        {
            calls.withLock { $0.append(Thread.isMainThread) }
            return nil
        }
    }

    @Test func warmUpAsksForTheDetectorOffTheMainThread() async {
        let calls = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let pipeline = VisualConfirmationPipeline(detector: recordingSource(calls))

        for _ in 0..<200 where calls.withLock({ $0.isEmpty }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let seen = calls.withLock { $0 }
        #expect(seen == [false], "one warm-up request, not on the main thread")
        withExtendedLifetime(pipeline) {}
    }

    @Test func buildingThePipelineWithoutWarmUpNeverAsksForTheDetector() async {
        let calls = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let pipeline = VisualConfirmationPipeline(detector: recordingSource(calls),
                                                  warmUp: false)

        try? await Task.sleep(for: .milliseconds(100))
        #expect(calls.withLock { $0 }.isEmpty)
        withExtendedLifetime(pipeline) {}
    }
}
