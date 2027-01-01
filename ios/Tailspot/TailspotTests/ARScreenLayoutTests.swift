//
//  ARScreenLayoutTests.swift
//  TailspotTests
//
//  The camera screen's floating surfaces, measured. ContentView needs a
//  camera and live sensors, so these host the containers it lays out with
//  (ARScreenLayout.swift) and read the frames SwiftUI gives their contents.
//

#if DEBUG
import SwiftUI
import Testing
import UIKit
@testable import Tailspot

@MainActor
@Suite("Camera screen layout")
struct ARScreenLayoutTests {

    static let types: [DynamicTypeSize] = [.large, .accessibility5]

    /// The top strip with everything on at once, as ContentView stacks it.
    private func hostTopStrip(_ log: FrameLog, phone: TestPhone, type: DynamicTypeSize) throws -> HostedScreen {
        try HostedScreen(
            ZStack {
                TopCenterStack {
                    CautionBadge(accuracyText: "±40°", animated: false)
                        .logsFrame("banner", in: log)
                } toast: {
                    Text("Nearest plane is 25 mi out, beyond eyeshot")
                        .logsFrame("toast", in: log)
                }
                TopTrailingControls {
                    Color.red
                        .frame(width: TopStripLayout.controlDiameter, height: TopStripLayout.controlDiameter)
                        .logsFrame("account", in: log)
                } wrench: {
                    Color.red
                        .frame(width: TopStripLayout.wrenchDiameter, height: TopStripLayout.wrenchDiameter)
                        .logsFrame("wrench", in: log)
                }
            },
            phone: phone, type: type)
    }

    /// The compass banner is a button. Neither control may sit on it: the
    /// wrench once covered its right end and took its taps.
    @Test(arguments: [TestPhone.se, .iPhone16], types)
    func theCornerControlsStayOffTheCompassBanner(phone: TestPhone, type: DynamicTypeSize) throws {
        let log = FrameLog()
        let screen = try hostTopStrip(log, phone: phone, type: type)
        defer { screen.close() }
        let banner = try log.frame("banner")
        let account = try log.frame("account")
        // The wrench's hit region is larger than its disc.
        let wrench = try log.frame("wrench")
            .insetBy(dx: -TopStripLayout.wrenchHitInset, dy: -TopStripLayout.wrenchHitInset)
        #expect(!banner.intersects(account), "banner \(banner), account button \(account)")
        #expect(!banner.intersects(wrench), "banner \(banner), wrench \(wrench)")
        #expect(!account.intersects(wrench), "account button \(account), wrench \(wrench)")
        let screenRect = CGRect(origin: .zero, size: phone.size)
        #expect(screenRect.contains(banner) && screenRect.contains(account) && screenRect.contains(wrench))
    }

    /// A tall compass warning pushes the toast down.
    @Test(arguments: [TestPhone.se, .iPhone16], types)
    func theToastStartsBelowTheCompassBanner(phone: TestPhone, type: DynamicTypeSize) throws {
        let log = FrameLog()
        let screen = try hostTopStrip(log, phone: phone, type: type)
        defer { screen.close() }
        let banner = try log.frame("banner")
        let toast = try log.frame("toast")
        #expect(toast.minY >= banner.maxY, "toast \(toast), banner \(banner)")
    }

    /// The status pill sits in the middle whatever else is on the screen,
    /// and a wrapped one keeps its margins.
    @Test(arguments: types)
    func theStatusPillIsCentred(type: DynamicTypeSize) throws {
        let log = FrameLog()
        let screen = try HostedScreen(
            LowStatusPill {
                HUDStatusPill(text: "NO PLANES IN VIEW · 3 NEARBY", tint: .white, pulsing: false)
                    .logsFrame("pill", in: log)
            }, type: type)
        defer { screen.close() }
        let pill = try log.frame("pill")
        let width = TestPhone.se.size.width
        #expect(abs(pill.midX - width / 2) < 1, "pill \(pill) on a \(width) pt screen")
        #expect(pill.minX >= 16 && pill.maxX <= width - 16, "pill \(pill)")
    }

    /// The wrench panel may hold more than a screen of controls. It scrolls
    /// them and stops above the capture button.
    @Test(arguments: types)
    func theWrenchPanelScrollsAboveTheCaptureButton(type: DynamicTypeSize) throws {
        let phone = TestPhone.se
        let screen = try HostedScreen(
            WrenchPanelCard {
                ForEach(0..<30) { Text("Building/tree check \($0)") }
            }, phone: phone, type: type)
        defer { screen.close() }
        let scroll = try #require(HostedScreen.descendants(of: screen.view)
            .compactMap { $0 as? UIScrollView }.first, "the panel must scroll")
        let frame = scroll.convert(scroll.bounds, to: nil)
        #expect(frame.minY >= phone.top)
        // 72 pt capture button plus its inset.
        #expect(frame.maxY <= phone.size.height - 72 - 12, "panel ends at \(frame.maxY)")
        #expect(scroll.contentSize.height > frame.height, "the overflow is reachable by scrolling")
        #expect(scroll.contentSize.width <= frame.width + 0.5, "nothing runs off the side")
    }
}

@Suite("Catch button, spoken")
struct CatchButtonLabelTests {

    private func observed(callsign: String?, registration: String?) -> [ObservedAircraft] {
        let aircraft = Aircraft(
            icao24: "a1b2c3", callsign: callsign, originCountry: "", longitude: -122.2, latitude: 37.9,
            altitudeMeters: 3_000, velocityMps: 200, trackDeg: 90, onGround: false,
            positionTimestamp: nil, registration: registration)
        return [ObservedAircraft(aircraft: aircraft, bearingDeg: 0, elevationDeg: 30,
                                 groundDistanceMeters: 5_000, slantDistanceMeters: 6_000)]
    }

    @Test func itNamesThePlaneTheWayTheLabelDoes() {
        #expect(CatchButtonLabel.single(icao24: "a1b2c3", observed: observed(callsign: "UAL248", registration: "N1"))
                == "Catch UAL248")
        #expect(CatchButtonLabel.single(icao24: "a1b2c3", observed: observed(callsign: nil, registration: "N4521C"))
                == "Catch N4521C")
        #expect(CatchButtonLabel.single(icao24: "a1b2c3", observed: observed(callsign: "", registration: "N4521C"))
                == "Catch N4521C")
    }

    /// Letter-by-letter hex means nothing read aloud.
    @Test func itNeverReadsTheHexID() {
        for label in [CatchButtonLabel.single(icao24: "a1b2c3", observed: observed(callsign: nil, registration: nil)),
                      CatchButtonLabel.single(icao24: "a1b2c3", observed: [])] {
            #expect(label == "Catch plane")
        }
    }
}
#endif
