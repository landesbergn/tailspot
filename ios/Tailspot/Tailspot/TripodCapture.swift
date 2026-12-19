//
//  TripodCapture.swift
//  Tailspot
//
//  Tripod mode for the aim eval. DEBUG ONLY: the whole file compiles out
//  of Release, so only a build deployed from Xcode / `bin/deploy` can run
//  it (Noah's own phone). Nothing is uploaded; `bin/aim-pull` copies the
//  files off the phone.
//
//  While the wrench switch is on, the phone stays awake and every few
//  seconds this runs the plane detector over the WHOLE camera frame (the
//  app itself only looks near a predicted plane at catch time) and writes
//  one TripodFrame: the pose, every plane in data, every detection. A
//  small crop of each detection is saved beside it so a person can check
//  what the detector locked onto. See AimTripod.swift for the scoring.
//

#if DEBUG

import Combine
import CoreImage
import CoreVideo
import Foundation
import UIKit
import os

@MainActor
final class TripodCapture: ObservableObject {

    /// What the capture loop needs from the live app at one instant.
    struct Snapshot: Sendable {
        var pose: AimSample.Pose
        var view: AimSample.View
        var planes: [AimSample.Plane]
    }

    @Published private(set) var isRunning = false
    @Published private(set) var frameCount = 0
    @Published private(set) var detectionCount = 0

    /// Seconds between frames. Each frame is about eight detector passes.
    static let interval: Duration = .seconds(3)

    private var task: Task<Void, Never>?

