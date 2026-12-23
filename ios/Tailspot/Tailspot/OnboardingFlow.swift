//
//  OnboardingFlow.swift
//  Tailspot
//
//  Three-step onboarding presented before the AR view becomes
//  reachable on first launch:
//
//   1. Welcome — brand lockup + value pitch + CTA.
//   2. Permissions — what we'll ask for and why. iOS prompts fire
//      on advance, not at the end of onboarding (testers reported
//      the end-of-flow prompt timing as confusing).
//   3. Pick a handle — seeds the public leaderboard identity.
//      Claiming it completes onboarding.
//
//  Compass-calibration coaching is NOT part of onboarding (the old
//  step 4 was removed 2026-08-13 — confusing, in the way); it lives
//  in CompassCalibrationSheet, reachable via the AR caution badge.
//
//  Completion latches in @AppStorage so subsequent launches skip
//  the flow entirely.
//

import SwiftUI
import SwiftData
import AVFoundation
import CoreLocation   // CLAuthorizationStatus cases in the permission-outcome hook
import os

// MARK: - Gate

enum Onboarding {
    static let storageKey = "tailspot.onboarding.completed"
}

/// Wraps `ContentView` so onboarding is presented on first launch
/// and `ContentView` only takes over once it completes. Lives in
/// `TailspotApp.swift` (via this view) so the root tree is unchanged.
///
/// Critical: ContentView is NOT mounted while onboarding is on
/// screen. Mounting it (even at opacity 0) fires its `.task`
/// blocks, which kick off camera / location / ADS-B requests —
/// system permission alerts would pop over the Welcome step and
/// OpenSky credits would burn before the user finished onboarding.
/// The conditional below makes the swap exclusive.
struct RootView: View {
    @AppStorage(Onboarding.storageKey) private var completed: Bool = false
    @Environment(\.modelContext) private var modelContext
    /// Existing-user migration. When the Hangar already has catches,
    /// the user predates onboarding — flip them through automatically
    /// so they aren't walled out of the AR view by a new launch screen.
    /// A COUNT, not an `@Query`: this view only needs "any at all?", and a
    /// query here loaded every catch row at launch a second time (the
    /// camera screen holds the real one).
    private var hasExistingCatches: Bool {
        ((try? modelContext.fetchCount(FetchDescriptor<Catch>())) ?? 0) > 0
    }
    @State private var didMigrate = false

    /// UI-test hook: launch the app straight into the Hangar (skipping
    /// onboarding + the camera/permission AR flow the simulator can't run) so
    /// the Sets-navigation regression test can tap through reliably. Gated on a
    /// launch argument that production never passes — see SetsNavigationUITests.
    private var uiTestHangar: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTestHangar")
    }

    /// DEBUG-only screen-recording hook: `-demoCatchReveal` opens straight
    /// on a catch reveal with a sample plane, so the card (and its flip) can
    /// be recorded in the simulator, which has no camera to catch with.
    private var demoCatchReveal: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-demoCatchReveal")
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            #if DEBUG
            if YearWrappedSample.isRequested {
                YearWrappedView(wrapped: YearWrappedSample.year(planes: YearWrappedSample.requestedPlanes),
                                onClose: {})
            } else {
                launchScreen
            }
            #else
            launchScreen
            #endif
        }
        .task {
            guard !didMigrate else { return }
            didMigrate = true
            if uiTestHangar {
                // Seed one catch so the Hangar shows its segmented Sets browser
                // (the empty state hides it). icao24 only — the Sets list shows
                // every family regardless of catch contents.
                #if DEBUG
                // With `-tailspotWrappedPlanes N`: a whole sample year, to see
                // Wrapped's banner over a real Hangar.
                if !hasExistingCatches, YearWrappedSample.hasPlanesArgument {
                    for row in YearWrappedSample.rows(planes: YearWrappedSample.requestedPlanes) {
                        modelContext.insert(row)
                    }
                    try? modelContext.save()
                    return
                }
                #endif
                if !hasExistingCatches {
                    modelContext.insert(Catch(
                        icao24: "uitest",
                        callsign: "UAL1",
                        model: "737-800",
                        manufacturer: "BOEING",
                        operatorName: "United Airlines",
                        caughtAt: Date(timeIntervalSince1970: 1_716_000_000),
                        observerLat: 37.87, observerLon: -122.27,
                        slantDistanceMeters: 5000
                    ))
                    try? modelContext.save()
                }
                return
            }
            if !completed, hasExistingCatches {
                completed = true
            }
            if !completed { LaunchTiming.onboardingShown() }
        }
    }

    @ViewBuilder
    private var launchScreen: some View {
        if uiTestHangar {
            HangarView()
        } else if demoCatchReveal {
            demoReveal
        } else if completed {
            ContentView()
        } else {
            OnboardingFlow {
                completed = true
            }
        }
    }
}

