//
//  OnboardingSnapshotTests.swift
//  TailspotTests
//
//  Visual-pass harness for the onboarding re-do (PLAN §9 #3 phase 2).
//  Renders every onboarding step and every permission-recovery variant to
//  PNGs via ImageRenderer so the layout can be eyeballed off-device.
//  NOT an assertion test: it writes images to /private/tmp/tailspot_snaps
//  and passes. Review the PNGs after running.
//

#if DEBUG
import Testing
import SwiftUI
import UIKit
@testable import Tailspot

@MainActor
@Suite("Onboarding snapshots (visual pass)")
struct OnboardingSnapshotTests {

    private let screen = CGSize(width: 393, height: 852)
    private let smallScreen = CGSize(width: 375, height: 667)   // SE-class height

    private func write(_ view: some View, _ name: String) {
        let dir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        if let image = renderer.uiImage, let png = image.pngData() {
            try? png.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }

    @Test func renderOnboardingSteps() {
        for step in 0...2 {
            let view = OnboardingFlow(onFinish: {}, initialStep: step)
                ._snapshotScreen(size: screen)
            write(view, "onboarding_step\(step)_\(ActivationTelemetry.stepName(step))")
        }
        // The (now-final) handle step on an SE-class height — the class of
        // device that clipped the old fixed-VStack flow (issue #36).
        let view = OnboardingFlow(onFinish: {}, initialStep: 2)
            ._snapshotScreen(size: smallScreen)
        write(view, "onboarding_step2_handle_se")
    }

    /// Each welcome catch on its own, so both photos and both label
    /// positions can be checked (the step itself only renders the first).
    @Test func renderWelcomeCatchPictures() {
        for shot in WelcomeCatchPicture.shots {
            #expect(UIImage(named: shot.image) != nil, "\(shot.image) is missing from the asset catalog")
        }
        #expect(WelcomeCatchPicture.shots.count == 2)
        for (i, shot) in WelcomeCatchPicture.shots.enumerated() {
            let view = WelcomeCatchPicture(startAt: i)
                .frame(width: 337)
                .padding(20)
                .background(Brand.Color.bgPrimary)
            write(view, "onboarding_welcome_picture_\(shot.callsign)")
        }
    }

    @Test func renderPermissionRecoveryVariants() {
        let variants: [(String, Bool, Bool)] = [
            ("camera", true, false),
            ("location", false, true),
            ("both", true, true),
        ]
        for (name, cam, loc) in variants {
            let view = ZStack {
                Brand.Color.bgPrimary
                PermissionRecoveryCard(cameraDenied: cam, locationDenied: loc)
            }
            .frame(width: screen.width, height: screen.height)
            write(view, "recovery_\(name)_denied")
        }
    }
}

/// The line under the handle field: the rule when the draft is fine, and
/// which part of it is broken when it is not.
@Suite("Onboarding handle rule line")
struct OnboardingHandleRuleTests {

    @Test func emptyAndWellFormedDraftsHaveNoProblem() {
        #expect(OnboardingFlow.handleRuleProblem("") == nil)
        #expect(OnboardingFlow.handleRuleProblem("   ") == nil)
        #expect(OnboardingFlow.handleRuleProblem("spotter_42") == nil)
        #expect(OnboardingFlow.handleRuleProblem("abc") == nil)
        #expect(OnboardingFlow.handleRuleProblem(String(repeating: "a", count: 20)) == nil)
    }

    @Test func aBrokenDraftSaysWhichPartIsWrong() {
        #expect(OnboardingFlow.handleRuleProblem("ab")
                == "Too short. Use 3 to 20 letters, numbers or underscores.")
        #expect(OnboardingFlow.handleRuleProblem(String(repeating: "a", count: 21))
                == "Too long. Use 3 to 20 letters, numbers or underscores.")
        #expect(OnboardingFlow.handleRuleProblem("no spaces")
                == "Use only letters, numbers and underscores.")
        // Bad characters win over length: fixing them is the first step.
        #expect(OnboardingFlow.handleRuleProblem("a!")
                == "Use only letters, numbers and underscores.")
    }
}
#endif
