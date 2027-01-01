//
//  EvalSession.swift
//  Tailspot
//
//  Raw recording for the catch eval. DEBUG ONLY: the whole file compiles
//  out of Release, so only a build deployed from Xcode / `bin/deploy` can
//  run it (Noah's own phone). Nothing is uploaded yet; `bin/eval-pull`
//  copies the sessions off the phone.
//
//  While the wrench switch "Eval session" is on, everything the app takes
//  in is written to one folder, `Documents/eval/<utc>/`:
//
//    manifest.json   who/when/what, and at stop: size, battery, heat
//    video.mov       every camera frame the app's video output delivers
//    frames.jsonl    one line per video frame: index and capture time
//    motion.jsonl    every CoreMotion sample (30 Hz)
//    heading.jsonl   every compass update
//    location.jsonl  every GPS fix
//    feed.jsonl      every /v1/aircraft reply, body verbatim
//    events.jsonl    zoom changes and session notes
//    aim.jsonl       the aim sample of every catch and empty tap
//    replay.jsonl    the 1 Hz replay recorder (taps, pins, what was drawn)
//    app.log         the app's own log for the session
//
//  The point is replay: a Mac tool can feed these inputs to the catch code
//  as it is today or as it is after a change, and compare the result with
//  what the app did and what Noah tapped.
//
//  Clock: every `t` is seconds on the uptime clock (the one CoreMotion
//  timestamps, camera frame times and `CACurrentMediaTime()` share). The
//  manifest pairs one uptime reading with wall time so `t` converts.
//

#if DEBUG

import AVFoundation
import Combine
import CoreLocation
import CoreMotion
import Foundation
import QuartzCore
import SwiftUI
import UIKit
import os

// MARK: - Records

nonisolated enum EvalRecord {
    static let schemaVersion = 1

    struct Manifest: Codable, Equatable, Sendable {
        var schema = EvalRecord.schemaVersion
        var session: String
        var appVersion: String
        var deviceModel: String
        var osVersion: String
        /// One reading of both clocks, taken together at the start.
        var startedUnix: Double
        var startedUptime: Double
        var zoom: Double
        var screenWidth: Double
        var screenHeight: Double
        var baseHfovDeg: Double
        var baseVfovDeg: Double
        var videoBitrate: Int
        var batteryStart: Double?
        var thermalStart: String
        /// Filled in when the session stops. A manifest without it is a
        /// session the app did not get to close (killed or crashed).
        var end: End?
    }

    struct End: Codable, Equatable, Sendable {
        var durationS: Double
        var reason: String
        var frames: Int
        var droppedFrames: Int
        var videoFailed: Bool
        var bytes: [String: Int]
        var totalBytes: Int
        var batteryEnd: Double?
        var thermalMax: String
    }

    struct Frame: Codable, Equatable, Sendable {
        var i: Int
        /// Capture time of the frame.
        var t: Double
        /// When the app received it.
        var arrived: Double
    }

    struct Motion: Codable, Equatable, Sendable {
        var t: Double
        var qw: Double, qx: Double, qy: Double, qz: Double
        var pitch: Double, roll: Double, yaw: Double
        var gx: Double, gy: Double, gz: Double
        var rx: Double, ry: Double, rz: Double
        var ax: Double, ay: Double, az: Double
    }

    struct Heading: Codable, Equatable, Sendable {
        var t: Double
        var unix: Double
        var trueDeg: Double
        var magneticDeg: Double
        var accuracyDeg: Double
        var x: Double, y: Double, z: Double
    }

    struct Location: Codable, Equatable, Sendable {
        var t: Double
        var unix: Double
        var lat: Double, lon: Double
        var altitude: Double
        var horizontalAccuracy: Double
        var verticalAccuracy: Double
        var speed: Double
        var course: Double
    }

    struct Feed: Codable, Equatable, Sendable {
        var sent: Double
        var received: Double
        var query: String
        /// The reply body exactly as the server sent it; nil on failure.
        var body: String?
        var error: String?
    }

    struct Event: Codable, Equatable, Sendable {
        var t: Double
        var kind: String
        var value: Double?
        var text: String?
    }
}

nonisolated extension EvalRecord.Motion {
    init(_ m: CMDeviceMotion) {
        // The recording keeps the sensor's own pitch next to the quaternion, so
        // a replay can redo the app's elevation math from raw input. Nothing
        // here projects with it (the guardrail baseline allows this one use).
        let q = m.attitude.quaternion
        self.init(
            t: m.timestamp, qw: q.w, qx: q.x, qy: q.y, qz: q.z,
            pitch: m.attitude.pitch, roll: m.attitude.roll, yaw: m.attitude.yaw,
            gx: m.gravity.x, gy: m.gravity.y, gz: m.gravity.z,
            rx: m.rotationRate.x, ry: m.rotationRate.y, rz: m.rotationRate.z,
            ax: m.userAcceleration.x, ay: m.userAcceleration.y, az: m.userAcceleration.z
        )
    }
}