// MARK: - Flow

struct OnboardingFlow: View {
    let onFinish: () -> Void

    @State private var step: Int

    /// `initialStep` exists for the snapshot harness (render any step
    /// without tapping through) — production always starts at 0.
    init(onFinish: @escaping () -> Void, initialStep: Int = 0) {
        self.onFinish = onFinish
        _step = State(initialValue: initialStep)
    }
    @AppStorage(SpotterHandle.storageKey) private var handle: String = SpotterHandle.defaultPlaceholder
    @State private var draftHandle: String = ""
    /// Held as a @StateObject so its CLLocationManager delegate stays
    /// alive long enough for iOS to surface the prompt and receive the
    /// user's answer. Discarded when onboarding completes; ContentView
    /// then creates its own LocationManager.
    @StateObject private var locationForPermissions = LocationManager()
    @State private var permissionsRequested = false
    /// Latches the one-shot `permission_outcome` (location) event — the
    /// authorization status can re-publish without changing meaning.
    @State private var locationOutcomeReported = false
    /// Non-nil when the backend returned 409 (handle taken) during the
    /// last claim attempt.
    @State private var handleTakenError: String? = nil

    private let totalSteps = 3
    private let accountClient = TailspotAccountClient()

    /// Suggested handles offered in the handle step. Seeded with a LOCALLY
    /// randomized set so the chips are never the old deterministic four
    /// ("spotter_42", …) that every user collided on — then replaced by
    /// backend-verified-free suggestions once `loadSuggestions()` returns.
    /// Held in @State so the async load can update them; they stay fixed
    /// thereafter unless a claim comes back taken (then they refresh).
    @State private var handleSuggestions: [String] = HandleSuggestions.randomized(count: 4)
    /// Latches the one-time backend fetch so re-entering the handle step
    /// (e.g. via Back) doesn't reshuffle while the user is mid-thought.
    @State private var suggestionsLoaded = false

    var body: some View {
        ZStack {
            Brand.Color.bgPrimary.ignoresSafeArea()
            backdrop.ignoresSafeArea()
            VStack(spacing: 16) {
                // Scroll the step content so it never truncates or clips on
                // shorter iPhones (e.g. SE / 8, 667pt) — the old fixed VStack
                // compressed the title to one line ("Spot every plane ove…",
                // issue #36). The footer button stays pinned below.
                ScrollView(.vertical, showsIndicators: false) {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 80)
                }
                footer
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
        }
        // Activation funnel: record every step the user actually SEES, so
        // PostHog can show where the ~36 openers → 5 catchers leak starts
        // (nothing between "Application Opened" and first_plane_catch was
        // instrumented before). onAppear covers step 0; onChange the rest.
        .onAppear { ActivationTelemetry.fireStepViewed(step: step) }
        .onChange(of: step) { _, newStep in
            ActivationTelemetry.fireStepViewed(step: newStep)
        }
        // Location permission outcome. The camera outcome comes straight
        // from the requestAccess callback; location only surfaces through
        // the (throwaway) manager's published authorization status.
        .onChange(of: locationForPermissions.authorizationStatus) { _, status in
            guard permissionsRequested, !locationOutcomeReported,
                  status != .notDetermined else { return }
            locationOutcomeReported = true
            let granted = status == .authorizedWhenInUse || status == .authorizedAlways
            // Precise vs approximate (the "Precise Location" switch in the
            // iOS prompt). It's an app-wide setting, so a fresh
            // CLLocationManager reads the same value without touching
            // LocationManager. Only meaningful when location was granted.
            let accuracy = granted
                ? ActivationTelemetry.locationAccuracyName(CLLocationManager().accuracyAuthorization)
                : nil
            ActivationTelemetry.firePermissionOutcome(
                permission: "location", granted: granted, locationAccuracy: accuracy
            )
        }
    }

