//
//  VisualConfirmationPipeline.swift
//  Tailspot
//
//  Glue between the camera frame tap, the CoreML detector, and the AR
//  overlay (SWIFT-DESIGN.md). Per detector frame:
//
//    camera queue ──ingestFrame──▶ busy-skip ──▶ detection queue:
//        read the current target (icao + predicted SCREEN point),
//        map screen → buffer pixels (AspectFillTransform),
//        crop 640px native around the prediction, run the detector,
//        map hits back to screen space,
//    ──▶ MainActor: VisualFixTracker.ingest → published `fixes`.
//
//  The render loop (30 Hz TimelineView) reads `fixes` and draws the
//  bracket at the corrected position when a live fix exists. Scope for
//  the spike: ONE tracked aircraft per frame — the lock-engine target or
//  the tap-pinned plane (SWIFT-DESIGN.md defers multi-crop scheduling).
//
//  While a replay recording is active, the pipeline also saves the crop
//  JPEG + a JSONL sidecar (timestamp, icao, predicted point, crop rect,
//  detections) at ~1 Hz to Documents/replays/frames/ — the offline
//  ground-truth for the go/no-go gate, deliberately OUTSIDE the stable
//  ReplayEvent format (frames can be re-scored by future detectors).
//

import Combine     // @Published/ObservableObject without import SwiftUI
import CoreImage
import CoreVideo
import Foundation
import UIKit       // UIImage for the reveal shell's freeze-frame
import QuartzCore
import os

@MainActor
final class VisualConfirmationPipeline: ObservableObject {

    /// Live corrected positions keyed by icao24. Published on main so the
    /// TimelineView body can read it like any other observable state.
    @Published private(set) var fixes: [String: VisualFix] = [:]