nonisolated extension EvalRecord.Heading {
    init(_ h: CLHeading, now: Double) {
        self.init(
            t: now, unix: h.timestamp.timeIntervalSince1970,
            trueDeg: h.trueHeading, magneticDeg: h.magneticHeading,
            accuracyDeg: h.headingAccuracy, x: h.x, y: h.y, z: h.z
        )
    }
}

nonisolated extension EvalRecord.Location {
    init(_ l: CLLocation, now: Double) {
        self.init(
            t: now, unix: l.timestamp.timeIntervalSince1970,
            lat: l.coordinate.latitude, lon: l.coordinate.longitude,
            altitude: l.altitude, horizontalAccuracy: l.horizontalAccuracy,
            verticalAccuracy: l.verticalAccuracy, speed: l.speed, course: l.course
        )
    }
}

// MARK: - Files

/// Appends JSON lines to one file from any thread. Writes are buffered and
/// happen on the writer's own queue, so a 30 Hz caller never waits on disk.
nonisolated final class EvalLineWriter: @unchecked Sendable {
    private let queue: DispatchQueue
    private var handle: FileHandle?
    private var pending = Data()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    private static let flushBytes = 32 * 1024

    init?(url: URL) {
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url)
        else { return nil }
        self.handle = handle
        self.queue = DispatchQueue(label: "tailspot.eval.\(url.lastPathComponent)", qos: .utility)
    }

    func write<T: Encodable & Sendable>(_ value: T) {
        queue.async {
            guard let data = try? self.encoder.encode(value) else { return }
            self.queueLine(data)
        }
    }

    /// One already-encoded JSON object, with or without its newline.
    func writeLine(_ line: Data) {
        queue.async { self.queueLine(line) }
    }

    private func queueLine(_ data: Data) {
        pending.append(data)
        if data.last != 0x0A { pending.append(0x0A) }
        if pending.count >= Self.flushBytes { flush() }
    }

    private func flush() {
        guard !pending.isEmpty, let handle else { return }
        try? handle.write(contentsOf: pending)
        pending.removeAll(keepingCapacity: true)
    }

    /// Writes what is buffered so far. The session calls this every couple
    /// of seconds, so a session the app never got to close (killed, crashed)
    /// still has its slow streams on disk: compass, GPS and events would
    /// otherwise sit under the 32 KB threshold for a whole session.
    func flushToDisk() {
        queue.async { self.flush() }
    }

    /// Writes what is buffered and closes the file. Later writes are dropped.
    func close() {
        queue.sync {
            flush()
            try? handle?.close()
            handle = nil
        }
    }
}

/// Encodes camera frames to `video.mov` and logs each frame's time.
/// `append` runs on the camera's video queue; the lock is for `finish`,
/// which comes from elsewhere.
nonisolated final class EvalVideoWriter: @unchecked Sendable {
    /// HEVC at 1080p. Planes are a few pixels wide, so this is set high
    /// for the resolution; first field sessions decide whether it stays.
    static let bitrate = 12_000_000

    private let url: URL
    private let frames: EvalLineWriter
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var finished = false
    private var written = 0
    private var dropped = 0
    private var failed = false

    init(url: URL, frames: EvalLineWriter) {
        self.url = url
        self.frames = frames
    }

    func appendSample(_ sample: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, !failed else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if writer == nil, !open(for: sample, at: time) {
            failed = true
            return
        }
        guard let writer, let input else { return }
        guard writer.status == .writing else {
            failed = true
            Log.ui.error("Eval video stopped: \(writer.error.map { String(describing: $0) } ?? "unknown", privacy: .public)")
            return
        }
        guard input.isReadyForMoreMediaData, input.append(sample) else {
            dropped += 1
            return
        }
        frames.write(EvalRecord.Frame(i: written, t: time.seconds, arrived: CACurrentMediaTime()))
        written += 1
    }

    private func open(for sample: CMSampleBuffer, at time: CMTime) -> Bool {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { return false }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            // Fragments keep the file playable up to the last few seconds
            // if the app is killed before `finish`.
            writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Self.bitrate,
                    AVVideoExpectedSourceFrameRateKey: 30,
                ],
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { return false }
            writer.add(input)
            guard writer.startWriting() else { return false }
            writer.startSession(atSourceTime: time)
            self.writer = writer
            self.input = input
            return true
        } catch {
            Log.ui.error("Eval video could not start: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    struct Result: Sendable {
        var frames: Int
        var dropped: Int
        var failed: Bool
    }

    func finish() async -> Result {
        let (writer, result) = lock.withLock { () -> (AVAssetWriter?, Result) in
            finished = true
            input?.markAsFinished()
            return (self.writer, Result(frames: written, dropped: dropped, failed: failed))
        }
        if let writer, writer.status == .writing {
            await writer.finishWriting()
        }
        return result
    }
}

