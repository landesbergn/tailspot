//
//  SkippedLabelSnapshotTests.swift
//  TailspotTests
//
//  Visual-pass harness for tap-to-skip (2026-12-12): the real PlaneLabel in
//  its `.skipped` state beside lit labels, with the capture button's badge,
//  over a sky photo when one is present at
//  /private/tmp/tailspot_snaps/deselect/bg.jpg (a plain sky gradient
//  otherwise). Not an assertion test: it writes PNGs to
//  /private/tmp/tailspot_snaps/deselect and passes.
//

#if DEBUG
import Testing
import SwiftUI
import UIKit
@testable import Tailspot

@MainActor
@Suite("Skipped label snapshots (visual pass)", .serialized)
struct SkippedLabelSnapshotTests {
    private static let dir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps/deselect", isDirectory: true)
    private static let bgURL = dir.appendingPathComponent("bg.jpg")
    private static let screen = CGSize(width: 393, height: 852)

    private func write(_ view: some View, _ name: String) {
        let renderer = ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .environment(\.replayMaskingDisabled, true))
        renderer.scale = 3
        guard let img = renderer.uiImage, let data = img.pngData() else { return }
        try? data.write(to: Self.dir.appendingPathComponent("\(name).png"))
    }

    // MARK: Planes

    struct P {
        let icao: String, callsign: String, typecode: String, maker: String, model: String, op: String
        let pos: CGPoint
        var obs: ObservedAircraft {
            ObservedAircraft(
                aircraft: Aircraft(
                    icao24: icao, callsign: callsign, originCountry: "United States",
                    longitude: -122.3, latitude: 37.7, altitudeMeters: 9_000,
                    velocityMps: 230, trackDeg: 90, onGround: false, positionTimestamp: nil,
                    typecode: typecode, notable: nil),
                bearingDeg: 10, elevationDeg: 30,
                groundDistanceMeters: 9_000, slantDistanceMeters: 11_400)
        }
        var meta: AircraftMetadata {
            AircraftMetadata(icao24: icao, registration: nil, manufacturerName: maker,
                             manufacturerIcao: nil, model: model, typecode: typecode, operatorName: op)
        }
    }

    static let ual = P(icao: "a1b2c3", callsign: "UPS2916", typecode: "A306", maker: "Airbus",
                       model: "A300-600F", op: "UPS", pos: CGPoint(x: 168, y: 252))
    static let asa = P(icao: "a2b2c3", callsign: "ASA1374", typecode: "E75L", maker: "Embraer",
                       model: "E175", op: "Alaska Airlines", pos: CGPoint(x: 318, y: 96))
    static let swa = P(icao: "a3b2c3", callsign: "SWA4244", typecode: "B738", maker: "Boeing",
                       model: "737-800", op: "Southwest Airlines", pos: CGPoint(x: 78, y: 420))
    private func label(_ p: P, _ style: PlaneLabel.Style) -> some View {
        PlaneLabel(aircraft: p.obs, position: p.pos, style: style, metadata: p.meta)
    }

    /// The capture button, copied from ContentView.captureButton's label.
    private func capture(count: Int) -> some View {
        let isEnabled = count > 0
        return ZStack(alignment: .topTrailing) {
            ZStack {
                Circle().fill(Brand.Color.bgPrimary.opacity(0.7)).frame(width: 72, height: 72)
                Circle()
                    .strokeBorder(isEnabled ? Brand.Color.cyan : Brand.Color.textTertiary,
                                  lineWidth: isEnabled ? 2.5 : 1.5)
                    .frame(width: 72, height: 72)
                Circle().fill(Brand.Color.cyan.opacity(isEnabled ? 0.15 : 0)).frame(width: 60, height: 60)
                Text("CAPTURE")
                    .font(Brand.Font.mono(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(isEnabled ? Brand.Color.cyan : Brand.Color.textTertiary)
            }
            if count >= 2 {
                Text("×\(count)")
                    .font(Brand.Font.mono(size: 9, weight: .bold))
                    .foregroundStyle(Brand.Color.bgPrimary)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Brand.Color.alertAdvisory, in: .capsule)
                    .overlay(Capsule().strokeBorder(Brand.Color.bgPrimary, lineWidth: 2))
                    .offset(x: 4, y: -4)
            }
        }
    }

    private func scene(_ marks: [(P, PlaneLabel.Style)], count: Int, tap: CGPoint? = nil) -> some View {
        ZStack {
            if let ui = UIImage(contentsOfFile: Self.bgURL.path) {
                Image(uiImage: ui).resizable().scaledToFill()
                    .frame(width: Self.screen.width, height: Self.screen.height).clipped()
            } else {
                LinearGradient(colors: [Color(red: 0.36, green: 0.60, blue: 0.88),
                                        Color(red: 0.78, green: 0.88, blue: 0.97)],
                               startPoint: .top, endPoint: .bottom)
            }
            ForEach(Array(marks.enumerated()), id: \.offset) { _, m in label(m.0, m.1) }
            if let tap {
                Circle().strokeBorder(.white, lineWidth: 2.5).frame(width: 46, height: 46)
                    .background(Circle().fill(.white.opacity(0.28)))
                    .position(tap)
            }
            capture(count: count).position(x: Self.screen.width / 2, y: Self.screen.height - 92)
        }
        .frame(width: Self.screen.width, height: Self.screen.height)
    }

    @Test func renderSkippedLabels() {
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        let (u, a, s) = (Self.ual, Self.asa, Self.swa)
        write(scene([(u, .chosen), (a, .chosen), (s, .chosen)], count: 3), "skip_0_all_lit")
        write(scene([(u, .chosen), (a, .chosen), (s, .skipped)], count: 2), "skip_1_one_skipped")
        write(scene([(u, .chosen), (a, .skipped), (s, .skipped)], count: 1), "skip_2_one_left")
        write(scene([(u, .skipped), (a, .skipped), (s, .skipped)], count: 0), "skip_3_none_left")
    }
}
#endif