    /// Kill switch. Ships ON by default (2026-06-26 go-live — previously
    /// Release-OFF pending a formal field gate; enabled to learn from real
    /// users instead, since worst case it no-ops to the geometric prediction).
    /// It gates the live pre-press tracking (legacy catch mode) and the
    /// `visual_confirm_enabled` telemetry property — the catch-time snap runs
    /// regardless. Wrench row: "Live plane tracking" (removed 2026-09-05,
    /// back 2026-10-25 when the flag made legacy the default again, removed
    /// again 2026-12-25 — see `RetiredDebugSwitches`).
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? Self.defaultEnabled }
        set {
            objectWillChange.send()   // not @Published (UserDefaults-backed)
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            enabledSnapshot.withLock { $0 = newValue }
            if !newValue { fixes = [:] }
        }
    }
    nonisolated static let enabledKey = "tailspot.debug.visualConfirm"
    private static let defaultEnabled = true

    /// L2 localized sky gate ENFORCEMENT. Ships ON since 2026-07-04: the
    /// shadow telemetry confirmed the texture dial transfers on-device (sky
    /// ≤ 0.0116 vs the 0.014 threshold) and the two real false-block classes
    /// it surfaced (night patches, golden-hour warmth) are guarded in
    /// `LocalSkyGate.verdict`. The verdict is shadow telemetry only; the debug
    /// toggle still controls whether it joins the combined suspicion event.
    /// There is no user-facing control by design.
    var localGateEnforcing: Bool {
        get { UserDefaults.standard.object(forKey: Self.localGateKey) as? Bool ?? true }
        set {
            objectWillChange.send()   // not @Published (UserDefaults-backed)
            UserDefaults.standard.set(newValue, forKey: Self.localGateKey)
        }
    }
    static let localGateKey = "tailspot.debug.localGateEnforcing"

    /// L4 detector soft-gate ENFORCEMENT. Ships in SHADOW (default OFF, the
    /// same rollout the L2 gate used): `catch_detector_gate` telemetry fires
    /// for every searched plane either way, but only enforcement adds
    /// `no_detection` to the combined shadow signal. Flip after the stream shows the in-envelope
    /// no-detection rate is a cheat signal, not a detector-recall artifact.
    /// Debug-overlay toggle; no user-facing control by design.
    var detectorGateEnforcing: Bool {
        get { UserDefaults.standard.object(forKey: Self.detectorGateKey) as? Bool ?? false }
        set {
            objectWillChange.send()   // not @Published (UserDefaults-backed)
            UserDefaults.standard.set(newValue, forKey: Self.detectorGateKey)
        }
    }
    static let detectorGateKey = "tailspot.debug.detectorGateEnforcing"

    /// What the detector should look for, refreshed every render frame.
    nonisolated struct Target: Sendable {
        let icao24: String
        let predictedScreen: CGPoint
        let screenSize: CGSize
    }

    /// Crop side in native buffer pixels (SWIFT-DESIGN.md: covers ±15° of
    /// compass error at 1× on the 4032-px-wide sensor's preview stream).
    nonisolated static let cropSidePixels: CGFloat = 640

    /// Where the detector comes from. Called only off the main thread (the
    /// warm-up task and the detection queue), because the first call loads
    /// the model and that can take seconds.
    nonisolated private let detectorSource: @Sendable () -> AirplaneDetector?
    private let detectionQueue = DispatchQueue(label: "tailspot.visualconfirm",
                                               qos: .userInitiated)
    /// Camera-queue-readable snapshot of the main-actor state the frame
    /// path needs. Tiny critical sections; written at 30 Hz, read at 8 Hz.
    private let targetSnapshot = OSAllocatedUnfairLock<Target?>(initialState: nil)
    private let enabledSnapshot: OSAllocatedUnfairLock<Bool>
    private let recordingSnapshot = OSAllocatedUnfairLock<Bool>(initialState: false)
    /// Drops frames while a detection is in flight rather than queueing
    /// them — stale frames are worse than skipped ones.
    private let busy = OSAllocatedUnfairLock<Bool>(initialState: false)
    /// Latest sky-scene features for the v1 authenticity gate. Written on
    /// the camera queue every frame (independent of the detector toggle),
    /// read at catch time. nil until the first frame arrives.
    private let skyFeaturesSnapshot = OSAllocatedUnfairLock<SkyFeatures?>(initialState: nil)
    /// Latest per-tile scene grid for the L2 localized sky gate. Written on the
    /// camera queue every frame (independent of the detector toggle), read at
    /// catch time to judge the patch under each target's bracket.
    private let localGridSnapshot = OSAllocatedUnfairLock<LocalSkyGrid?>(initialState: nil)
    /// Latest tapped camera frame, retained for the reveal shell's tap-time
    /// freeze-frame (capture-lag work, 2026-08-13). Exactly ONE pool buffer
    /// held at a time, replaced on every arrival — safe for AVCapture's
    /// buffer pool. CVPixelBuffer isn't Sendable; the box's
    /// `nonisolated(unsafe)` documents that the lock is the confinement and
    /// carries the `Sendable` conformance `withLock`'s return type requires.
    private struct FrameBox: Sendable {
        nonisolated(unsafe) var buffer: CVPixelBuffer?
    }
    private let latestFrameSnapshot = OSAllocatedUnfairLock<FrameBox>(initialState: FrameBox(buffer: nil))
    /// Shared context for the freeze-frame render. CIContext is documented
    /// thread-safe (and Sendable as of the iOS 26 SDK); creating one per
    /// conversion would dominate the cost.
    nonisolated private static let frameImageContext = CIContext()

    private var tracker = VisualFixTracker(gateRadius: 150)
    // `nonisolated`: CropFrameSaver is itself a nonisolated class (it uses
    // nonisolated(unsafe) state by design) and is called synchronously from the
    // background detection queue. Without this the property inherits the class's
    // @MainActor isolation and can't be touched from that Sendable closure.
    nonisolated private let frameSaver = CropFrameSaver()

    /// `ContentView` builds this while the camera screen is being created,
    /// so nothing here may load the model on the calling thread. Through
    /// 1.3.1 it did, and iOS killed a launch that took too long there.
    /// `warmUp` starts the load in the background instead, so the model is
    /// normally ready long before the first catch.
    init(detector: @escaping @Sendable () -> AirplaneDetector? = { AirplaneDetector.shared },
         warmUp: Bool = true) {
        self.detectorSource = detector
        let initial = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool
            ?? Self.defaultEnabled
        self.enabledSnapshot = OSAllocatedUnfairLock(initialState: initial)
        if warmUp {
            Task.detached(priority: .userInitiated) { _ = detector() }
        }
    }

    /// Snapshot of the most recent frame's sky features (v1 authenticity
    /// gate). nil before the first frame arrives.
    nonisolated var latestSkyFeatures: SkyFeatures? { skyFeaturesSnapshot.withLock { $0 } }

    /// Snapshot of the most recent frame's per-tile grid (L2 localized gate).
    /// nil before the first frame arrives.
    nonisolated var latestLocalGrid: LocalSkyGrid? { localGridSnapshot.withLock { $0 } }

    /// Called from the render loop every frame with the single plane worth
    /// confirming (lock target or pin), or nil when there isn't one.
    ///
    /// `nonisolated` + lock-only on purpose: this runs INSIDE the SwiftUI
    /// body evaluation (the TimelineView frame), where mutating @Published
    /// state would be a publish-during-view-update violation. Stale-state
    /// pruning happens on the next detector ingest instead (a main-actor
    /// hop that is always outside body evaluation).
    nonisolated func updateTarget(_ target: Target?) {
        targetSnapshot.withLock { $0 = target }
    }

    /// Mirror of ReplayRecorder.isRecording, pushed in by ContentView so
    /// the frame path can check it without touching main-actor state.
    func setRecording(_ recording: Bool) {
        recordingSnapshot.withLock { $0 = recording }
    }

    /// The most recent tapped camera frame as a display image — the reveal
    /// shell's freeze-frame. Called once per catch tap, OFF main (a ~1080p
    /// BGRA → CGImage render). Buffers arrive portrait (the video connection
    /// rotates 90° — CameraPreview), so no orientation fix-up. nil before
    /// the first frame (camera denied / session not yet running).
    nonisolated func latestFrameImage() -> UIImage? {
        // Return the whole box: FrameBox is the Sendable carrier — returning
        // the bare CVPixelBuffer would trip its unavailable Sendable conformance.
        guard let buffer = latestFrameSnapshot.withLock({ $0 }).buffer else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let cg = Self.frameImageContext.createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    #if DEBUG
    /// Tripod mode (TripodCapture.swift): run `body` on the most recent
    /// camera frame, off main. Nil before the first frame.
    nonisolated func withLatestFrame<T>(_ body: (CVPixelBuffer) -> T) -> T? {
        guard let buffer = latestFrameSnapshot.withLock({ $0 }).buffer else { return nil }
        return body(buffer)
    }
    #endif

    /// Frame entry point — runs on the camera's video queue (~8 fps).
    nonisolated func ingestFrame(_ pixelBuffer: CVPixelBuffer) {
        // Freeze-frame retention — before every gate, so the catch tap has
        // a frame even with the detector off or no lock target.
        do {
            nonisolated(unsafe) let frame = pixelBuffer
            latestFrameSnapshot.withLock { $0.buffer = frame }
        }
        // v1 authenticity gate: compute sky features on EVERY frame,
        // independent of the visual-confirm detector toggle and of having
        // a lock target. Cheap (12×12 sample lattice); stored for a read
        // at catch time.
        if let sky = SkyFeatures.extract(from: pixelBuffer) {
            skyFeaturesSnapshot.withLock { $0 = sky }
        }
        // L2 localized gate grid — also every frame, also toggle-independent.
        if let grid = LocalSkyGrid.extract(from: pixelBuffer) {
            localGridSnapshot.withLock { $0 = grid }
        }
        guard enabledSnapshot.withLock({ $0 }),
              let target = targetSnapshot.withLock({ $0 })
        else { return }
        // Busy-skip: at most one detection in flight.
        let wasBusy = busy.withLock { b -> Bool in
            if b { return true }
            b = true
            return false
        }
        guard !wasBusy else { return }

        let recording = recordingSnapshot.withLock { $0 }
        // CVPixelBuffer isn't Sendable, but a CoreVideo buffer is safe to hand
        // to a single serial queue. `nonisolated(unsafe)` opts this one capture
        // out of the Swift 6 data-race check for the @Sendable closure below.
        nonisolated(unsafe) let frame = pixelBuffer
        detectionQueue.async { [weak self] in
            defer { self?.busy.withLock { $0 = false } }
            // Resolved here, on the detection queue: if the model is still
            // loading this waits for it, and `busy` drops the frames that
            // arrive meanwhile.
            guard let self, let detector = self.detectorSource() else { return }

            let bufferSize = CGSize(width: CVPixelBufferGetWidth(frame),
                                    height: CVPixelBufferGetHeight(frame))
            let transform = AspectFillTransform(screenSize: target.screenSize,
                                                photoSize: bufferSize)
            let predictedBuffer = transform.photoPoint(fromScreenPoint: target.predictedScreen)
            let crop = AirplaneDetector.cropRect(center: predictedBuffer,
                                                 side: Self.cropSidePixels,
                                                 in: bufferSize)

            let detections = detector.detect(in: frame, cropRect: crop)

            // Buffer-space → screen-space for the tracker/overlay.
            let screenDetections = detections.map {
                Detection(
                    rect: CGRect(
                        origin: transform.screenPoint(fromPhotoPoint: $0.rect.origin),
                        size: CGSize(width: $0.rect.width * transform.scale,
                                     height: $0.rect.height * transform.scale)
                    ),
                    confidence: $0.confidence
                )
            }
            // Gate = the crop's half-side in screen points, so "inside the
            // searched area" and "acceptable" are the same circle.
            let gate = Self.cropSidePixels / 2 * transform.scale

            if recording {
                self.frameSaver.saveIfDue(pixelBuffer: frame, crop: crop,
                                          target: target, detections: detections)
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                // Prune state for planes that are no longer the target
                // (deferred from updateTarget — see its doc comment).
                self.tracker.retain(only: [target.icao24])
                self.tracker.gateRadius = gate
                let fix = self.tracker.ingest(icao24: target.icao24,
                                              detections: screenDetections,
                                              predicted: target.predictedScreen)
                var next: [String: VisualFix] = [:]
                if let fix { next[target.icao24] = fix }
                if next != self.fixes { self.fixes = next }
            }
        }
    }
}