// MARK: - Taps

/// Everything one running session writes to.
nonisolated final class EvalSink: Sendable {
    let videoWriter: EvalVideoWriter
    let frames: EvalLineWriter
    let motion: EvalLineWriter
    let heading: EvalLineWriter
    let location: EvalLineWriter
    let feed: EvalLineWriter
    let events: EvalLineWriter
    let aim: EvalLineWriter

    static let lineFiles = ["frames", "motion", "heading", "location", "feed", "events", "aim"]

    init?(directory: URL) {
        func lines(_ name: String) -> EvalLineWriter? {
            EvalLineWriter(url: directory.appendingPathComponent("\(name).jsonl"))
        }
        guard let frames = lines("frames"), let motion = lines("motion"),
              let heading = lines("heading"), let location = lines("location"),
              let feed = lines("feed"), let events = lines("events"), let aim = lines("aim")
        else { return nil }
        self.frames = frames
        self.motion = motion
        self.heading = heading
        self.location = location
        self.feed = feed
        self.events = events
        self.aim = aim
        self.videoWriter = EvalVideoWriter(url: directory.appendingPathComponent("video.mov"), frames: frames)
    }

    func flushLines() {
        for writer in [frames, motion, heading, location, feed, events, aim] { writer.flushToDisk() }
    }

    func closeLines() {
        for writer in [frames, motion, heading, location, feed, events, aim] { writer.close() }
    }
}

/// The hooks the sensor, camera and network code call. Each is one lock
/// read and a return when no session is running.
nonisolated enum EvalTaps {
    private static let current = OSAllocatedUnfairLock<EvalSink?>(initialState: nil)

    static var sink: EvalSink? { current.withLock { $0 } }
    static func install(_ sink: EvalSink?) { current.withLock { $0 = sink } }

    static func frame(_ sample: CMSampleBuffer) {
        sink?.videoWriter.appendSample(sample)
    }

    static func motion(_ motion: CMDeviceMotion) {
        guard let sink else { return }
        sink.motion.write(EvalRecord.Motion(motion))
    }

    static func heading(_ heading: CLHeading) {
        guard let sink else { return }
        sink.heading.write(EvalRecord.Heading(heading, now: CACurrentMediaTime()))
    }

    static func location(_ location: CLLocation) {
        guard let sink else { return }
        sink.location.write(EvalRecord.Location(location, now: CACurrentMediaTime()))
    }

    static func feed(sent: Double, query: String, body: Data?, error: Error?) {
        guard let sink else { return }
        sink.feed.write(EvalRecord.Feed(
            sent: sent, received: CACurrentMediaTime(), query: query,
            body: body.map { String(decoding: $0, as: UTF8.self) },
            error: error.map { String(describing: $0) }
        ))
    }

    static func event(_ kind: String, value: Double? = nil, text: String? = nil) {
        guard let sink else { return }
        sink.events.write(EvalRecord.Event(t: CACurrentMediaTime(), kind: kind, value: value, text: text))
    }

    /// An aim sample's JSON line, exactly as `AimLog` wrote it.
    static func aimLine(_ line: Data) {
        sink?.aim.writeLine(line)
    }
}

// MARK: - Session

@MainActor
final class EvalSession: ObservableObject {

    /// The view geometry a replay needs to turn angles into pixels.
    struct ViewInfo: Sendable {
        var zoom: Double
        var screenWidth: Double
        var screenHeight: Double
        var baseHfovDeg: Double
        var baseVfovDeg: Double
    }

    @Published private(set) var isRunning = false
    @Published private(set) var elapsed: TimeInterval = 0
    /// When the running session began; drives the on-screen REC timer.
    @Published private(set) var startedAt: Date?
    @Published private(set) var bytes = 0
    /// One line about the session that just ended, for the wrench panel.
    @Published private(set) var lastSummary: String?
    /// Sessions and bytes sitting on the phone.
    @Published private(set) var stored: (sessions: Int, bytes: Int) = (0, 0)