    func start(
        pipeline: VisualConfirmationPipeline,
        snapshot: @escaping @MainActor () -> Snapshot?
    ) {
        guard !isRunning, let directory = AimLog.directory() else { return }
        let session = Self.sessionName(for: Date())
        guard let worker = TripodWorker(directory: directory, session: session) else {
            Log.ui.error("Tripod capture: detector unavailable")
            return
        }
        isRunning = true
        frameCount = 0
        detectionCount = 0
        UIApplication.shared.isIdleTimerDisabled = true
        Log.ui.notice("Tripod capture started: \(session, privacy: .public)")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        task = Task { [weak self] in
            var index = 0
            while !Task.isCancelled {
                // Backgrounded or behind a sheet the pose and camera are
                // stopped; skip rather than log a stale frame.
                if UIApplication.shared.applicationState == .active, let snap = snapshot() {
                    let now = Date()
                    let frameIndex = index
                    let found = await Task.detached(priority: .utility) {
                        pipeline.withLatestFrame { buffer in
                            worker.process(buffer, index: frameIndex, at: now,
                                           snapshot: snap, appVersion: version)
                        }
                    }.value
                    if let found = found ?? nil, let self {
                        index += 1
                        self.frameCount = index
                        self.detectionCount += found
                    }
                }
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        task?.cancel()
        task = nil
        isRunning = false
        UIApplication.shared.isIdleTimerDisabled = false
        Log.ui.notice("Tripod capture stopped after \(self.frameCount, privacy: .public) frames")
    }

    nonisolated static func sessionName(for date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }
}

// MARK: - Whole-frame detection

nonisolated enum TripodTiling {
    /// Square tiles of `side` that cover `size` with at least `overlap`
    /// between neighbours, so a plane on a seam is whole in one of them.
    static func tiles(covering size: CGSize, side: CGFloat = 640, overlap: CGFloat = 96) -> [CGRect] {
        let s = min(side, min(size.width, size.height))
        guard s > 0 else { return [] }
        func starts(_ length: CGFloat) -> [CGFloat] {
            guard length > s else { return [0] }
            let n = Int(((length - overlap) / (s - overlap)).rounded(.up))
            let step = (length - s) / CGFloat(max(n - 1, 1))
            return (0..<max(n, 2)).map { (CGFloat($0) * step).rounded() }
        }
        var out: [CGRect] = []
        for y in starts(size.height) {
            for x in starts(size.width) {
                out.append(CGRect(x: x, y: y, width: s, height: s))
            }
        }
        return out
    }

    /// Drop a detection whose centre sits inside a stronger one's box: the
    /// same plane seen in two overlapping tiles.
    static func merged(_ detections: [Detection]) -> [Detection] {
        var kept: [Detection] = []
        for d in detections.sorted(by: { $0.confidence > $1.confidence }) {
            let centre = CGPoint(x: d.rect.midX, y: d.rect.midY)
            if !kept.contains(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(centre) }) {
                kept.append(d)
            }
        }
        return kept
    }
}

/// Runs on a detached task: detection, crop saving and the JSONL append.
/// One frame at a time (the capture loop awaits each), so the file handle
/// needs no lock.
private nonisolated final class TripodWorker: @unchecked Sendable {
    private let detector: AirplaneDetector
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let session: String
    private let logURL: URL
    private let cropDirectory: URL

    /// A whole downscaled frame is saved this often, for context.
    private static let contextEvery = 20
    /// At most this many crops per frame; a flock of birds is not data.
    private static let maxCrops = 8

    init?(directory: URL, session: String) {
        guard let detector = AirplaneDetector() else { return nil }
        self.detector = detector
        self.session = session
        self.logURL = directory.appendingPathComponent("tripod-\(session).jsonl")
        self.cropDirectory = directory.appendingPathComponent("tripod-\(session)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: cropDirectory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
    }

    /// The last frame logged. A paused camera keeps handing back the same
    /// buffer, and logging it again would pair old pixels with new plane
    /// positions.
    private var lastBuffer: CVPixelBuffer?

    /// Returns the number of detections logged, or nil when the camera
    /// has produced no new frame since the last call.
    func process(
        _ buffer: CVPixelBuffer, index: Int, at now: Date,
        snapshot: TripodCapture.Snapshot, appVersion: String?
    ) -> Int? {
        guard buffer !== lastBuffer else { return nil }
        lastBuffer = buffer
        let bufferSize = CGSize(width: CVPixelBufferGetWidth(buffer),
                                height: CVPixelBufferGetHeight(buffer))
        let screenSize = CGSize(width: snapshot.view.screenWidth, height: snapshot.view.screenHeight)
        let transform = AspectFillTransform(screenSize: screenSize, photoSize: bufferSize)
        var raw: [Detection] = []
        for tile in TripodTiling.tiles(covering: bufferSize) {
            raw += detector.detect(in: buffer, cropRect: tile)
        }
        let found = TripodTiling.merged(raw)
        let image = CIImage(cvPixelBuffer: buffer)

        var logged: [TripodFrame.Detection] = []
        for (i, d) in found.enumerated() {
            let centre = transform.screenPoint(
                fromPhotoPoint: CGPoint(x: d.rect.midX, y: d.rect.midY)
            )
            var crop: String?
            if i < Self.maxCrops {
                let name = String(format: "f%05d-d%d.jpg", index, i)
                let side = max(96, max(d.rect.width, d.rect.height) * 3)
                let rect = AirplaneDetector.cropRect(
                    center: CGPoint(x: d.rect.midX, y: d.rect.midY), side: side, in: bufferSize
                )
                if save(image, rect: rect, bufferHeight: bufferSize.height, scale: 1, as: name) {
                    crop = name
                }
            }
            logged.append(.init(
                x: Double(centre.x), y: Double(centre.y),
                width: Double(d.rect.width * transform.scale),
                height: Double(d.rect.height * transform.scale),
                confidence: Double(d.confidence), crop: crop
            ))
        }
        if index % Self.contextEvery == 0 {
            _ = save(image, rect: CGRect(origin: .zero, size: bufferSize),
                     bufferHeight: bufferSize.height, scale: 540 / bufferSize.width,
                     as: String(format: "f%05d-frame.jpg", index))
        }

        let frame = TripodFrame(
            session: session, timestamp: now, pose: snapshot.pose, view: snapshot.view,
            planes: snapshot.planes, detections: logged, appVersion: appVersion
        )
        do {
            let line = try AimJSONL.line(encoding: frame)
            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try line.write(to: logURL, options: .atomic)
            }
        } catch {
            Log.ui.error("Tripod capture write failed: \(error.localizedDescription, privacy: .public)")
        }
        return logged.count
    }

    /// `rect` is top-left-origin buffer pixels.
    private func save(
        _ image: CIImage, rect: CGRect, bufferHeight: CGFloat, scale: CGFloat, as name: String
    ) -> Bool {
        let ciRect = CGRect(x: rect.minX, y: bufferHeight - rect.maxY,
                            width: rect.width, height: rect.height)
        var out = image.cropped(to: ciRect)
        if scale != 1 { out = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = ciContext.jpegRepresentation(of: out, colorSpace: space)
        else { return false }
        return (try? data.write(to: cropDirectory.appendingPathComponent(name))) != nil
    }
}

#endif