// MARK: - Ground-truth frame saver

/// Writes the detector's crop (as JPEG) + a JSONL sidecar line at ~1 Hz
/// while a replay recording is active. Lives entirely on the detection
/// queue. Files land in Documents/replays/frames/ next to the replay
/// JSONLs; retrieve with the same devicectl copy incantation.
private final nonisolated class CropFrameSaver {
    private static let interval: CFTimeInterval = 1.0

    nonisolated(unsafe) private var lastSave: CFTimeInterval = 0
    nonisolated(unsafe) private var sidecarHandle: FileHandle?
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let iso = ISO8601DateFormatter()

    func saveIfDue(pixelBuffer: CVPixelBuffer, crop: CGRect,
                   target: VisualConfirmationPipeline.Target,
                   detections: [Detection]) {
        let now = CACurrentMediaTime()
        guard now - lastSave >= Self.interval else { return }
        lastSave = now

        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("replays/frames", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let stamp = iso.string(from: Date()).replacingOccurrences(of: ":", with: "")
        let bufferH = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        let ciRect = CGRect(x: crop.minX, y: bufferH - crop.maxY,
                            width: crop.width, height: crop.height)
        let image = CIImage(cvPixelBuffer: pixelBuffer).cropped(to: ciRect)

        let jpegURL = dir.appendingPathComponent("crop-\(stamp)-\(target.icao24).jpg")
        if let data = ciContext.jpegRepresentation(
            of: image, colorSpace: CGColorSpaceCreateDeviceRGB(),
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8]
        ) {
            try? data.write(to: jpegURL)
        }

        let line: [String: Any] = [
            "ts": iso.string(from: Date()),
            "icao24": target.icao24,
            "predictedScreenX": target.predictedScreen.x,
            "predictedScreenY": target.predictedScreen.y,
            "screenW": target.screenSize.width,
            "screenH": target.screenSize.height,
            "cropX": crop.minX, "cropY": crop.minY, "cropSide": crop.width,
            "detections": detections.map {
                ["x": $0.rect.minX, "y": $0.rect.minY,
                 "w": $0.rect.width, "h": $0.rect.height,
                 "conf": Double($0.confidence)]
            },
            "file": jpegURL.lastPathComponent,
        ]
        if let json = try? JSONSerialization.data(withJSONObject: line),
           var text = String(data: json, encoding: .utf8) {
            text += "\n"
            let sidecar = dir.appendingPathComponent("frames.jsonl")
            if sidecarHandle == nil {
                if !FileManager.default.fileExists(atPath: sidecar.path) {
                    FileManager.default.createFile(atPath: sidecar.path, contents: nil)
                }
                sidecarHandle = try? FileHandle(forWritingTo: sidecar)
                _ = try? sidecarHandle?.seekToEnd()
            }
            sidecarHandle?.write(text.data(using: .utf8)!)
        }
    }
}