    /// Tests point this at a temp folder.
    static var directoryOverride: URL?

    /// A session stops itself below this much free space.
    static let minimumFreeBytes: Int64 = 2_000_000_000

    private(set) var directory: URL?
    private var manifest: EvalRecord.Manifest?
    private var sink: EvalSink?
    private var startedUptime: Double = 0
    private var thermalMax = ProcessInfo.ThermalState.nominal
    private var statusTask: Task<Void, Never>?
    private var backgroundObserver: NSObjectProtocol?
    private var onStop: (@MainActor () -> Void)?
    /// True from the moment a stop begins until its files are closed. A new
    /// session must not start in that window: the stop still owns `sink`,
    /// `directory` and `onStop`, and would clear the new session's.
    private var isStopping = false

    /// Starts a session and returns its folder, or nil when the folder or
    /// its files could not be made. `onStop` runs once however the session
    /// ends (the switch, the app leaving the foreground, a full disk).
    @discardableResult
    func start(view: ViewInfo, now: Date = Date(), onStop: (@MainActor () -> Void)? = nil) -> URL? {
        guard !isRunning, !isStopping, let root = Self.root() else { return nil }
        let name = Self.sessionName(for: now)
        let directory = root.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            Log.ui.error("Eval session folder failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        guard let sink = EvalSink(directory: directory) else { return nil }

        UIDevice.current.isBatteryMonitoringEnabled = true
        let uptime = CACurrentMediaTime()
        let manifest = EvalRecord.Manifest(
            session: name,
            appVersion: ReplayRecorder.bundleShortVersion(),
            deviceModel: ReplayRecorder.currentDeviceModel(),
            osVersion: UIDevice.current.systemVersion,
            startedUnix: now.timeIntervalSince1970,
            startedUptime: uptime,
            zoom: view.zoom,
            screenWidth: view.screenWidth,
            screenHeight: view.screenHeight,
            baseHfovDeg: view.baseHfovDeg,
            baseVfovDeg: view.baseVfovDeg,
            videoBitrate: EvalVideoWriter.bitrate,
            batteryStart: Self.batteryLevel(),
            thermalStart: Self.name(ProcessInfo.processInfo.thermalState)
        )
        Self.write(manifest, in: directory)

        self.directory = directory
        self.manifest = manifest
        self.sink = sink
        self.onStop = onStop
        startedUptime = uptime
        thermalMax = ProcessInfo.processInfo.thermalState
        elapsed = 0
        bytes = 0
        lastSummary = nil
        startedAt = Date()
        isRunning = true
        EvalTaps.install(sink)
        EvalTaps.event("zoom", value: view.zoom)

        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Closing the video takes a moment; without a background task iOS
            // can suspend the app first and the session reads as a crash.
            MainActor.assumeIsolated {
                let task = UIApplication.shared.beginBackgroundTask(withName: "eval-session-stop")
                Task {
                    await self?.stop(reason: "background")
                    UIApplication.shared.endBackgroundTask(task)
                }
            }
        }
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.isRunning, !Task.isCancelled else { return }
                await self.tick()
            }
        }
        Log.ui.notice("Eval session started: \(name, privacy: .public)")
        return directory
    }

    private func tick() async {
        guard let directory else { return }
        sink?.flushLines()
        elapsed = CACurrentMediaTime() - startedUptime
        bytes = await Self.sizes(in: directory).values.reduce(0, +)
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal.rawValue > thermalMax.rawValue {
            thermalMax = thermal
            EvalTaps.event("thermal", text: Self.name(thermal))
        }
        if let free = Self.freeBytes(at: directory), free < Self.minimumFreeBytes {
            await stop(reason: "disk")
        }
    }

    func stop(reason: String = "switch") async {
        guard isRunning, let directory, var manifest, let sink else { return }
        isRunning = false
        isStopping = true
        defer { isStopping = false }
        startedAt = nil
        statusTask?.cancel()
        statusTask = nil
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
        backgroundObserver = nil
        EvalTaps.install(nil)

        let duration = CACurrentMediaTime() - startedUptime
        let video = await sink.videoWriter.finish()
        sink.closeLines()
        // The replay recorder and the log writer close their own files.
        onStop?()
        onStop = nil

        let sizes = await Self.sizes(in: directory)
        let total = sizes.values.reduce(0, +)
        manifest.end = EvalRecord.End(
            durationS: duration, reason: reason,
            frames: video.frames, droppedFrames: video.dropped, videoFailed: video.failed,
            bytes: sizes, totalBytes: total,
            batteryEnd: Self.batteryLevel(),
            thermalMax: Self.name(thermalMax)
        )
        Self.write(manifest, in: directory)
        self.manifest = nil
        self.sink = nil
        self.directory = nil
        elapsed = duration
        bytes = total
        lastSummary = Self.summary(of: manifest)
        refreshStored()
        Log.ui.notice("Eval session stopped: \(self.lastSummary ?? "", privacy: .public)")
    }

    /// Counts what is on the phone. Call when the panel opens.
    func refreshStored() {
        guard let root = Self.root() else { return }
        Task {
            let found = await Self.storedSessions(in: root)
            self.stored = found
        }
    }

    /// Deletes every finished session. A running one is left alone.
    func deleteStored() {
        guard let root = Self.root() else { return }
        let keep = directory?.lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name != keep {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
        lastSummary = nil
        refreshStored()
    }

    // MARK: Helpers

    nonisolated static func summary(of manifest: EvalRecord.Manifest) -> String? {
        guard let end = manifest.end else { return nil }
        var parts = [clock(end.durationS), megabyteText(end.totalBytes)]
        if end.durationS > 0 {
            let perMinute = Double(end.totalBytes) / end.durationS * 60
            parts.append("\(megabyteText(Int(perMinute))) a minute")
        }
        if let start = manifest.batteryStart, let stop = end.batteryEnd {
            parts.append("battery \(Int((start * 100).rounded()))% to \(Int((stop * 100).rounded()))%")
        }
        parts.append("heat \(end.thermalMax)")
        if end.droppedFrames > 0 { parts.append("\(end.droppedFrames) frames dropped") }
        if end.videoFailed { parts.append("video failed") }
        if end.reason != "switch" { parts.append("stopped by \(end.reason)") }
        return parts.joined(separator: ", ")
    }

    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    nonisolated static func megabyteText(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_000_000
        return mb >= 1000 ? String(format: "%.1f GB", mb / 1000) : String(format: "%.0f MB", mb)
    }

    nonisolated static func name(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "normal"
        case .fair: return "warm"
        case .serious: return "hot"
        case .critical: return "very hot"
        @unknown default: return "unknown"
        }
    }

    nonisolated static func sessionName(for date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }

    static func root() -> URL? {
        if let directoryOverride { return directoryOverride }
        #if targetEnvironment(simulator)
        return nil
        #else
        return try? FileManager.default
            .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("eval", isDirectory: true)
        #endif
    }

    private static func batteryLevel() -> Double? {
        let level = UIDevice.current.batteryLevel
        return level < 0 ? nil : Double(level)
    }

    private static func write(_ manifest: EvalRecord.Manifest, in directory: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(manifest) else { return }
        try? data.write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
    }

    @concurrent
    nonisolated static func sizes(in directory: URL) async -> [String: Int] {
        var out: [String: Int] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names {
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: directory.appendingPathComponent(name).path
            )
            if let size = attributes?[.size] as? Int { out[name] = size }
        }
        return out
    }

    @concurrent
    nonisolated static func storedSessions(in root: URL) async -> (sessions: Int, bytes: Int) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var total = 0
        for name in names {
            total += await sizes(in: root.appendingPathComponent(name)).values.reduce(0, +)
        }
        return (names.count, total)
    }

    private static func freeBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

