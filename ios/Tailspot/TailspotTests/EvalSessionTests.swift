//
//  EvalSessionTests.swift
//  TailspotTests
//
//  The raw eval recorder (EvalSession.swift): what lands in a session
//  folder, and that nothing is written when no session is running.
//

#if DEBUG

import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import SwiftUI
import Testing
@testable import Tailspot

@MainActor
@Suite(.serialized)
struct EvalSessionTests {

    private static let view = EvalSession.ViewInfo(
        zoom: 1.5, screenWidth: 393, screenHeight: 852, baseHfovDeg: 56, baseVfovDeg: 90
    )

    private func tempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("eval-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func lines<T: Decodable>(_ type: T.Type, at url: URL) throws -> [T] {
        try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
            .map { try JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }

    private func manifest(in folder: URL) throws -> EvalRecord.Manifest {
        try JSONDecoder().decode(
            EvalRecord.Manifest.self,
            from: Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        )
    }

    private func frame(at seconds: Double, width: Int = 320, height: Int = 240) throws -> CMSampleBuffer {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels
        )
        let buffer = try #require(pixels)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format
        )
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: try #require(format),
            sampleTiming: &timing, sampleBufferOut: &sample
        )
        return try #require(sample)
    }

    @Test func aSessionWritesEveryStreamAndClosesItsManifest() async throws {
        let root = try tempRoot()
        EvalSession.directoryOverride = root
        defer { EvalSession.directoryOverride = nil; EvalTaps.install(nil) }

        let session = EvalSession()
        var stopped = 0
        let folder = try #require(session.start(view: Self.view, onStop: { stopped += 1 }))
        #expect(session.isRunning)
        #expect(try manifest(in: folder).end == nil)

        let sink = try #require(EvalTaps.sink)
        sink.motion.write(EvalRecord.Motion(
            t: 10, qw: 1, qx: 0, qy: 0, qz: 0, pitch: 1.5, roll: 0, yaw: 0.2,
            gx: 0, gy: -1, gz: 0, rx: 0, ry: 0, rz: 0, ax: 0, ay: 0, az: 0
        ))
        // Other suites run in parallel and share the taps, so everything
        // this test writes carries a mark it can filter on.
        EvalTaps.feed(sent: 11, query: "evaltest=1", body: Data(#"{"aircraft":[]}"#.utf8), error: nil)
        EvalTaps.feed(sent: 12, query: "evaltest=1", body: nil, error: ADSBSourceError.rateLimited)
        EvalTaps.event("evaltest", value: 2)
        EvalTaps.aimLine(Data(#"{"kind":"catch"}"#.utf8))

        await session.stop()
        #expect(!session.isRunning)
        #expect(stopped == 1)
        #expect(EvalTaps.sink == nil)

        let motion = try lines(EvalRecord.Motion.self, at: folder.appendingPathComponent("motion.jsonl"))
        #expect(motion.contains { $0.t == 10 && $0.pitch == 1.5 })

        let feed = try lines(EvalRecord.Feed.self, at: folder.appendingPathComponent("feed.jsonl"))
            .filter { $0.query == "evaltest=1" }
        #expect(feed.count == 2)
        #expect(feed[0].body == #"{"aircraft":[]}"#)
        #expect(feed[0].error == nil)
        #expect(feed[1].body == nil)
        #expect(feed[1].error != nil)

        // The session's own zoom at start, then the change.
        let events = try lines(EvalRecord.Event.self, at: folder.appendingPathComponent("events.jsonl"))
        #expect(events.first == events.first { $0.kind == "zoom" })
        #expect(events.first?.value == 1.5)
        #expect(events.contains { $0.kind == "evaltest" && $0.value == 2 })

        let aim = try String(contentsOf: folder.appendingPathComponent("aim.jsonl"), encoding: .utf8)
        #expect(aim.split(separator: "\n").contains("{\"kind\":\"catch\"}"))

        let closed = try manifest(in: folder)
        let end = try #require(closed.end)
        #expect(closed.zoom == 1.5)
        #expect(end.reason == "switch")
        #expect(end.frames == 0)
        #expect(end.bytes["motion.jsonl"] ?? 0 > 0)
        #expect(end.totalBytes == end.bytes.values.reduce(0, +))
        #expect(session.lastSummary != nil)
    }

    @Test func tapsWriteNothingWithoutASession() throws {
        EvalTaps.install(nil)
        // No sink: each of these must be a no-op rather than a crash.
        EvalTaps.event("zoom", value: 1)
        EvalTaps.feed(sent: 0, query: "", body: Data(), error: nil)
        EvalTaps.aimLine(Data("{}".utf8))
        #expect(EvalTaps.sink == nil)
    }

    @Test func aSecondStartWhileRunningIsRefused() async throws {
        let root = try tempRoot()
        EvalSession.directoryOverride = root
        defer { EvalSession.directoryOverride = nil; EvalTaps.install(nil) }
        let session = EvalSession()
        #expect(session.start(view: Self.view) != nil)
        #expect(session.start(view: Self.view) == nil)
        await session.stop()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
    }

    @Test func deletingRemovesFinishedSessionsOnly() async throws {
        let root = try tempRoot()
        EvalSession.directoryOverride = root
        defer { EvalSession.directoryOverride = nil; EvalTaps.install(nil) }
        let session = EvalSession()
        session.start(view: Self.view, now: Date(timeIntervalSince1970: 1_800_000_000))
        await session.stop()
        let running = try #require(
            session.start(view: Self.view, now: Date(timeIntervalSince1970: 1_800_000_100))
        )
        session.deleteStored()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [running.lastPathComponent])
        await session.stop()
    }

    @Test func videoFramesAreEncodedAndLogged() async throws {
        let root = try tempRoot()
        let frames = try #require(EvalLineWriter(url: root.appendingPathComponent("frames.jsonl")))
        let url = root.appendingPathComponent("video.mov")
        let video = EvalVideoWriter(url: url, frames: frames)
        for i in 0..<6 {
            video.appendSample(try frame(at: 100 + Double(i) / 30))
            // A real-time writer takes one frame at a time.
            try? await Task.sleep(for: .milliseconds(40))
        }
        let result = await video.finish()
        frames.close()
        #expect(!result.failed)
        #expect(result.frames + result.dropped == 6)
        #expect(result.frames >= 1)

        let logged = try lines(EvalRecord.Frame.self, at: root.appendingPathComponent("frames.jsonl"))
        #expect(logged.count == result.frames)
        #expect(logged.first?.t == 100)
        #expect(logged.map(\.i) == Array(0..<result.frames))
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int
        #expect((size ?? 0) > 0)

        // A frame after finish is ignored.
        video.appendSample(try frame(at: 101))
        #expect(await video.finish().frames == result.frames)
    }

    @Test func lineWriterKeepsOrderAndDropsWritesAfterClose() throws {
        let root = try tempRoot()
        let url = root.appendingPathComponent("events.jsonl")
        let writer = try #require(EvalLineWriter(url: url))
        for i in 0..<500 { writer.write(EvalRecord.Event(t: Double(i), kind: "n")) }
        writer.close()
        writer.write(EvalRecord.Event(t: 999, kind: "late"))
        writer.close()
        let read = try lines(EvalRecord.Event.self, at: url)
        #expect(read.map(\.t) == (0..<500).map(Double.init))
    }

    /// A killed session never reaches `close`, so the periodic flush is what
    /// puts the slow streams (compass, GPS, events) on disk.
    @Test func aFlushPutsBufferedLinesOnDiskBeforeClose() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("eval-flush-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try #require(EvalLineWriter(url: url))
        writer.write(EvalRecord.Event(t: 1, kind: "zoom", value: 2, text: nil))
        #expect(try Data(contentsOf: url).isEmpty)
        writer.flushToDisk()
        var onDisk = Data()
        for _ in 0..<50 where onDisk.isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
            onDisk = try Data(contentsOf: url)
        }
        #expect(String(decoding: onDisk, as: UTF8.self).contains("\"kind\":\"zoom\""))
        writer.close()
    }

    @Test func summaryReadsLikeASentence() {
        var manifest = EvalRecord.Manifest(
            session: "s", appVersion: "1", deviceModel: "d", osVersion: "26",
            startedUnix: 0, startedUptime: 0, zoom: 1, screenWidth: 1, screenHeight: 1,
            baseHfovDeg: 56, baseVfovDeg: 90, videoBitrate: 1, batteryStart: 0.8,
            thermalStart: "normal"
        )
        #expect(EvalSession.summary(of: manifest) == nil)
        manifest.end = .init(
            durationS: 120, reason: "disk", frames: 3600, droppedFrames: 2, videoFailed: false,
            bytes: [:], totalBytes: 180_000_000, batteryEnd: 0.77, thermalMax: "warm"
        )
        #expect(EvalSession.summary(of: manifest)
                == "2:00, 180 MB, 90 MB a minute, battery 80% to 77%, heat warm, 2 frames dropped, stopped by disk")
    }
    /// The catch-screen record button: the timer date exists exactly while a
    /// session runs, and both looks render (PNGs in /private/tmp/tailspot_snaps).
    @Test func theRecordButtonShowsRecordingOnlyWhileASessionRuns() async throws {
        let root = try tempRoot()
        EvalSession.directoryOverride = root
        defer { EvalSession.directoryOverride = nil; EvalTaps.install(nil) }

        let session = EvalSession()
        #expect(session.startedAt == nil)

        func render(_ name: String) throws -> CGSize {
            let view = VStack(alignment: .trailing, spacing: TopStripLayout.controlSpacing) {
                Circle().fill(.gray).frame(width: 44, height: 44)
                Image(systemName: "wrench")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 32, height: 32)
                    .background(.black.opacity(0.2), in: .circle)
                EvalRecordButton(session: session, start: {})
            }
            .padding(12)
            .frame(width: 200, alignment: .trailing)
            .background(Color(red: 0.35, green: 0.55, blue: 0.8))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            let image = try #require(renderer.uiImage)
            let dir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? image.pngData()?.write(to: dir.appendingPathComponent("eval-rec-\(name).png"))
            return ImageRenderer(content: EvalRecordButton(session: session, start: {})).uiImage?.size ?? .zero
        }

        let idle = try render("idle")
        #expect(session.start(view: Self.view) != nil)
        #expect(session.startedAt != nil)
        let recording = try render("recording")
        #expect(recording.width > idle.width, "the recording look is a wider labelled capsule")
        await session.stop()
        #expect(session.startedAt == nil)
    }
}

#endif
