//
//  SessionReplayPrivacyTests.swift
//  TailspotTests
//
//  Pins the structural privacy guarantee for PostHog session replay
//  (GA gate, 2026-07-11): the live camera view must never reach PostHog.
//
//  Replay's screenshot mode captures via drawHierarchy(afterScreenUpdates:
//  false), which cannot read an AVCaptureVideoPreviewLayer's out-of-process
//  video surface — the camera region records as black. That guarantee only
//  holds while PreviewView is BACKED by AVCaptureVideoPreviewLayer
//  (`layerClass` override). If the preview is ever reimplemented as a
//  drawable pipeline — blitting camera frames into a UIImageView, CALayer
//  contents, or a Metal/CoreImage view — drawHierarchy WOULD capture those
//  pixels and users' camera frames would leak into replays.
//
//  A `.postHogMask()` is NOT the fallback: CameraPreview spans the whole
//  window, and PostHog redacts by drawing masked-view rects over the flat
//  screenshot, so a full-window mask blacks every replay frame (the 2026-06
//  all-black-replay bug — see ContentView + PostHogSessionReplay.swift).
//  If this test fails, redesign the replay privacy story before shipping.
//

import Testing
import AVFoundation
import SwiftData
import SwiftUI
import UIKit
@testable import Tailspot

@Suite("Session-replay privacy")
struct SessionReplayPrivacyTests {

    @Test("Camera preview stays backed by AVCaptureVideoPreviewLayer (screenshot-proof)")
    func cameraPreviewIsGPUBacked() {
        // Class-level check only — instantiating PreviewView would spin up an
        // AVCaptureSession, which the simulator can't provide.
        #expect(PreviewView.layerClass == AVCaptureVideoPreviewLayer.self,
                "PreviewView must keep AVCaptureVideoPreviewLayer as its backing layer: session-replay screenshots (drawHierarchy) can't read that surface, which is what keeps live camera frames out of PostHog. See PostHogSessionReplay.swift.")
    }
}

#if DEBUG
/// The other half: what replay CAN capture and must not. PostHog redacts by
/// painting over the rect of each masked view, and on iOS 26 its mask puts a
/// full-size `PostHogFrameCaptureUIView` over the content to find that rect.
/// These host the real screens and look for that view over the private part.
/// If an SDK update renames it, everything here fails at once: find the new
/// marker, do not drop the check. (The masks were removed once while
/// debugging and nothing noticed for weeks.)
@MainActor
@Suite("Session-replay masks", .serialized)
struct SessionReplayMaskTests {

    private func maskedRects(in screen: HostedScreen) -> [CGRect] {
        HostedScreen.descendants(of: screen.view)
            .filter { String(describing: type(of: $0)).contains("PostHogFrameCapture") }
            .map { $0.convert($0.bounds, to: nil) }
    }

    /// Waits for a mask covering `rect` (some photos decode off the main thread).
    private func isMasked(_ rect: CGRect, in screen: HostedScreen) async throws -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            screen.layout()
            if maskedRects(in: screen).contains(where: { $0.insetBy(dx: -1, dy: -1).contains(rect) }) { return true }
            try await Task.sleep(for: .seconds(0.05))
        }
        return false
    }

    /// A catch photo in the app's own photo folder.
    private func withCatchPhoto(_ body: (_ filename: String, _ url: URL) async throws -> Void) async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image {
            UIColor.magenta.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        let data = try #require(image.jpegData(compressionQuality: 0.9))
        let name = try #require(CatchPhotoStore.save(data, icao24: "mask01", at: Date(timeIntervalSince1970: 7)))
        defer { CatchPhotoStore.delete(filename: name) }
        try await body(name, try #require(CatchPhotoStore.url(forFilename: name)))
    }

    /// Every pin is where the user stood.
    @Test func theCatchMapIsMasked() async throws {
        let container = try hangarContainer([hangarRow()])
        let screen = try HostedScreen(NavigationStack { MapScreen() }.modelContainer(container))
        defer { screen.close() }
        let pin = try await screen.element("pin") { $0.label == "SWA1187, COMMON" }
        #expect(try await isMasked(pin.frame, in: screen))
    }

    @Test(arguments: PhotoSite.allCases)
    func catchPhotosAreMasked(_ site: PhotoSite) async throws {
        try await withCatchPhoto { name, url in
            let log = FrameLog()
            let screen = try HostedScreen(site.view(filename: name, url: url).logsFrame("photo", in: log))
            defer { screen.close() }
            #expect(try await isMasked(try log.frame("photo"), in: screen), "\(site) shows an unmasked photo")
        }
    }

    /// The screens that show those views: a photo by another route would
    /// slip past the list above.
    @Test func theDetailScreenMasksItsPhoto() async throws {
        try await withCatchPhoto { name, _ in
            let row = hangarRow(photoFilename: name)
            let container = try hangarContainer([row])
            let log = FrameLog()
            let screen = try HostedScreen(
                CatchDetailView(row: HangarRow(icao24: row.icao24, mostRecent: row, count: 1, allCatches: [row]))
                    // The card reports where its photo is.
                    .onPreferenceChange(CardFrameKey.self) { frames in
                        MainActor.assumeIsolated { log.frames["photo"] = frames[.photo] }
                    }
                    .modelContainer(container), phone: .iPhone16)
            defer { screen.close() }
            try await screen.element("photo") { $0.label == "View photo full screen" }
            let photo = try log.frame("photo")
            #expect(try await isMasked(photo, in: screen), "photo \(photo), masks \(maskedRects(in: screen))")
        }
    }

    @Test func theWrappedStoryIsMasked() async throws {
        let container = try hangarContainer(YearWrappedSample.rows(planes: 12))
        let wrapped = try #require(await YearWrapped.load(year: 2026, in: container))
        let log = FrameLog()
        let screen = try HostedScreen(
            YearWrappedView(wrapped: wrapped, onClose: {}).logsFrame("story", in: log).modelContainer(container))
        defer { screen.close() }
        #expect(try await isMasked(try log.frame("story"), in: screen))
    }
}

@MainActor
enum PhotoSite: String, CaseIterable {
    case hero, heroAimedAtThePlane, viewfinderFrame, listThumbnail, viewer, zooming

    func view(filename: String, url: URL) -> AnyView {
        switch self {
        case .hero:
            AnyView(RevealPhoto(url: url).frame(width: 300, height: 200))
        case .heroAimedAtThePlane:
            AnyView(RevealPhoto(url: url, focus: CGPoint(x: 0.2, y: 0.8)).frame(width: 300, height: 200))
        case .viewfinderFrame:
            AnyView(RevealPhoto(url: nil, provisional: UIImage(contentsOfFile: url.path)).frame(width: 300, height: 200))
        case .listThumbnail:
            AnyView(FocusThumbnail(url: url, side: 76))
        case .viewer:
            AnyView(CatchPhotoViewer(image: RevealPhoto.cachedDecode(url: url), onClose: {}))
        case .zooming:
            AnyView(HeroZoomOverlay(model: {
                let model = HeroZoomModel()
                model.heroFrame = CGRect(x: 0, y: 0, width: 375, height: 300)
                model.pinchChanged(magnification: 1.2, url: url, focus: nil)
                return model
            }()))
        }
    }
}
#endif