/// The record control on the catch screen, under the wrench. A 44 pt disc
/// with a red dot when idle; a red "REC 0:42" capsule while a session
/// runs, so a recording can't be left on unnoticed. Tap starts or stops.
struct EvalRecordButton: View {
    @ObservedObject var session: EvalSession
    let start: () -> Void

    var body: some View {
        Button {
            if session.isRunning {
                Task { await session.stop() }
            } else {
                start()
            }
        } label: {
            Group {
                if let startedAt = session.startedAt, session.isRunning {
                    HStack(spacing: 7) {
                        Image(systemName: "stop.fill")
                        Text("REC")
                        Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
                            .monospacedDigit()
                    }
                    .font(Brand.Font.mono(size: 15).weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: TopStripLayout.controlDiameter)
                    .background(Color.red, in: .capsule)
                } else {
                    // Same 44 pt disc as the account button: Noah found the
                    // 32 pt one hard to find and press (2026-12-31).
                    Circle()
                        .fill(Color.red)
                        .frame(width: 24, height: 24)
                        .frame(width: TopStripLayout.controlDiameter, height: TopStripLayout.controlDiameter)
                        .background(Brand.Color.bgPrimary.opacity(0.6), in: .circle)
                }
            }
            .shadow(color: .black.opacity(0.5), radius: 2)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(session.isRunning ? "Stop eval recording" : "Start eval recording")
    }
}


#endif