    #if DEBUG
    /// Snapshot-only mirror of `body` with the ScrollView flattened —
    /// ImageRenderer renders ScrollView content as empty (the same
    /// limitation CatchRevealView's `_snapshotScreen` works around).
    /// Production layout keeps the ScrollView for SE-height devices.
    @MainActor func _snapshotScreen(size: CGSize) -> some View {
        ZStack {
            Brand.Color.bgPrimary
            backdrop
            VStack(spacing: 16) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 80)
                Spacer(minLength: 0)
                footer
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
        }
        .frame(width: size.width, height: size.height)
    }
    #endif

    private var backdrop: some View {
        ZStack {
            // Subtle cyan radial near the top.
            RadialGradient(
                gradient: Gradient(colors: [Brand.Color.cyan.opacity(0.08), .clear]),
                center: UnitPoint(x: 0.5, y: 0.25),
                startRadius: 0,
                endRadius: 360
            )
            // Magenta radial near the lower half — adds depth on
            // dark surfaces, mirrors the canvas backdrop.
            RadialGradient(
                gradient: Gradient(colors: [Brand.Color.alertAdvisory.opacity(0.06), .clear]),
                center: UnitPoint(x: 0.5, y: 0.75),
                startRadius: 0,
                endRadius: 320
            )
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case 0: welcomeStep
        case 1: permissionsStep
        default: handleStep
        }
    }

    // MARK: - Step 1: Welcome

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            lockup
            stepLabel("STEP 1 / 3")
            Text("Spot every plane overhead.")
                .brandDisplayFont()
                .foregroundStyle(Brand.Color.textPrimary)
                .multilineTextAlignment(.leading)
            Text("Point your phone at the sky. Tailspot uses live ADS-B data to identify the aircraft you're looking at, then lets you catch it to your Hangar.")
                .font(Brand.Font.body)
                .foregroundStyle(Brand.Color.textSecondary)
            arViewportHint
        }
    }

    /// A miniature of the actual AR experience — the real `LockBrackets`
    /// + callsign pill (mirroring `PlaneLabel`'s ambient styling) over a
    /// dusk-sky viewport, with a second dimmed label for depth. Replaced
    /// the collection-card mock (2026-07-20 feedback): the card is the
    /// reward, but THIS is the app experience the welcome step promises.
    private var arViewportHint: some View {
        ZStack {
            // Dusk sky: deep navy up top settling toward the horizon, with
            // a faint warm band low — evening light, not a black void.
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.04, green: 0.07, blue: 0.15), location: 0),
                    .init(color: Color(red: 0.09, green: 0.13, blue: 0.24), location: 0.62),
                    .init(color: Color(red: 0.23, green: 0.19, blue: 0.25), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )

            // The spotted plane: silhouette inside the REAL HUD brackets,
            // callsign pill beneath — the ambient (unpinned) label look.
            VStack(spacing: 2) {
                ZStack {
                    Image(systemName: "airplane")
                        .font(.system(size: 30, weight: .regular))
                        .foregroundStyle(.white.opacity(0.85))
                        .rotationEffect(.degrees(-18))
                    LockBrackets(boxSize: 84, color: Brand.Color.cyan,
                                 opacity: 0.9, lineWidth: 2)
                }
                HStack(spacing: 4) {
                    Text("UAL248")
                        .font(Brand.Font.mono(size: 9, weight: .bold))
                        .foregroundStyle(Brand.Color.cyan)
                    Text("· \(Rarity.rare.label)")
                        .font(Brand.Font.mono(size: 8, weight: .semibold))
                        .foregroundStyle(Rarity.rare.tint)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Brand.Color.bgPrimary.opacity(0.55),
                            in: .rect(cornerRadius: 4))
            }
            .offset(x: -38, y: -16)

            // A second, farther plane — dimmed the way the HUD dims
            // non-primary labels — so the sky reads as live, not staged.
            VStack(spacing: 2) {
                ZStack {
                    Image(systemName: "airplane")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.white.opacity(0.5))
                        .rotationEffect(.degrees(8))
                    LockBrackets(boxSize: 40, color: Brand.Color.cyan,
                                 opacity: 0.45, lineWidth: 1.5)
                }
                Text("SKW3412")
                    .font(Brand.Font.mono(size: 7, weight: .bold))
                    .foregroundStyle(Brand.Color.cyan.opacity(0.6))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(Brand.Color.bgPrimary.opacity(0.45),
                                in: .rect(cornerRadius: 3))
            }
            .offset(x: 96, y: 52)
        }
        .frame(height: 250)
        .clipShape(.rect(cornerRadius: Brand.Radius.card))
        .overlay(
            RoundedRectangle(cornerRadius: Brand.Radius.card)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
        .padding(.top, 18)
        .accessibilityHidden(true)   // decorative; the copy above says it all
    }

    // MARK: - Step 2: Permissions

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            stepLabel("STEP 2 / 3 · PERMISSIONS")
            Text("Three things we need to read the sky.")
                .brandDisplayFont()
                .foregroundStyle(Brand.Color.textPrimary)
            VStack(spacing: 10) {
                permissionRow(glyph: "location.fill",  title: "Location, while in use",
                              body: "Match your viewing angle against live flight positions. Not retained as history.")
                permissionRow(glyph: "camera.fill",    title: "Camera",
                              body: "Used for AR overlay only. Tailspot never records or transmits the camera feed.")
                permissionRow(glyph: "gyroscope",      title: "Motion & orientation",
                              body: "Read which way you're aiming so the labels match the plane in view.")
            }
            .padding(.top, 4)
        }
    }

    private func permissionRow(glyph: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: glyph)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Brand.Color.cyan)
                .frame(width: 28, height: 28)
                .background(Brand.Color.cyan.opacity(0.12), in: .rect(cornerRadius: Brand.Radius.chip))
                // The title restates the glyph; keep VoiceOver from
                // reading the raw SF Symbol name.
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    // A semantic text style (not a fixed point size) so
                    // the row title scales with Dynamic Type like its body.
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.Color.textPrimary)
                Text(body)
                    .font(Brand.Font.caption)
                    .foregroundStyle(Brand.Color.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Brand.Color.bgElevated, in: .rect(cornerRadius: Brand.Radius.row))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Step 3: Handle

    private var handleStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepLabel("FINAL STEP · PUBLIC HANDLE")
            Text("Pick a handle.")
                .brandDisplayFont()
                .foregroundStyle(Brand.Color.textPrimary)
            Text("Shown on the global leaderboard.")
                .font(Brand.Font.body)
                .foregroundStyle(Brand.Color.textSecondary)

            // Input row + inline availability pill.
            VStack(alignment: .leading, spacing: 6) {
                Text("HANDLE")
                    .font(Brand.Font.mono(size: 10, weight: .semibold, relativeTo: .caption2))
                    .tracking(1.2)
                    .foregroundStyle(Brand.Color.textTertiary)
                HStack {
                    Text("@")
                        .font(Brand.Font.mono(size: 22, weight: .bold, relativeTo: .title2))
                        .foregroundStyle(Brand.Color.textTertiary)
                        .accessibilityHidden(true)
                    TextField("spotter_42", text: $draftHandle)
                        .font(Brand.Font.mono(size: 22, weight: .bold, relativeTo: .title2))
                        .foregroundStyle(Brand.Color.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Handle")
                        .onChange(of: draftHandle) { _, _ in handleTakenError = nil }
                    if !draftHandle.isEmpty {
                        availabilityPill
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(Brand.Color.bgElevated, in: .rect(cornerRadius: Brand.Radius.row))
                .overlay(
                    RoundedRectangle(cornerRadius: Brand.Radius.row)
                        .strokeBorder(
                            handleIsValid
                                ? Brand.Color.alertNormal.opacity(0.35)
                                : (draftHandle.isEmpty
                                   ? Color.clear
                                   : Brand.Color.alertCaution.opacity(0.45)),
                            lineWidth: 1
                        )
                )
                Text("Letters, numbers, underscores. 3–20 characters.")
                    .font(Brand.Font.caption)
                    .foregroundStyle(Brand.Color.textTertiary)
                if let takenMsg = handleTakenError {
                    Label(takenMsg, systemImage: "exclamationmark.circle.fill")
                        .font(Brand.Font.caption)
                        .foregroundStyle(Brand.Color.alertCaution)
                }
            }

            // Suggestion chips.
            VStack(alignment: .leading, spacing: 8) {
                Text("SUGGESTIONS")
                    .font(Brand.Font.mono(size: 10, weight: .semibold, relativeTo: .caption2))
                    .tracking(1.2)
                    .foregroundStyle(Brand.Color.textTertiary)
                LazyVGrid(
                    columns: [GridItem(.flexible()), GridItem(.flexible())],
                    spacing: 8
                ) {
                    ForEach(handleSuggestions, id: \.self) { s in
                        Button {
                            draftHandle = s
                        } label: {
                            HStack(spacing: 2) {
                                Text("@")
                                    .foregroundStyle(Brand.Color.textTertiary)
                                Text(s)
                                    .foregroundStyle(Brand.Color.textPrimary)
                            }
                            .font(Brand.Font.mono(size: 13, weight: .semibold, relativeTo: .footnote))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Brand.Color.bgElevated, in: .rect(cornerRadius: Brand.Radius.row))
                            .overlay(
                                RoundedRectangle(cornerRadius: Brand.Radius.row)
                                    .strokeBorder(Brand.Color.cyan.opacity(0.20), lineWidth: 1)
                            )
                            // Visible chip stays ~36 pt; the frame grows the
                            // HIT region to the 44 pt HIG minimum.
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        // Replace the local randomized chips with backend-verified-free
        // suggestions the first time this step appears. Best-effort.
        .task { await loadSuggestions() }
    }

    /// Compact status pill rendered inside the handle field. Reads
    /// "● TOO SHORT" when length is wrong, "● BAD CHARS" when characters
    /// are invalid — and renders NOTHING when the draft is well-formed.
    /// The old "● AVAILABLE" pill promised the server's answer with only
    /// a local format check in hand (real uniqueness is enforced at claim
    /// time: the backend 409 → inline "taken" error), so a quiet field
    /// plus an enabled button is now the whole "go" signal (error-copy
    /// pass, 2026-08-14). The suggestion chips remain separately
    /// pre-filtered to free names by the backend.
    @ViewBuilder
    private var availabilityPill: some View {
        let label: String? = {
            let t = draftHandle.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count < 3 { return "TOO SHORT" }
            if t.count > 20 { return "TOO LONG" }
            return handleIsValid ? nil : "BAD CHARS"
        }()
        if let label {
            HStack(spacing: 4) {
                Circle().fill(Brand.Color.alertCaution).frame(width: 6, height: 6)
                Text(label)
                    .font(Brand.Font.mono(size: 9, weight: .bold, relativeTo: .caption2))
                    .tracking(0.8)
                    .foregroundStyle(Brand.Color.alertCaution)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Brand.Color.alertCaution.opacity(0.12), in: .capsule)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 14) {
            progressBar
            primaryButton
            if step > 0 {
                // textSecondary (not tertiary) — a primary navigation
                // affordance shouldn't sit at the lowest contrast tier;
                // the 44 pt frame gives it a full-height hit target.
                Button {
                    withAnimation { step -= 1 }
                } label: {
                    Text("Back")
                        .font(Brand.Font.caption)
                        .foregroundStyle(Brand.Color.textSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var progressBar: some View {
        HStack(spacing: 6) {
            ForEach(0..<totalSteps, id: \.self) { i in
                Rectangle()
                    .fill(i <= step ? Brand.Color.cyan : Brand.Color.bgElevated)
                    .frame(maxWidth: .infinity)
                    .frame(height: 3)
                    .clipShape(Capsule())
            }
        }
    }

    private var primaryButton: some View {
        // Inactive = the handle step before a valid handle is typed. It
        // reads as a quiet elevated slab with a dim label, not a faded
        // cyan one (cyan at 60% over navy looked broken, not waiting).
        let inactive = step == 2 && !handleIsValid
        return Button {
            advance()
        } label: {
            HStack {
                Text(primaryButtonTitle)
                    .font(Brand.Font.button)
                if step < totalSteps - 1 {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 14, weight: .bold))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .foregroundStyle(inactive ? Brand.Color.textSecondary : .black.opacity(0.88))
            // Buttons sit on the `row` radius (Brand.Radius doc); no glow.
            .background(inactive ? Brand.Color.bgElevated : Brand.Color.cyan,
                        in: .rect(cornerRadius: Brand.Radius.row))
            // A hairline edge so the inactive slab still reads as a button.
            .overlay(RoundedRectangle(cornerRadius: Brand.Radius.row)
                .strokeBorder(Brand.Color.textPrimary.opacity(inactive ? 0.10 : 0), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(inactive)
        .animation(.easeOut(duration: 0.15), value: handleIsValid)
    }

    private var primaryButtonTitle: String {
        switch step {
        case 0: return "Get started"
        // "Continue", not "Allow …" — App Review 5.1.1(iv) rejects priming
        // screens whose CTA pre-commits the user to granting (2026-08-03).
        case 1: return "Continue"
        default: return "Claim handle"
        }
    }

    /// Handle validation. Letters/digits/underscore, length 3-20.
    private var handleIsValid: Bool {
        let t = draftHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...20).contains(t.count) else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        return t.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private func advance() {
        switch step {
        case 1:
            requestSystemPermissions()
            withAnimation { step += 1 }
        case 2:
            // Claim before finishing — a 409 shows the inline error and
            // keeps the user here; success/offline completes onboarding.
            let trimmed = draftHandle.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { await claimHandleIfNeeded(trimmed) }
        default:
            withAnimation { step += 1 }
        }
    }

    /// Fire the funnel's completion event and latch onboarding done —
    /// the handle step is the last step, so a settled claim IS completion.
    private func finish(claimResult: String) {
        ActivationTelemetry.fireCompleted(claimResult: claimResult)
        onFinish()
    }

    /// Attempt to claim `trimmed` on the backend. On success (or no backend
    /// conflict) persist locally and complete onboarding. On 409 (taken), set
    /// `handleTakenError` so the UI shows an inline error and the user stays
    /// on the handle step.
    private func claimHandleIfNeeded(_ trimmed: String) async {
        // Already confirmed on the server in a run that didn't latch
        // completion — no second network claim.
        if UserDefaults.standard.string(forKey: SpotterHandle.confirmedKey) == trimmed {
            finish(claimResult: "success")
            return
        }
        do {
            let deviceId = try await accountClient.ensureRegistered()
            try await accountClient.claimHandle(trimmed)
            // Success — persist locally and record the backend confirmation so
            // HandleSyncer knows this handle is already on the server.
            handle = trimmed
            UserDefaults.standard.set(trimmed, forKey: SpotterHandle.confirmedKey)
            handleTakenError = nil
            // Identify to the canonical server device id (established by
            // `ensureRegistered()` above) and `$set` the handle in ONE call. For
            // a first-time user this is the SDK's first identify, so PostHog
            // aliases the prior anonymous activity into the server-id person —
            // one person, handle attached. See AnalyticsIdentity.
            Analytics.identify(deviceId, handle: trimmed)
            Analytics.capture("handle_claimed", ["result": .string("success")])
            finish(claimResult: "success")
        } catch AccountError.handleTaken {
            handleTakenError = "@\(trimmed) is already taken. Try a different handle."
            Analytics.capture("handle_claimed", ["result": .string("taken")])
            // Offer a fresh set of verified-free chips so the user has a quick out.
            await refreshSuggestions()
        } catch AccountError.handleNotAllowed {
            // Server validation / profanity rejection (422) — terminal for this
            // handle. Do NOT fall into the offline fallback: persisting a
            // rejected handle stranded it locally with HandleSyncer re-claiming
            // it every foreground, forever (GA hardening, 2026-07-20).
            handleTakenError = "That handle isn't allowed. Try a different one."
            Analytics.capture("handle_claimed", ["result": .string("not_allowed")])
            await refreshSuggestions()
        } catch {
            // Network/auth failure — persist locally anyway and move on.
            // The handle claim can be retried from Settings later.
            Log.ui.error("Onboarding: handle claim failed (non-fatal): \(error, privacy: .public)")
            handle = trimmed
            handleTakenError = nil
            finish(claimResult: "offline_fallback")
        }
    }

    /// Fetch backend-verified-free suggestions once and replace the local
    /// randomized fallback. Best-effort: on any failure (offline, or the
    /// backend endpoint not yet deployed) we keep the randomized fallback, so
    /// the chips are never the old deterministic set regardless.
    private func loadSuggestions() async {
        guard !suggestionsLoaded else { return }
        suggestionsLoaded = true
        do {
            let fetched = try await accountClient.suggestHandles(count: 4)
            if !fetched.isEmpty { handleSuggestions = fetched }
        } catch {
            Log.ui.notice("Onboarding: suggestion fetch failed; keeping local fallback: \(error, privacy: .public)")
        }
    }

    /// Replace the chips with a fresh free set after a claim came back taken.
    /// Falls back to a new local randomized set if the backend is unreachable.
    private func refreshSuggestions() async {
        do {
            let fetched = try await accountClient.suggestHandles(count: 4)
            handleSuggestions = fetched.isEmpty ? HandleSuggestions.randomized(count: 4) : fetched
        } catch {
            handleSuggestions = HandleSuggestions.randomized(count: 4)
        }
    }

    /// Fire camera + location prompts when the user advances out of the
    /// permissions step. iOS surfaces them modally and queues automatically,
    /// so the user dismisses both before the next step appears. CMMotion
    /// doesn't gate on permission so there's no prompt for the motion row.
    private func requestSystemPermissions() {
        guard !permissionsRequested else { return }
        permissionsRequested = true
        // The callback runs on an arbitrary queue; Analytics.capture is
        // nonisolated + thread-safe (the PostHog SDK queues internally).
        AVCaptureDevice.requestAccess(for: .video) { granted in
            ActivationTelemetry.firePermissionOutcome(permission: "camera", granted: granted)
        }
        locationForPermissions.requestPermissionAndStart()
    }

    // MARK: - Bits

    private var lockup: some View {
        HStack(spacing: 10) {
            Image(systemName: "airplane")
                .font(.system(size: 22))
                .foregroundStyle(Brand.Color.cyan)
                .accessibilityHidden(true)
            Text("TAILSPOT")
                .font(Brand.Font.mono(size: 22, weight: .bold, relativeTo: .title2))
                .tracking(3)
                .foregroundStyle(Brand.Color.textPrimary)
        }
    }

    private func stepLabel(_ text: String) -> some View {
        Text(text)
            .font(Brand.Font.mono(size: 10, weight: .semibold, relativeTo: .caption2))
            .tracking(1.4)
            .foregroundStyle(Brand.Color.cyan)
    }
}

#Preview {
    OnboardingFlow(onFinish: {})
}


#if DEBUG
private extension RootView {
    /// The `-demoCatchReveal` card: a long-haul widebody with a route, a
    /// streak and an entry number, like a typical catch.
    var demoReveal: some View {
        var reveal = CatchRevealView(
            plane: CardPlane(callsign: "BAW6B", model: "Boeing 777-300ER",
                             carrier: "British Airways", rarity: .common, type: .wide,
                             altText: "10,350 ft", speedText: "345 mph",
                             originIcao: "SFO", destIcao: "LHR",
                             originName: "San Francisco", destName: "London",
                             icao24: "400ac2"),
            entryNumber: 523, onDismiss: {}, onViewInHangar: {})
        reveal.streakDays = 7
        return reveal
    }
}
#else
private extension RootView {
    var demoReveal: some View { EmptyView() }
}
#endif
