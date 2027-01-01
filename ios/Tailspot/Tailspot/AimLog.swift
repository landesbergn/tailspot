//
//  AimLog.swift
//  Tailspot
//
//  Writes aim samples (see AimSample.swift) to
//  `Documents/aim/aim-<yyyy-MM-dd>.jsonl`, one JSON object per line.
//  DEBUG ONLY: the whole file compiles out of Release, so only a build
//  deployed from Xcode / `bin/deploy` ever records (Noah's own phone).
//  Nothing here is uploaded; `bin/aim-pull` copies the files off the phone.
//
//  Always on in a Debug build on a device, so a miss is captured without
//  remembering to start a recording first. The Simulator writes nothing
//  unless a test points `directoryOverride` at a temp folder.
//

#if DEBUG

import Foundation
import CoreGraphics
import os

@MainActor
enum AimLog {
    /// Tests set this to capture what would be written.
    static var directoryOverride: URL?

    /// Files older than this are deleted the first time the log is used in
    /// a launch. Samples are a few kB each, so this is housekeeping, not a
    /// storage limit.
    static let retentionDays = 90

    private static var pruned = false

    static func record(_ sample: AimSample) {
        guard let dir = directory() else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            pruneOnce(in: dir, now: sample.timestamp)
            let url = dir.appendingPathComponent(fileName(for: sample.timestamp))
            let line = try AimJSONL.line(for: sample)
            EvalTaps.aimLine(line)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try line.write(to: url, options: .atomic)
            }
        } catch {
            Log.ui.error("Aim log write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func fileName(for date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return "aim-\(f.string(from: date)).jsonl"
    }

    static func directory() -> URL? {
        if let directoryOverride { return directoryOverride }
        #if targetEnvironment(simulator)
        return nil
        #else
        return try? FileManager.default
            .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("aim", isDirectory: true)
        #endif
    }

    private static func pruneOnce(in dir: URL, now: Date) {
        guard !pruned else { return }
        pruned = true
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        // Day files, tripod session files and tripod crop folders alike.
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            if let modified, modified < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

// MARK: - Building samples from live state

extension AimSample.Plane {
    init(_ obs: ObservedAircraft, now: Date) {
        let tier: String
        switch obs.visibilityTier {
        case .full: tier = "full"
        case .faint: tier = "faint"
        case .hidden: tier = "hidden"
        }
        self.init(
            icao24: obs.aircraft.icao24,
            callsign: obs.aircraft.callsign,
            bearingDeg: obs.bearingDeg,
            elevationDeg: obs.elevationDeg,
            slantMeters: obs.slantDistanceMeters,
            tier: tier,
            grounded: obs.grounded,
            fixAgeSeconds: obs.aircraft.positionTimestamp.map { now.timeIntervalSince($0) }
        )
    }
}

extension AimSample {
    /// One sample for `subjectIcao` (nil for a tap that found nothing),
    /// with every other plane in front of the camera as context.
    static func make(
        kind: Kind,
        at now: Date,
        observed: [ObservedAircraft],
        subjectIcao: String?,
        pose: Pose,
        view: View,
        truth: CGPoint?,
        predicted: CGPoint?,
        outcome: String,
        catchMode: String?
    ) -> AimSample {
        let basis = Geo.cameraBasis(
            headingDeg: pose.headingDeg,
            cameraElevationDeg: pose.cameraElevationDeg,
            rollDeg: pose.rollDeg
        )
        var subject: Plane?
        var others: [Plane] = []
        for obs in observed {
            if obs.aircraft.icao24 == subjectIcao, subject == nil {
                subject = Plane(obs, now: now)
                continue
            }
            let v = Geo.cameraFrameVector(
                targetBearingDeg: obs.bearingDeg, targetElevationDeg: obs.elevationDeg, basis: basis
            )
            if v.z > 0 { others.append(Plane(obs, now: now)) }
        }
        return AimSample(
            kind: kind,
            timestamp: now,
            pose: pose,
            view: view,
            subject: subject,
            truth: truth.map { Point(x: Double($0.x), y: Double($0.y)) },
            predicted: predicted.map { Point(x: Double($0.x), y: Double($0.y)) },
            outcome: outcome,
            others: others,
            catchMode: catchMode,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        )
    }
}

#endif
