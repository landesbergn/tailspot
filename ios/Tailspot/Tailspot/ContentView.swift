//
//  ContentView.swift
//  Tailspot
//
//  Day 2 POC: camera background + sensor readout (top) + scrollable list
//  of nearby aircraft with their bearing/elevation/distance from us
//  (bottom). No projected labels yet — that's Day 3.
//

import SwiftUI
import SwiftData
import UIKit
import AVFoundation
import CoreLocation   // CLAuthorizationStatus cases in the denied-recovery check
import StoreKit       // \.requestReview environment action (the review ask)
import os

struct ContentView: View {
    /// Camera FOV at 1× zoom (approximate for iPhone 16 main wide camera
    /// in portrait). The effective FOV passed to projection math is
    /// these divided by the current `zoom` factor — at 2× the visible
    /// world halves horizontally and vertically. Refine when we query
    /// `AVCaptureDevice.activeFormat.videoFieldOfView` (which gives
    /// only horizontal); for v0 the approximation is good enough.
    private static let baseHfovDeg: Double = 56
    private static let baseVfovDeg: Double = 72

    /// Compass accuracy must exceed this (degrees) for the caution
    /// badge to be considered. Bumped from 10° to 25° because typical
    /// urban CL readings are 10–20° even when the compass is fine —
    /// 10° fired the badge constantly. At 25° the bracket-vs-plane
    /// offset is unambiguously visible to the user, so the warning
    /// carries information.
    private static let compassBadThreshold: Double = 25
    /// Hysteresis floor: once the badge is up, accuracy must improve
    /// below this to dismiss. Prevents flicker when readings hover
    /// at the bad threshold. Shared with the calibration sheet via
    /// `CompassAccuracy.goodDeg` so the two can't disagree again.
    private static let compassGoodThreshold: Double = CompassAccuracy.goodDeg
    /// Seconds of continuously-bad readings before the badge appears.
    /// A momentary spike (passing under a bridge, briefly near a car)
    /// shouldn't surface a warning.
    private static let compassBadDebounce: TimeInterval = 4.0

    @Environment(\.modelContext) private var modelContext
    /// Drives lifecycle teardown: when the app resigns active we stop the
    /// motion + ADS-B loops (no one's looking, no network worth running);
    /// on return to active we restart them. See the `.onChange(of:
    /// scenePhase)` handler below. (The app-level scenePhase handler in
    /// TailspotApp owns the upload/sync-on-foreground side, separately.)
    @Environment(\.scenePhase) private var scenePhase
    /// Read only for the Leaders button's discovery dot. Optional because
    /// snapshot harnesses don't inject it.
    @Environment(ChallengesModel.self) private var challenges: ChallengesModel?
    @StateObject private var location = LocationManager()
    @StateObject private var motion = MotionManager()
    @StateObject private var adsb = ADSBManager()
    /// LEGACY catch mode only (`CatchMode.legacy`): the tap-to-pin state
    /// machine. Stays `.idle` for the whole session while the frame mode
    /// is live — nothing calls `update`/`forceLock` on it there.
    @StateObject private var lockOn = LockOnEngine()
    /// Steadies the capture button's press between frames (see `PressHold`).
    /// A plain reference in @State: ticking it never invalidates the view.
    @State private var pressHold = PressHold()
    /// Catch-rule feature flag (see `CatchMode.swift`). `catchMode` is
    /// what the view actually runs: the PostHog `frame-is-the-catch` flag,
    /// unless this Debug install has a wrench override (Release ignores
    /// the override). The wrench-panel `catchModeRow` is the override's
    /// only writer; `reconcileCatchMode` clears the outgoing mode's state
    /// whenever the effective mode changes, whichever side changed it.
    @AppStorage(CatchMode.storageKey) private var catchModeOverrideRaw: String?
    private let catchModeFlag = CatchModeFlag.shared
    private var catchMode: CatchMode {
        CatchMode.effective(override: catchModeOverrideRaw, remoteEnabled: catchModeFlag.remoteEnabled)
    }
    /// The mode whose state (pins, assertions) is currently live — lags
    /// `catchMode` until `reconcileCatchMode` clears the old mode's state.
    @State private var appliedCatchMode: CatchMode?
    /// Set when the app reaches `.background`; the next `.active` consumes
    /// it to start a new catch-rule session. (The return goes background →
    /// INACTIVE → active, so `oldPhase` alone never reads `.background`.)
    @State private var catchModeSessionEnded = false
    /// LEGACY catch mode: metadata for the engine's current target, fetched
    /// the moment it changes (the ambient prefetch re-keys only when
    /// `observed` republishes, ~1 Hz). Always nil in frame mode, where the
    /// engine stays idle.
    @State private var lockedMetadata: AircraftMetadata?
    /// Field-session recorder for replay/regression. Off by default;
    /// the debug overlay carries a tap-to-start row. When active a 1 Hz
    /// task captures the current sensor state + visible aircraft and
    /// appends a tick line to `Documents/replays/replay-<utc>.jsonl`.
    @StateObject private var recorder = ReplayRecorder()
    /// Captures the session's os.Logger output to a `.log` paired with the
    /// recording (U3); driven by the same record toggle as the recorder.
    @State private var logCapture = LogCapture()
    @State private var cameraAuthorized = false
    /// True only after an explicit camera denial (vs. not-yet-asked) — the
    /// difference between "wait for the prompt" and "show Open Settings".
    @State private var cameraDenied = false
    /// Hidden by default. Tap the small wrench glyph in the top-right
    /// to reveal the sensor readout (top) + nearby-aircraft list
    /// (bottom). Field-testing UI is intentionally clean; raw sensor
    /// dumps are for inspection, not normal use.
    /// Debug builds can open with the wrench panel showing (launch argument
    /// `-tailspotShowDebugPanel`), so the panel can be screenshotted in the
    /// Simulator without a tap. Release always starts with it closed.
    @State private var showDebug = ContentView.debugPanelOpenAtLaunch
    private static var debugPanelOpenAtLaunch: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-tailspotShowDebugPanel")
        #else
        false
        #endif
    }
    #if DEBUG
    /// Cycles the debug "Simulate catch" preset (tier) on each tap.
    @State private var simCatchIndex = 0
    /// Bumped to force the wrench panel's STREAK row to re-read the
    /// override, which lives in UserDefaults where SwiftUI can't see it.
    @State private var streakDebugRefresh = 0
    /// Last line the STREAK row printed (permission state, what's queued,
    /// or the result of a manual fire).
    @State private var streakDebugStatus = "—"
    #endif
    /// Which full-height surface is up over the AR view: the Hangar (bottom
    /// left), the Leaderboard (bottom right) or the Profile (account button,
    /// top right). nil = none. One enum instead of one Bool per sheet so a
    /// third surface didn't cost the body another `.sheet` + `.onChange`
    /// chain link — see PrimarySheet.swift for why that matters here.
    @State private var primarySheet: PrimarySheet?
    /// Becomes true only after the Hangar/Profile presentation controller has
    /// completed its opening transition. Their request flags flip at tap time,
    /// before SwiftUI has a sheet ready to cover the camera; using those flags
    /// directly for camera occlusion detaches the preview and exposes its black
    /// backing view.
    @State private var primarySheetVisible = false
    /// Turns the primary sheet's content on as the native opening transition
    /// begins. Kept separate from `primarySheetVisible` so the content can fade
    /// with the sheet before the camera is stopped at presentation completion.
    @State private var primarySheetContentVisible = false
    /// Opaque brand wash over the presenting AR view. It fades over the live
    /// camera as Hangar/Profile enters, then stays in place while the capture
    /// session is stopped so the preview's black backing is never exposed.
    @State private var primarySheetBackdropOpaque = false
    /// Drives the compass calibration sheet. Tapping the AR
    /// caution badge sets this true; the sheet explains what's
    /// wrong and shows the figure-8 calibration motion.
    @State private var showCompassSheet = false
    /// Lightweight @Query used only to render the catch-count badge
    /// on the Hangar button. HangarView runs its own @Query for the
    /// actual list — keeping these separate means ContentView's body
    /// doesn't re-evaluate the full sorted list on every catch.
    @Query private var catches: [Catch]
    /// Cache of metadata for every visible plane. Powers the ambient
    /// per-plane label's rarity teaser — without prefetch, every
    /// non-pinned label would render "COMMON" until that plane became
    /// the pin. Driven by a `.task(id:)` keyed on the sorted set of
    /// visible icao24s; the MetadataCache actor dedupes hits across
    /// re-runs so this is cheap after the first fill.
    @State private var ambientMetadata: [String: AircraftMetadata?] = [:]
    /// Camera zoom factor. 1.0 = default wide. Pinch gesture below
    /// drives the binding; CameraPreview applies it via
    /// AVCaptureDevice.videoZoomFactor. The projection math also reads
    /// this to shrink the effective FOV so lock brackets stay glued
    /// to planes as the user zooms in.
    @State private var zoom: CGFloat = 1.0
    /// Zoom at the moment the current pinch started — the gesture's
    /// `magnification` value is a *relative* scale (1.0 at gesture
    /// start), so we multiply against this to get the new absolute zoom.
    @State private var zoomGestureBase: CGFloat = 1.0
    /// User-asserted planes (frame-is-the-catch, 2026-08-28): icao24 →
    /// the last instant the plane was confirmed on frame (or the assert
    /// time, until the 1 Hz prune first sees it). An assertion is the
    /// user saying "there's a plane here you're not showing me" — a tap
    /// on a faint-tier label, or an empty-sky tap whose diagnosis says
    /// `filtered` / `off-frame` (the FDX1268 / DAL972 rescue classes).
    /// Asserted planes label bright, are guaranteed a press slot, and
    /// are exempt from the occlusion demote. Lifetime (D5): refreshed
    /// while the plane projects onto the frame, dropped after
    /// `assertedGraceSeconds` off-frame or the moment it leaves the
    /// data — pruned at 1 Hz in the ambient poll task, never in `body`.
    @State private var assertedPlanes: [String: Date] = [:]
    /// Frame mode: planes the user tapped OUT of the press (2026-12-12,
    /// reopening D7) → the last instant each was on frame. A skipped plane
    /// is never a press member and draws the grey SKIPPED label; tapping
    /// it again restores it. Same lifetime as an assertion (on frame +
    /// `assertedGraceSeconds`), and every skip clears once a catch
    /// finishes. A plane is never both asserted and skipped.
    @State private var skippedPlanes: [String: Date] = [:]
    /// Set at the press; the 1 Hz prune clears `skippedPlanes` once the
    /// capture is no longer in flight (so the label doesn't relight while
    /// the shutter is still working).
    @State private var clearSkipsAfterCatch = false
    /// LEGACY catch mode only: the tap-pinned plane. Overrides the
    /// center-driven closest-target heuristic; tap-elsewhere clears,
    /// tap-same-plane toggles off, the plane leaving visibility clears
    /// (via the `.onChange(of: lockOn.state.targetIcao24)` housekeeping). Taps drive `forceLock()` on the
    /// engine — the only way into `.locked`. Always nil in the frame mode.
    @State private var pinnedIcao: String?
    /// LEGACY catch mode only: tap-to-reveal (2026-06-19) — a plane the
    /// user tapped even though the visibility filter hid it (the FDX1268
    /// class). Surfaced as visible for labeling / lock / catch only while
    /// it is the pin; always kept equal to `pinnedIcao` while set, cleared
    /// together with it. The frame mode's equivalent is `assertedPlanes`.
    /// Strong whole-frame not-sky suppression overrides both escape hatches.
    @State private var revealedIcao: String?
    /// The AR view's current size, captured from the GeometryReader so
    /// the 1 Hz asserted-plane prune can project without a body pass.
    @State private var arScreenSize: CGSize = .zero
    /// Bridges to `PreviewView` so the auto-catch path can grab a
    /// still photo. `PreviewView.bridgeCapture(to:)` installs the
    /// capture closure at `makeUIView` time. Held via `@State` (not
    /// `@StateObject`) — it's a one-method mailbox, not a publisher.
    @State private var captureBridge = CameraCaptureBridge()
    /// Frame tap for visual confirmation — same mailbox pattern as
    /// captureBridge. Wired to the pipeline in the root `.task` below.
    @State private var frameBridge = CameraFrameBridge()
    /// Visual confirmation: detector + tracker behind the camera tap
    /// (SWIFT-DESIGN.md). Publishes per-icao corrected positions that the
    /// lock bracket prefers over the geometric prediction.
    @StateObject private var visualConfirm = VisualConfirmationPipeline()
    #if DEBUG
    /// Aim eval tripod mode (wrench switch "Tripod recording").
    @StateObject private var tripod = TripodCapture()
    #endif
    /// Guards re-entry of the capture button while a catch is in
    /// flight. Cleared when the user dismisses the reveal sheet.
    /// NOTE: T7 un-wired the read at the button site when collapsing
    /// the multi-button chrome. T8 will re-wire inside the new merged
    /// `performCatch(mode:)`. Reveal-dismiss callbacks still clear it.
    @State private var captureInFlight = false
    /// Streak notification pre-prompt, staged by the catch path when the
    /// just-landed catch made the streak worth protecting (eligibility in
    /// `StreakReminders.shouldOfferAsk`) and promoted at reveal dismiss.
    /// The value is the current streak the card quotes.
    /// Carries the re-offer details when this is the one second chance for
    /// a "Not now" decliner (`StreakReminders.reoffer`).
    @State private var pendingStreakAsk: StreakReminders.Offer? = nil
    /// The presented pre-prompt card (nil = hidden). One-shot: presenting
    /// latches `StreakReminders.permissionAskedKey` (or, for the re-offer,
    /// `reofferUsedKey`) immediately, so a kill mid-card still counts.
    @State private var streakAsk: StreakReminders.Offer? = nil
    /// True while the visible card was forced by the wrench's 🔔 Ask —
    /// keeps the ask-shown/response events real-promotions-only (the
    /// debug-seam rule: debug paths stay out of telemetry).
    @State private var streakAskFromDebug = false
    /// Strong whole-frame not-sky evidence suppresses ambient labels after
    /// a sustained spell. There is deliberately no user-facing warning:
    /// the classifier is useful as a conservative visibility guard, not as
    /// an accusation or a catch gate.
    @State private var suppressAmbientLabels = false
    @State private var notSkyStreak = 0
    /// When suppression began — feeds the legacy `indoor_hint_cleared`
    /// duration event so the historical signal stays continuous.
    @State private var labelsSuppressedAt: Date?
    /// Latched compass warning. Set true after `compassBadDebounce`
    /// seconds of continuously-bad readings; cleared when accuracy
    /// crosses back under `compassGoodThreshold`. Drives the
    /// caution badge so the badge isn't flicker-driven by every CL
    /// heading update.
    @State private var showCompassWarning = false
    /// Debounce task that flips `showCompassWarning` to true after
    /// the bad-reading streak is long enough. Cancelled on any good
    /// reading so we don't show a stale warning after the compass
    /// settles.
    @State private var compassDebounceTask: Task<Void, Never>?
    /// Carries the card-reveal moment data when a catch just landed.
    /// Non-nil → full-screen reveal sheet is presented. Set inside
    /// `performCatch(mode:)` via `presentReveal`; cleared by the user
    /// via the reveal's dismiss buttons.
    @State private var pendingReveal: PendingReveal?
    /// Tailspot Wrapped is open over the camera (YearWrappedOpener).
    @State private var wrappedCovering = false
    @State private var launchWrapped: YearWrappedOpener.Opened?
    /// Carries the multi-catch reveal payload when the user
    /// captures N≥2 planes from a single frame. Non-nil → full-screen
    /// `MultiCatchReveal` sheet is presented.
    @State private var pendingMultiReveal: PendingMultiReveal?
    /// When the in-card BONUS ROUND's chips popped — the deliberation clock for
    /// the `_answered`/`_skipped` elapsed-ms telemetry. Stamped by the reveal's
    /// `onGuessShown` (chips-pop) callback, read by `onGuessResolved`.
    @State private var guessShownAt: Date?
    /// Bonus-round cadence + kind decider (game-layer PR3). Owns the persistent
    /// UserDefaults counters; one instance for the app's life. `@State` holds
    /// the reference stably across body re-renders (no observation needed —
    /// it's a plain decision object, not an ObservableObject).
    @State private var guessScheduler = GuessScheduler()
    /// Owns the trophy unlock queue + ledger. Seeded on its first
    /// `enqueueNewUnlocks` (fired by the `catches`-count task below), so an
    /// existing tester is never flooded. Survives the Hangar sheet as a
    /// `@StateObject`, so a moment interrupted by backgrounding re-renders
    /// on return (the overlay is declarative, bound to `hasPending`).
    @StateObject private var unlockCenter = TrophyUnlockCenter(inputsMemo: .shared)
    /// Hangar restore-from-server (PLAN §9 #7, issue #58): checks once per
    /// launch whether this (Keychain-surviving) device identity holds
    /// catches on the backend while the local Hangar is empty — the
    /// reinstall signature — and, if so, drives the restore prompt overlay.
    @StateObject private var restoreManager = HangarRestoreManager()
    /// One-shot recovery runner (see MissedCatchRepair). Holds no observable
    /// state — it just needs somewhere to live — so a plain `let`, not a
    /// `@StateObject`.
    private let missedCatchRepair = MissedCatchRepairRunner()
    /// One-time delete of server catches removed from the Hangar before
    /// deletes synced (HangarReconcile.swift).
    private let hangarReconcile = HangarReconcileManager()
    /// Counter that triggers `sensoryFeedback(.success)` once per
    /// catch (Bool trigger collapses repeats; a counter doesn't).
    @State private var catchHaptic = 0
    /// Same-frame capture acknowledgment (capture-lag work, 2026-08-13):
    /// the impact haptic fires at the TAP, not at pipeline
    /// end — a working press must be distinguishable from a missed one
    /// before any async work starts. Counter, like `catchHaptic`.
    @State private var captureTapHaptic = 0
    /// Collapsed by default. Tap the NEARBY AIRCRAFT header in the
    /// debug panel to expand the per-plane list.
    @State private var showAircraftList = false
    /// Active empty-tap ripple, if any: (tap point, timestamp). Set by
    /// `showEmptyTapRipple` when a tap lands in truly empty sky (no
    /// plane within the widened 250 px search). Auto-clears after 1.0 s
    /// so the ripple doesn't linger.
    @State private var emptyRipple: (CGPoint, Date)? = nil
    /// The ONE active transient top toast, or nil. Grounded / far-tap /
    /// save-fail / streak all share this slot, so two can never stack into
    /// overlapping capsules — the failure mode three independent overlays
    /// made possible. The timestamp guards the auto-clear against clearing
    /// a NEWER toast (same pattern as `emptyRipple`).
    @State private var topToast: (kind: TopToast, at: Date)? = nil
    /// Set when the post-catch `modelContext.save()` throws; flushed into
    /// the save-failure toast when the reveal dismisses (presenting at
    /// catch time would hide it behind the full-screen reveal). Without
    /// this the reveal has already played, so a lost catch reads as a
    /// success (error-copy pass, 2026-08-14).
    @State private var pendingSaveFailToast = false
    /// Reminder-tap → camera-toast channel, injected by `TailspotApp`. The
    /// delegate is app-level and the toast slot is ContentView-private, so
    /// the streak line crosses the boundary through this small observable.
    @Environment(StreakToastRelay.self) private var streakRelay
    /// Cached content signature of the currently-visible icao24 set — the id
    /// that keys the ambient-metadata prefetch `.task(id:)`. CACHED (not a
    /// computed var) so `body` doesn't rebuild it (map+sort+join over all
    /// observed) on every 30 Hz frame; it's recomputed only when `observed`
    /// republishes (~1 Hz) in `.onReceive(adsb.$observed)`. Membership-change
    /// semantics are unchanged — the string only differs when the set does.
    @State private var visibleIcaoSignature = ""
    /// Session latch for the "first plane seen" activation telemetry. The fire
    /// itself is once-per-install (persisted), but this short-circuits the
    /// per-tick filter work in `.onReceive(adsb.$observed)` after it's latched.
    @State private var firstPlaneSeenLatched = false
    /// Session latch for `first_label_on_screen` (a label actually drawn in
    /// frame). Like `firstPlaneSeenLatched`, it only saves the 1 Hz projection
    /// work once the install-wide latch is set; see `activationFunnelTick`.
    @State private var firstLabelOnScreenLatched = false
    /// `empty_sky_state_shown` session: its start ("stuck scanning" is
    /// measured from here) and the variants already reported (once per
    /// variant per session). Reset when the app goes to the background, in
    /// the `.onChange(of: scenePhase)` handler.
    @State private var emptySkySession = ActivationTelemetry.EmptySkySession()
    /// First-catch steering pill (`SteeringPill`). `@AppStorage` is a
    /// property wrapper over one UserDefaults key that also re-renders the
    /// view when it changes; it latches true the first time the Hangar is
    /// non-empty and never clears, so the pill is gone for good.
    @AppStorage(SteeringPill.retiredKey) private var steeringRetired = false
    /// The Hangar button's badge: distinct planes (icao24), the same
    /// number the Hangar's pill and Catches list show. A plane caught
    /// twice is one catch. Set in the `.task(id: catches.count)` below,
    /// not in the body (a pass over every catch per render).
    @State private var hangarPlaneCount = 0
    #if DEBUG
    /// Wrench override: show the steering pill as if this device had zero
    /// catches and had never retired it. DEBUG-only; read through
    /// `steeringEligible`, and keeps the pill out of telemetry.
    @AppStorage(SteeringPill.debugForceKey) private var steeringDebugForce = false
    /// Wrench override: treat every plane as notable (NotableDebug).
    @AppStorage(NotableDebug.forceKey) private var notableDebugForce = false
    #endif
    /// The plane the pill points at, carried across ticks for hysteresis.
    /// Written only by the 1 Hz `steeringPillTick`, never from `body`.
    @State private var steeringTargetIcao: String?
    /// When `steering_pill_shown` fired this session (nil = not yet).
    /// Reset on background, like `emptySkySession`.
    @State private var steeringShownAt: Date?
    /// Whether the permission recovery card was showing on the last 1 Hz
    /// tick, so `permission_recovery_shown` fires once per hidden-to-shown
    /// transition (see `permissionRecoveryFunnelTick`).
    @State private var permissionRecoveryWasShowing = false

    var body: some View {
        ZStack {
            // Main AR view and overlays (camera, lock brackets, debug panels, etc.)
            ZStack {
                if cameraAuthorized {
                    // Hangar/Profile keep the capture session attached during
                    // their entrance while an opaque brand wash fades over the
                    // live preview. The session stops only after presentation
                    // completes, when that wash fully hides its black backing.
                    CameraPreview(zoomFactor: zoom, captureBridge: captureBridge,
                                  frameBridge: frameBridge,
                                  isActive: scenePhase == .active && !cameraOccluded)
                        .ignoresSafeArea()
                        // PRIVACY (GA posture, 2026-07-11): the live camera view
                        // is excluded from PostHog session replay STRUCTURALLY,
                        // not via .postHogMask(). Replay's screenshot capture
                        // uses drawHierarchy(afterScreenUpdates:false), which
                        // cannot read AVCaptureVideoPreviewLayer's out-of-process
                        // video surface — the camera region records as black
                        // (verified live in the 2026-06 replay-debugging round).
                        // Do NOT re-add .postHogMask() here: this view spans the
                        // whole window, and PostHog redacts by drawing each
                        // masked view's rect over the flat screenshot — a
                        // full-window rect blacks out EVERY replay frame,
                        // including the AR overlays on top and the sheets
                        // presented over this root (that was the all-black-replay
                        // bug). The structural guarantee is pinned by
                        // SessionReplayPrivacyTests: PreviewView must stay backed
                        // by AVCaptureVideoPreviewLayer (never a drawable
                        // image/Metal blit, which drawHierarchy WOULD capture).
                } else {
                    Brand.Color.bgPrimary.ignoresSafeArea()
                }

                // Recovery for explicitly-denied permissions. Before this,
                // a camera denial was a silent black void and a location
                // denial a forever-"waiting" GPS — both first-run dead ends
                // with no way back short of finding Settings unaided.
                if cameraDenied || locationDenied {
                    permissionRecoveryOverlay
                }

                // AR overlay (frame-is-the-catch, 2026-08-28). Every
                // visible plane carries an ambient label; press membership
                // (bright tier, size-ranked, ≤ maxCatchTargets) decides
                // which render full-bright — those are exactly what the
                // capture button catches. Taps assert planes the app
                // isn't showing (faint promotion / hidden rescue); they
                // never select a target.
                //
                // The 30 Hz TimelineView re-derives projections and
                // membership every frame. Membership is pure — repeated
                // update() calls with the same target are idempotent —
                // so calling it from inside the TimelineView body is safe.
                GeometryReader { geo in
                    let effectiveHfov = Self.baseHfovDeg / zoom
                    let effectiveVfov = Self.baseVfovDeg / zoom

                    // `paused: arOccluded` freezes this 30 Hz render loop
                    // while an opaque sheet covers the AR view — no point
                    // re-projecting labels the user can't see. It resumes the
                    // instant the sheet dismisses. The clear-background catch
                    // reveals deliberately DON'T set arOccluded (they show the
                    // live AR behind the card), so labels keep gliding there.
                    TimelineView(.animation(minimumInterval: 1.0/30.0, paused: arOccluded)) { context in
                        let now = context.date
                        // Interactive-visible set: the ambient visibility tier
                        // plus any user-asserted plane — see `interactiveVisible`.
                        // Strong whole-frame not-sky evidence suppresses the
                        // entire set, including asserted planes and the legacy
                        // pin, so a blank-wall tap cannot restore a label or
                        // catch target. GROUNDED planes remain excluded from
                        // the asserted clause (the tap path never asserts one —
                        // this guard is belt-and-suspenders).
                        let visible = interactiveVisible(adsb.observed)
                        let heading = location.heading ?? 0
                        let camEl = motion.cameraElevationDeg
                        // Camera roll from the gravity vector (robust at the
                        // portrait hold where Euler roll is unreliable). The
                        // basis is built once per frame and reused for every
                        // label projection below; the tap path takes `roll`
                        // and rebuilds the identical basis internally.
                        let roll = Geo.rollDeg(
                            gravityX: motion.gravityX, gravityY: motion.gravityY, gravityZ: motion.gravityZ
                        )
                        let basis = Geo.cameraBasis(
                            headingDeg: heading, cameraElevationDeg: camEl, rollDeg: roll
                        )

                        // Frame-is-the-catch (2026-08-28): project every
                        // visible plane once; the projections drive the label
                        // layer, the press membership, and the bracket
                        // overlays baked into the saved photo. The frame IS
                        // the zone — there is no catch radius and no pin.
                        let onScreenProjected: [(icao: String, position: CGPoint)] = visible.compactMap { obs in
                            guard let pos = obs.screenPosition(
                                basis: basis,
                                in: geo.size,
                                hfovDeg: effectiveHfov,
                                vfovDeg: effectiveVfov
                            ) else { return nil }
                            return (obs.aircraft.icao24, pos)
                        }
                        let onScreenPositions: [String: CGPoint] = Dictionary(
                            onScreenProjected.map { ($0.icao, $0.position) },
                            uniquingKeysWith: { first, _ in first }
                        )
                        // The per-frame selection — label styles, the
                        // capture mode, the pinned-label draw override —
                        // resolved in ONE place for whichever catch mode is
                        // live (`resolveFrameSelection`): frame mode runs
                        // `chooseCatchMembers` (D1·2/D3·2); legacy mode runs
                        // the LockOnEngine tick + zone/dominance selection.
                        // Pulled out of `body` so the branch costs the
                        // type-checker nothing (ContentView is at budget).
                        let frame = resolveFrameSelection(
                            visible: visible,
                            onScreenPositions: onScreenPositions,
                            screenSize: geo.size,
                            headingDeg: heading,
                            cameraElevationDeg: camEl,
                            rollDeg: roll,
                            hfovDeg: effectiveHfov,
                            vfovDeg: effectiveVfov,
                            now: now
                        )

                        ZStack {
                            // Background tap-and-pinch layer. Color.clear +
                            // contentShape makes the whole AR area receive
                            // gestures; the lock-label's own tap (further
                            // up the Z-stack) still wins for taps that
                            // land on it because innermost-first wins.
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(
                                    MagnificationGesture()
                                        .onChanged { value in
                                            let next = zoomGestureBase * CGFloat(value)
                                            zoom = min(max(CameraPreview.zoomRange.lowerBound, next),
                                                       CameraPreview.zoomRange.upperBound)
                                        }
                                        .onEnded { _ in zoomGestureBase = zoom }
                                )
                                .simultaneousGesture(
                                    SpatialTapGesture()
                                        .onEnded { event in
                                            handleTap(
                                                at: event.location,
                                                in: geo.size,
                                                visible: visible,
                                                phoneHeadingDeg: heading,
                                                phoneHeadingAccuracyDeg: location.headingAccuracy,
                                                cameraElevationDeg: camEl,
                                                rollDeg: roll,
                                                hfovDeg: effectiveHfov,
                                                vfovDeg: effectiveVfov,
                                                now: now
                                            )
                                        }
                                )

                            // All-frame labels (frame-is-the-catch, D3·2).
                            // Three states, driven by press membership:
                            //   chosen   — full-bright, expanded label with
                            //              points: what a press catches, ≤3.
                            //   quiet    — bright-tier but unchosen. Only
                            //              exists on a >3-bright frame; steps
                            //              down so the ×N badge always equals
                            //              the full-bright count.
                            //   faint    — beyond-confidence tier (2026-06-12
                            //              doctrine): in the data, not in the
                            //              press. Tap to promote.
                            //
                            // Tap handling lives on the underlying
                            // Color.clear background layer above
                            // (handleTap) — labels themselves are
                            // `.allowsHitTesting(false)` so they
                            // don't intercept taps meant for the
                            // plane behind them.
                            ForEach(visible, id: \.aircraft.icao24) { obs in
                                let icao = obs.aircraft.icao24
                                // Legacy mode draws the pinned label at the
                                // detector's live fix when one exists (pre-
                                // catch only — the photo path keeps
                                // `onScreenPositions`); frame mode has no
                                // override, so this IS the projection.
                                if let pos = frame.labelPositions[icao] {
                                    let style = frame.style(for: icao)
                                    // Legacy's pinned plane prefers the
                                    // freshly fetched `lockedMetadata`.
                                    let metaForPlane: AircraftMetadata? = icao == frame.pinned
                                        ? (lockedMetadata ?? (ambientMetadata[icao] ?? nil))
                                        : (ambientMetadata[icao] ?? nil)
                                    PlaneLabel(
                                        aircraft: obs,
                                        position: pos,
                                        style: style,
                                        metadata: metaForPlane
                                    )
                                    // VoiceOver: frame mode reads the plane's
                                    // details (D7 — activation carries no
                                    // behavior; a chosen plane says so in the
                                    // value); legacy mode keeps its pin/unpin
                                    // action. One bundled modifier so the
                                    // chain length is the same in both.
                                    // Nearest plane reads first via sort
                                    // priority.
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(planeAccessibilityLabel(
                                        obs, metadata: metaForPlane))
                                    .modifier(PlaneLabelAccessibility(
                                        style: style,
                                        legacyPinToggle: catchMode == .legacy
                                            ? { accessibilityTogglePin(icao: icao) }
                                            : nil,
                                        frameToggle: { accessibilityToggleSkip(obs) }))
                                    .accessibilitySortPriority(-obs.slantDistanceMeters)
                                }
                            }

                            // Empty-sky overlay. Shown when nothing
                            // is in view — OR whenever the feed is
                            // erroring, even with planes still on
                            // screen (error-copy pass, 2026-08-14):
                            // extrapolated labels keep gliding on
                            // stale data during an outage, and
                            // catching against 90-second-old
                            // positions with no warning undercuts
                            // "is the catch real?". The pill's
                            // error variant wins its text switch,
                            // so this never shows "NO PLANES"
                            // over visible planes. Otherwise, for a
                            // zero-catch user with planes in range
                            // but none on screen, the same pill
                            // steers toward the nearest one. One
                            // call so the body's expression stays
                            // inside the type-check budget.
                            hudStatusOverlay(
                                visible: visible,
                                headingDeg: heading,
                                cameraElevationDeg: camEl,
                                rollDeg: roll,
                                hfovDeg: effectiveHfov,
                                vfovDeg: effectiveVfov
                            )
                                .frame(width: geo.size.width, height: geo.size.height)
                                .allowsHitTesting(false)

                            // Empty-tap ripple. Shown when a tap lands
                            // on truly empty sky (no plane within the
                            // widened 250 px search). Brief cyan ring
                            // + NO PLANES HERE text at the tap point;
                            // auto-clears after 1 s.
                            if let (point, since) = emptyRipple {
                                EmptyTapRippleView(at: point, since: since)
                                    .allowsHitTesting(false)
                            }

                            // The central capture button stays inside the
                            // TimelineView because its appearance and payload
                            // react to per-frame membership. Hangar/Profile are
                            // rendered once outside this 30 Hz subtree below.
                            // A single always-present capture button with
                            // ONE cause (frame-is-the-catch, D-round 1):
                            // lit exactly when the press membership is
                            // non-empty, ×N badge = chosen count, disabled
                            // only on a genuinely member-less frame. A
                            // press catches exactly the chosen set the
                            // labels are showing full-bright. (Legacy mode:
                            // pin / lone plane / zone + dominance — see
                            // `legacyCaptureMode`.)
                            VStack {
                                Spacer()
                                captureButton(mode: frame.mode, screenSize: geo.size,
                                              positions: onScreenPositions)
                                // Clear the home-indicator gesture zone: pad
                                // from the safe-area bottom when there is one
                                // (`geo` sits inside .ignoresSafeArea(), so the
                                // proxy still reports the insets the expansion
                                // crossed). Falls back to the original 28 pt on
                                // home-button devices — and if the proxy ever
                                // reports zero, behavior is exactly pre-change.
                                .padding(.bottom, max(28, geo.safeAreaInsets.bottom + 12))
                            }
                            .frame(width: geo.size.width,
                                   height: geo.size.height)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                    // Mirror the AR view's size into state (initial: true
                    // covers first layout) for the 1 Hz asserted-plane
                    // prune, which projects on-frame checks outside any
                    // GeometryReader.
                    .onChange(of: geo.size, initial: true) { _, size in
                        arScreenSize = size
                    }

                    // Static navigation controls must not inherit the AR
                    // TimelineView's 30 Hz invalidation cadence. A clear
                    // capture-sized spacer preserves the established layout
                    // while taps fall through to the live capture button.
                    VStack {
                        Spacer()
                        HStack {
                            bottomHangarButton
                            Spacer()
                            Color.clear
                                .frame(width: 72, height: 72)
                                .allowsHitTesting(false)
                            Spacer()
                            bottomLeadersButton
                        }
                        .padding(.horizontal, 28)
                        .padding(.bottom, max(28, geo.safeAreaInsets.bottom + 12))
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .ignoresSafeArea()

                // Top-center floating surfaces share one layout owner so
                // SwiftUI can stack their measured heights. The transient
                // toast used to be a separate root overlay with a fixed 60 pt
                // top offset; a tall compass warning therefore overlapped it
                // instead of pushing it down.
                VStack(spacing: 8) {
                    VStack(spacing: 8) {
                        cautionBadge
                        zoomPill
                        #if DEBUG
                        // "Badge the lying screen": while the new rule is
                        // live this phone behaves unlike the App Store
                        // default — say so on screen, always.
                        catchModeBadge
                        #endif
                        wrappedBanner
                    }
                    // Keep the loud compass banner off the screen edges
                    // without narrowing the notice/toast region below it.
                    // Asymmetric since the account button took the top
                    // right corner (2026-09-15): the badge was ~307 pt wide
                    // at default type with its old mono subtitle, so a symmetric
                    // 60 would wrap it on every phone, and a symmetric 16
                    // slides it 13 pt under the button. 16 + 60 leaves
                    // 317 pt: fits on a 393 pt screen, clears the button,
                    // and the 22 pt off-centre is invisible in practice.
                    // The numbers live in `TopStripLayout` so the overlap
                    // test reads the same ones this view lays out with.
                    .padding(.leading, TopStripLayout.bannerLeading)
                    .padding(.trailing, TopStripLayout.bannerTrailing)
                    // Preserve the notices' 60 pt resting offset when no
                    // compass/zoom affordance is showing: 8 outer padding
                    // (shared with the account button, so the banner's top
                    // lines up with it) + 44 reserved here + 8 stack
                    // spacing = 60. When an affordance is taller, its
                    // measured height wins.
                    .frame(minHeight: 44, alignment: .top)

                    topToastBanner
                    Spacer()
                }
                .padding(.top, TopStripLayout.bannerTopPadding)
                .animation(.easeInOut(duration: 0.2), value: isHeadingAccuracyBad)
                .animation(.easeInOut(duration: 0.2), value: zoom > 1.01)
                // One-shot warning haptic the moment the compass latches
                // bad — a felt cue so the banner isn't purely visual (you
                // may be staring at the plane, not the HUD). Fires only on
                // the false→true edge; recovery is silent.
                .sensoryFeedback(trigger: showCompassWarning) { _, isBad in
                    isBad ? .warning : nil
                }

                // Debug overlays — hidden by default; revealed by the
                // wrench toggle below.
                if showDebug {
                    debugPanel
                        .transition(.opacity)
                }

                // Top-trailing controls: the account button (Profile), with
                // the DEBUG wrench stacked under it (see
                // `topTrailingControls`). The bottom bar is Hangar /
                // Capture / Leaders (Challenges navigation change,
                // 2026-09-15): the leaderboard is a high-value destination
                // that was two taps deep, and the Profile — identity,
                // settings, share — reads as "account", which lives top
                // right on most iOS surfaces.
                VStack {
                    HStack {
                        Spacer()
                        topTrailingControls
                    }
                    .padding(.top, TopStripLayout.controlsTopPadding)
                    .padding(.trailing, TopStripLayout.controlsTrailingPadding)
                    Spacer()
                }
            }

            PrimarySheetBackdrop(isOpaque: primarySheetBackdropOpaque)
        }
        .overlay { trophyUnlockOverlay }
        // Restore prompt + streak pre-prompt share one overlay link — body's
        // modifier chain is AT the type-check budget (PR #184), so additions
        // ride existing links instead of adding new ones. The two can't
        // co-fire: restore needs an EMPTY Hangar, the streak ask a 2-day
        // catch streak.
        // Third rider on the same overlay link: the invite-link router.
        // It's a zero-size observer of the app-wide ChallengesModel (and
        // owns its own "too old" alert), so a universal link can reach the
        // UI without body growing a single new modifier — see
        // ChallengeInviteRouter.swift and PrimarySheet.swift for why that
        // constraint is real.
        .overlay { hangarRestoreOverlay; streakAskOverlay; challengeInviteRouter }
        // Seed at launch and re-diff on every new catch (idempotent +
        // deduped). Drives the catch-flow celebration; the reveal cover
        // shows first, then this overlay once it dismisses.
        .task(id: catches.count) {
            hangarPlaneCount = Set(catches.map(\.icao24)).count
            // First catch: retire the steering pill for good, and close the
            // shown -> caught funnel if it showed this session.
            if !catches.isEmpty && !steeringRetired {
                if let shownAt = steeringShownAt,
                   SteeringPill.shouldFireCaught(shownAt: shownAt, catchDates: catches.lazy.map(\.caughtAt)) {
                    SteeringPill.fireCaught(secondsSinceShown: Date().timeIntervalSince(shownAt))
                }
                steeringRetired = true
            }
            // The first diff of a big Hangar computes off the main thread
            // (see `enqueueLaunchUnlocks`); every later one is synchronous.
            await unlockCenter.enqueueLaunchUnlocks(from: catches, container: modelContext.container)
            // Upgrade/restore date backfill, off the first frame (1.2.0
            // shipped it synchronously here and hung big Hangars at launch).
            await unlockCenter.finishAchievementDates()
        }
        // Hangar restore check — once per launch, self-gating (empty local
        // Hangar + registered identity + server catches > 0). It waits for
        // TailspotApp's launch registration rather than registering itself,
        // so a fresh install can't race two POST /v1/devices calls.
        .task {
            await restoreManager.checkIfNeeded(context: modelContext)
            // Same task, after the restore check, so a fresh restore offer is
            // already up (and skips this) before the reconcile reads the Hangar.
            await hangarReconcile.runIfNeeded(context: modelContext,
                                              restorePresenting: { restoreManager.isPresenting })
        }
        // One-shot recovery of two catches that never reached the server (see
        // MissedCatchRepair). Double-gated on device id + a fixed uuid
        // allowlist, so on every other install this returns immediately
        // without touching the network. Delete once it has run.
        .task {
            LaunchTiming.cameraAppeared(catchCount: catches.count)
            await missedCatchRepair.runIfNeeded(context: modelContext)
            // Press sizes for multi-catches made before the field existed
            // (and for restored rows, which arrive without one), so their
            // points include the multi-catch bonus the server now pays.
            // Idempotent. Rides this task rather than its own modifier:
            // `body` is at the type-check budget.
            // The scan runs on a background context and hands back only
            // the rows to fix (none, on almost every launch); it used to
            // walk every catch on the main thread at launch. Nothing waits
            // on it, so it starts a few seconds in, clear of the camera
            // start and the launch trophy diff's own background read.
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            HangarBackgroundWork.apply(
                await HangarBackgroundWork.pressSizeFixes(in: modelContext.container),
                in: modelContext)
        }
        // When any primary sheet closes, re-diff the trophies. Hangar: a
        // country backfill done inside CatchDetailView can cross Mr.
        // Worldwide while the sheet was open. Profile / Leaders: the
        // leaderboard fetches inside them refresh the cached server facts,
        // and a Monday crown can cross Top Flight / Dynasty / Chart Topper
        // while open. Re-diffing here makes the FIRST live crossing
        // celebrate as soon as the sheet dismisses.
        // Keyed on "something closed" (old value non-nil), not "nothing is
        // open now": a future deep link can swap one case for another
        // while presented (SwiftUI dismisses and re-presents on id change),
        // and that transition must re-diff too.
        .onChange(of: primarySheet) { old, _ in
            if old != nil {
                unlockCenter.enqueueNewUnlocks(from: catches)
            }
        }
        // ONE sheet for the three primary surfaces (see PrimarySheet.swift).
        // The reveal modifier + presentation observer wrap whichever content
        // the enum picked, so the camera-occlusion choreography is shared.
        .sheet(item: $primarySheet) { sheet in
            Group {
                switch sheet {
                case .hangar:     HangarView()
                case .profile:    ProfileScreen()
                case .leaders:    LeadersSheet()
                case .challenges: ChallengesSheet()
                case .weeklyRecap: WeeklyRecapSheet()
                }
            }
            .modifier(PrimarySheetReveal(isReady: primarySheetContentVisible))
            .background {
                PrimarySheetPresentationObserver(
                    onWillAppear: primarySheetWillAppear,
                    onDidAppear: primarySheetDidAppear,
                    onWillDisappear: primarySheetWillDisappear,
                    onDidDisappear: primarySheetDidDisappear
                )
            }
        }
        .sheet(isPresented: $showCompassSheet) {
            CompassCalibrationSheet(location: location)
        }
        .task {
            await requestCameraPermission()
            location.requestPermissionAndStart()
            motion.start()
            adsb.start { location.cllocation }
        }
        // Occlusion gating: while an opaque sheet covers the AR view, stop the
        // 30 Hz motion feed and the 1 Hz re-annotation. The 10 s ADS-B poll
        // keeps running so data stays fresh. Resume both when the sheet
        // dismisses. Clear-background reveals never flip arOccluded, so they
        // don't reach here (see `arOccluded`). The detector target is
        // cleared too (a nil target makes the pipeline skip inference) —
        // only the legacy mode ever sets one (pre-press tracking of the
        // pinned plane); the frame mode runs the detector at catch time
        // only, so for it this is a no-op. The render loop re-establishes
        // the legacy target on its next tick.
        .onChange(of: arOccluded) { _, occluded in
            if occluded {
                motion.stop()
                adsb.pauseReAnnotation()
                visualConfirm.updateTarget(nil)
            } else {
                motion.start()
                adsb.resumeReAnnotation()
            }
        }
        // Lifecycle teardown: when the app resigns active nobody's looking, so
        // stop the motion feed and BOTH ADS-B loops (no network worth running
        // between resign-active and suspension) and drop the detector target.
        // On return to active, restart the ADS-B loops (idempotent) and the
        // motion feed — but only if the AR is actually on screen. If a sheet is
        // still up we also re-pause re-annotation, since arOccluded didn't
        // change across the background trip so its onChange won't fire. The
        // first-launch startup runs in the `.task` above (scenePhase starts
        // `.active`, and onChange fires only on CHANGES) so the two don't
        // double-start. LocationManager is intentionally left untouched here
        // (GPS lifecycle is out of scope).
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                // Session boundary: the one moment the catch-rule flag may
                // change. Only a return from the BACKGROUND counts — a
                // Control Center pull or a system alert goes inactive →
                // active while the user is still aiming.
                if catchModeSessionEnded {
                    catchModeSessionEnded = false
                    catchModeFlag.refreshForNewSession()
                }
                adsb.start { location.cllocation }
                if arOccluded {
                    adsb.pauseReAnnotation()
                } else {
                    motion.start()
                }
            case .inactive, .background:
                motion.stop()
                adsb.stop()
                visualConfirm.updateTarget(nil)
                // A trip to the background ends the empty-sky session, so
                // the return starts fresh variants and a fresh clock.
                // (.inactive alone, e.g. pulling down Control Center, doesn't.)
                if phase == .background {
                    catchModeSessionEnded = true
                    emptySkySession.reset()
                    steeringShownAt = nil
                }
            @unknown default:
                break
            }
        }
        // Ambient metadata prefetch for all-frame labels. The id is a
        // content-keyed signature of the currently-visible icao24
        // set (sorted, joined) so it only re-runs when membership
        // actually changes — not on every TimelineView tick. The
        // MetadataCache actor dedupes lookups, so the first sighting
        // of an icao24 fires a single OpenSky request and every later
        // observation is a free in-memory hit.
        // LEGACY catch mode (the engine is idle in frame mode, so both of
        // these no-op there). Re-runs whenever the lock engine switches to
        // (or away from) a target icao. Hits ADSBManager.metadata(for:) —
        // instant on a cache hit.
        .task(id: lockOn.state.targetIcao24) {
            if let icao = lockOn.state.targetIcao24 {
                lockedMetadata = await adsb.metadata(for: icao)
            } else {
                lockedMetadata = nil
            }
        }
        // Pin housekeeping, as shipped: if the engine moved off the pinned
        // plane (target left visibility → sticky → idle), clear the pin at
        // once so the next empty-sky tap isn't spent un-pinning a plane the
        // engine already let go. A revealed plane is only visible *because*
        // it's pinned, so the reveal drops with the pin.
        // Clear the outgoing rule's pins/assertions the moment the rule
        // changes (flag landed, or a wrench flip), before the next frame.
        .onChange(of: catchMode) { _, _ in reconcileCatchMode() }
        .onChange(of: lockOn.state.targetIcao24) { _, newIcao in
            if let pin = pinnedIcao, newIcao != pin {
                pinnedIcao = nil
                revealedIcao = nil
            }
        }
        .task(id: visibleIcaoSignature) {
            // Body extracted to a method: the inline task-group closure made
            // this one expression too complex for the type checker (compile
            // error), and a named function with explicit types is clearer
            // anyway.
            await prefetchAmbientMetadata()
        }
        // Compass-warning debounce. Watches CL's heading accuracy
        // and only flips the badge on after a sustained-bad streak.
        // Hysteresis floor on the dismiss side keeps the badge stable
        // when accuracy hovers near the threshold.
        .onChange(of: location.headingAccuracy ?? -1) { _, newAcc in
            updateCompassWarning(accuracy: newAcc)
        }
        // Catch feedback surface: pipeline-end success haptic + tap-time
        // impact haptic (see `performCatch`). Bundled into
        // ONE modifier because `body` is a single expression already at the
        // type-check budget — adding chain links here times out the compiler.
        .modifier(CaptureFeedback(
            catchHaptic: catchHaptic,
            tapHaptic: captureTapHaptic
        ))
        // Card-reveal moment. Replaces the v0 green flash overlay.
        // Presented full-screen so the rarity bloom + holo card fill
        // the device. Dismiss path either closes the sheet (Keep
        // spotting) or closes + opens the Hangar (View in Hangar).
        .fullScreenCover(item: $pendingReveal) { reveal in
            CatchRevealView(
                plane: reveal.plane,
                entryNumber: reveal.entryNumber,
                onDismiss: {
                    pendingReveal = nil
                    captureInFlight = false
                    guessShownAt = nil
                    releaseGuessHold(for: reveal)
                    presentPostRevealMomentIfNeeded()
                },
                onViewInHangar: {
                    pendingReveal = nil
                    captureInFlight = false
                    guessShownAt = nil
                    releaseGuessHold(for: reveal)
                    primarySheet = .hangar
                    presentPostRevealMomentIfNeeded()
                },
                isDuplicate: reveal.isDuplicate,
                // In-card BONUS ROUND (game-layer PR3; in-card per Noah
                // 2026-07-10). The round is threaded INTO the reveal — no
                // separate cover. Telemetry fires here: `shown` when the chips
                // pop, `answered`/`skipped` on resolve; the ✦ Catch simulator
                // keeps its `isSimulated` mute (no telemetry, transient row).
                guess: reveal.guess,
                // With an early-shell loader the question can arrive AFTER
                // presentation, so the callbacks must exist whenever a loader
                // does — they only ever fire once chips actually pop.
                onGuessShown: (reveal.guess == nil && reveal.loader == nil) ? nil : {
                    guessShownAt = Date()
                    if !reveal.isSimulated {
                        CatchTelemetry.fireGuessRoundShown(
                            kind: .route, route: guessRouteContext(for: reveal))
                    }
                },
                onGuessResolved: (reveal.guess == nil && reveal.loader == nil) ? nil : { answeredValue, correct in
                    let elapsedMs = guessShownAt.map { Int(Date().timeIntervalSince($0) * 1000) }
                    // Freeze the outcome onto the row (like serverUuid — after
                    // the row is born). A SKIP / dismiss (nil value) freezes
                    // nothing, leaving all three guess fields nil. The shell
                    // path's row arrives via the loader (it didn't exist at
                    // presentation).
                    if let answeredValue, let row = reveal.loader?.row ?? reveal.row {
                        row.guessKind = GuessKind.route.rawValue
                        row.guessValue = answeredValue
                        row.guessCorrect = correct
                        if !reveal.isSimulated {
                            try? modelContext.save()
                            CatchTelemetry.fireGuessRoundAnswered(
                                kind: .route, correct: correct, elapsedMs: elapsedMs,
                                route: guessRouteContext(for: reveal))
                        }
                    } else if !reveal.isSimulated {
                        CatchTelemetry.fireGuessRoundSkipped(kind: .route, elapsedMs: elapsedMs)
                    }
                    releaseGuessHold(for: reveal)
                },
                streakDays: reveal.streakDays,
                isSimulated: reveal.isSimulated,
                loader: reveal.loader
            )
            .presentationBackground(.clear)
        }
        // Multi-catch reveal — N≥2 planes play the single reveal in turn
        // (chime+haptic per fresh plane), then a summary card with the
        // run's ledger; duplicates show their own already-caught reveal.
        // T11 routes every (fresh+dup) total ≥ 2 through here from
        // `presentReveal`.
        .fullScreenCover(item: $pendingMultiReveal) { multi in
            MultiCatchReveal(
                entries: multi.entries,
                lastEntryNumber: multi.lastEntryNumber,
                onDismiss: {
                    pendingMultiReveal = nil
                    captureInFlight = false
                    presentPostRevealMomentIfNeeded()
                },
                onViewInHangar: {
                    pendingMultiReveal = nil
                    captureInFlight = false
                    primarySheet = .hangar
                    presentPostRevealMomentIfNeeded()
                }
            )
            .presentationBackground(.clear)
        }
        // 1 Hz replay capture loop. Re-launches whenever the recorder
        // toggles on; tears down when it toggles off (Task is cancelled
        // because .task(id:) re-runs on id change).
        .task(id: recorder.isRecording) {
            // Mirror the recording flag into the detection pipeline so it
            // saves ground-truth crop frames alongside the replay JSONL.
            visualConfirm.setRecording(recorder.isRecording)
            guard recorder.isRecording else { return }
            while recorder.isRecording, !Task.isCancelled {
                recordReplayTick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .task {
            // Wire the camera frame tap into the detection pipeline once.
            // The handler runs on the camera's video queue; ingestFrame is
            // nonisolated and lock-guarded for exactly that.
            frameBridge.frameHandler = { [weak visualConfirm] buffer in
                visualConfirm?.ingestFrame(buffer)
                // Activation funnel: the first camera frame EVER means the
                // user reached a live AR view (permissions granted, session
                // up). Once-per-install latch inside; the guard is a cached
                // UserDefaults bool read, cheap enough for the frame path.
                ActivationTelemetry.fireARFirstFrameOnce()
            }
        }
        // Activation funnel: the first time any plane label is actually
        // visible (post-filter), the user has something to catch. ~1 Hz
        // re-annotation cadence; once-per-install latch inside the fire.
        // Skipped while labels are suppressed — no label rendered means the user
        // did NOT see a plane, and this latch fires once per install.
        .onReceive(adsb.$observed) { observed in
            // Recompute the prefetch-task signature HERE (~1 Hz, on each
            // `observed` publish) instead of in `body` on every 30 Hz frame.
            // Must run before the latch's early-return below, or the signature
            // would freeze once the activation telemetry latches.
            let interactive = interactiveVisible(observed)
            visibleIcaoSignature = interactive
                .map(\.aircraft.icao24)
                .sorted()
                .joined(separator: ",")

            // first_label_on_screen. Runs here at ~1 Hz, never in the 30 Hz
            // render pass, and before the first_plane_seen early-return
            // below. (empty_sky_state_shown runs from the 1 Hz `.task` loop
            // instead; see `emptySkyFunnelTick`.)
            activationFunnelTick(interactive: interactive)

            // Activation funnel: fire once when the first plane is actually
            // visible (post-filter). The fire is once-per-install (persisted);
            // `firstPlaneSeenLatched` short-circuits the per-tick filter work
            // for the rest of this session once we've reached that point.
            guard !firstPlaneSeenLatched else { return }
            guard !suppressAmbientLabels else { return }
            let visible = observed.filter(\.isLikelyVisibleToObserver)
            guard !visible.isEmpty else { return }
            ActivationTelemetry.fireFirstPlaneSeenOnce(visibleCount: visible.count)
            firstPlaneSeenLatched = true
        }
        // Ambient-label suppression: poll the gate verdict ~1 Hz off the
        // already-computed sky features (no extra camera work) and debounce
        // sustained, strong not-sky evidence before hiding labels.
        .task {
            // Sleep FIRST: SwiftUI runs a `.task` body synchronously inside
            // the view update that attaches it, up to the first suspension —
            // so a compute-then-sleep loop mutates @State (`notSkyStreak`)
            // mid-update on its first tick ("Modifying state during view
            // update", 2026-07-20). The streak needs 5 ticks before anything
            // suppresses, so a first-tick delay changes nothing observable.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                labelSuppressionTick()
                reconcileCatchMode()
                pruneAssertedPlanes()
                emptySkyFunnelTick()
                steeringPillTick()
                permissionRecoveryFunnelTick()
            }
        }
    }

    /// The interactive-visible set: the ambient visibility tier PLUS any
    /// user-asserted plane. One definition for the label render loop, the
    /// metadata prefetch, and its signature — they must agree or labels
    /// render without their metadata.
    ///
    /// The ambient tier is suppressed entirely while `suppressAmbientLabels`
    /// (2026-07-12, NYC couch session): the geometric band can't know about
    /// walls, and dense airspace (Manhattan: river-corridor GA at 2–3 km,
    /// LGA finals at 8 km) keeps planes inside the band that are plainly
    /// invisible from indoors. When the whole frame reads not-sky for the
    /// sustained streak, no label renders — not even an asserted plane or
    /// the legacy pin (an indoor wall tap must not recreate a label or a
    /// catch target; main's 2026-09-05 rule, which supersedes this branch's
    /// earlier "asserted planes survive"). Five consecutive strong reads are
    /// required. No banner accompanies the suppression: the signal is
    /// intentionally conservative and non-accusatory.
    private func interactiveVisible(_ observed: [ObservedAircraft]) -> [ObservedAircraft] {
        guard !suppressAmbientLabels else { return [] }
        return observed.filter {
            $0.isLikelyVisibleToObserver
                || (!$0.grounded && assertedPlanes[$0.aircraft.icao24] != nil)
                // Legacy mode's tap-reveal (frame mode never sets it).
                || (!$0.grounded && $0.aircraft.icao24 == revealedIcao)
        }
    }

    /// 1 Hz lifetime keeper for `assertedPlanes` (D5: on frame + grace).
    /// Refreshes the stamp while the plane still projects onto the AR
    /// frame at the current pose; once off frame, the assertion expires
    /// `assertedGraceSeconds` after the last on-frame instant. Leaves the
    /// data entirely (or turns up grounded) → dropped immediately. Runs
    /// from the 1 Hz ambient poll task, never inside `body`.
    private func pruneAssertedPlanes(now: Date = Date()) {
        if clearSkipsAfterCatch, !captureInFlight {
            clearSkipsAfterCatch = false
            if !skippedPlanes.isEmpty { skippedPlanes = [:] }
        }
        guard !assertedPlanes.isEmpty || !skippedPlanes.isEmpty else { return }
        let observedByIcao = Dictionary(
            adsb.observed.map { ($0.aircraft.icao24, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let heading = location.heading ?? 0
        let roll = Geo.rollDeg(
            gravityX: motion.gravityX, gravityY: motion.gravityY, gravityZ: motion.gravityZ
        )
        let basis = Geo.cameraBasis(
            headingDeg: heading,
            cameraElevationDeg: motion.cameraElevationDeg,
            rollDeg: roll
        )
        // One lifetime rule for both tap stores (tapped in, tapped out).
        func pruned(_ planes: [String: Date]) -> [String: Date] {
            var next = planes
            for (icao, lastOnFrame) in planes {
                guard let obs = observedByIcao[icao], !obs.grounded else {
                    next.removeValue(forKey: icao)
                    continue
                }
                let onFrame = arScreenSize != .zero && obs.screenPosition(
                    basis: basis, in: arScreenSize,
                    hfovDeg: Self.baseHfovDeg / zoom, vfovDeg: Self.baseVfovDeg / zoom
                ) != nil
                if onFrame {
                    next[icao] = now
                } else if now.timeIntervalSince(lastOnFrame) > Self.assertedGraceSeconds {
                    next.removeValue(forKey: icao)
                }
            }
            return next
        }
        let nextAsserted = pruned(assertedPlanes)
        if nextAsserted != assertedPlanes { assertedPlanes = nextAsserted }
        let nextSkipped = pruned(skippedPlanes)
        if nextSkipped != skippedPlanes { skippedPlanes = nextSkipped }
    }

    // MARK: - Per-frame selection (catch-mode funnel)

    /// Everything the 30 Hz AR frame needs from the live catch mode's
    /// selection rules: which labels render at which style, where the
    /// labels draw, and what the capture button would catch. Built once
    /// per frame by `resolveFrameSelection` — the single place both
    /// catch modes branch for rendering.
    private struct FrameSelection {
        /// Capture button mode (the press payload).
        let mode: CaptureMode
        /// Full-bright labels: frame mode's chosen set (≤ maxCatchTargets)
        /// or legacy mode's pinned plane.
        let bright: Set<String>
        /// Stepped-down (but not faint) labels: frame mode's overflow —
        /// bright-tier planes past the cap — or, in legacy mode, every
        /// unpinned bright-tier plane (there is no chosen highlight there:
        /// the button's payload is invisible until the press, as shipped).
        let quiet: Set<String>
        /// Label draw positions: the geometric projection, except legacy
        /// mode's pinned plane snaps to the detector's live fix.
        let labelPositions: [String: CGPoint]
        /// Legacy mode: the engine's current target (pin / sticky).
        let pinned: String?
        /// Frame mode: planes the user tapped out of the press.
        var skipped: Set<String> = []

        func style(for icao: String) -> PlaneLabel.Style {
            if icao == pinned { return .pinned }
            if skipped.contains(icao) { return .skipped }
            if bright.contains(icao) { return .chosen }
            if quiet.contains(icao) { return .quiet }
            return .faint
        }
    }

    /// The capture button's mode for a chosen set of planes.
    private static func captureMode(for icaos: [String]) -> CaptureMode {
        switch icaos.count {
        case 0:  return .disabled
        case 1:  return .single(icaos[0])
        default: return .multi(icaos)
        }
    }

    /// Resolve the frame's selection for whichever catch mode is live.
    /// Called from inside the TimelineView body every frame, so it must
    /// stay free of @State writes: the legacy path's `lockOn.update` is a
    /// pure idempotent state-machine tick (the pre-#229 app called it
    /// from exactly this spot) and `visualConfirm.updateTarget` is a
    /// lock-only write by design.
    private func resolveFrameSelection(
        visible: [ObservedAircraft],
        onScreenPositions: [String: CGPoint],
        screenSize: CGSize,
        headingDeg: Double,
        cameraElevationDeg: Double,
        rollDeg: Double,
        hfovDeg: Double,
        vfovDeg: Double,
        now: Date
    ) -> FrameSelection {
        switch catchMode {
        case .frame:
            // Press membership: bright (.full-tier) planes on frame,
            // occlusion-demoted via the live sky grid, asserted planes
            // guaranteed, ranked by apparent size, capped at
            // `maxCatchTargets`. Pure — see `chooseCatchMembers` for the
            // D1·2/D3·2 rules.
            let localGrid = visualConfirm.latestLocalGrid
            let occlusionDemotes = visualConfirm.localGateEnforcing
            let membership = chooseCatchMembers(
                visible.compactMap { obs -> MembershipCandidate? in
                    let icao = obs.aircraft.icao24
                    guard let pos = onScreenPositions[icao] else { return nil }
                    let asserted = assertedPlanes[icao] != nil
                    let occluded: Bool = {
                        guard occlusionDemotes, !asserted,
                              let grid = localGrid else { return false }
                        let f = grid.features(atScreenPoint: pos, screenSize: screenSize)
                        return LocalSkyGate().verdict(f) == .notSky
                    }()
                    return MembershipCandidate(
                        icao24: icao,
                        arcmin: obs.apparentSizeArcminutes,
                        isFullTier: obs.visibilityTier == .full,
                        isAsserted: asserted,
                        isOccluded: occluded,
                        isSkipped: skippedPlanes[icao] != nil
                    )
                }
            )
            // Steadied so a plane on a threshold can't flip ×2 to a single
            // catch between the look and the tap. The labels follow the
            // steadied set, so bright still means "in the press".
            let skipped = Set(skippedPlanes.keys)
            let chosen = pressHold.steady(
                raw: membership.chosen, onScreen: Set(onScreenPositions.keys), now: now,
                excluding: skipped)
            return FrameSelection(
                mode: Self.captureMode(for: chosen),
                bright: Set(chosen),
                quiet: Set(membership.overflow).subtracting(chosen),
                labelPositions: onScreenPositions,
                pinned: nil,
                skipped: skipped
            )

        case .legacy:
            // Target choice: the explicit tap-pinned plane (if still
            // visible) wins; otherwise fall back to whichever visible
            // plane is nearest to screen center. A pin pointing at a
            // no-longer-visible plane is ignored here; the `.onChange` housekeeping
            // clears it once the engine lets go.
            let centerClosest = closestTargetIcao24(
                in: visible,
                phoneHeadingDeg: headingDeg,
                cameraElevationDeg: cameraElevationDeg,
                rollDeg: rollDeg,
                screenSize: screenSize,
                hfovDeg: hfovDeg,
                vfovDeg: vfovDeg
            )
            let pinStillVisible = pinnedIcao.map { id in
                visible.contains { $0.aircraft.icao24 == id }
            } ?? false
            let engineTarget = pinStillVisible ? pinnedIcao : centerClosest
            lockOn.update(closestTargetIcao24: engineTarget, now: now)
            let pinned = lockOn.state.targetIcao24

            // Visual confirmation: tell the detector where the current
            // lock target is predicted to be; it picks it up on its next
            // frame. `arOccluded` guard: a PAUSED TimelineView still
            // re-renders on external state changes, and an unguarded write
            // would re-arm the detector behind an open sheet right after
            // the occlusion handler cleared it.
            visualConfirm.updateTarget(
                arOccluded ? nil : pinned.flatMap { icao in
                    onScreenPositions[icao].map {
                        .init(icao24: icao, predictedScreen: $0, screenSize: screenSize)
                    }
                }
            )
            // The pinned plane's bracket snaps to the detector's fix when
            // one is live; everything else stays at the geometric
            // prediction. Pre-catch only — the photo path uses the
            // geometric `onScreenPositions`.
            var labelPositions = onScreenPositions
            if let pinned, let fix = visualConfirm.fixes[pinned]?.screenPoint,
               labelPositions[pinned] != nil {
                labelPositions[pinned] = fix
            }
            // Unpinned bright-tier planes render at the shipped ambient
            // weight; faint tier (and everything else while a pin is set)
            // dims — the pinned/dimmed hierarchy as shipped.
            let quiet: Set<String> = pinned == nil
                ? Set(visible.filter { $0.visibilityTier == .full }.map(\.aircraft.icao24))
                : []
            let rawMode = legacyCaptureMode(
                visible: visible, onScreenPositions: onScreenPositions,
                pinned: pinned, screenSize: screenSize,
                headingDeg: headingDeg, cameraElevationDeg: cameraElevationDeg,
                rollDeg: rollDeg, hfovDeg: hfovDeg, vfovDeg: vfovDeg
            )
            // Same steadying as frame mode, for a multi-catch only: a pin is
            // the user's explicit choice and takes effect at once, and a
            // lone target swapping for another is the rule working, not
            // flicker. So only a press that WAS several planes is held.
            let legacyMode: CaptureMode
            if pinned != nil {
                pressHold.reset()
                legacyMode = rawMode
            } else if case .multi(let icaos) = rawMode {
                legacyMode = Self.captureMode(for: pressHold.steady(
                    raw: icaos, onScreen: Set(onScreenPositions.keys), now: now,
                    maxCount: max(icaos.count, maxCatchTargets)))
            } else {
                let held = pressHold.steady(
                    raw: [], onScreen: Set(onScreenPositions.keys), now: now)
                let wanted = rawMode.icaos
                legacyMode = held.count >= 2 && wanted.allSatisfy(held.contains)
                    ? .multi(held) : rawMode
            }
            return FrameSelection(
                mode: legacyMode,
                bright: [],
                quiet: quiet,
                labelPositions: labelPositions,
                pinned: pinned
            )
        }
    }

    /// LEGACY catch mode's capture-button payload (the shipped spec § 3.2
    /// + the 2026-07 refinements): an explicit pin still on screen wins;
    /// else the TIGHT central catch zone (anti-cheat L1 — aim, don't
    /// spray); a lone on-frame plane stays catchable when the zone is
    /// empty (#145); multiple in-zone planes single-catch the visually
    /// dominant one (the A319-class fix) or multi-catch a comparable
    /// cluster.
    private func legacyCaptureMode(
        visible: [ObservedAircraft],
        onScreenPositions: [String: CGPoint],
        pinned: String?,
        screenSize: CGSize,
        headingDeg: Double,
        cameraElevationDeg: Double,
        rollDeg: Double,
        hfovDeg: Double,
        vfovDeg: Double
    ) -> CaptureMode {
        if let pin = pinned, onScreenPositions[pin] != nil {
            return .single(pin)
        }
        let candidates = catchCandidates(
            in: visible,
            phoneHeadingDeg: headingDeg,
            cameraElevationDeg: cameraElevationDeg,
            rollDeg: rollDeg,
            screenSize: screenSize,
            hfovDeg: hfovDeg,
            vfovDeg: vfovDeg,
            zoneRadius: Self.catchZoneRadius
        )
        if candidates.isEmpty {
            // Central catch zone empty, but a LONE plane anywhere on frame
            // stays catchable (fix/lone-plane-catchable #145). Two+ on
            // frame still require aim or a tap.
            if onScreenPositions.count == 1, let only = onScreenPositions.keys.first {
                return .single(only)
            }
            return .disabled
        }
        if candidates.count == 1 {
            return .single(candidates[0].icao24)
        }
        if let dominant = dominantAimTarget(
            candidates, headingAccuracyDeg: location.headingAccuracy
        ) {
            return .single(dominant)
        }
        return .multi(candidates.map(\.icao24))
    }

    #if DEBUG
    /// Wrench-panel row for the catch-rule flag. Flipping the switch sets
    /// a Debug-only override of the PostHog flag; "Follow PostHog" drops
    /// the override. Persists across launches on this Debug install only.
    private var catchModeRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            debugFlagRow(
                title: "New catch rule",
                detail: "On: a press catches every bright-labeled plane on screen (up to 3, biggest first); a tap only rescues a plane the app is hiding. Off: App Store behavior, where you aim the center at a plane or tap to pin it, then press.",
                isOn: Binding(
                    get: { catchMode == .frame },
                    set: { setCatchModeOverride($0 ? .frame : .legacy) }
                )
            )
            HStack(spacing: 8) {
                Text(CatchMode.override(stored: catchModeOverrideRaw) == nil
                     ? "Following the PostHog flag (\(catchModeFlag.remoteEnabled ? "on" : "off"))."
                     : "Set on this phone. PostHog says \(catchModeFlag.remoteEnabled ? "on" : "off").")
                    .font(Brand.Font.mono(size: 10))
                    .foregroundStyle(Brand.Color.textTertiary)
                if CatchMode.override(stored: catchModeOverrideRaw) != nil {
                    Button("Follow PostHog") { setCatchModeOverride(nil) }
                        .font(Brand.Font.mono(size: 10, weight: .bold))
                        .buttonStyle(.bordered)
                        .tint(Brand.Color.cyan)
                }
            }
        }
    }

    /// Always-on screen badge while the NEW rule is live, so a field
    /// session (and its screenshots) can't mistake it for App Store
    /// behaviour. Nothing renders under the shipped rule.
    @ViewBuilder
    private var catchModeBadge: some View {
        if catchMode == .frame {
            Text("NEW CATCH RULE (flag on)")
                .font(Brand.Font.mono(size: 10, weight: .bold))
                .foregroundStyle(Brand.Color.alertCaution)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Brand.Color.bgElevated.opacity(0.92), in: .capsule)
                .overlay(Capsule().strokeBorder(Brand.Color.alertCaution.opacity(0.45), lineWidth: 1))
                .accessibilityLabel("New catch rule is on")
        }
    }
    #endif

    // MARK: - Activation funnel (label milestones + empty sky)

    /// How many of `planes` project inside the camera frame for the current
    /// pose and zoom: the same inputs the 30 Hz label loop uses, so it
    /// counts the labels actually drawn. nil until the compass has a real
    /// heading (the renderer's `heading ?? 0` fallback would otherwise make
    /// this count against a made-up direction).
    private func onScreenLabelCount(_ planes: [ObservedAircraft]) -> Int? {
        ActivationTelemetry.onScreenCount(
            targets: planes.map { (bearingDeg: $0.bearingDeg, elevationDeg: $0.elevationDeg) },
            headingDeg: location.heading,
            cameraElevationDeg: motion.cameraElevationDeg,
            rollDeg: Geo.rollDeg(
                gravityX: motion.gravityX, gravityY: motion.gravityY, gravityZ: motion.gravityZ
            ),
            hfovDeg: Self.baseHfovDeg / zoom,
            vfovDeg: Self.baseVfovDeg / zoom
        )
    }

    /// Only count what the user could see: no opaque sheet over the AR
    /// view, app in the foreground, a live camera (authorized, not just
    /// "not denied": while the prompt is pending there's no picture), and
    /// no permission recovery card standing in for the sky view.
    private var activationFunnelCanCount: Bool {
        !arOccluded && scenePhase == .active && cameraAuthorized && !locationDenied
    }

    /// `first_label_on_screen`, called from the `.onReceive(adsb.$observed)`
    /// hook (never from `body`). `interactive` comes from the value being
    /// published, which `adsb.observed` doesn't hold yet.
    private func activationFunnelTick(interactive: [ObservedAircraft]) {
        guard activationFunnelCanCount, !firstLabelOnScreenLatched else { return }
        // `interactive` is already empty while labels are suppressed, so a
        // suppressed frame can't fire it.
        if ActivationTelemetry.firstLabelOnScreenFired() {
            firstLabelOnScreenLatched = true
        } else if !interactive.isEmpty, let onScreen = onScreenLabelCount(interactive) {
            ActivationTelemetry.fireFirstLabelOnScreenOnce(
                headingAccuracyDeg: location.headingAccuracy,
                visibleCount: interactive.count,
                onScreenCount: onScreen
            )
            firstLabelOnScreenLatched = ActivationTelemetry.firstLabelOnScreenFired()
        }
    }

    /// `empty_sky_state_shown`, called once a second from the `.task` loop
    /// in `body` (next to `labelSuppressionTick`). It deliberately does NOT
    /// hang off `adsb.$observed`: without a GPS fix ADSBManager never
    /// publishes, so an observed-driven check would go quiet in exactly the
    /// "stuck on SCANNING SKY" case it exists to catch.
    private func emptySkyFunnelTick() {
        // Nothing left to report this session.
        guard !emptySkySession.isComplete else { return }
        // Start the session clock only while in the foreground, so a tick
        // that lands just after a background reset can't start it early.
        guard scenePhase == .active else { return }
        let now = Date()
        let secondsInSession = emptySkySession.secondsInSession(now: now)
        guard activationFunnelCanCount else { return }

        // The same counts the empty-sky pill uses (grounded planes are
        // parked, not "nearby" traffic).
        let observed = adsb.observed
        let interactive = interactiveVisible(observed)
        let airborne = observed.filter { !$0.grounded }
        guard let variant = ActivationTelemetry.emptySkyVariant(
            visibleCount: interactive.count,
            rawCount: airborne.count,
            hasError: adsb.lastError != nil || adsb.lastErrorUserMessage != nil,
            neverFetched: adsb.lastFetched == nil,
            isReconnecting: adsb.isReconnecting,
            labelsSuppressed: suppressAmbientLabels
        ) else { return }
        guard emptySkySession.claim(variant, now: now) else { return }
        ActivationTelemetry.fireEmptySkyStateShown(
            variant: variant,
            rawCount: airborne.count,
            nearestSlantMeters: airborne.map(\.slantDistanceMeters).min(),
            secondsInSession: secondsInSession,
            hasLocation: location.latitude != nil && location.longitude != nil
        )
    }

    /// `permission_recovery_shown`, called once a second from the `.task`
    /// loop in `body`. Fires on each hidden-to-shown transition of the
    /// recovery card (the same `cameraDenied || locationDenied` condition
    /// `body` uses to show it). Driven from this state rather than the
    /// card's `.onAppear`, which remounts and snapshot harnesses re-run.
    /// Foreground only, so the card counts when the user could see it.
    private func permissionRecoveryFunnelTick() {
        guard scenePhase == .active else { return }
        let showing = cameraDenied || locationDenied
        defer { permissionRecoveryWasShowing = showing }
        guard ActivationTelemetry.recoveryCardBecameVisible(
            wasShowing: permissionRecoveryWasShowing, isShowing: showing
        ) else { return }
        ActivationTelemetry.firePermissionRecoveryShown(
            cameraDenied: cameraDenied, locationDenied: locationDenied
        )
    }

    /// `first_label_tap`, called at each label pin site. Taps happen at human
    /// speed, so the projection here costs nothing; the install latch inside
    /// the fire makes every tap after the first a no-op.
    private func fireFirstLabelTap(via: String) {
        guard !UserDefaults.standard.bool(forKey: ActivationTelemetry.firstLabelTapFiredKey) else { return }
        let interactive = interactiveVisible(adsb.observed)
        // recordLabelTap fires first_label_on_screen first if the 1 Hz
        // sampler hasn't yet, so a quick tap can't land before it.
        ActivationTelemetry.recordLabelTap(
            via: via,
            headingAccuracyDeg: location.headingAccuracy,
            visibleCount: interactive.count,
            onScreenCount: onScreenLabelCount(interactive)
        )
    }

    /// True when an OPAQUE modal fully covers the camera / AR view — the
    /// standard sheets: Hangar, Profile, and compass calibration. Hangar/Profile join this
    /// set only after their presentation animation settles: their request
    /// flags and content tasks both start before SwiftUI has committed a sheet
    /// frame, and stopping the camera at either earlier point exposes its black
    /// backing view. While occluded we power
    /// down the sensors + the 30 Hz render loop the user can't see (see
    /// `.onChange(of: arOccluded)` and the `paused:` TimelineView).
    ///
    /// The catch-reveal covers (`pendingReveal` / `pendingMultiReveal`) are
    /// DELIBERATELY EXCLUDED: they present with `.presentationBackground(.clear)`
    /// so the live AR shows THROUGH the card — pausing labels/motion under
    /// them would visibly freeze the sky behind the reveal (a regression).
    /// Only fully-opaque presentations belong here.
    private var arOccluded: Bool {
        cameraOccluded
    }

    /// Presentations that fully hide the root may safely stop the capture
    /// session. Hangar/Profile enter this state only after their native
    /// presentation completes and the brand wash has covered the preview.
    private var cameraOccluded: Bool {
        primarySheetVisible
            || showCompassSheet
            || wrappedCovering
    }

    /// A sheet's content tree is mounted before its presentation starts, so
    /// `.task` and `.onAppear` are too early to coordinate a visible fade. The
    /// presentation observer calls these at the matching UIKit lifecycle
    /// boundaries instead of relying on device-specific delays.
    private func primarySheetWillAppear() {
        guard primarySheet != nil else { return }
        primarySheetContentVisible = true
        primarySheetBackdropOpaque = true
    }

    private func primarySheetDidAppear() {
        guard primarySheet != nil else { return }
        primarySheetVisible = true
    }

    private func primarySheetWillDisappear() {
        // Restart the camera behind the still-opaque wash. Its startup runs in
        // parallel with the native dismissal and is hidden from the user.
        primarySheetVisible = false
    }

    private func primarySheetDidDisappear() {
        guard primarySheet == nil else { return }
        primarySheetContentVisible = false
        primarySheetBackdropOpaque = false
    }

    /// Ambient-label metadata prefetch body (the `.task(id: visibleIcaoSignature)`
    /// above). Prunes session-stale entries — `ambientMetadata` is a view-local
    /// mirror of the bounded MetadataCache actor; without the filter the dict
    /// would grow unboundedly over a long session as planes leave + re-enter
    /// the visible set — then fetches the not-yet-known icaos with a BOUNDED
    /// number of lookups in flight (was a serial loop — 15 fresh planes ≈ 3 s
    /// to fully label at ~200 ms/lookup; 3-wide cuts that to ~1 s without
    /// stampeding the backend). Cancellation propagates: `.task(id:)` cancels
    /// this when the signature changes or the view disappears; each child bails
    /// early on `Task.isCancelled`, and the loop stops feeding new work once
    /// cancelled. Results apply as they arrive, so labels still populate
    /// incrementally like the old loop.
    private func prefetchAmbientMetadata() async {
        let icaos: [String] = interactiveVisible(adsb.observed).map(\.aircraft.icao24)
        let currentSet = Set(icaos)
        ambientMetadata = ambientMetadata.filter { currentSet.contains($0.key) }

        let pending: [String] = icaos.filter { ambientMetadata[$0] == nil }
        guard !pending.isEmpty else { return }

        // Bind the manager to a local so the child tasks capture the
        // (MainActor-isolated, hence Sendable) manager, not `self`.
        let manager = adsb
        let maxConcurrent = 3
        typealias Lookup = (icao: String, value: AircraftMetadata?)
        await withTaskGroup(of: Lookup?.self) { group in
            var iterator = pending.makeIterator()
            var inFlight = 0

            func addNext() {
                guard let icao = iterator.next() else { return }
                inFlight += 1
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    return (icao, await manager.metadata(for: icao))
                }
            }

            for _ in 0..<maxConcurrent { addNext() }
            while inFlight > 0, let result = await group.next() {
                inFlight -= 1
                if let result { ambientMetadata[result.icao] = result.value }
                if Task.isCancelled { break }
                addNext()
            }
        }
    }

    // MARK: - Catch reveal payloads

    /// Snapshot of the catch needed to render the reveal sheet —
    /// kept separate from the live Catch so the reveal stays stable
    /// even if SwiftData state churns underneath.
    ///
    /// `isDuplicate` is set by `performCatch(mode:)` when the icao24
    /// was already in the user's Hangar → the "ALREADY IN HANGAR" ledger line +
    /// quieter chrome.
    ///
    /// `guess`/`row`/`isSimulated` carry the in-card BONUS ROUND (game-layer
    /// PR3; in-card per Noah 2026-07-10): when a fresh single catch fires a
    /// round, the reveal is presented immediately WITH the question and the
    /// fresh `row` to freeze the answer onto. Not `Equatable` (holds a SwiftData
    /// row); `Identifiable` is all `.fullScreenCover(item:)` needs.
    struct PendingReveal: Identifiable {
        let id = UUID()
        let plane: CardPlane
        let entryNumber: Int
        var isDuplicate: Bool = false
        /// The in-card bonus-round question, or nil for a plain reveal.
        var guess: GuessRoundQuestion? = nil
        /// The fresh row the answer freezes onto (guessKind/Value/Correct). nil
        /// for a plain reveal or the ✦ Catch simulation's transient row.
        var row: Catch? = nil
        /// ✦ Catch simulation — the in-card round plays, but no telemetry and no
        /// persistence (transient row).
        var isSimulated: Bool = false
        /// Early-shell conduit (capture-lag work, 2026-08-13): non-nil when the
        /// reveal presented at TAP time as a loading shell and the pipeline is
        /// still filling it — `plane` above is then just the initial snapshot,
        /// and the finished plane/row/guess arrive through the loader. nil on
        /// the settled paths (multi fallback, simulator), where `plane`/`row`/
        /// `guess` are final at presentation exactly as before.
        var loader: RevealLoader? = nil
        /// Current day-streak after this catch (nil = below the chip
        /// threshold). On the shell path the value arrives via the loader
        /// instead; ✦ Catch passes it directly so the line is previewable.
        var streakDays: Int? = nil
    }

    /// Snapshot of a multi-catch run for `MultiCatchReveal`. Entries
    /// preserve both fresh + duplicate icaos so the reveal can render
    /// the ALREADY IN HANGAR stamp inline (T11). The dedupe + dedup-
    /// counted points math live in the view itself.
    struct PendingMultiReveal: Identifiable, Equatable {
        let id = UUID()
        let entries: [MultiCatchReveal.Entry]
        let lastEntryNumber: Int
    }


    // MARK: - Top-center overlays


    /// The single transient top toast (grounded / far-tap / save-fail /
    /// streak). One shared capsule, one shared state: message and border
    /// vary by kind — save-fail is `alertWarning` RED, because losing a
    /// catch is data loss and that is exactly what red is reserved for (the
    /// FAA colour rule in Brand.swift); the rest are caution amber.
    ///
    /// The outer ZStack is ALWAYS present (empty when there is no toast),
    /// which is load-bearing: the streak-relay watch hangs off it, so it
    /// stays live while keeping another modifier link out of `body`.
    private var topToastBanner: some View {
        ZStack(alignment: .top) {
            if let toast = topToast {
                Text(toast.kind.message(distanceUnit: UnitPreferences.shared.distance))
                    .font(Brand.Font.mono(size: 12, weight: .semibold))
                    .foregroundStyle(Brand.Color.textPrimary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Brand.Color.bgElevated.opacity(0.92), in: .capsule)
                    .overlay(Capsule().strokeBorder(toast.kind.borderColor, lineWidth: 1))
                    .padding(.horizontal, 24)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onChange(of: streakRelay.streakLine) { _, line in
            if let line {
                presentTopToast(.streak(line: line), duration: 4.0)
                streakRelay.streakLine = nil
            }
        }
    }

    /// Tailspot Wrapped from the camera. Level with the account button, and
    /// under the compass warning when there is one.
    private var wrappedBanner: some View {
        YearWrappedBanner(clear: nothingOnTop, catchCount: catches.count, opened: $launchWrapped)
    }

    /// Show `kind` as the single top toast for ~`duration` s. The timestamp
    /// guards the auto-clear against clearing a newer toast.
    private func presentTopToast(_ kind: TopToast, duration: TimeInterval = 3.0) {
        let shownAt = Date()
        withAnimation(.easeInOut(duration: 0.2)) { topToast = (kind, shownAt) }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            if topToast?.at == shownAt {
                withAnimation(.easeInOut(duration: 0.3)) { topToast = nil }
            }
        }
    }

    /// Present the save-failure toast (flushed at reveal dismiss — showing
    /// it at catch time would hide it behind the full-screen reveal).
    private func presentSaveFailToast() { presentTopToast(.saveFail) }

    /// Present the beyond-eyeshot toast.
    private func presentFarTapToast(slantMeters: Double) {
        presentTopToast(.farTap(slantMeters: slantMeters))
    }

    /// Present the parked-plane toast for ~3 s, record the attempt for the
    /// "Ground Stop" secret badge, and fire the one telemetry event. The
    /// unlock check runs immediately after recording so the badge's moment
    /// lands now, not on the next catch.
    private func presentGroundedTapToast(icao24: String) {
        presentTopToast(.grounded)
        TrophyEventStore().record(.groundedCatchAttempt)
        CatchTelemetry.fireGroundedAttempt(icao24: icao24)
        unlockCenter.enqueueNewUnlocks(from: catches)
    }

    /// Compass-bad caution banner. Surfaces only after
    /// `compassBadDebounce` s of readings past `compassBadThreshold`
    /// (latched via `updateCompassWarning`), then shouts: a filled-amber
    /// banner with a pulsing warning glyph, the live "COMPASS OFF ±N°"
    /// readout, and a plain line that the on-screen labels can't be
    /// trusted until it's fixed. Tap opens `CompassCalibrationSheet`.
    ///
    /// Deliberately LOUD — the prior slim translucent capsule was too
    /// easy to miss with a plane in frame, which is exactly how the SFO
    /// field misID slipped through (2026-07-13: a ~40°-off compass
    /// mis-projected every plane, so a huge 777 read as a distant
    /// Cessna). A one-shot warning haptic fires when it first appears
    /// (the `.sensoryFeedback` on the top-center stack). It does NOT
    /// gate catching — warn loudly, keep the shutter live (Noah's call).
    @ViewBuilder
    private var cautionBadge: some View {
        if isHeadingAccuracyBad {
            Button {
                showCompassSheet = true
                ActivationTelemetry.fireCompassSheetOpened(
                    headingAccuracyDeg: location.headingAccuracy
                )
            } label: {
                // The badge itself is `CautionBadge` (its own file) so the
                // width test measures the shipping view, not a copy.
                CautionBadge(accuracyText: formatHeadingAccuracyShort())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Compass off by \(formatHeadingAccuracyShort()). Labels may be wrong. Tap to calibrate.")
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// Zoom indicator. Faint capsule top-center; hidden at 1.0×.
    @ViewBuilder
    private var zoomPill: some View {
        if zoom > 1.01 {
            Text(String(format: "%.1f×", zoom))
                .font(Brand.Font.mono(size: 12, weight: .bold))
                .foregroundStyle(Brand.Color.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Brand.Color.bgPrimary.opacity(0.55), in: .capsule)
                .transition(.opacity)
        }
    }

    /// Compact form of the heading accuracy for the caution badge.
    /// Returns "±N°" rounded to the nearest degree. Negative / nil
    /// accuracy treated as unknown.
    private func formatHeadingAccuracyShort() -> String {
        guard let acc = location.headingAccuracy, acc >= 0 else { return "±?°" }
        return String(format: "±%.0f°", acc)
    }

    // MARK: - Top-trailing controls

    /// The account button, and in DEBUG the wrench BELOW it rather than
    /// beside it.
    ///
    /// Why the column: the compass banner's region is 16 leading / 60
    /// trailing, sized for the account button alone (~307 pt of badge in
    /// 317 pt of room on a 393 pt phone). A wrench beside the button put a
    /// 44 pt hit region at roughly x 295–327 — on top of the banner's right
    /// end, where it silently ate "tap to calibrate" taps in every Debug
    /// build, which is every build Noah field-tests. Stacking keeps the top
    /// row one button wide, so the Release layout and the banner's width
    /// are untouched and the DEBUG build stops stealing the tap.
    ///
    /// `#if DEBUG` keeps the wrench (and the panels it toggles) out of
    /// TestFlight / App Store builds — testers see a clean AR view, not the
    /// sensor readout. `#if` inside a view builder is legal Swift: the
    /// VStack simply has one fewer child in Release.
    private var topTrailingControls: some View {
        VStack(alignment: .trailing, spacing: TopStripLayout.controlSpacing) {
            accountButton
            #if DEBUG
            debugToggleButton
            #endif
        }
    }

    // MARK: - Debug toggle

    /// Small wrench glyph in the top-trailing corner; tap to toggle
    /// the sensor readout + aircraft-list overlays. Low-contrast on
    /// purpose so it doesn't compete with the AR view.
    private var debugToggleButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                showDebug.toggle()
            }
        } label: {
            Image(systemName: showDebug ? "wrench.fill" : "wrench")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Brand.Color.textPrimary.opacity(showDebug ? 0.9 : 0.45))
                .padding(8)
                .background(Brand.Color.bgPrimary.opacity(showDebug ? 0.45 : 0.20), in: .circle)
                .shadow(color: .black.opacity(0.5), radius: 2)
                // 32 pt visible disc; inset expands the hit region to 44.
                .contentShape(Rectangle().inset(by: -TopStripLayout.wrenchHitInset))
        }
        .accessibilityLabel(showDebug ? "Hide debug overlays" : "Show debug overlays")
    }

    // MARK: - Trophy unlock overlay

    /// The trophy-unlock celebration, presented over the AR as a gated
    /// overlay (not a third `fullScreenCover`, which would race the reveal
    /// covers' dismissal). Shown only when nothing else is on top: no card
    /// reveal, no sheet. A fallback unlock discovered while a sheet is open
    /// surfaces when the sheet dismisses (the `catches`-count and
    /// `primarySheet` tasks re-enqueue).
    @ViewBuilder
    private var trophyUnlockOverlay: some View {
        if unlockCenter.hasPending,
           pendingReveal == nil, pendingMultiReveal == nil,
           primarySheet == nil, !showCompassSheet,
           !restoreManager.isPresenting {
            TrophyUnlockView(center: unlockCenter)
                .transition(.opacity)
                .onDisappear { trophyCelebrationEnded() }
        }
    }

    // MARK: - Challenge invite links

    /// A `tailspot.app/c/CODE` link landed. The router does the watching
    /// and the deciding (and owns the "update to join" alert); this screen
    /// supplies only what it alone can do — close the sheet that's up,
    /// open the Challenges sheet, and use its one toast slot.
    ///
    /// A link BEATS whatever is open: the user just tapped it. But it
    /// can't simply overwrite `primarySheet`, because swapping one
    /// `.sheet(item:)` case for another races the dismissal, and an alert
    /// or toast raised from here is under any presented sheet. The
    /// dismiss-wait-present order lives in `ChallengeInvitePresentation`.
    private var challengeInviteRouter: some View {
        ZStack {
            ChallengeInviteRouter(
                sheetOpen: primarySheet,
                covered: launchWrapped != nil,
                dismissPrimarySheet: { primarySheet = nil; launchWrapped = nil },
                presentChallenges: { primarySheet = .challenges },
                showUnavailableToast: { presentTopToast(.challengesUnavailable) }
            )
            // The Monday recap notification's tap. Rides in the same
            // zero-size slot so ContentView.body pays nothing for it.
            WeeklyRecapRouter(
                sheetOpen: primarySheet,
                covered: launchWrapped != nil,
                dismissPrimarySheet: { primarySheet = nil; launchWrapped = nil },
                presentRecap: { primarySheet = .weeklyRecap }
            )
            // Tailspot Wrapped, by itself, once a season.
            YearWrappedOpener(clear: nothingOnTop, covering: $wrappedCovering, opened: $launchWrapped)
        }
    }

    /// Nothing is over the sky, or about to be: a catch in progress ends in
    /// a reveal, and two full-screen covers can't be up at once.
    private var nothingOnTop: Bool {
        !captureInFlight && pendingReveal == nil && pendingMultiReveal == nil && primarySheet == nil && !showCompassSheet
            && !restoreManager.isPresenting && !unlockCenter.hasPending
            && streakAsk == nil && pendingStreakAsk == nil
            && !WeeklyRecapRelay.shared.pendingOpen && challenges?.pendingInviteCode == nil
    }

    // MARK: - Hangar restore overlay

    /// The restore-from-server prompt (offer → restoring → done), same gated-
    /// overlay presentation as the trophy moment. In practice it only ever
    /// appears on a just-reinstalled app with an empty Hangar, so the "nothing
    /// else on top" gates are belt-and-suspenders.
    @ViewBuilder
    private var hangarRestoreOverlay: some View {
        if restoreManager.isPresenting,
           pendingReveal == nil, pendingMultiReveal == nil,
           primarySheet == nil, !showCompassSheet {
            HangarRestorePromptView(
                manager: restoreManager,
                context: modelContext,
                unlockCenter: unlockCenter
            )
            .transition(.opacity)
        }
    }

    /// Streak notification pre-prompt: a bottom card, presented once
    /// (plus at most one re-offer to a "Not now" decliner; see
    /// `presentPostRevealMomentIfNeeded`), asking to protect the streak with
    /// the evening nudge. Accepting fires the SYSTEM permission prompt — the
    /// pre-prompt exists so that prompt lands with context instead of
    /// ambushing at cold launch. The card itself is `StreakAskCard`.
    @ViewBuilder
    private var streakAskOverlay: some View {
        if let offer = streakAsk {
            StreakAskCard(
                days: offer.days,
                acceptLabel: offer.reoffer?.routesToSettings == true ? "Open Settings" : "Notify me",
                onAccept: { resolveStreakAsk(offer, accepted: true) },
                onDecline: { resolveStreakAsk(offer, accepted: false) }
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// The card's two buttons. Accept fires the system dialog, or, for a
    /// re-offer to someone iOS already denied, opens iOS Settings (the
    /// dialog can't be shown twice). "Not now" on the FIRST ask records the
    /// decline that makes the one re-offer possible.
    private func resolveStreakAsk(_ offer: StreakReminders.Offer, accepted: Bool) {
        if !streakAskFromDebug {
            if let reoffer = offer.reoffer {
                StreakTelemetry.fireReofferResponse(reoffer, streakDays: offer.days, accepted: accepted)
            } else {
                StreakTelemetry.fireAskResponse(accepted: accepted, streakDays: offer.days)
                if !accepted {
                    UserDefaults.standard.set(true, forKey: StreakReminders.permissionDeclinedKey)
                    UserDefaults.standard.set(Streaks.dayKey(for: Date()),
                                              forKey: StreakReminders.permissionDeclinedDayKey)
                }
            }
        }
        withAnimation(.easeIn(duration: 0.2)) { streakAsk = nil }
        guard accepted else { return }
        if offer.reoffer?.routesToSettings == true {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            return
        }
        Task { @MainActor in
            let granted = await StreakReminderCenter.shared.requestPermission()
            // The re-offer mirrors Settings' "Turn on reminders": fetch an
            // APNs token now so challenge pushes work before a relaunch.
            if granted, offer.reoffer != nil {
                PushRegistration.registerForRemoteNotifications()
            }
            await StreakReminderCenter.shared.sync(context: modelContext)
        }
    }

    // MARK: - Bottom capture bar

    /// Snapshot of the catch options visible to the user on the
    /// current frame — used to drive the capture button's appearance
    /// and payload. Computed inline at 30 Hz inside the TimelineView
    /// from the visible aircraft set + tap-pin so the button stays
    /// in sync without any extra plumbing.
    ///
    /// Spec § 3.2:
    /// - `.disabled` when no aircraft are visible (button faded).
    /// - `.single(icao)` for either (a) an explicitly tap-pinned plane
    ///   that is still visible, or (b) the lone visible plane.
    /// - `.multi(icaos)` when ≥2 planes are visible and no pin is set;
    ///   the unified button shows a magenta `×N` corner badge.
    private enum CaptureMode {
        case disabled
        case single(String)        // icao24
        case multi([String])       // icao24 list

        /// The target icao24 list this mode resolves to (empty when disabled).
        var icaos: [String] {
            switch self {
            case .disabled:        return []
            case .single(let i):   return [i]
            case .multi(let list): return list
            }
        }
    }

    /// How long a user assertion survives OFF frame (D5, 2026-08-28): the
    /// asserted plane stays labeled + catchable while it projects onto the
    /// frame, plus this grace once it slips off (pan away and back without
    /// re-tapping). Leaves the data → dropped immediately. Tunable in
    /// field test.
    private static let assertedGraceSeconds: TimeInterval = 15

    /// LEGACY catch mode — anti-cheat L1: radius (screen points) of the
    /// central catch zone the capture button draws its targets from.
    /// Tighter than whole-frame so a catch means "I aimed at this plane."
    /// In points (not degrees) so it scales with zoom. The lock zone is
    /// 80; this starts a touch wider so a centred plane with mild compass
    /// drift still qualifies.
    private static let catchZoneRadius: CGFloat = 100

    /// LEGACY catch mode — aim-confidence floor for the uncertain-aim
    /// shadow signal (Gate 5). Below this, a CENTER (non-tapped) catch made
    /// under a poor compass, off the crosshair, and on a small target is
    /// recorded for calibration but never interrupts or quarantines the
    /// catch. Conservative so it flags only clearly marginal catches
    /// (fail-open). See `aimConfidence`.
    private static let uncertainAimConfidenceFloor: Double = 0.3

    /// Resolve the optional moments that may follow a catch reveal. Authenticity
    /// signals no longer claim this moment: they remain silent telemetry.
    private func presentPostRevealMomentIfNeeded() {
        // Also the reveal-dismissal flush point for the save-failure toast:
        // presenting it at catch time would hide it behind the full-screen
        // reveal and it would expire unseen.
        var momentClaimed = false
        if pendingSaveFailToast {
            pendingSaveFailToast = false
            presentSaveFailToast()
            momentClaimed = true
        }
        // Streak notification pre-prompt (one-shot). Only an uncontested
        // dismissal promotes it: a jump to the Hangar wins the moment and the
        // ask is dropped, not queued. Presenting latches the asked bit
        // immediately, so it can never fire twice.
        //
        // The re-offer additionally keeps 20 s clear of the review ask
        // (either order); too close → dropped, and since the used-latch
        // isn't set it re-stages on the next catch.
        if let offer = pendingStreakAsk {
            pendingStreakAsk = nil
            let defaults = UserDefaults.standard
            let clearOfReview = offer.reoffer == nil || StreakReminders.isSeparated(
                now: Date(), from: ReviewPrompter.shared.lastRequestedAt)
            if primarySheet == nil, pendingReveal == nil, pendingMultiReveal == nil, clearOfReview {
                if let reoffer = offer.reoffer {
                    defaults.set(true, forKey: StreakReminders.reofferUsedKey)
                    defaults.set(Date(), forKey: StreakReminders.reofferShownAtKey)
                    StreakTelemetry.fireReofferShown(reoffer, streakDays: offer.days)
                } else {
                    defaults.set(true, forKey: StreakReminders.permissionAskedKey)
                    StreakTelemetry.fireAskShown(streakDays: offer.days)
                }
                streakAskFromDebug = false
                withAnimation(.easeOut(duration: 0.25)) { streakAsk = offer }
                momentClaimed = true
            }
        }
        maybeRequestReview(momentClaimed: momentClaimed)
    }

    /// The SwiftUI review-request action — Apple's canonical StoreKit
    /// plumbing for a SwiftUI app. Read here and passed into the prompter;
    /// the raw scene-based `AppStore.requestReview(in:)` proved unreliable
    /// on-device (2026-08-25: analytics fired, sheet never showed).
    @Environment(\.requestReview) private var requestReview

    /// The last reveal's rating ask is waiting for the trophy celebration to
    /// be dismissed (see `maybeRequestReview`). Reset by every reveal.
    @State private var reviewAskAwaitsCelebration = false

    /// Lowest-priority claimant of the post-reveal moment (v1.1 R7): the
    /// App Store rating ask, only when nothing else took the moment — no
    /// toast, no streak pre-prompt, no Hangar jump. Contested → drop, not
    /// queue; eligibility is durable (the Hangar), so it re-tries when the
    /// next catch's reveal closes. Thresholds + the once-per-version stamp
    /// live in `ReviewPrompt.swift`.
    ///
    /// One exception to "drop": a pending trophy celebration DEFERS the ask
    /// instead (Noah, 2026-12-11). The celebration is the app's best moment
    /// and used to be the one moment guaranteed not to ask; now dismissing
    /// it hands off to the ask (`trophyCelebrationEnded`).
    private func maybeRequestReview(momentClaimed: Bool) {
        switch ReviewPromptPolicy.postRevealAction(
            momentClaimed: momentClaimed,
            uiBusy: reviewAskBlockedByUI,
            celebrationPending: unlockCenter.hasPendingCelebration,
            nearMissPending: unlockCenter.pendingNearMiss != nil
        ) {
        case .drop:
            reviewAskAwaitsCelebration = false
        case .afterCelebration:
            reviewAskAwaitsCelebration = true
        case .ask:
            reviewAskAwaitsCelebration = false
            requestReviewIfEligible(trigger: "post_catch_reveal")
        }
    }

    /// Anything on screen (or just shown) that the rating sheet must not
    /// land on top of.
    private var reviewAskBlockedByUI: Bool {
        streakAsk != nil || primarySheet != nil
            || pendingReveal != nil || pendingMultiReveal != nil
            // 20 s clear of the notification re-offer, either order.
            || !StreakReminders.isSeparated(
                now: Date(),
                from: UserDefaults.standard.object(forKey: StreakReminders.reofferShownAtKey) as? Date)
    }

    /// The trophy overlay left the screen. If the last reveal deferred its
    /// rating ask to this celebration and the whole queue is now done, ask —
    /// unless something else has taken the screen since, in which case the
    /// ask drops and re-tries on the next reveal like any contested moment.
    private func trophyCelebrationEnded() {
        // Still pending = the overlay was only covered (a sheet, a new
        // reveal); it comes back, so keep waiting.
        guard reviewAskAwaitsCelebration, !unlockCenter.hasPending else { return }
        reviewAskAwaitsCelebration = false
        guard !reviewAskBlockedByUI else { return }
        requestReviewIfEligible(trigger: "post_trophy_celebration")
    }

    /// Waits out the dismiss transition of the reveal cover or the trophy
    /// overlay (a request made mid-transition is silently dropped —
    /// field-observed 2026-08-25), then asks only if the screen is still
    /// free. The check comes AFTER the wait and BEFORE the prompter stamps:
    /// a shutter press or a second trophy inside the wait drops the ask
    /// without spending the 120-day stamp.
    private func requestReviewIfEligible(trigger: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            guard !reviewAskBlockedByUI, !captureInFlight, !unlockCenter.hasPending
            else { return }
            ReviewPrompter.shared.catchMomentEnded(
                totalCatches: catches.count,
                // Day buckets via Streaks.dayKey — the frozen insert-time label
                // (the one-owner rule; recomputing from caughtAt in the current
                // zone would disagree with the streak card after a flight home).
                distinctCatchDays: Set(catches.map { Streaks.dayKey(for: $0) }).count,
                trigger: trigger,
                // SwiftUI's own action (the raw scene call proved unreliable).
                present: { requestReview() }
            )
        }
    }

    /// Merged capture path. Single entry point used by the unified
    /// capture button regardless of whether the user is catching one
    /// plane (pin or lone visible) or several (≥2 visible, no pin).
    ///
    /// Per-icao dedup gate: `Catch.exists(icao24:in:)` decides whether
    /// to insert a new row or record the icao as a duplicate. New rows
    /// share one JPEG (captured once, persisted per row to keep the
    /// per-row `photoFilename` self-contained — same shape as the
    /// old `performMultiCatch`). After all rows land, `presentReveal`
    /// picks the appropriate reveal sheet payload.
    ///
    /// Re-entry is guarded by `captureInFlight`; the flag clears in
    /// the reveal's dismiss callbacks (and on the fall-through where
    /// no reveal is presented).
    /// Build the capture-time targeting diagnostics blob for one caught plane
    /// (pure debugging — see `CatchCaptureDiagnostics`). Rounds values for a
    /// compact JSON; the caught plane's offset is computed directly from its
    /// observation so it's present even if it drifted out of the catch zone by
    /// capture time. Pose values come in from the caller's SHUTTER-PRESS
    /// snapshot — never read the live sensors here (the pipeline runs seconds
    /// past the press; see the snapshot comment in `runCatch`).
    private func buildCaptureDiagnostics(
        for icao: String,
        observed: ObservedAircraft?,
        candidates: [CatchCandidate],
        basis: Geo.CameraBasis,
        headingDeg: Double?,
        headingAccuracyDeg: Double?,
        cameraElevationDeg: Double,
        rollDeg: Double,
        zoom: CGFloat,
        wasTapped: Bool,
        catchMode: CatchMode,
        snap: CatchCaptureDiagnostics.SnapRecord? = nil
    ) -> String? {
        func r1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
        // Coordinates need more precision than the 0.1° the angles get:
        // 5 decimal places is ~1 m, far tighter than the validator's
        // tolerances, and still keeps the blob compact.
        func r5(_ x: Double) -> Double { (x * 100_000).rounded() / 100_000 }
        let targetOffset: Double? = observed.map { obs in
            let v = Geo.cameraFrameVector(
                targetBearingDeg: obs.bearingDeg, targetElevationDeg: obs.elevationDeg, basis: basis
            )
            return v.z <= 0 ? 180.0 : atan2((v.x*v.x + v.y*v.y).squareRoot(), v.z) * 180 / .pi
        }
        let alts = candidates.filter { $0.icao24 != icao }.prefix(4).map {
            CatchCaptureDiagnostics.Alternative(
                icao24: $0.icao24, offsetDeg: r1($0.offsetDeg),
                slantKm: r1($0.slantMeters / 1000), arcmin: r1($0.arcmin)
            )
        }
        var diag = CatchCaptureDiagnostics(
            headingDeg: headingDeg.map(r1),
            cameraElevationDeg: r1(cameraElevationDeg),
            rollDeg: r1(rollDeg),
            zoom: (Double(zoom) * 100).rounded() / 100,
            headingAccuracyDeg: headingAccuracyDeg.map(r1),
            targetOffsetDeg: targetOffset.map(r1),
            targetArcmin: observed.map { r1($0.apparentSizeArcminutes) },
            wasTapped: wasTapped,
            candidateCount: candidates.count,
            alternatives: alts.isEmpty ? nil : Array(alts),
            selector: catchMode == .legacy ? "prominence-v1" : "membership-v1",
            // The caught plane's own ADS-B fix at press time. `observed` is
            // the SHUTTER-PRESS snapshot (`visibleByIcao`), not a live read,
            // so this is the position the reticle was actually drawn from.
            // Recorded here (and only here) so `CatchUploader` can send it to
            // the backend validator; nil when the plane had already fallen out
            // of the observed set, which uploads as `aircraft: null` exactly
            // like every pre-2026-09-07 catch.
            aircraftLat: observed.map { r5($0.aircraft.latitude) },
            aircraftLon: observed.map { r5($0.aircraft.longitude) },
            aircraftAltitudeMeters: observed.map { $0.aircraft.altitudeMeters.rounded() },
            aircraftPositionTimestamp: observed?.aircraft.positionTimestamp,
            aircraftTrackDeg: observed?.aircraft.trackDeg.map(r1),
            aircraftVerticalRateMps: observed?.aircraft.verticalRateMps.map(r1)
        )
        if let snap { diag.apply(snap) }
        return diag.jsonString()
    }

    private func performCatch(
        mode: CaptureMode,
        screenSize: CGSize,
        positions: [String: CGPoint]
    ) {
        let icaos = mode.icaos
        guard !icaos.isEmpty else { return }
        guard !captureInFlight else { return }

        // Skips are spent by the press: report how many were on screen,
        // then let the 1 Hz tick clear them once the capture is done.
        if !skippedPlanes.isEmpty {
            let onScreenSkips = skippedPlanes.keys.filter { positions[$0] != nil }.count
            CatchTelemetry.firePressWithSkips(skipped: onScreenSkips, caught: icaos.count)
            clearSkipsAfterCatch = true
        }

        // Acknowledge the tap in THIS frame with an impact haptic. Keep the
        // viewfinder free of bright shutter overlays for night spotting;
        // the capture spinner and early card reveal provide visual feedback.
        // Everything after this point is async (shutter ~0.2–0.6 s, detector,
        // compose) — without this beat a working press was indistinguishable
        // from a missed one until the reveal, ~1.4 s later (field report
        // 2026-08-13). The success haptic at pipeline end is unchanged.
        captureTapHaptic &+= 1

        // Authenticity gates are silent shadow signals. They never block,
        // quarantine, or interrupt a catch; their only product effect is the
        // separate strong whole-frame label suppression while the camera is
        // confidently not pointed at sky.
        var authenticitySignals: [String: CatchSuspicion] = [:]

        // Gate 1 — indoor (v1 whole-frame authenticity gate). A confident
        // "not sky" suspects the whole tap; everything else passes (fail open).
        let skyFeatures = visualConfirm.latestSkyFeatures
        let gpsAccuracy = location.horizontalAccuracy
        let skyVerdict = computeOutdoorVerdict(features: skyFeatures, gps: gpsAccuracy)
        if skyVerdict == .notSky {
            CatchTelemetry.fireBlockedOutdoors(
                verdict: .notSky, features: skyFeatures, gpsAccuracyMeters: gpsAccuracy
            )
            for icao in icaos {
                authenticitySignals[icao] = CatchSuspicion.preferred(
                    authenticitySignals[icao], .indoor
                )
            }
        }

        // Gate 2 — angular-size floor (L3). A plane too small-and-distant to
        // resolve by eye is doubtful (independent of occlusion, which the
        // localized sky gate owns). Per-target: specks are caught + flagged,
        // never dropped.
        let observedByIcao = Dictionary(
            adsb.observed.map { ($0.aircraft.icao24, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for icao in icaos {
            // No observation (shouldn't happen — it was on screen) → fail open.
            guard let obs = observedByIcao[icao], !obs.clearsCatchSizeFloor else { continue }
            CatchTelemetry.fireBlockedSize(
                arcmin: obs.apparentSizeArcminutes,
                slantKm: obs.slantDistanceMeters / 1000
            )
            authenticitySignals[icao] = CatchSuspicion.preferred(
                authenticitySignals[icao], .tooFar
            )
        }

        // Gate 3 — localized sky gate (L2). Judge the patch under each
        // target's bracket. SHADOW (debug toggle) → telemetry only;
        // enforcing (the default) → a confidently-occluded bracket
        // (building/tree under it) raises suspicion.
        let enforcing = visualConfirm.localGateEnforcing
        if let grid = visualConfirm.latestLocalGrid {
            let gate = LocalSkyGate()
            for icao in icaos {
                guard let pos = positions[icao] else { continue }
                let f = grid.features(atScreenPoint: pos, screenSize: screenSize)
                let v = gate.verdict(f)
                let wouldBlock = (v == .notSky)
                CatchTelemetry.fireLocalGate(
                    verdict: v, features: f, wouldBlock: wouldBlock, enforcing: enforcing
                )
                if wouldBlock, enforcing {
                    authenticitySignals[icao] = CatchSuspicion.preferred(
                        authenticitySignals[icao], .occluded
                    )
                }
            }
        }

        // Gate 5 — uncertain aim — LEGACY mode only. Retired from the frame
        // mode with the crosshair (2026-08-28): its premise was "the reticle
        // says which plane you meant"; under frame-is-the-catch there is no
        // picking, so there is no mis-pick. Per-plane honesty stays with
        // gates 1–3 above. Like every gate since 2026-09-05 it is a silent
        // shadow signal: it records, never blocks or prompts.
        if catchMode == .legacy {
            applyUncertainAimGate(icaos: icaos, observedByIcao: observedByIcao,
                                  signals: &authenticitySignals)
        }

        runCatch(
            icaos: icaos,
            screenSize: screenSize,
            positions: positions,
            skyVerdict: skyVerdict,
            authenticitySignals: authenticitySignals
        )
    }

    /// Gate 5 (LEGACY catch mode, 2026-07-13). A CENTER (non-tapped) catch
    /// whose target sits off the crosshair AND is too small to resolve, made
    /// under a POOR compass, may be the WRONG plane — the reticle can't be
    /// trusted to say which plane you meant (the A319 field mis-catch:
    /// bagged a 12.9 km cruise jet instead of a closer, lower plane). Record
    /// it silently and never block. An explicit tap
    /// (`lockOn.state.targetIcao24`) is a deliberate choice and is exempt.
    private func applyUncertainAimGate(
        icaos: [String],
        observedByIcao: [String: ObservedAircraft],
        signals: inout [String: CatchSuspicion]
    ) {
        guard let acc = location.headingAccuracy, acc >= Self.compassGoodThreshold,
              let heading = location.heading else { return }
        let roll = Geo.rollDeg(
            gravityX: motion.gravityX, gravityY: motion.gravityY, gravityZ: motion.gravityZ
        )
        let basis = Geo.cameraBasis(
            headingDeg: heading, cameraElevationDeg: motion.cameraElevationDeg, rollDeg: roll
        )
        for icao in icaos where icao != lockOn.state.targetIcao24 {
            guard let obs = observedByIcao[icao] else { continue }
            let v = Geo.cameraFrameVector(
                targetBearingDeg: obs.bearingDeg, targetElevationDeg: obs.elevationDeg, basis: basis
            )
            let offsetDeg = v.z <= 0 ? 180.0
                : atan2((v.x*v.x + v.y*v.y).squareRoot(), v.z) * 180 / .pi
            let conf = aimConfidence(
                offsetDeg: offsetDeg, arcmin: obs.apparentSizeArcminutes, headingAccuracyDeg: acc
            )
            guard conf < Self.uncertainAimConfidenceFloor else { continue }
            CatchTelemetry.fireUncertainAim(
                offsetDeg: offsetDeg, arcmin: obs.apparentSizeArcminutes,
                headingAccuracyDeg: acc, confidence: conf
            )
            signals[icao] = CatchSuspicion.preferred(signals[icao], .uncertainAim)
        }
    }

    /// Project an aircraft's shutter-press observation through the
    /// shutter-press pose — the bracket's geometric prediction. This used
    /// to re-read the LIVE pose after the shutter returned (the idea:
    /// account for hand drift during shutter latency), but a slow shutter
    /// inverted it — the "live" pose was the phone being lowered after the
    /// press, projecting the plane off where the photo shows it (ASA1374,
    /// 2026-08-26). Drift between press and exposure is the detector
    /// snap's job; geometry sticks to the press instant. nil when the
    /// plane wasn't observed at press or the compass was down — caller
    /// falls back to the tap-time position.
    private func pressScreenPosition(
        for icao: String,
        in observed: [ObservedAircraft],
        screenSize: CGSize,
        headingDeg: Double?,
        cameraElevationDeg: Double,
        rollDeg: Double,
        zoom: CGFloat
    ) -> CGPoint? {
        guard let obs = observed.first(where: { $0.aircraft.icao24 == icao }),
              let heading = headingDeg else { return nil }
        let basis = Geo.cameraBasis(
            headingDeg: heading,
            cameraElevationDeg: cameraElevationDeg,
            rollDeg: rollDeg
        )
        return obs.screenPosition(
            basis: basis,
            in: screenSize,
            hfovDeg: Self.baseHfovDeg / zoom,
            vfovDeg: Self.baseVfovDeg / zoom
        )
    }

    /// The actual catch — capture the JPEG, build + save the rows, fire
    /// `catch_performed`, present the reveal. Authenticity decisions live in
    /// `performCatch`; this method only records their shadow telemetry.
    private func runCatch(
        icaos: [String],
        screenSize: CGSize,
        positions: [String: CGPoint],
        skyVerdict: SkyVerdict,
        authenticitySignals: [String: CatchSuspicion] = [:]
    ) {
        guard !icaos.isEmpty else { return }
        guard !captureInFlight else { return }
        captureInFlight = true

        // Snapshot observer pose + visible-aircraft map up front. The
        // map is keyed by icao24 so the per-row loop is O(N) (not N×M
        // linear scans).
        let observerLat = location.latitude ?? 0
        let observerLon = location.longitude ?? 0
        // SHUTTER-PRESS SNAPSHOT (2026-08-26 ASA1374 field case): everything
        // pose-derived downstream — the bracket's fallback projection and the
        // capture diagnostics — must reflect the aim at THIS instant, not
        // whenever the async pipeline gets around to reading the sensors. A
        // slow shutter (~2 s on Debug builds) meant the "current" pose was
        // the phone being LOWERED post-press: diagnostics recorded a
        // -21.7° elevation / 41.5°-off-target catch of a plane the user had
        // dead-centered, and the fallback bracket landed on empty sky.
        let pressObserved = adsb.observed
        // Catch rule + tap state at the press, for the same reason: the
        // flag can land a second after a foreground, and the 1 Hz prune can
        // drop an assertion during a slow shutter. One catch, one rule.
        let pressCatchMode = catchMode
        let pressTapped = Set(assertedPlanes.keys).union(lockOn.state.targetIcao24.map { [$0] } ?? [])
        let pressHeading = location.heading
        let pressHeadingAccuracy = location.headingAccuracy
        let pressElevationDeg = motion.cameraElevationDeg
        let pressRollDeg = Geo.rollDeg(
            gravityX: motion.gravityX, gravityY: motion.gravityY, gravityZ: motion.gravityZ
        )
        let pressZoom = zoom
        // `Dictionary(uniquingKeysWith:)` over `uniqueKeysWithValues:` —
        // if upstream ever emits two observations with the same icao24
        // (reannotation race, future provider quirk) we deduplicate
        // instead of crashing the catch button.
        let visibleByIcao = Dictionary(
            pressObserved.map { ($0.aircraft.icao24, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Pipeline stage clock (fed to `catch_pipeline_timing` at the end —
        // the storyboard's numbers were estimates; this measures the field).
        let tapAt = Date()

        // EARLY REVEAL SHELL (capture-lag work, 2026-08-13). Single-target
        // catches present the reveal NOW — before the shutter — as a loading
        // shell over tap-time data: the dedup verdict and entry number are
        // cheap local fetches that used to run after the detector for no
        // reason, callsign/typecode/rarity/alt/speed ride the live feed
        // (the route is withheld until pipeline end — see `shellCardPlane`),
        // and the photo slot holds `SkyPlaceholder` until the pipeline
        // delivers the still through the loader. The reveal's own split-flap
        // settle (~2 s) covers the fill window, so loading reads as the
        // ceremony, not as waiting. Multi-catches keep the settled flow —
        // `MultiCatchReveal` is built from finished rows.
        var earlyLoader: RevealLoader? = nil
        if icaos.count == 1, let icao = icaos.first {
            // Narrowed duplicate rule (v1.1, scope R11): same airframe +
            // same callsign + same local day. The live feed's callsign is
            // the flight identity — the same one persisted on the row below.
            let isDup = Catch.isDuplicate(
                icao24: icao,
                callsign: visibleByIcao[icao]?.aircraft.callsign,
                on: Streaks.dayKey(for: tapAt),
                in: modelContext
            )
            // "ENTRY #N" = unique AIRFRAMES after this catch, which is no
            // longer the same question as "is this a duplicate": under R12 a
            // second sighting of a known tail on a new day is a full new row
            // but NOT a new entry number.
            let entryNumber = Set(catches.map(\.icao24)).count
                + (Catch.airframeCaught(icao24: icao, in: modelContext) ? 0 : 1)
            let shellPlane: CardPlane?
            if isDup {
                // A duplicate re-reveals the EXISTING catch — complete
                // already (old photo included), just presented ~1 s sooner.
                shellPlane = fetchExistingCatch(icao: icao).map {
                    cardPlane(from: $0, observed: visibleByIcao[icao])
                }
            } else {
                shellPlane = visibleByIcao[icao].map {
                    shellCardPlane(observed: $0, metadata: cachedMetadata(for: icao))
                }
            }
            if let shellPlane {
                let loader = RevealLoader(plane: shellPlane)
                earlyLoader = loader
                pendingReveal = PendingReveal(
                    plane: shellPlane,
                    entryNumber: entryNumber,
                    isDuplicate: isDup,
                    loader: loader
                )
                // Freeze the viewfinder into the shell's photo slot: convert
                // the pipeline's latest tapped frame (≤ ~125 ms old at 8 fps)
                // off-main and hand it to the loader — it lands during the
                // cover animation, so the slot opens showing the actual sky
                // instead of a placeholder. Fresh catches only: a duplicate
                // shell already carries the existing catch's photo.
                if !isDup {
                    Task.detached(priority: .userInitiated) { [visualConfirm] in
                        guard let frame = visualConfirm.latestFrameImage() else { return }
                        await MainActor.run { loader.provisionalPhoto = frame }
                    }
                }
            }
        }

        // Multi-catches get the same early shell (see `presentMultiShell`);
        // empty when it couldn't be built, which keeps the settled flow.
        let multiShell: [String: RevealLoader] = icaos.count >= 2
            ? presentMultiShell(icaos: icaos, visibleByIcao: visibleByIcao, tapAt: tapAt)
            : [:]

        Task { @MainActor in
            // Backstop: the latch is normally cleared by the reveal's
            // dismiss callbacks, but if this task exits before a reveal
            // is presented (e.g. an error/cancellation at an await) the
            // catch button would soft-lock. Clear it unless a sheet
            // actually went up. The early shell counts as up from the start
            // (its dismiss callbacks own the latch from presentation on).
            var revealPresented = (earlyLoader != nil) || !multiShell.isEmpty
            defer { if !revealPresented { captureInFlight = false } }
            defer { for loader in multiShell.values { loader.pipelineFinished = true } }
            // However this task exits, the shell must stop reading as
            // "loading" — a photo-less catch settles to the classic
            // placeholder instead of a perpetual loading slot.
            defer { earlyLoader?.pipelineFinished = true }
            // Catch-time route resolve (see CatchBackfill.resolveCatchTimeRoute):
            // the backend attaches routes a poll LATE, so a freshly-caught
            // plane usually froze a route-less row and the bonus round couldn't
            // fire. Kick the resolve NOW — concurrently with the shutter/detector
            // below — for the single-catch path (the only guess-eligible one),
            // and only when the live feed carried no route to begin with. Awaited
            // just before the row is built; because it overlaps the ~19-pass
            // detector snap it adds no perceptible latency to the reveal.
            let routeResolve: Task<BackendAircraft.Route?, Never>? = {
                guard icaos.count == 1, let icao = icaos.first,
                      let obs = visibleByIcao[icao],
                      obs.aircraft.originIcao == nil, obs.aircraft.destIcao == nil
                else { return nil }
                let callsign = obs.aircraft.callsign
                // The plane's live position + track ride along so the server
                // can pick the current LEG of a multi-leg filing (ONT–SFO–ORD
                // → "ONT → SFO" on the arrival) and reject a stale filing the
                // plane is nowhere near (2026-07-19).
                let lat = obs.aircraft.latitude
                let lng = obs.aircraft.longitude
                let track = obs.aircraft.trackDeg
                // Altitude + vertical rate (2026-12-12): near an airport they
                // tell the server an arrival from a departure, which decides
                // whether the route is safe to quiz on.
                let altitude = obs.aircraft.onGround ? nil : obs.aircraft.altitudeMeters
                let verticalRate = obs.aircraft.verticalRateMps
                return Task {
                    await CatchBackfill.resolveCatchTimeRoute(
                        callsign: callsign, lat: lat, lng: lng, track: track,
                        altitudeMeters: altitude, verticalRateMps: verticalRate
                    )
                }
            }()
            // One JPEG, reused for every new row in this catch. If the
            // camera isn't ready (auth denied, session not running),
            // `captureJPEG` returns nil — Catches are still valid
            // without a photo. Capture first so a slow shutter doesn't
            // double-fire the dedup gate when the user re-taps.
            let shutterStart = Date()
            let photoData = await captureBridge.captureJPEG()
            let shutterMs = Int(Date().timeIntervalSince(shutterStart) * 1000)
            if photoData == nil {
                Log.adsb.notice("Catch: camera capture returned no data")
            }
            let now = Date()
            var snapMs: Int? = nil
            var snapPasses: Int? = nil
            var composeMs: Int? = nil

            // Bracket snap (D4·2 — catch-time-only assignment, 2026-08-28):
            // geometry places each bracket, but compass wobble plus hand
            // drift during the ~0.2-0.6 s shutter latency leaves it off the
            // plane in the saved photo (field reports 2026-07-04/05). Per
            // chosen target (the press is capped at `maxCatchTargets`):
            //   1. Re-project from the SHUTTER-PRESS pose — tap-time screen
            //      coordinates are stale by the time the photo exists.
            //   2. Ring-search the captured still around that prediction
            //      (CatchPhotoSnapper), anchored per plane, and snap to the
            //      plane it finds.
            //   3. Enforce unique assignment across targets — no detection
            //      serves two brackets (`resolveSnapConflicts`); the loser
            //      falls back to its geometric prediction. Membership is
            //      already frozen: vision moves brackets, never edits the
            //      caught set.
            var bracketPositions = positions
            // Gate 4 — L4 detector soft-gate (anti-cheat PR3), fed by the
            // SAME still search: the snapper's ring pass is the strongest
            // detector evidence the catch path has, so its outcome doubles
            // as the corroboration signal. Judged only inside the detector's
            // competence envelope (daylight + expected footprint above the
            // model's resolution floor — DetectorGate); out-of-envelope
            // catches are never doubted. Every searched target gets a
            // verdict in telemetry, but only a single-target miss can join
            // the combined shadow signal (`DetectorGate.raisesSuspicion`).
            // SHADOW by default: telemetry always fires, and the debug flag
            // controls whether a no-detection outcome joins that signal.
            var authenticitySignals = authenticitySignals
            var detectorVerdicts: [String: DetectorGateVerdict] = [:]
            var snapEvidence: [(icao: String, snap: CatchPhotoSnapper.Snap, snapped: CGPoint?)] = []
            // Per-target record of what the search did, for the row's
            // diagnostics blob.
            var snapRecords: [String: CatchCaptureDiagnostics.SnapRecord] = [:]
            // The still search has two stages: the detector, then a
            // sky-speck finder for planes too small for it. Either one
            // moves the bracket; only the detector counts as L4 evidence.
            // The legacy rule snaps single catches only, as shipped: a
            // multi-catch there is a zone cluster, and per-target searches
            // (each up to ~11 CoreML passes, sequential) would slow the
            // reveal for every flag-off user.
            let snapsThisCatch = pressCatchMode == .frame || icaos.count == 1
            if let data = photoData, !icaos.isEmpty, snapsThisCatch {
                let predictions: [(icao: String, predicted: CGPoint, altitude: Double?)] = icaos.compactMap { icao in
                    let predicted = pressScreenPosition(
                        for: icao, in: pressObserved, screenSize: screenSize,
                        headingDeg: pressHeading, cameraElevationDeg: pressElevationDeg,
                        rollDeg: pressRollDeg, zoom: pressZoom
                    ) ?? positions[icao]
                    let altitude = pressObserved
                        .first { $0.aircraft.icao24 == icao }?.aircraft.altitudeMeters
                    return predicted.map { (icao, $0, altitude) }
                }
                // Detached: each search is up to ~11 CoreML passes (fine
                // ring + coarse crop + refine), after one decode and at
                // most one resample of the still shared by every target;
                // never on the MainActor. Sequential inside the one task —
                // CoreML serializes on the ANE anyway.
                let snapStart = Date()
                let outcomes = await Task.detached(priority: .userInitiated) {
                    () -> [(icao: String, predicted: CGPoint, snap: CatchPhotoSnapper.Snap)] in
                    let snaps = CatchPhotoSnapper.snapOutcomes(
                        jpegData: data,
                        targets: predictions.map {
                            .init(predictedScreen: $0.predicted, altitudeMeters: $0.altitude)
                        },
                        screenSize: screenSize,
                        zoom: pressZoom
                    )
                    return zip(predictions, snaps).map { ($0.icao, $0.predicted, $1) }
                }.value
                snapMs = Int(Date().timeIntervalSince(snapStart) * 1000)
                snapPasses = outcomes.reduce(0) { $0 + $1.snap.detectorPasses }
                let resolved = resolveSnapConflicts(outcomes.map {
                    TargetSnap(icao24: $0.icao, predicted: $0.predicted,
                               snapped: $0.snap.screenPoint,
                               fromDetector: $0.snap.source == nil
                                   || $0.snap.source == .detector)
                })
                for snap in resolved {
                    let outcome: String
                    if let snapped = snap.snapped {
                        bracketPositions[snap.icao24] = snapped
                        outcome = "snapped"
                    } else if CGRect(origin: .zero, size: screenSize).contains(snap.predicted) {
                        bracketPositions[snap.icao24] = snap.predicted
                        outcome = "fallback"
                    } else {
                        // The re-projected target was outside the frame at
                        // exposure and the detector found nothing — baking a
                        // clipped bracket at the frame edge points at nothing
                        // and reads as a bug (2026-07-08 ACA708 field photo).
                        // Save the photo bracket-free instead.
                        bracketPositions.removeValue(forKey: snap.icao24)
                        outcome = "offframe"
                    }
                    // "detector" / "speck" when this target kept its snap.
                    let searched = outcomes.first { $0.icao == snap.icao24 }?.snap
                    let source = snap.snapped == nil ? nil : searched?.source
                    let speckReason = searched?.speckAbstain?.rawValue
                    let contrailReason = searched?.contrailAbstain?.rawValue
                    let speckZoomReason = searched?.speckZoomAbstain?.rawValue
                    snapRecords[snap.icao24] = CatchCaptureDiagnostics.SnapRecord(
                        outcome: outcome,
                        stage: searched?.source?.rawValue,
                        predicted: searched?.predictedNormalized,
                        lostConflict: searched?.screenPoint != nil && snap.snapped == nil,
                        speckReason: speckReason,
                        speckRejects: searched?.speckRejections?.nonZero,
                        contrailReason: contrailReason,
                        speckZoomReason: speckZoomReason
                    )
                    let correction = snap.snapped.map {
                        Int(hypot($0.x - snap.predicted.x, $0.y - snap.predicted.y).rounded())
                    }
                    Log.adsb.notice("Catch photo snap: \(outcome, privacy: .public) source=\(source?.rawValue ?? "none", privacy: .public) correction=\(correction ?? 0, privacy: .public)pt")
                    var snapProps: [String: AnalyticsValue] = [
                        "outcome": .string(outcome),
                        "correction_pt": .int(correction ?? 0),
                        "targets": .int(icaos.count),
                    ]
                    if let source { snapProps["source"] = .string(source.rawValue) }
                    if let speckReason { snapProps["speck_reason"] = .string(speckReason) }
                    if let contrailReason { snapProps["contrail_reason"] = .string(contrailReason) }
                    if let speckZoomReason { snapProps["speck_zoom_reason"] = .string(speckZoomReason) }
                    snapProps["zoom"] = .double(Double(pressZoom))
                    Analytics.capture("catch_photo_snap", snapProps)
                    #if DEBUG
                    // Aim eval (Debug builds only): where geometry put this
                    // plane against where the detector found it.
                    if let heading = pressHeading {
                        AimLog.record(.make(
                            kind: .catchTarget, at: tapAt, observed: pressObserved,
                            subjectIcao: snap.icao24,
                            pose: .init(
                                headingDeg: heading, headingAccuracyDeg: pressHeadingAccuracy,
                                cameraElevationDeg: pressElevationDeg, rollDeg: pressRollDeg,
                                zoom: Double(pressZoom)
                            ),
                            view: .init(
                                screenWidth: Double(screenSize.width),
                                screenHeight: Double(screenSize.height),
                                baseHfovDeg: Self.baseHfovDeg, baseVfovDeg: Self.baseVfovDeg
                            ),
                            truth: snap.snapped, predicted: snap.predicted,
                            outcome: outcome, catchMode: pressCatchMode.rawValue
                        ))
                    }
                    #endif
                }
                // `resolveSnapConflicts` returns the input's order, so the
                // two arrays line up target for target.
                snapEvidence = zip(outcomes, resolved).map {
                    (icao: $0.icao, snap: $0.snap, snapped: $1.snapped)
                }
            }
            // One verdict per searched target. A multi-plane press (frame
            // mode) is judged plane by plane, so those catches carry the
            // same evidence as a single catch.
            // Same for every plane of the press: one photo, one frame. The
            // count is the press's, not the searched subset's, so a plane
            // that couldn't be projected never makes its neighbour look
            // like a single catch.
            let meanLum = visualConfirm.latestSkyFeatures?.meanLuminance
            let enforcing = visualConfirm.detectorGateEnforcing
            let pressTargetCount = icaos.count
            for evidence in snapEvidence {
                let icao = evidence.icao
                let snap = evidence.snap
                // Detector hits only: a speck snap fixes the bracket but
                // isn't the model seeing a plane, so the gate reads it as
                // "the detector saw nothing", exactly as before.
                let snapHit = evidence.snapped != nil && evidence.snap.detectorSawPlane
                // A live preview fix also corroborates (fresh by construction
                // — it expires after ~1 s of detector misses). Only the
                // legacy mode tracks pre-press, so in the frame mode this is
                // always false and the still search is the whole evidence.
                let liveFix = visualConfirm.fixes[icao] != nil
                // Envelope footprint only when the still was actually
                // searched — an undecodable photo must fail open.
                let footprintPx: Double? = snap.searched
                    ? visibleByIcao[icao].flatMap { obs in
                        snap.photoWidthPx.flatMap { photoWidth in
                            DetectorGate.expectedFootprintPx(
                                wingspanMeters: obs.aircraft.estimatedWingspanMeters,
                                slantMeters: obs.slantDistanceMeters,
                                effectiveHfovDeg: Self.baseHfovDeg / pressZoom,
                                photoWidthPx: photoWidth
                            )
                        }
                    }
                    : nil
                let verdict = DetectorGate().verdict(
                    sawPlane: snapHit || liveFix,
                    expectedFootprintPx: footprintPx,
                    meanLuminance: meanLum
                )
                detectorVerdicts[icao] = verdict
                CatchTelemetry.fireDetectorGate(
                    verdict: verdict, snapHit: snapHit, liveFix: liveFix,
                    expectedFootprintPx: footprintPx, meanLuminance: meanLum,
                    enforcing: enforcing,
                    targets: pressTargetCount,
                    // The search found a plane but a nearer target claimed
                    // it, so this miss is weaker evidence than a clean one.
                    snapConflict: snap.detectorSawPlane && evidence.snapped == nil
                )
                if DetectorGate.raisesSuspicion(
                    verdict, enforcing: enforcing, targetCount: pressTargetCount
                ) {
                    authenticitySignals[icao] = CatchSuspicion.preferred(
                        authenticitySignals[icao], .noDetection
                    )
                }
            }

            // Snapshot BEFORE inserting: was the Hangar empty? (The
            // first_plane_catch activation event fires on the tap that
            // takes it 0 → N.)
            let priorCatchCount = (try? modelContext.fetchCount(
                FetchDescriptor<Catch>()
            )) ?? 0

            // Capture-time targeting diagnostics (pure debugging — never gates
            // or scores). Built from the SHUTTER-PRESS snapshot, not the live
            // sensors — by this point the pipeline is seconds past the press
            // and the phone may already be lowered, which recorded nonsense
            // (-21.7° elevation on a dead-centered catch — ASA1374,
            // 2026-08-26). Press-time is what makes a "wrong plane" mis-catch
            // diagnosable from the row (the A319 field case, 2026-07-13).
            let diagBasis = Geo.cameraBasis(
                headingDeg: pressHeading ?? 0,
                cameraElevationDeg: pressElevationDeg, rollDeg: pressRollDeg
            )
            // Frame mode: every on-frame plane (the frame is the zone).
            // Legacy mode: the 100 pt central catch zone, as shipped.
            let diagCandidates: [CatchCandidate] = pressCatchMode == .legacy
                ? catchCandidates(
                    in: pressObserved, phoneHeadingDeg: pressHeading ?? 0,
                    cameraElevationDeg: pressElevationDeg, rollDeg: pressRollDeg,
                    screenSize: screenSize,
                    hfovDeg: Self.baseHfovDeg / pressZoom, vfovDeg: Self.baseVfovDeg / pressZoom,
                    zoneRadius: Self.catchZoneRadius
                )
                : frameDiagCandidates(
                    in: pressObserved, phoneHeadingDeg: pressHeading ?? 0,
                    cameraElevationDeg: pressElevationDeg, rollDeg: pressRollDeg,
                    screenSize: screenSize,
                    hfovDeg: Self.baseHfovDeg / pressZoom, vfovDeg: Self.baseVfovDeg / pressZoom
                )

            var newCatches: [Catch] = []
            var duplicates: [String] = []

            // Await the catch-time route resolve kicked off above (nil unless
            // this was a single catch whose live feed carried no route). It ran
            // during the shutter/detector work, so this is usually already done.
            // Merged onto the fresh row below — equivalent to the Hangar
            // backfill's per-callsign heal, just applied AT catch so the bonus
            // round can render. Only the fully-nil-route case is filled (never
            // a one-sided as-observed route — see the row's route comment).
            let resolvedRoute = await routeResolve?.value

            for icao in icaos {
                // Narrowed duplicate rule (scope R11/R12) — see
                // `Catch.isDuplicate`. Keyed off `now`, the same instant
                // written to `caughtAt` below, so a catch taken across a
                // midnight boundary is gated against the day it is filed
                // under rather than the day the shutter opened.
                if Catch.isDuplicate(
                    icao24: icao,
                    callsign: visibleByIcao[icao]?.aircraft.callsign,
                    on: Streaks.dayKey(for: now),
                    in: modelContext
                ) {
                    duplicates.append(icao)
                    continue
                }
                // Metadata: legacy's pinned snapshot, then the ambient
                // prefetch cache (which covers every labeled plane), then a
                // direct manager lookup.
                let metadata: AircraftMetadata?
                if let locked = lockedMetadata,
                   icao == lockOn.state.targetIcao24 {
                    metadata = locked
                } else if let cached = ambientMetadata[icao] ?? nil {
                    metadata = cached
                } else {
                    metadata = await adsb.metadata(for: icao)
                }

                let observed = visibleByIcao[icao]
                // Superimpose the cyan lock-on bracket around the plane
                // at its captured-frame screen position so the saved
                // JPEG records which plane this catch represents. If the
                // plane has no recorded position (unusual — it was on
                // screen when the button rendered, but the dict missed)
                // we fall back to the raw photo bytes.
                // The composer also reports WHERE the plane sits in the
                // photo (the bracket center, normalized 0…1); persisted so
                // photo displays crop around the plane, not the frame center.
                var photoFocus: CGPoint? = nil
                var photoFilename: String? = nil
                if let data = photoData {
                    let composeStart = Date()
                    let overlayPos = bracketPositions[icao]
                    // Detached like the snapper above: the 12 MP decode +
                    // bracket bake + JPEG re-encode + disk write were a
                    // synchronous MainActor block (~0.1–0.4 s) that froze
                    // the camera preview mid-capture. The composer and
                    // store are `nonisolated` — hop off to run them.
                    let saved = await Task.detached(priority: .userInitiated) {
                        () -> (filename: String?, focus: CGPoint?) in
                        let toSave: Data
                        var focus: CGPoint? = nil
                        if let pos = overlayPos {
                            let overlay = CatchPhotoComposer.BracketOverlay(
                                screenPosition: pos,
                                screenSize: screenSize
                            )
                            if let composed = CatchPhotoComposer.compose(
                                jpegData: data, overlay: overlay
                            ) {
                                toSave = composed.jpegData
                                focus = composed.normalizedFocus
                            } else {
                                toSave = data
                            }
                        } else {
                            // No bracket to bake (missing position or
                            // off-frame target) — still normalize orientation
                            // and cap the size so a raw 12 MP sensor still
                            // never lands in the Hangar verbatim.
                            toSave = CatchPhotoComposer.normalizedWithoutBracket(
                                jpegData: data) ?? data
                        }
                        let filename = CatchPhotoStore.save(toSave, icao24: icao, at: now)
                        // Warm the reveal's decode cache while still off-main
                        // so the early shell's photo swap-in is a cache hit,
                        // not a ~12 MP main-thread decode mid-flap-animation.
                        if let filename,
                           let url = CatchPhotoStore.url(forFilename: filename) {
                            await RevealPhoto.preloadDecoded(url: url)
                        }
                        return (filename, focus)
                    }.value
                    photoFilename = saved.filename
                    photoFocus = saved.focus
                    composeMs = (composeMs ?? 0)
                        + Int(Date().timeIntervalSince(composeStart) * 1000)
                }
                let row = Catch(
                    icao24: icao,
                    callsign: observed?.aircraft.callsign,
                    model: metadata?.model,
                    manufacturer: metadata?.manufacturerName,
                    operatorName: metadata?.operatorName
                        ?? Airlines.name(forCallsign: observed?.aircraft.callsign),
                    photoFilename: photoFilename,
                    caughtAt: now,
                    observerLat: observerLat,
                    observerLon: observerLon,
                    slantDistanceMeters: observed?.slantDistanceMeters ?? 0,
                    // Prefer the LIVE feed's type/registration (adsb.lol carries
                    // them for essentially every airframe, incl. foreign tails the
                    // FAA-only /v1/metadata endpoint can't resolve), falling back
                    // to the metadata endpoint. See Catch.preferredAirframeField.
                    registration: Catch.preferredAirframeField(
                        feed: observed?.aircraft.registration, metadata: metadata?.registration),
                    typecode: Catch.preferredAirframeField(
                        feed: observed?.aircraft.typecode, metadata: metadata?.typecode),
                    // Emitter category is feed-only (the metadata endpoint has no
                    // such field), so record the live value as-observed.
                    category: observed?.aircraft.category,
                    altitudeMeters: observed?.aircraft.altitudeMeters,
                    velocityMps: observed?.aircraft.velocityMps,
                    // Route (origin → destination): record as-observed from
                    // the feed; nil when the feed had none. A fully-nil route
                    // may later heal via CatchBackfill's per-callsign lookup
                    // (2026-07-04) — a one-sided as-observed route never does.
                    // `resolvedRoute` is that SAME lookup pulled forward to
                    // catch time (single-catch, feed-had-no-route path) so the
                    // bonus round can render; it's a complete origin+dest pair
                    // or nil, so it never fabricates a one-sided journey.
                    originIcao: observed?.aircraft.originIcao ?? resolvedRoute?.originIcao,
                    destIcao: observed?.aircraft.destIcao ?? resolvedRoute?.destIcao,
                    originIata: observed?.aircraft.originIata ?? resolvedRoute?.originIata,
                    destIata: observed?.aircraft.destIata ?? resolvedRoute?.destIata,
                    originName: observed?.aircraft.originName ?? resolvedRoute?.originName,
                    destName: observed?.aircraft.destName ?? resolvedRoute?.destName,
                    // Authenticity signals are analytics-only. New catches
                    // are never quarantined from upload.
                    suspectReason: nil,
                    photoFocusX: photoFocus.map { Double($0.x) },
                    photoFocusY: photoFocus.map { Double($0.y) }
                )
                row.captureDiagnosticsJSON = buildCaptureDiagnostics(
                    for: icao, observed: observed, candidates: diagCandidates,
                    basis: diagBasis,
                    headingDeg: pressHeading,
                    headingAccuracyDeg: pressHeadingAccuracy,
                    cameraElevationDeg: pressElevationDeg,
                    rollDeg: pressRollDeg,
                    zoom: pressZoom,
                    // Frame mode: a user assertion; legacy mode: the pin.
                    wasTapped: pressTapped.contains(icao),
                    catchMode: pressCatchMode,
                    snap: snapRecords[icao]
                )
                // Minted before the save so `catch_performed` and every later
                // event about this catch carry the same persisted `catch_uuid`.
                row.ensureServerUuid()
                // The server's notable flag, as the live feed carried it at
                // the press. This is the only place a catch becomes notable
                // on the phone; the upload sends it as `notableClaim` and the
                // response can only confirm or clear it.
                #if DEBUG
                row.setNotable(NotableDebug.catchFlag(observed?.aircraft.notable))
                #else
                row.setNotable(observed?.aircraft.notable)
                #endif
                modelContext.insert(row)
                newCatches.append(row)
            }

            // Multi-catch (scoring v10): every fresh row of this press records
            // how many fresh planes it caught, before the save, so the reveal,
            // the Hangar and the weekly recap all show the bonus the server
            // pays. Already-caught planes made no row and don't count.
            if newCatches.count >= 2 {
                for row in newCatches { row.pressSize = newCatches.count }
            }

            if !newCatches.isEmpty {
                do {
                    try modelContext.save()
                } catch {
                    Log.adsb.error("Catch save failed: \(error.localizedDescription, privacy: .public)")
                    // Surfaced after the reveal dismisses (see
                    // `presentPostRevealMomentIfNeeded`) — silently losing a
                    // catch the reveal just celebrated reads as success.
                    pendingSaveFailToast = true
                }
                // One haptic per catch event regardless of N — the
                // reveal carries the multiplicity message.
                catchHaptic &+= 1
                Log.adsb.notice("Caught \(newCatches.count, privacy: .public) plane(s); \(duplicates.count, privacy: .public) duplicate(s)")
                // The per-catch immediate upload kick lives below the bonus
                // round decision (see "Per-catch immediate upload"), so a
                // catch hosting a route guess can be held until it resolves.
                // Reverse-geocode the observer position ONCE for the
                // batch (every row shares it) and stamp the new rows.
                // Post-save and fire-and-forget: a catch never waits
                // on — or fails because of — the geocoder. Offline →
                // placeName stays nil; CatchDetailView's backfill
                // retries on a later open.
                Task { @MainActor in
                    let (place, country) = await ReverseGeocode.placeAndCountry(
                        lat: observerLat, lon: observerLon
                    )
                    guard place != nil || country != nil else { return }
                    for row in newCatches where !row.isDeleted {
                        if row.placeName == nil { row.placeName = place }
                        if row.country == nil { row.country = country }
                    }
                    try? modelContext.save()
                    // A late country stamp can cross Mr. Worldwide — re-diff.
                    unlockCenter.enqueueNewUnlocks(from: catches)
                }
            } else if !duplicates.isEmpty {
                Log.adsb.notice("Catch: all \(duplicates.count, privacy: .public) target(s) already in Hangar")
            }

            // Catch-confirmation telemetry (north-star). One event per
            // processed target: new catches carry rarity/type/slant,
            // duplicates record the dedup hit. Fire-and-forget.
            // Planes the visibility filter was showing, not everything in
            // the fetch box; Debug test stamps do not count.
            let notableInView = visibleByIcao.values.count {
                $0.isLikelyVisibleToObserver && $0.aircraft.notable?.isDebugTest == false
            }
            for row in newCatches {
                CatchTelemetry.firePerformed(
                    row,
                    visualConfirmEnabled: visualConfirm.enabled,
                    visualFixConfidence: visualConfirm.fixes[row.icao24]?.confidence,
                    // Anti-cheat signals: how many this tap caught (L1 → ~1) and
                    // the caught plane's apparent size (L3 → trending bigger).
                    multiN: newCatches.count,
                    angularSizeArcmin: visibleByIcao[row.icao24]?.apparentSizeArcminutes,
                    // Keyed by plane, so a multi-catch row carries its own
                    // verdict. nil when the still wasn't searched for it (a
                    // legacy zone cluster, or no photo).
                    detectorVerdict: detectorVerdicts[row.icao24],
                    catchMode: pressCatchMode,
                    skyVerdict: skyVerdict,
                    notableInView: notableInView
                )
            }
            for icao in duplicates { CatchTelemetry.fireDuplicate(icao24: icao) }

            // Activation milestone: this tap took the Hangar from empty to
            // its first catch(es). Latched inside fireFirstCatch.
            if priorCatchCount == 0, let first = newCatches.first {
                CatchTelemetry.fireFirstCatch(first)
            }

            // Daily streak bookkeeping. Every successful catch action makes
            // today a catch-day, and under the narrowed duplicate rule that
            // is always reflected in a `Catch` row: a fresh catch writes one,
            // and a duplicate can only BE a duplicate because an earlier row
            // from today already exists (Streaks.swift, rule 3).
            //
            // `catches` is the @Query slice, which may not have observed this
            // tap's inserts yet — so prior days are read with those rows
            // filtered out (making "is this the day's first catch?" exact,
            // not a race), and today is then unioned in explicitly.
            var streakDaysForReveal: Int? = nil
            if !newCatches.isEmpty || !duplicates.isEmpty {
                let todayKey = Streaks.dayKey(for: now)
                let priorRows = catches.filter { row in
                    !newCatches.contains(where: { $0 === row })
                }
                // ONE entry point, shared with the Profile card. This used
                // to call `Streaks.currentStreak` directly, which is how the
                // two screens came to report different streaks minutes apart
                // (2026-08-21) — the debug override is applied inside the
                // day-set funnel, and this path was reaching past it.
                let current = Streaks.summary(
                    catches: priorRows, assumingCatchOn: todayKey, asOf: now
                ).current
                // Telemetry reads the REAL rows, always: a forced streak is
                // for looking at, and `streak_extended` is a fact about the
                // user that lands in PostHog forever.
                let realPriorDays = Streaks.realDaySet(catches: priorRows)
                if !realPriorDays.contains(todayKey) {
                    let realCurrent = Streaks.currentStreak(
                        days: realPriorDays.union([todayKey]), todayKey: todayKey,
                        covered: StreakCoverStore.coveredDays()
                    )
                    StreakTelemetry.fireExtended(streakDays: realCurrent)
                }
                if current >= StreakReminders.minimumStreak {
                    streakDaysForReveal = current
                }
                earlyLoader?.streakDays = streakDaysForReveal
                // Re-plan the protection nudge (a catch today pushes it to
                // tomorrow evening) and stage the one-time permission ask if
                // this streak just became worth protecting. Async because the
                // authorization status read is; lands well before the reveal
                // dismisses (its ceremony runs ≥1.7 s).
                Task { @MainActor in
                    let center = StreakReminderCenter.shared
                    let defaults = UserDefaults.standard
                    let status = await center.authorizationStatus()
                    if StreakReminders.shouldOfferAsk(
                        currentStreak: current,
                        enabled: center.remindersEnabled,
                        alreadyAsked: defaults.bool(
                            forKey: StreakReminders.permissionAskedKey),
                        authStatusIsNotDetermined: status == .notDetermined
                    ) {
                        pendingStreakAsk = StreakReminders.Offer(days: current)
                    } else if let reoffer = StreakReminders.reoffer(
                        currentStreak: current,
                        placedOnWeeklyBoard: LeaderboardStandingCache().everPlacedWeekly,
                        enabled: center.remindersEnabled,
                        declined: defaults.bool(forKey: StreakReminders.permissionDeclinedKey),
                        reofferUsed: defaults.bool(forKey: StreakReminders.reofferUsedKey),
                        authStatus: status,
                        declinedToday: defaults.string(
                            forKey: StreakReminders.permissionDeclinedDayKey) == Streaks.dayKey(for: now)
                    ) {
                        pendingStreakAsk = StreakReminders.Offer(days: current, reoffer: reoffer)
                    }
                    await center.sync(context: modelContext)
                }
            }

            // Preserve one combined shadow signal per affected catch for
            // aggregate integrity trends. This has no upload or UI effect.
            for row in newCatches {
                guard let reason = authenticitySignals[row.icao24] else { continue }
                CatchTelemetry.fireSuspected(
                    icao24: row.icao24,
                    reason: reason,
                    arcmin: visibleByIcao[row.icao24]?.apparentSizeArcminutes,
                    slantKm: row.slantDistanceMeters / 1000
                )
            }

            // In-card BONUS ROUND (game-layer PR3; in-card per Noah 2026-07-10).
            // Only a fresh SINGLE catch is eligible — a duplicate awards no
            // points to bonus and a multi-catch owns its own MultiCatchReveal,
            // so those paths are untouched. The scheduler (cadence + kind) runs
            // ONLY here, so its UserDefaults counters advance on exactly the
            // catches that could host a round. When it fires AND an honest
            // question builds, the reveal is presented immediately WITH the
            // question threaded in (no separate cover); otherwise, plain reveal.
            let firstFresh = newCatches.first
            // The server's check of the route the row just froze (feed route
            // if the feed had one, else the catch-time lookup). A route it
            // marked low confidence is still shown on the card, but is not
            // used as a quiz answer key: the filing may be stale or reversed.
            let routeCheck = GuessRoundPlanner.routeCheck(
                feed: firstFresh.flatMap { visibleByIcao[$0.icao24]?.aircraft },
                resolved: resolvedRoute
            )
            let guessInputs = GuessRoundPlanner.inputs(
                freshCount: newCatches.count,
                duplicateCount: duplicates.count,
                suspectReason: firstFresh?.suspectReason,
                originIcao: firstFresh?.originIcao,
                destIcao: firstFresh?.destIcao,
                routeCheck: routeCheck
            )
            if guessInputs.isFreshSingle, guessInputs.suppressedForConfidence, let row = firstFresh {
                CatchTelemetry.fireGuessRoundSuppressed(route: .init(
                    check: routeCheck, callsign: row.callsign,
                    originIcao: row.originIcao, destIcao: row.destIcao
                ))
            }
            var guessPayload: (question: GuessRoundQuestion, row: Catch)?
            if guessInputs.isFreshSingle, let row = firstFresh {
                let kind = guessScheduler.decideForRecordedCatch(
                    isFreshSingle: true,
                    isDuplicate: false,
                    isSuspect: guessInputs.isSuspect,
                    routeAvailable: guessInputs.routeAvailable
                )
                if kind != nil, let question = buildGuessQuestion(row: row, routeCheck: routeCheck) {
                    guessPayload = (question, row)
                }
            }

            // Per-catch immediate upload (2026-08-24): push the fresh row(s)
            // to the backend NOW instead of waiting for the next foreground
            // transition — a first-time user otherwise opened Profile/
            // Leaderboard with 0 server-side points and no rank. Fire-and-
            // forget; uploadPending is idempotent and serverUuid-deduped, so
            // overlapping the scene-activation sweep is safe, and a failure
            // just defers to that sweep.
            //
            // A catch hosting a route-guess round is HELD first (2026-10-21):
            // a row is POSTed once, so uploading before the answer meant the
            // server never saw the guess and never awarded its bonus. The
            // reveal's resolve/dismiss callbacks release the hold and upload.
            // No hold when this catch's early shell is no longer the reveal
            // on screen (closed, or replaced by another catch's reveal), see
            // `CatchUploadHolds.shouldHold`. This must stay in the same MainActor
            // run as the save above (no `await` in between), so no sweep can
            // slip the row out before the hold lands. The guess round never
            // fires on a first catch, so the first-catch rank upload is
            // still immediate.
            if !newCatches.isEmpty {
                if let payload = guessPayload,
                   CatchUploadHolds.shouldHold(hasGuess: true,
                                               earlyShell: earlyLoader,
                                               shellOnScreen: pendingReveal?.loader) {
                    CatchUploader.holdForGuess(payload.row, context: modelContext)
                }
                Task { await CatchUploader().uploadPending(context: modelContext) }
            }

            let presentMs: Int
            let revealMode: String
            if let loader = earlyLoader {
                // The shell has been up since tap time — hand it the finished
                // catch. Swapping the whole CardPlane keeps photo/route/
                // first-of-type consistent in one update; the row rides along
                // for the guess round to freeze onto; the question (if the
                // scheduler fired one) pops when the reveal settles.
                if let row = newCatches.first {
                    loader.plane = cardPlane(from: row, observed: visibleByIcao[row.icao24])
                    loader.row = row
                    if let payload = guessPayload { loader.guess = payload.question }
                }
                // If the user tap-skipped and dismissed the shell before the
                // pipeline finished, the dismiss callbacks already ran — flush
                // any other post-reveal moment that became ready meanwhile.
                if pendingReveal == nil {
                    presentPostRevealMomentIfNeeded()
                }
                revealPresented = (pendingReveal != nil)
                presentMs = 0
                revealMode = "shell"
            } else if !multiShell.isEmpty {
                // The run has been up since the tap: fill each fresh plane.
                fillMultiShell(multiShell, newCatches: newCatches, visibleByIcao: visibleByIcao)
                // Dismissed before the pipeline finished: its callbacks
                // already ran, so flush any moment that became ready since.
                if pendingMultiReveal == nil {
                    presentPostRevealMomentIfNeeded()
                }
                revealPresented = (pendingMultiReveal != nil)
                presentMs = 0
                revealMode = "multi_shell"
            } else {
                presentReveal(newCatches: newCatches, duplicates: duplicates,
                              visibleByIcao: visibleByIcao, guess: guessPayload,
                              streakDays: streakDaysForReveal)
                revealPresented = (pendingReveal != nil || pendingMultiReveal != nil)
                presentMs = Int(Date().timeIntervalSince(tapAt) * 1000)
                revealMode = pendingMultiReveal != nil ? "multi"
                    : (pendingReveal != nil ? "settled" : "none")
            }
            CatchTelemetry.firePipelineTiming(
                mode: revealMode,
                shutterMs: shutterMs,
                snapMs: snapMs,
                snapPasses: snapPasses,
                composeMs: composeMs,
                presentMs: presentMs,
                totalMs: Int(Date().timeIntervalSince(tapAt) * 1000),
                catchMode: pressCatchMode
            )
        }
    }

    /// Release the reveal's route-guess upload hold, if it placed one, and
    /// upload the row now (with the frozen guess, when one was answered).
    /// Called from every path that ends the bonus round: answer, skip, and
    /// both reveal-close buttons. Lives outside `body` because body is at
    /// the compiler's type-check budget. The shell path's row arrives via the
    /// loader, so read it from there first. A no-op for un-held rows and for
    /// the ✦ Catch simulation's transient row (never held).
    private func releaseGuessHold(for reveal: PendingReveal) {
        CatchUploader.releaseGuessHold(for: reveal.loader?.row ?? reveal.row,
                                       context: modelContext)
    }

    /// Build the route guess question off a fresh catch row, or nil when no
    /// honest option set can be rendered (e.g. the airport distractor pool is
    /// too thin for the correct answer's region). Production RNG.
    private func buildGuessQuestion(row: Catch, routeCheck: RouteCheck? = nil) -> GuessRoundQuestion? {
        var rng = SystemRandomNumberGenerator()
        return GuessOptions.routeQuestion(
            originIcao: row.originIcao,
            destIcao: row.destIcao,
            observerLat: row.observerLat,
            observerLon: row.observerLon,
            using: &rng
        ).map { GuessRoundQuestion(route: $0, routeCheck: routeCheck) }
    }

    /// The route context for a reveal's guess telemetry: where the route came
    /// from, what the server made of it, and which endpoint was asked. The
    /// shell path's question and row arrive via the loader, so read those
    /// first. Outside `body` (type-check budget).
    private func guessRouteContext(for reveal: PendingReveal) -> CatchTelemetry.GuessRouteContext {
        let row = reveal.loader?.row ?? reveal.row
        return .init(question: reveal.loader?.guess ?? reveal.guess,
                     callsign: row?.callsign,
                     originIcao: row?.originIcao, destIcao: row?.destIcao)
    }

    /// One ~1 Hz tick of the ambient-label suppression debounce: read the
    /// gate verdict, advance the streak, flip suppression on a sustained
    /// change, and fire the legacy hint telemetry on each flip. Lives OUTSIDE
    /// `body` — inlining this work in the `.task` closure pushed
    /// ContentView.body over the compiler's type-check budget (2026-08-27;
    /// see the ~880-line lesson from PR #184).
    ///
    /// `indoor_hint_shown` / `_cleared` keep their historical names for
    /// continuity, but now describe label suppression rather than visible UI.
    private func labelSuppressionTick() {
        let skyFeatures = visualConfirm.latestSkyFeatures
        let gpsAccuracy = location.horizontalAccuracy
        let verdict = computeOutdoorVerdict(features: skyFeatures, gps: gpsAccuracy)
        notSkyStreak = verdict == .notSky ? notSkyStreak + 1 : 0
        let shouldSuppress = notSkyStreak >= 5
        guard shouldSuppress != suppressAmbientLabels else { return }
        suppressAmbientLabels = shouldSuppress
        if shouldSuppress {
            // Suppression applies to the full interactive set. Clear an
            // existing explicit reveal immediately so it cannot remain a
            // hidden-but-catchable lock while the camera points at a wall.
            pinnedIcao = nil
            revealedIcao = nil
            lockOn.unpin()
            labelsSuppressedAt = Date()
            CatchTelemetry.fireIndoorHintShown(
                features: skyFeatures, gpsAccuracyMeters: gpsAccuracy
            )
        } else if let shownAt = labelsSuppressedAt {
            labelsSuppressedAt = nil
            CatchTelemetry.fireIndoorHintCleared(
                shownSeconds: Int(Date().timeIntervalSince(shownAt).rounded())
            )
        }
    }

    /// v1 authenticity gate decision. Pure: maps the latest camera-frame
    /// sky features + GPS accuracy to the "pointed at open sky?" verdict.
    /// Missing features (camera not warmed up) → `.uncertain`, which
    /// always allows (fail open). Telemetry and label suppression live at
    /// their call sites; the verdict never blocks or quarantines a catch.
    private func computeOutdoorVerdict(features: SkyFeatures?, gps: Double?) -> SkyVerdict {
        features.map { SkyCheck().verdict(features: $0, gpsAccuracyMeters: gps) } ?? .uncertain
    }

    /// Picks the right reveal payload based on what landed.
    ///
    /// - Single (1 fresh OR 1 dup) → `CatchRevealView` via `pendingReveal`.
    /// - Multi (≥2 combined fresh + dup) → `MultiCatchReveal` via
    ///   `pendingMultiReveal`. Fresh and dup entries are interleaved
    ///   in the same order they were captured; the reveal renders
    ///   ALREADY IN HANGAR stamps inline on dups and only credits fresh
    ///   tails toward the count + points (T11).
    ///
    /// Duplicate-only case (single dup): synthesizes a `CardPlane`
    /// from the already-stored row + (when available) the current
    /// live observation for fresh alt/speed/distance.
    #if DEBUG
    /// STREAK row of the wrench panel. The feature's three surfaces all key
    /// off streak LENGTH and an evening clock, so without this the only way to
    /// see any of them is to catch planes on N consecutive days and then
    /// wait for the evening. The override is DEBUG-only and printed back on
    /// the line above in amber whenever it's live — a stuck override that
    /// quietly makes the Profile lie is the mock-mode failure mode.
    @ViewBuilder
    private var streakDebugRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(StreakDebug.label)
                    .foregroundStyle(StreakDebug.override == nil
                                     ? Brand.Color.textTertiary
                                     : Brand.Color.alertCaution)
                Text("·")
                    .foregroundStyle(Brand.Color.textTertiary)
                Text(streakDebugStatus)
                    .foregroundStyle(Brand.Color.textTertiary)
            }
            .font(Brand.Font.mono(size: 10, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)

            debugActionGrid {
                // nil → 2 → 3 → … → 12 → nil. Re-plans on every step so the
                // pending reminder always matches what the panel claims.
                debugAction(StreakDebug.override.map { "Streak: \($0.current) days" } ?? "Set a streak") {
                    StreakDebug.cycle()
                    streakDebugRefresh &+= 1
                    Task { await StreakReminderCenter.shared.sync(context: modelContext) }
                }
                // At-risk vs safe — the branch the card's state line and the
                // planner's "today" test both hang off.
                debugAction(streakSummaryNow.caughtToday ? "Today: caught" : "Today: at risk") {
                    StreakDebug.toggleCaughtToday()
                    streakDebugRefresh &+= 1
                    Task { await StreakReminderCenter.shared.sync(context: modelContext) }
                }
                .disabled(StreakDebug.override == nil)
                // The real notification, 10 s out: same id, same content, same
                // delegate — only the trigger differs, plus a marker that
                // lets it through the camera-silence rule (this button IS on
                // the camera). Re-reads the status once it has landed so the
                // row reports what the delegate actually did with it.
                debugAction("Send reminder in 10 s") {
                    let streak = max(streakSummaryNow.current, StreakReminders.minimumStreak)
                    Task {
                        streakDebugStatus = await StreakReminderCenter.shared
                            .debugFireReminder(streakAtStake: streak)
                        try? await Task.sleep(for: .seconds(13))
                        streakDebugStatus = await StreakReminderCenter.shared.debugStatusLine()
                    }
                }
                // The one-shot pre-prompt, unlatched so it can be re-tested.
                debugAction("Show notify ask") {
                    streakAskFromDebug = true
                    withAnimation(.easeOut(duration: 0.25)) {
                        streakAsk = StreakReminders.Offer(
                            days: max(streakSummaryNow.current, StreakReminders.minimumStreak))
                    }
                }
                // Clear the override AND the asked latch, then re-plan from
                // the real Hangar — back to a truthful device.
                debugAction("Reset streak tools") {
                    StreakDebug.clear()
                    for key in [StreakReminders.permissionAskedKey,
                                StreakReminders.permissionDeclinedKey,
                                StreakReminders.permissionDeclinedDayKey,
                                StreakReminders.reofferUsedKey,
                                StreakReminders.reofferShownAtKey] {
                        UserDefaults.standard.removeObject(forKey: key)
                    }
                    // The debug fire has its own slot, so `sync` below won't
                    // clear it — Reset has to.
                    UNUserNotificationCenter.current().removePendingNotificationRequests(
                        withIdentifiers: [StreakReminders.debugNotificationId])
                    UNUserNotificationCenter.current().removeDeliveredNotifications(
                        withIdentifiers: [StreakReminders.debugNotificationId])
                    StreakReminderCenter.lastForegroundDecision = nil
                    streakDebugRefresh &+= 1
                    Task {
                        await StreakReminderCenter.shared.sync(context: modelContext)
                        streakDebugStatus = await StreakReminderCenter.shared.debugStatusLine()
                    }
                }
            }
        }
        // `streakDebugRefresh` is read here so mutating it re-evaluates the
        // row — the override lives in UserDefaults, which SwiftUI can't
        // observe on its own.
        .id(streakDebugRefresh)
        .task {
            streakDebugStatus = await StreakReminderCenter.shared.debugStatusLine()
        }
    }

    /// The live summary the panel reports and its buttons act on — override
    /// included, since that is the whole point of the row.
    private var streakSummaryNow: Streaks.Summary {
        Streaks.summary(catches: catches)
    }
    #endif

    #if DEBUG
    /// Debug-only: fabricate a catch at a cycling tier and fire the reveal,
    /// so the catch / reveal / economy can be eyeballed on-device without a
    /// real plane (the synthetic ADS-B source was removed). Non-persisting —
    /// shows the reveal card without writing to the Hangar.
    private func simulateCatch() {
        struct Sim {
            let icao, callsign, model, mfr, op, typecode: String
            let alt, vel, dist: Double
            let origin, dest, originName, destName: String?
        }
        let presets: [Sim] = [
            Sim(icao: "5101c7", callsign: "RCH872", model: "Boeing C-17 Globemaster III",
                mfr: "Boeing", op: "U.S. Air Force", typecode: "C17",
                alt: 8500, vel: 215, dist: 9200, origin: "KSUU", dest: "PHIK",
                originName: "Travis AFB", destName: "Honolulu"),
            Sim(icao: "a4e172", callsign: "N4521C", model: "Cessna 172",
                mfr: "Cessna", op: "Private", typecode: "C172",
                alt: 1100, vel: 52, dist: 3800, origin: nil, dest: nil,
                originName: nil, destName: nil),
            Sim(icao: "a9bc53", callsign: "JBU613", model: "Airbus A220-300",
                mfr: "Airbus", op: "JetBlue", typecode: "BCS3",
                alt: 10800, vel: 232, dist: 14500, origin: "KBOS", dest: "KSFO",
                originName: "Boston Logan", destName: "San Francisco"),
            Sim(icao: "3b7440", callsign: "GEC8160", model: "Boeing 747-400",
                mfr: "Boeing", op: "Lufthansa Cargo", typecode: "B744",
                alt: 11200, vel: 251, dist: 22000, origin: "RJAA", dest: "KSFO",
                originName: "Tokyo Narita", destName: "San Francisco"),
            Sim(icao: "ae0b52", callsign: "DOOM11", model: "Boeing B-52 Stratofortress",
                mfr: "Boeing", op: "U.S. Air Force", typecode: "B52",
                alt: 12200, vel: 244, dist: 31000, origin: "KBAD", dest: nil,
                originName: "Barksdale AFB", destName: nil),
            // Three-line name: the tallest card a real catch has produced (a
            // TestFlight SE tester, 2026-09-06). Previews the reveal's scroll +
            // pinned-CTA behaviour, which a 6.1" phone otherwise never triggers.
            Sim(icao: "a1d5c8", callsign: "N217MH", model: "Bell 206 JetRanger / LongRanger",
                mfr: "Bell", op: "Private", typecode: "B06",
                alt: 600, vel: 33, dist: 600, origin: nil, dest: nil,
                originName: nil, destName: nil),
        ]
        let s = presets[simCatchIndex % presets.count]
        simCatchIndex += 1
        let c = Catch(
            icao24: s.icao, callsign: s.callsign, model: s.model, manufacturer: s.mfr,
            operatorName: s.op, caughtAt: Date(),
            observerLat: 37.8, observerLon: -122.27,  // fabricated — observer coords irrelevant to the reveal
            slantDistanceMeters: s.dist, typecode: s.typecode,
            altitudeMeters: s.alt, velocityMps: s.vel,
            originIcao: s.origin, destIcao: s.dest,
            originName: s.originName, destName: s.destName
        )
        // Route the simulation through the REAL in-card guess seam whenever the
        // preset carries a route and a question builds — the debug button is how
        // the bonus-round pacing gets felt without field-catching. No telemetry,
        // no persistence (isSimulated + transient row). The route-less presets
        // (C172, and the B-52 with a nil destination + uncurated origin) still
        // preview the plain reveal.
        let question = buildGuessQuestion(row: c)
        // Carry the streak so ✦ Catch previews the reveal's streak line too —
        // with the wrench override set, that's the only way to see the line
        // at an arbitrary length without catching for real on N days.
        let streak = Streaks.summary(catches: catches).current
        pendingReveal = PendingReveal(
            plane: cardPlane(from: c, observed: nil),
            entryNumber: Set(catches.map(\.icao24)).count + 1,
            isDuplicate: false,
            guess: question,
            row: question != nil ? c : nil,
            isSimulated: true,
            streakDays: streak >= StreakReminders.minimumStreak ? streak : nil
        )
    }
    #endif

    private func presentReveal(
        newCatches: [Catch],
        duplicates: [String],
        visibleByIcao: [String: ObservedAircraft],
        guess: (question: GuessRoundQuestion, row: Catch)? = nil,
        streakDays: Int? = nil
    ) {
        let uniqueIcaoCount = Set(catches.map(\.icao24)).count
        let totalCount = newCatches.count + duplicates.count

        // Multi path — combine fresh + dups into a single ordered
        // entry list. Dup fetches that fail (icao vanished between
        // the dedup gate and the fetch) are dropped silently rather
        // than dropping the whole reveal.
        if totalCount >= 2 {
            var entries: [MultiCatchReveal.Entry] = []
            // First-of-type per the server's rule: one bonus per typecode the
            // Hangar didn't already hold, even when the run has two of it.
            let heldTypecodes = Set(catches
                .filter { row in !newCatches.contains { $0 === row } }
                .compactMap(\.typecode))
            let firstOfType = MultiCatchReveal.runFirstOfType(
                typecodes: newCatches.map(\.typecode), heldTypecodes: heldTypecodes)
            for (c, isFirst) in zip(newCatches, firstOfType) {
                let observed = visibleByIcao[c.icao24]
                let plane = cardPlane(from: c, observed: observed, firstOfType: isFirst)
                entries.append(.init(plane: plane, isDuplicate: false))
            }
            for dupIcao in duplicates {
                if let existing = fetchExistingCatch(icao: dupIcao) {
                    let observed = visibleByIcao[dupIcao]
                    let plane = cardPlane(from: existing, observed: observed)
                    entries.append(.init(plane: plane, isDuplicate: true))
                }
            }
            if entries.count >= 2 {
                pendingMultiReveal = PendingMultiReveal(
                    entries: entries,
                    lastEntryNumber: uniqueIcaoCount
                )
                return
            }
            // Degenerate: lost enough dup fetches that we're back
            // below 2. Fall through to the single-card paths below.
        }

        if let first = newCatches.first {
            let observed = visibleByIcao[first.icao24]
            let plane = cardPlane(from: first, observed: observed)
            // A bonus round only ever rides a fresh single catch (the scheduler
            // gate guarantees it, so `guess.row` is `first`); it's nil on every
            // other path.
            pendingReveal = PendingReveal(
                plane: plane,
                entryNumber: uniqueIcaoCount,
                isDuplicate: false,
                guess: guess?.question,
                row: guess?.row,
                streakDays: streakDays
            )
            return
        }

        if let dupIcao = duplicates.first,
           let existing = fetchExistingCatch(icao: dupIcao) {
            let observed = visibleByIcao[dupIcao]
            let plane = cardPlane(from: existing, observed: observed)
            pendingReveal = PendingReveal(
                plane: plane,
                entryNumber: uniqueIcaoCount,
                isDuplicate: true,
                streakDays: streakDays
            )
            return
        }

        // Nothing to present (e.g., all icaos somehow vanished from
        // the model store between the dedup check and the fetch). Drop
        // the in-flight latch so the button isn't soft-locked.
        captureInFlight = false
    }

    /// Fetches the most-recent stored `Catch` for the given icao24,
    /// or nil if none. Used by `presentReveal` to synthesize a
    /// `CardPlane` for duplicate entries (both single + multi paths).
    private func fetchExistingCatch(icao: String) -> Catch? {
        let key = icao.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var descriptor = FetchDescriptor<Catch>(
            predicate: #Predicate { $0.icao24 == key },
            sortBy: [SortDescriptor(\.caughtAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    /// Build a presentational `CardPlane` from a stored `Catch`,
    /// borrowing live alt/speed values from `observed` when the
    /// catch is still in view. Used by both the new-catch and
    /// duplicate paths so the reveal renders consistently.
    ///
    /// `firstOfType` overrides the Hangar scan below. The multi-catch path
    /// passes it because the scan can't tell a run's own rows apart (see
    /// `MultiCatchReveal.runFirstOfType`).
    private func cardPlane(from row: Catch, observed: ObservedAircraft?,
                           firstOfType: Bool? = nil) -> CardPlane {
        let canonical = AircraftNaming.canonical(
            typecode: row.typecode,
            manufacturer: row.manufacturer,
            model: row.model
        )
        let distMeters = observed?.slantDistanceMeters ?? row.slantDistanceMeters
        // Route, when the catch captured one (adsb.lol doesn't carry it for
        // every plane). Display codes prefer IATA ("HND") over ICAO ("RJTT")
        // per source — live observation first, then the stored row; names
        // are the optional human-readable airport/city labels.
        let origin = observed.flatMap { $0.aircraft.originIata ?? $0.aircraft.originIcao }
            ?? row.displayOrigin
        let dest = observed.flatMap { $0.aircraft.destIata ?? $0.aircraft.destIcao }
            ?? row.displayDest
        // First-of-type: no *other* Hangar row shares this typecode. Display
        // only — the reveal ledger mirrors what the backend awards.
        // Server first (ServerScore.swift): at the reveal the reply hasn't
        // landed, so these are the phone's own values; a re-render after
        // the reply follows the server.
        let isFirstOfType = row.firstOfTypeShown(local: firstOfType ?? row.typecode.map { tc in
            !catches.contains { $0 !== row && $0.typecode == tc }
        } ?? false)
        // Guess bonus (game-layer PR3; route-only per Noah 2026-07-09): a
        // "25% ROUTE BONUS +N" line only for a CORRECT call (wrong/skipped/
        // no-round → nil kind → no line). The amount derives off the row's
        // tier and its own caughtAt (the fraction era), like firstOfType.
        let guessKind = row.creditedGuessKind
        let guessBonusPoints = row.creditedGuessBonus
        return CardPlane(
            callsign: Callsign.cardIdentifier(callsign: row.callsign, registration: row.registration),
            model: canonical.displayName ?? row.model,
            // Same derivation as CatchDetailView's card: recorded operator,
            // else the callsign-prefix airline, else Private/unknown — so the
            // reveal's identity row matches the Hangar detail's exactly.
            carrier: Airlines.operatorLabel(operatorName: row.operatorName,
                                            callsign: row.callsign),
            rarity: row.resolvedRarity,
            type: row.resolvedType,
            altText: CardPlane.altText(fromMeters: observed?.aircraft.altitudeMeters ?? row.altitudeMeters),
            speedText: CardPlane.speedText(fromMps: observed?.aircraft.velocityMps ?? row.velocityMps),
            distText: CardPlane.distText(fromMeters: distMeters),
            photoURL: row.photoFilename.flatMap { CatchPhotoStore.url(forFilename: $0) },
            photoFocus: row.photoFocus,
            originIcao: origin,
            destIcao: dest,
            originName: observed?.aircraft.originName ?? row.originName,
            destName: observed?.aircraft.destName ?? row.destName,
            isFirstOfType: isFirstOfType,
            guessKind: guessKind,
            guessBonusPoints: guessBonusPoints,
            pressSize: row.scoredPressSize,
            // The row's own flag only, never the live feed: a catch that
            // was not recorded (or not paid) as notable shows no plate.
            notable: row.notableInfo,
            icao24: row.icao24,
            serverPoints: row.syncedServerPoints,
            caughtAt: row.caughtAt,
            multiCatchConfirmed: row.multiCatchConfirmed,
            registration: row.registration,
            placeName: row.placeName
        )
    }

    /// Tap-time `CardPlane` for the early reveal SHELL — built from the live
    /// observation plus whatever metadata is already cached, BEFORE any row
    /// exists (CardPlane's documented pre-persistence path). Mirrors
    /// `cardPlane(from:observed:)` field-for-field where the data exists at
    /// tap time; photo and guess fields start empty, and the loader swaps in
    /// the full row-built snapshot when the pipeline finishes.
    ///
    /// The ROUTE is deliberately withheld (nil) even when the feed carries it:
    /// whether this catch gets a route BONUS ROUND isn't known until the
    /// pipeline finishes (scheduler + suspect verdict need the recorded row),
    /// and a shell that shows the real route first LEAKS THE ANSWER — the
    /// route flashed, then the masked "Where's it headed?" prompt overtook it
    /// (Noah's field report, 2026-08-25). The card's DIST fallback fills the
    /// slot instead; at pipeline end the loader swaps in plane + row + guess
    /// in one MainActor pass, so the slot resolves atomically to either the
    /// real route or the masked prompt — never one then the other.
    ///
    /// `firstOfType` / `pressSize` are the multi-catch shell's overrides: a
    /// run of two planes of a new type pays first-of-type once, and each
    /// fresh plane of the run shows its multi-catch bonus from the start.
    private func shellCardPlane(
        observed: ObservedAircraft, metadata: AircraftMetadata?,
        firstOfType: Bool? = nil, pressSize: Int = 1
    ) -> CardPlane {
        let aircraft = observed.aircraft
        let typecode = Catch.preferredAirframeField(
            feed: aircraft.typecode, metadata: metadata?.typecode
        )
        let canonical = AircraftNaming.canonical(
            typecode: typecode,
            manufacturer: metadata?.manufacturerName,
            model: metadata?.model
        )
        // Same derivations as `Catch.resolvedRarity` / `resolvedType`:
        // typecode is authoritative; no typecode → conservative `.common`
        // plus the string classifier for the type bucket. The one exception
        // is by airframe or callsign (`AircraftNaming.legendaryAirframes` and
        // `legendaryCallsigns`: Air Force One and Two).
        let rarity = AircraftNaming.rarity(
            forTypecode: typecode, icao24: aircraft.icao24, callsign: aircraft.callsign
        ) ?? .common
        let type = AircraftNaming.aircraftType(forTypecode: typecode)
            ?? AircraftClassifier.classify(
                manufacturer: metadata?.manufacturerName,
                model: metadata?.model,
                operatorName: metadata?.operatorName
            ).type
        // No row exists yet, so unlike `cardPlane(from:)` there's nothing to
        // exclude from the scan: first-of-type ⇔ no existing row shares the
        // typecode.
        let isFirstOfType = firstOfType ?? typecode.map { tc in
            !catches.contains { $0.typecode == tc }
        } ?? false
        return CardPlane(
            callsign: Callsign.cardIdentifier(
                callsign: aircraft.callsign,
                registration: aircraft.registration ?? metadata?.registration),
            model: canonical.displayName ?? metadata?.model,
            carrier: Airlines.operatorLabel(
                operatorName: metadata?.operatorName
                    ?? Airlines.name(forCallsign: aircraft.callsign),
                callsign: aircraft.callsign
            ),
            rarity: rarity,
            type: type,
            altText: CardPlane.altText(fromMeters: aircraft.altitudeMeters),
            speedText: CardPlane.speedText(fromMps: aircraft.velocityMps),
            distText: CardPlane.distText(fromMeters: observed.slantDistanceMeters),
            isFirstOfType: isFirstOfType,
            pressSize: pressSize,
            notable: aircraft.notable,
            icao24: aircraft.icao24,
            registration: aircraft.registration ?? metadata?.registration
        )
    }

    /// EARLY SHELL for a multi-catch (2026-11-13, Noah's field report: "a
    /// TON of lag"). A press of several planes used to wait for the shutter,
    /// one detector search per plane and one photo compose per plane before
    /// anything appeared (about 1.2 s at the median on Release builds, several
    /// seconds on a Debug build). Now the run presents at the tap, like the
    /// single reveal's shell: each fresh plane starts from tap-time feed data
    /// behind its own `RevealLoader`, and the pipeline fills the loaders when
    /// it finishes. Already-caught planes are complete from the start.
    ///
    /// Returns the loaders keyed by icao24, or empty when the shell could not
    /// be built for every plane (one fell out of the observed set, or an
    /// existing row could not be read); the caller then keeps the settled
    /// flow, which builds the reveal from finished rows.
    ///
    /// The duplicate verdict is taken at the tap; the pipeline re-checks it
    /// at save time. They can only differ across a local midnight, and then
    /// the page shows the tap-time verdict while the Hangar holds the truth.
    private func presentMultiShell(
        icaos: [String],
        visibleByIcao: [String: ObservedAircraft],
        tapAt: Date
    ) -> [String: RevealLoader] {
        let day = Streaks.dayKey(for: tapAt)
        var fresh: [(icao: String, observed: ObservedAircraft, metadata: AircraftMetadata?)] = []
        var dupPlanes: [CardPlane] = []
        for icao in icaos {
            guard let observed = visibleByIcao[icao] else { return [:] }
            if Catch.isDuplicate(icao24: icao, callsign: observed.aircraft.callsign,
                                 on: day, in: modelContext) {
                guard let existing = fetchExistingCatch(icao: icao) else { return [:] }
                dupPlanes.append(cardPlane(from: existing, observed: observed))
            } else {
                fresh.append((icao, observed, cachedMetadata(for: icao)))
            }
        }
        // First-of-type as the server pays it: once per typecode the Hangar
        // doesn't hold, even with two of it in the run.
        let firstFlags = MultiCatchReveal.runFirstOfType(
            typecodes: fresh.map {
                Catch.preferredAirframeField(feed: $0.observed.aircraft.typecode,
                                             metadata: $0.metadata?.typecode)
            },
            heldTypecodes: Set(catches.compactMap(\.typecode)))
        var loaders: [String: RevealLoader] = [:]
        var entries: [MultiCatchReveal.Entry] = []
        for (plane, isFirst) in zip(fresh, firstFlags) {
            let shell = shellCardPlane(observed: plane.observed, metadata: plane.metadata,
                                       firstOfType: isFirst, pressSize: fresh.count)
            let loader = RevealLoader(plane: shell)
            loaders[plane.icao] = loader
            entries.append(.init(plane: shell, isDuplicate: false, loader: loader))
        }
        entries.append(contentsOf: dupPlanes.map { .init(plane: $0, isDuplicate: true) })
        guard entries.count >= 2, !loaders.isEmpty else { return [:] }

        let newAirframes = fresh.filter {
            !Catch.airframeCaught(icao24: $0.icao, in: modelContext)
        }.count
        pendingMultiReveal = PendingMultiReveal(
            entries: entries,
            lastEntryNumber: Set(catches.map(\.icao24)).count + newAirframes
        )
        // The viewfinder's latest frame fills every fresh page's photo slot
        // until its composed photo lands (see the single shell above).
        let waiting = Array(loaders.values)
        Task.detached(priority: .userInitiated) { [visualConfirm] in
            guard let frame = visualConfirm.latestFrameImage() else { return }
            await MainActor.run { for loader in waiting { loader.provisionalPhoto = frame } }
        }
        return loaders
    }

    /// Hand the finished rows of a multi-catch to the shell that has been up
    /// since the tap. One swap per plane keeps photo, route, first-of-type
    /// and the multi-catch bonus consistent, as `presentReveal` builds them.
    private func fillMultiShell(_ loaders: [String: RevealLoader],
                                newCatches: [Catch],
                                visibleByIcao: [String: ObservedAircraft]) {
        let heldTypecodes = Set(catches
            .filter { row in !newCatches.contains { $0 === row } }
            .compactMap(\.typecode))
        let firstOfType = MultiCatchReveal.runFirstOfType(
            typecodes: newCatches.map(\.typecode), heldTypecodes: heldTypecodes)
        for (row, isFirst) in zip(newCatches, firstOfType) {
            guard let loader = loaders[row.icao24] else { continue }
            loader.plane = cardPlane(from: row, observed: visibleByIcao[row.icao24],
                                     firstOfType: isFirst)
            loader.row = row
        }
    }

    /// Metadata already on hand at tap time — legacy's pinned snapshot,
    /// else the ambient prefetch cache, which covers every labeled plane.
    /// Never the network: the shell can't wait, and the pipeline's own
    /// `adsb.metadata(for:)` fallback fills the row (and thus the loader's
    /// final snapshot) later.
    private func cachedMetadata(for icao: String) -> AircraftMetadata? {
        if let locked = lockedMetadata, icao == lockOn.state.targetIcao24 {
            return locked
        }
        return ambientMetadata[icao] ?? nil
    }

    /// Big central capture button. A single circle that is always
    /// present; multi-mode adds a small magenta `×N` badge in the
    /// top-right corner.
    private func captureButton(
        mode: CaptureMode,
        screenSize: CGSize,
        positions: [String: CGPoint]
    ) -> some View {
        let isMulti: Bool = {
            if case .multi = mode { return true }
            return false
        }()
        let count: Int = {
            if case .multi(let icaos) = mode { return icaos.count }
            return 0
        }()
        let isEnabled: Bool = {
            if case .disabled = mode { return false }
            return true
        }()

        return Button {
            guard isEnabled else { return }
            performCatch(mode: mode, screenSize: screenSize, positions: positions)
        } label: {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    // Disabled is styled on its own rather than dimming the
                    // whole button to 40%: a thin grey ring and a grey but
                    // legible CATCH. Cyan is kept for when a press would
                    // actually catch something.
                    Circle()
                        .fill(Brand.Color.bgPrimary.opacity(0.7))
                        .frame(width: 72, height: 72)
                    Circle()
                        .strokeBorder(isEnabled ? Brand.Color.cyan : Brand.Color.textTertiary,
                                      lineWidth: isEnabled ? 2.5 : 1.5)
                        .frame(width: 72, height: 72)
                    Circle()
                        .fill(Brand.Color.cyan.opacity(isEnabled ? 0.15 : 0))
                        .frame(width: 60, height: 60)
                    // Capturing state: `captureInFlight` was previously a
                    // pure re-entry latch that nothing rendered — now the
                    // button owns it visually. Mostly visible on the multi
                    // path (the single path's reveal shell covers it fast).
                    if captureInFlight {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Brand.Color.cyan)
                    } else {
                        Text("CATCH")
                            .font(Brand.Font.mono(size: 10, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(isEnabled ? Brand.Color.cyan : Brand.Color.textTertiary)
                    }
                }
                if isMulti {
                    Text("×\(count)")
                        .font(Brand.Font.mono(size: 9, weight: .bold))
                        .foregroundStyle(Brand.Color.bgPrimary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Brand.Color.alertAdvisory, in: .capsule)
                        .overlay(
                            Capsule()
                                .strokeBorder(Brand.Color.bgPrimary,
                                              lineWidth: 2)
                        )
                        .offset(x: 4, y: -4)
                }
            }
            .animation(.easeInOut(duration: 0.15), value: isEnabled)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(captureA11y(mode: mode))
    }

    private func captureA11y(mode: CaptureMode) -> String {
        switch mode {
        case .disabled:         return "Catch (no planes in view)"
        case .single(let icao):
            // Spoken by callsign, then registration: the ICAO hex means
            // nothing read aloud.
            let plane = adsb.observed.first { $0.aircraft.icao24 == icao }?.aircraft
            let name = [plane?.callsign, plane?.registration]
                .compactMap { $0 }.first { !$0.isEmpty }
            return "Catch \(name ?? "plane")"
        case .multi(let icaos): return "Catch \(icaos.count) planes"
        }
    }

    /// Hangar button in the bottom bar. Square-ish 56×56 chip with
    /// the count badge — matches the design canvas `BottomControls`.
    private var bottomHangarButton: some View {
        Button {
            primarySheet = .hangar
        } label: {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: Brand.Radius.card)
                    .fill(Brand.Color.bgPrimary.opacity(0.7))
                    .overlay(
                        RoundedRectangle(cornerRadius: Brand.Radius.card)
                            .strokeBorder(Brand.Color.textPrimary.opacity(0.08),
                                          lineWidth: 1)
                    )
                    .frame(width: 56, height: 56)
                HangarGlyph(
                    lineWidth: 2,
                    tint: Brand.Color.textPrimary.opacity(0.9)
                )
                .frame(width: 26, height: 26)
                .frame(width: 56, height: 56)
                if hangarPlaneCount > 0 {
                    Text("\(hangarPlaneCount)")
                        .font(Brand.Font.mono(size: 10, weight: .bold))
                        .foregroundStyle(Brand.Color.bgPrimary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Brand.Color.alertNormal, in: .capsule)
                        .offset(x: 4, y: -4)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "Open hangar (\(CountCopy.phrase(hangarPlaneCount, singular: "catch", plural: "catches")))"
        )
    }

    /// Leaderboard button in the bottom bar (was the Profile button until
    /// the 2026-09-15 navigation change). Mirrors the hangar button's
    /// visual weight so the two flank the capture button evenly. The
    /// glyph is the same `list.number` the Profile's Leaders tile uses, so
    /// the two entry points read as one destination.
    ///
    /// Carries the Challenges discovery dot until the hub is first opened
    /// (Noah, 2026-09-30). That overrides the spec's "no dots on the AR
    /// bottom bar" for discovery only: live counts stay off the catch
    /// screen, so the bar goes quiet once Challenges has been seen.
    private var bottomLeadersButton: some View {
        let showsDot = challenges?.showsBarDiscoveryDot ?? false
        return Button {
            primarySheet = .leaders
        } label: {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: Brand.Radius.card)
                    .fill(Brand.Color.bgPrimary.opacity(0.7))
                    .overlay(
                        RoundedRectangle(cornerRadius: Brand.Radius.card)
                            .strokeBorder(Brand.Color.textPrimary.opacity(0.08),
                                          lineWidth: 1)
                    )
                    .frame(width: 56, height: 56)
                Image(systemName: "list.number")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Brand.Color.textPrimary.opacity(0.9))
                    .frame(width: 56, height: 56)
                if showsDot {
                    ChallengeDiscoveryDot(diameter: 11, ring: 2)
                        .offset(x: 3, y: -3)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open leaderboard")
        .accessibilityValue(showsDot ? "Challenges, new" : "")
    }

    /// Account button, top right of the AR view — opens the Profile sheet
    /// (identity, points and rank, streak, Map, Rarity guide, Settings,
    /// Share). A 44 pt circle rather than the bar's 56 pt square: it is
    /// secondary chrome up where the compass banner and toasts live, so it
    /// takes the smaller footprint that still meets the HIG hit target.
    /// Same fill + hairline as the bar chips so the three controls read as
    /// one family.
    private var accountButton: some View {
        Button {
            primarySheet = .profile
        } label: {
            ZStack {
                Circle()
                    .fill(Brand.Color.bgPrimary.opacity(0.7))
                    .overlay(
                        Circle().strokeBorder(Brand.Color.textPrimary.opacity(0.08),
                                              lineWidth: 1)
                    )
                    .frame(width: TopStripLayout.controlDiameter,
                           height: TopStripLayout.controlDiameter)
                Image(systemName: "person.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Brand.Color.textPrimary.opacity(0.9))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open profile")
    }

    // MARK: - Empty-sky state

    /// The low status pill's one slot: the empty-sky / error pill when
    /// nothing is in view or the feed is erroring, else the first-catch
    /// steering pill when it applies, else nothing. Pulled out of the 30 Hz
    /// body so the branch adds no expression weight there.
    @ViewBuilder
    private func hudStatusOverlay(
        visible: [ObservedAircraft],
        headingDeg: Double,
        cameraElevationDeg: Double,
        rollDeg: Double,
        hfovDeg: Double,
        vfovDeg: Double
    ) -> some View {
        if visible.isEmpty || adsb.lastError != nil {
            // Grounded planes are excluded from the "N NEARBY" count:
            // they're not below-horizon or too-far traffic, they're parked.
            // count(where:) tallies without allocating the intermediate
            // filtered array (hot path, every empty-sky frame).
            emptySkyOverlay(rawCount: adsb.observed.count(where: { !$0.grounded }))
        } else if let hint = steeringHint(
            visible: visible,
            headingDeg: headingDeg,
            cameraElevationDeg: cameraElevationDeg,
            rollDeg: rollDeg,
            hfovDeg: hfovDeg,
            vfovDeg: vfovDeg
        ) {
            statusPillOverlay(
                HUDStatusPill(
                    text: SteeringPill.text(hint, unit: UnitPreferences.shared.distance),
                    tint: Brand.Color.cyan,
                    pulsing: true,
                    glyph: SteeringPill.glyph(hint)
                )
            )
        }
    }

    /// The steering decision for the current pose. Shared by the render
    /// (`hudStatusOverlay`) and the 1 Hz telemetry tick, so the event
    /// reports what the pill actually showed. The eligibility check runs
    /// first and is two reads, so veterans pay nothing per frame.
    private func steeringHint(
        visible: [ObservedAircraft],
        headingDeg: Double,
        cameraElevationDeg: Double,
        rollDeg: Double,
        hfovDeg: Double,
        vfovDeg: Double
    ) -> SteeringHint? {
        guard steeringEligible else { return nil }
        return SteeringPill.hint(
            eligible: true,
            hasFeedError: adsb.lastError != nil || adsb.lastErrorUserMessage != nil,
            compassReliable: SteeringPill.isCompassReliable(
                headingDeg: location.heading,
                headingAccuracyDeg: location.headingAccuracy,
                cautionLatched: showCompassWarning
            ),
            candidates: visible.map {
                SteeringTarget(
                    icao24: $0.aircraft.icao24,
                    bearingDeg: $0.bearingDeg,
                    elevationDeg: $0.elevationDeg,
                    slantDistanceMeters: $0.slantDistanceMeters
                )
            },
            currentTargetIcao24: steeringTargetIcao,
            headingDeg: headingDeg,
            cameraElevationDeg: cameraElevationDeg,
            rollDeg: rollDeg,
            hfovDeg: hfovDeg,
            vfovDeg: vfovDeg
        )
    }

    /// The ONE steering eligibility funnel, read by both the render and the
    /// 1 Hz tick: zero catches and not retired, or the DEBUG wrench override.
    private var steeringEligible: Bool {
        SteeringPill.isEligible(
            catchCount: catches.count, retired: steeringRetired, debugForced: steeringDebugForced
        )
    }

    /// The wrench override's value; always false in release builds.
    private var steeringDebugForced: Bool {
        #if DEBUG
        steeringDebugForce
        #else
        false
        #endif
    }

    /// `steering_pill_shown` (once per session) and the hysteresis target,
    /// from the 1 Hz `.task` loop in `body` (never from the render pass).
    private func steeringPillTick() {
        guard steeringEligible, let heading = location.heading else {
            if steeringTargetIcao != nil { steeringTargetIcao = nil }
            return
        }
        let hint = steeringHint(
            visible: interactiveVisible(adsb.observed),
            headingDeg: heading,
            cameraElevationDeg: motion.cameraElevationDeg,
            rollDeg: Geo.rollDeg(
                gravityX: motion.gravityX, gravityY: motion.gravityY, gravityZ: motion.gravityZ
            ),
            hfovDeg: Self.baseHfovDeg / zoom,
            vfovDeg: Self.baseVfovDeg / zoom
        )
        if steeringTargetIcao != hint?.icao24 { steeringTargetIcao = hint?.icao24 }
        // A wrench-forced pill is a debug lie, so it never reaches telemetry
        // (and with `steeringShownAt` left nil, no caught event either).
        guard let hint, steeringShownAt == nil, activationFunnelCanCount,
              !steeringDebugForced else { return }
        steeringShownAt = Date()
        SteeringPill.fireShown(hint, headingAccuracyDeg: location.headingAccuracy)
    }

    /// Overlay shown when no aircraft are above the horizon + within
    /// the visibility cap. Restraint-first per the field feedback
    /// (the chat-canvas "scanning screen" with radar pings was
    /// noisy): faint center reticle + a status pill anchored well
    /// below screen center so it doesn't fight the compass / zoom
    /// pills up top.
    ///
    /// `rawCount` is the count of bbox-level aircraft (pre-visibility
    /// filter). When > 0 we can tell the user "no planes in view ·
    /// N nearby" so they understand traffic IS there, just below
    /// the horizon or past 30 km.
    private func emptySkyOverlay(rawCount: Int) -> some View {
        // The pill renders the ErrorCopy-mapped message ("NO INTERNET —
        // RETRYING" / "WEAK CONNECTION — RETRYING" / "TAILSPOT
        // UNREACHABLE — RETRYING"), never the raw
        // transport string — that stays in `lastError` for the debug
        // aircraft list and logs (error-copy pass, 2026-08-14).
        let lastErr = adsb.lastErrorUserMessage
        let neverFetched = adsb.lastFetched == nil && lastErr == nil
        let pillText: String = {
            if let lastErr { return lastErr.uppercased() }
            if neverFetched { return "SCANNING SKY…" }
            // Polls failing inside the cold-start grace with only stale
            // data (back from background): say so, rather than a stale
            // "N NEARBY" count or an error that may clear in seconds.
            if adsb.isReconnecting { return "RECONNECTING…" }
            if rawCount > 0 {
                return "NO PLANES IN VIEW · \(rawCount) NEARBY"
            }
            return "NO PLANES NEARBY"
        }()
        // Errors (transport, backend down) → amber caution; the neutral
        // scanning / empty states use the textSecondary tint.
        let pillTint: Color = lastErr != nil
            ? Brand.Color.alertCaution
            : Brand.Color.textSecondary
        return statusPillOverlay(
            HUDStatusPill(text: pillText, tint: pillTint, pulsing: lastErr == nil)
        )
    }

    /// Places a status pill low and centred over the AR view.
    private func statusPillOverlay(_ pill: HUDStatusPill) -> some View {
        GeometryReader { geo in
            ZStack {
                // No centered reticle box here by design: the camera
                // opens clean and a reticle only appears once a plane
                // is in view (the per-plane brackets in `PlaneLabel`).
                // Only the low status pill remains so the user still
                // knows whether we're scanning / out of range / errored.
                //
                // `maxWidth: .infinity` is load-bearing: it makes this
                // VStack fill the GeometryReader's width so the pill
                // centers horizontally. (GeometryReader pins content to
                // .topLeading, so without it the pill jams against the
                // left edge.) The pill used to rely on a sibling
                // `emptyReticle.position(...)` to stretch the ZStack —
                // removing that reticle (#62) silently un-centered the
                // pill. Declaring our own width stops that recurring.
                VStack {
                    Spacer()
                    pill
                        // 16 pt gutter so a wrapped pill (accessibility
                        // type sizes) never runs edge to edge.
                        .padding(.horizontal, 16)
                        .padding(.bottom, geo.size.height * 0.18)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Top: sensor readout

    private var sensorReadout: some View {
        VStack(alignment: .leading, spacing: 8) {

            // SOURCE section — the feed's poll age / error line. (The
            // provider label went in the 2026-09-05 declutter: there has
            // been exactly one source since the 2026-06-21 cutover.)
            Text("SOURCE")
                .font(Brand.Font.mono(size: 10))
                .foregroundStyle(Brand.Color.textTertiary)
            Text(formatADSBStatus())
                .font(Brand.Font.mono(size: 12))
                .foregroundStyle(Brand.Color.textPrimary)

            // SENSORS section
            Text("SENSORS")
                .font(Brand.Font.mono(size: 10))
                .foregroundStyle(Brand.Color.textTertiary)
                .padding(.top, 8)
            Group {
                Text(formatLocation())
                Text(formatHeading())
                    .foregroundStyle(isHeadingAccuracyBad ? Brand.Color.alertCaution : Brand.Color.textPrimary)
                // Own 10 Hz tick: MotionManager no longer publishes, so this
                // debug line would otherwise freeze while the heading holds.
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    Text(formatCameraElevation())
                }
                if !cameraAuthorized {
                    Text("camera: not authorized")
                }
            }
            .font(Brand.Font.mono(size: 12))
            .foregroundStyle(Brand.Color.textPrimary)
            // One readout per line, always: shrink a hair rather than wrap.
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

    /// The wrench panel (rebuilt 2026-11-15, Noah: "basically unusable").
    /// It had grown past the screen: the switches ran under the capture
    /// button, the action buttons sat on top of the bottom bar and the
    /// steering pill, and the streak buttons truncated to "S…". Now it is
    /// ONE scrolling card that ends above the capture button, nearly opaque
    /// so it reads over a bright camera frame, with every control inside it
    /// under a plain section title.
    private var debugPanel: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                // Readouts first, inset on the right so the account and
                // wrench buttons (which float above the panel) cover nothing.
                sensorReadout
                    .padding(.trailing, TopStripLayout.controlDiameter + 8)
                // Buttons before switches: they are short, and the
                // switch descriptions fill a screen on their own.
                debugSection("ACTIONS") {
                    VStack(alignment: .leading, spacing: 8) {
                        recordingRow
                            .font(Brand.Font.mono(size: 12))
                            .foregroundStyle(Brand.Color.textPrimary)
                        #if DEBUG
                        debugActionGrid {
                            debugAction("Fake a catch") { simulateCatch() }
                            debugAction("Reset rating prompt") {
                                ReviewPrompter.shared.debugClearStamp()
                            }
                            // The card's new-user peek (CardFlipTease) runs
                            // again on the next cards.
                            debugAction("Reset card peek") { CardFlipTeaseStore.debugReset() }
                            // The post-reveal "Almost there" card, without
                            // needing a catch that lands two short.
                            debugAction("Show almost-there card") {
                                unlockCenter.debugShowSampleNearMiss()
                            }
                        }
                        #endif
                    }
                }
                #if DEBUG
                debugSection("STREAK") { streakDebugRow }
                debugSection("CARDS VS LEADERBOARD") { CardPointsSyncRow() }
                #endif
                debugSection("SWITCHES") {
                    VStack(alignment: .leading, spacing: 10) {
                        localGateRow
                        detectorGateRow
                        liveTrackingRow
                        #if DEBUG
                        catchModeRow
                        steeringDebugRow
                        notableDebugRow
                        tripodRow
                        #endif
                    }
                    .font(Brand.Font.mono(size: 12))
                    .foregroundStyle(Brand.Color.textPrimary)
                }
                aircraftList
            }
            .padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Brand.Color.bgPrimary.opacity(0.93), in: .rect(cornerRadius: Brand.Radius.card))
        .overlay(
            RoundedRectangle(cornerRadius: Brand.Radius.card)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
        .clipShape(.rect(cornerRadius: Brand.Radius.card))
        .padding(.horizontal, 8)
        .padding(.top, 4)
        // Ends above the capture button and the bottom bar, which stay
        // usable while the panel is open.
        .padding(.bottom, Self.debugPanelBottomInset)
    }

    /// Space the panel leaves at the bottom of the safe area: the 72 pt
    /// capture button, its inset, and a gap.
    static let debugPanelBottomInset: CGFloat = 100

    /// A titled group in the wrench panel.
    private func debugSection<Content: View>(
        _ title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Brand.Font.mono(size: 10, weight: .bold))
                .foregroundStyle(Brand.Color.textTertiary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Two equal columns of full-width buttons: every label is whole, and
    /// every button is a comfortable target.
    private func debugActionGrid<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())],
                  spacing: 8, content: content)
            .font(Brand.Font.mono(size: 11, weight: .bold))
            .buttonStyle(.bordered)
            .tint(Brand.Color.cyan)
    }

    /// One wrench-panel button, filling its grid column.
    private func debugAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 28)
        }
    }

    // MARK: - Bottom: nearby-aircraft list

    private var aircraftList: some View {
        // Same predicate as the AR layer: above horizon + within
        // maxVisibleDistanceMeters. Keeps the bottom panel honest with
        // what's on-screen instead of dumping the full 50 km bbox.
        let visible = adsb.observed.filter(\.isLikelyVisibleToObserver)
        return VStack(alignment: .leading, spacing: 0) {
            // Tappable header — always visible, shows live count
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showAircraftList.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text("NEARBY AIRCRAFT (\(visible.count))")
                        .font(Brand.Font.mono(size: 10))
                        .foregroundStyle(Brand.Color.textTertiary)
                    Spacer()
                    Image(systemName: showAircraftList ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Brand.Color.textTertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if showAircraftList {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(visible) { obs in
                            aircraftRow(obs)
                        }
                        if visible.isEmpty {
                            Text(emptyListMessage)
                                .font(Brand.Font.mono(size: 12))
                                .foregroundStyle(Brand.Color.textPrimary.opacity(0.7))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .frame(maxHeight: 320)
            }
        }
        .background(Brand.Color.bgPrimary.opacity(0.7))
    }

    private func aircraftRow(_ obs: ObservedAircraft) -> some View {
        let cs = obs.aircraft.callsign ?? obs.aircraft.icao24
        let altKm = obs.aircraft.altitudeMeters / 1000
        let distUnit = UnitPreferences.shared.distance
        let dist = distUnit.value(meters: obs.slantDistanceMeters)

        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(cs)
                .frame(width: 70, alignment: .leading)
                .bold()
            Text(String(format: "brg %5.1f°", obs.bearingDeg))
                .frame(width: 86, alignment: .leading)
            Text(String(format: "el %+5.1f°", obs.elevationDeg))
                .frame(width: 76, alignment: .leading)
            Text(String(format: "%4.1f%@", dist, distUnit.symbol))
                .frame(width: 60, alignment: .leading)
            // Flight-level shorthand in feet mode; whole meters otherwise.
            Text(UnitPreferences.shared.altitude == .feet
                 ? String(format: "FL%03.0f", altKm * 32.8)
                 : String(format: "%5.0fm", obs.aircraft.altitudeMeters))
                .foregroundStyle(Brand.Color.textPrimary.opacity(0.7))
        }
        .font(Brand.Font.mono(size: 11))
        .foregroundStyle(Brand.Color.textPrimary)
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
    }

    // MARK: - Permission

    /// True after an explicit location denial. `.notDetermined` is NOT
    /// denied — the prompt may still be pending from onboarding.
    private var locationDenied: Bool {
        location.authorizationStatus == .denied
            || location.authorizationStatus == .restricted
    }

    private var permissionRecoveryOverlay: some View {
        PermissionRecoveryCard(cameraDenied: cameraDenied, locationDenied: locationDenied)
    }

    private func requestCameraPermission() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraAuthorized = true
        case .notDetermined:
            cameraAuthorized = await AVCaptureDevice.requestAccess(for: .video)
            cameraDenied = !cameraAuthorized
        case .denied, .restricted:
            cameraAuthorized = false
            // An explicit prior "don't allow" — unlike notDetermined, only
            // the Settings app can undo it, so the recovery overlay shows
            // an Open Settings path instead of a silent black screen.
            cameraDenied = true
        @unknown default:
            cameraAuthorized = false
        }
    }

    // MARK: - Formatting

    private func formatLocation() -> String {
        guard let lat = location.latitude, let lon = location.longitude else {
            return "GPS:     waiting…"
        }
        let alt = location.altitude ?? 0
        let acc = location.horizontalAccuracy ?? -1
        return String(format: "GPS:     %.5f°, %.5f° alt %.0fm ±%.0fm", lat, lon, alt, acc)
    }

    private func formatHeading() -> String {
        guard let h = location.heading else { return "Heading: waiting…" }
        let acc = location.headingAccuracy ?? -1
        return String(format: "Heading: %6.1f°  ±%.1f°", h, acc)
    }

    /// Reflects the latched compass-warning state — true only after
    /// `compassBadDebounce` seconds of continuously-bad heading
    /// accuracy. See `updateCompassWarning(accuracy:)`. Kept as a
    /// property so the few call sites that read it (badge, debug
    /// heading row) stay simple.
    private var isHeadingAccuracyBad: Bool { showCompassWarning }

    /// State machine driving the compass warning. Called from
    /// `.onChange(of:location.headingAccuracy)`:
    /// - Accuracy crosses `compassBadThreshold` → start a debounce
    ///   task; if it stays bad for `compassBadDebounce` seconds, flip
    ///   the badge on.
    /// - Accuracy crosses `compassGoodThreshold` (hysteresis floor) →
    ///   cancel any pending debounce and flip the badge off.
    /// - Anything in between keeps the current state.
    private func updateCompassWarning(accuracy: Double) {
        let bad = accuracy > Self.compassBadThreshold
        let good = accuracy >= 0 && accuracy < Self.compassGoodThreshold

        if showCompassWarning {
            if good {
                showCompassWarning = false
                compassDebounceTask?.cancel()
                compassDebounceTask = nil
            }
            return
        }

        if bad {
            // Already arming — let the existing task keep counting.
            if compassDebounceTask != nil { return }
            compassDebounceTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.compassBadDebounce))
                guard !Task.isCancelled else { return }
                let acc = location.headingAccuracy ?? -1
                if acc > Self.compassBadThreshold {
                    showCompassWarning = true
                    // Activation funnel: how often the compass is bad enough
                    // to warn — the suspected silent killer of "label points
                    // the wrong way" first sessions.
                    ActivationTelemetry.fireCompassCautionShown(headingAccuracyDeg: acc)
                }
                compassDebounceTask = nil
            }
        } else {
            // Accuracy improved (or went unknown) before the streak
            // completed — reset the debounce.
            compassDebounceTask?.cancel()
            compassDebounceTask = nil
        }
    }

    /// Camera elevation above the horizon — the gravity-derived angle
    /// fed into projection math. Negative = camera below horizon.
    private func formatCameraElevation() -> String {
        let camElDeg = motion.cameraElevationDeg
        return String(format: "Cam-el:  %+.1f°", camElDeg)
    }

    /// Empty-state message for the bottom list. Surfaces the actual
    /// reason — error, no fix yet, or just no traffic — instead of the
    /// blanket "Waiting for first fetch…" which used to stick around
    /// even after a failure.
    private var emptyListMessage: String {
        if let err = adsb.lastError { return err }
        if adsb.lastFetched == nil  { return "Waiting for first fetch…" }
        return "No aircraft nearby."
    }

    private func formatADSBStatus() -> String {
        if let t = adsb.lastFetched {
            let secs = Int(Date().timeIntervalSince(t))
            return String(format: "ADSB:    %d aircraft, %ds ago", adsb.observed.count, secs)
        }
        return "ADSB:    fetching…"
    }

    #if DEBUG
    /// Wrench row: lets Noah see the first-catch steering pill on a phone
    /// with a real Hangar. Applied at `steeringEligible`, kept out of
    /// telemetry by `steeringPillTick`.
    #if DEBUG
    private var tripodRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            debugFlagRow(
                title: "Tripod recording",
                detail: "On: the phone stays awake and, every 3 seconds, logs every plane the camera can see and where the app thinks each plane is. Keep the phone still on a tripod, plugged in. Off: nothing extra is recorded.",
                isOn: Binding(
                    get: { tripod.isRunning },
                    set: { on in
                        if on {
                            tripod.start(pipeline: visualConfirm) { tripodSnapshot() }
                        } else {
                            tripod.stop()
                        }
                    }
                )
            )
            if tripod.isRunning {
                Text("\(tripod.frameCount) frames, \(tripod.detectionCount) planes seen")
                    .font(Brand.Font.mono(size: 10))
                    .foregroundStyle(Brand.Color.cyan)
            }
        }
    }

    /// The pose and every plane in front of the camera, for one tripod
    /// frame. Nil until there is a heading and a laid-out screen.
    private func tripodSnapshot() -> TripodCapture.Snapshot? {
        guard let heading = location.heading, arScreenSize != .zero else { return nil }
        let now = Date()
        let pose = AimSample.Pose(
            headingDeg: heading, headingAccuracyDeg: location.headingAccuracy,
            cameraElevationDeg: motion.cameraElevationDeg,
            rollDeg: Geo.rollDeg(
                gravityX: motion.gravityX, gravityY: motion.gravityY, gravityZ: motion.gravityZ
            ),
            zoom: Double(zoom)
        )
        let basis = Geo.cameraBasis(
            headingDeg: pose.headingDeg, cameraElevationDeg: pose.cameraElevationDeg,
            rollDeg: pose.rollDeg
        )
        var planes: [AimSample.Plane] = []
        for obs in adsb.observed {
            // The front hemisphere, not just the frame: the compass can be
            // tens of degrees off, and the scorer needs the real plane.
            let v = Geo.cameraFrameVector(
                targetBearingDeg: obs.bearingDeg, targetElevationDeg: obs.elevationDeg, basis: basis
            )
            // Airborne and above the horizon only: nothing else can be in
            // the picture, and a dense sky is a lot of lines per hour.
            if v.z > 0, !obs.grounded, obs.elevationDeg > 0 {
                planes.append(AimSample.Plane(obs, now: now))
            }
        }
        return TripodCapture.Snapshot(
            pose: pose,
            view: .init(
                screenWidth: Double(arScreenSize.width), screenHeight: Double(arScreenSize.height),
                baseHfovDeg: Self.baseHfovDeg, baseVfovDeg: Self.baseVfovDeg
            ),
            planes: planes
        )
    }
    #endif

    private var steeringDebugRow: some View {
        debugFlagRow(
            title: "Act like a first-timer",
            detail: "On: the camera treats this phone as if it had never caught a plane, so the \"turn left / behind you\" pill shows. Off: normal behavior, where the pill only shows for someone with no catches yet.",
            isOn: $steeringDebugForce
        )
    }

    /// Wrench row: see notable planes without waiting for a real one.
    /// Turning it off removes the test star from every catch made with it.
    private var notableDebugRow: some View {
        debugFlagRow(
            title: "Every plane is notable",
            detail: "On: every plane gets the gold star, and a catch shows a test plate (\"Wrench Test Team\") and the +50% on this phone only. The leaderboard does not pay it. Off: only real notable planes, and the test star is removed from catches made while this was on.",
            isOn: Binding(
                get: { notableDebugForce },
                set: { on in
                    notableDebugForce = on
                    if !on, NotableDebug.clearTestFlags(in: catches) > 0 {
                        try? modelContext.save()
                    }
                }
            )
        )
    }

    #endif


    /// Feature flag: the L2 localized sky gate's enforcement (ships ON since
    /// 2026-07-04). Off = shadow: telemetry only, no flag, no demote.
    private var localGateRow: some View {
        debugFlagRow(
            title: "Building/tree check",
            detail: "On: when the camera says a bracket sits on a building or tree, the catch is quietly marked suspect, and with the new catch rule the plane also drops out of the press. Off: the check only logs.",
            isOn: Binding(
                get: { visualConfirm.localGateEnforcing },
                set: { visualConfirm.localGateEnforcing = $0 }
            )
        )
    }

    /// Feature flag: visual confirmation's live pre-press tracking (ships
    /// ON). Only the old catch rule tracks before the press; the catch-time
    /// photo snap runs either way. Back since the flag made the old rule
    /// the default again (a stored OFF otherwise had no way back).
    private var liveTrackingRow: some View {
        debugFlagRow(
            title: "Live plane tracking",
            detail: "On: with the old catch rule, the pinned plane's bracket follows the camera's detection of it. Off: the bracket stays at the predicted position.",
            isOn: Binding(
                get: { visualConfirm.enabled },
                set: { visualConfirm.enabled = $0 }
            )
        )
    }

    /// Feature flag: the L4 detector soft-gate's enforcement (ships OFF =
    /// shadow, telemetry only). On = an in-envelope single catch the still
    /// search can't corroborate joins the combined shadow signal — never a
    /// prompt, never a block.
    private var detectorGateRow: some View {
        debugFlagRow(
            title: "Plane-in-photo check",
            detail: "On: a single catch whose photo shows no detectable plane is quietly marked suspect. Off: the check only logs.",
            isOn: Binding(
                get: { visualConfirm.detectorGateEnforcing },
                set: { visualConfirm.detectorGateEnforcing = $0 }
            )
        )
    }

    /// One feature-flag row for the wrench panel (Noah, 2026-09-05: plain
    /// language, consistent on/off, "think of them like feature flags").
    /// A real switch — same look for every flag — with the title and a
    /// one-sentence "On: … Off: …" description under it.
    private func debugFlagRow(
        title: String,
        detail: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(Brand.Font.mono(size: 10))
                    .foregroundStyle(Brand.Color.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Brand.Color.cyan)
        .padding(.vertical, 4)
    }

    /// Tap-to-toggle row for the replay recorder. Idle → "Record
    /// session"; active → "REC <count>  <basename>" with a red dot.
    /// File lands in `Documents/replays/`; retrieve via
    /// `xcrun devicectl device copy from --device <udid>
    /// --domain-type appDataContainer
    /// --domain-identifier com.landesberg.Tailspot
    /// --source Documents/replays --destination ./replays`.
    private var recordingRow: some View {
        HStack(spacing: 10) {
            Image(systemName: recorder.isRecording ? "record.circle.fill" : "record.circle")
                .font(.title3)
                .foregroundStyle(recorder.isRecording ? Brand.Color.alertWarning : Brand.Color.textPrimary.opacity(0.85))
            if recorder.isRecording {
                Text("REC \(recorder.eventCount) +log  \(recorder.currentFileURL?.lastPathComponent ?? "—")")
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Record replay session")
            }
            Spacer()
        }
        // Full-width, padded tap target — a single-line row was too small to
        // hit reliably (on-device feedback). The background signals it's a
        // button and the padding grows the hit area.
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: Brand.Radius.row)
                .fill(recorder.isRecording
                      ? Brand.Color.alertWarning.opacity(0.18)
                      : Color.white.opacity(0.07))
        )
        .contentShape(.rect)
        .onTapGesture {
            toggleRecording()
        }
    }

    private func toggleRecording() {
        if recorder.isRecording {
            recorder.stop()
            logCapture.stop()
        } else {
            do {
                let url = try recorder.start()
                // Pair the session log to the recording (.jsonl → .log) and
                // capture os.Logger output for the session window (U3).
                let logURL = url.deletingPathExtension().appendingPathExtension("log")
                logCapture.start(at: logURL, since: Date())
            } catch {
                Log.ui.error("Failed to start replay recording: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// One tick's worth of sensor state + the currently-visible ADS-B
    /// snapshot. Fed to the recorder by the 1 Hz loop above. Captures
    /// the current zoom factor so the analyzer can reconstruct the
    /// effective FOV when replaying.
    private func recordReplayTick() {
        // Record the FULL annotated set, NOT the visible-filtered subset.
        // The whole point of the replay → ReplayAnalyzer loop is to re-apply
        // `isLikelyVisibleToObserver` offline with different cap/elevation
        // tuning; if we pre-filter here, every plane the live filter rejected
        // (e.g. a distant contrail) is absent from the file and can never be
        // studied. `observed` already excludes stale rows (dropped in
        // annotate); it keeps below-horizon, far, and — since the grounded
        // easter egg — on-ground planes (hidden tier, `grounded` flag),
        // which is exactly what offline filter tuning needs.
        let annotated = adsb.observed
        let tick = ReplayEvent.Tick(
            timestamp: Date(),
            sensor: .init(
                latitude: location.latitude,
                longitude: location.longitude,
                altitudeMeters: location.altitude,
                horizontalAccuracyMeters: location.horizontalAccuracy,
                headingDeg: location.heading,
                headingAccuracyDeg: location.headingAccuracy,
                pitchRad: motion.pitch,
                rollRad: motion.roll,
                yawRad: motion.yaw,
                cameraElevationDeg: motion.cameraElevationDeg,
                zoomFactor: Double(zoom),
                gravityX: motion.gravityX,
                gravityY: motion.gravityY,
                gravityZ: motion.gravityZ
            ),
            aircraft: annotated.map { ReplayEvent.AircraftSnapshot($0.aircraft) }
        )
        recorder.recordTick(tick)
    }

    // MARK: - Tap-to-ID

    /// Record a user assertion: this plane is visibly THERE. It labels
    /// bright, is guaranteed a press slot, and is exempt from the
    /// occlusion demote; lifetime is `pruneAssertedPlanes`' job (on frame
    /// + grace). `recordTapPin` stays the replay event on purpose — a pin
    /// in a recording has always meant "the observer saw this plane
    /// here", which is exactly what an assertion is, so the offline
    /// regression bench keeps its ground-truth stream unchanged.
    private func assertPlane(
        _ icao: String, at now: Date, tapPoint: CGPoint?, reason: String
    ) {
        assertedPlanes[icao] = now
        skippedPlanes.removeValue(forKey: icao)
        recorder.recordTapPin(icao24: icao, at: now, tapPoint: tapPoint)
        Analytics.capture("tap_reveal", [
            "icao24": .string(icao), "reason": .string(reason),
        ])
    }

    /// VoiceOver's version of the tap: activation always counts as inside
    /// the bracket.
    private func accessibilityToggleSkip(_ obs: ObservedAircraft) {
        applyLabelTap(obs.aircraft.icao24, obs: obs, insideBracket: true,
                      at: Date(), tapPoint: nil)
    }

    /// A tap on or near a labeled plane in frame mode: one gesture flips a
    /// plane in or out of the press (`resolveLabelTap` has the table).
    /// Every outcome, including the no-ops, sends `plane_label_tap`, so the
    /// rate of skips and of ignored taps on lit planes is readable.
    private func applyLabelTap(
        _ icao: String, obs: ObservedAircraft?, insideBracket: Bool,
        at now: Date, tapPoint: CGPoint?
    ) {
        let pressBefore = pressHold.current
        let outcome = resolveLabelTap(
            isSkipped: skippedPlanes[icao] != nil,
            isAsserted: assertedPlanes[icao] != nil,
            isFullTier: obs?.visibilityTier == .full,
            isFaintTier: obs?.visibilityTier == .faint,
            isInPress: pressBefore.contains(icao),
            insideBracket: insideBracket
        )
        switch outcome {
        case .promote:
            assertPlane(icao, at: now, tapPoint: tapPoint, reason: "faint")
        case .restore:
            skippedPlanes.removeValue(forKey: icao)
        case .skip:
            skippedPlanes[icao] = now
        case .unassert(let thenSkip):
            assertedPlanes.removeValue(forKey: icao)
            if thenSkip { skippedPlanes[icao] = now }
        case .ignored:
            break
        }
        // Not written to the replay recording: the offline analyzer's
        // simulated membership does not know about skips (it would still
        // count a skipped plane as chosen on those ticks).
        CatchTelemetry.fireLabelTap(
            outcome: outcome, icao24: icao, pressSizeBefore: pressBefore.count)
    }

    /// The empty-sky tap's rescue, for whichever catch mode is live: the
    /// diagnosed `filtered` / `off-frame` plane becomes labeled + catchable.
    /// Frame mode asserts it (`assertPlane`); legacy mode reveals + pins it
    /// and force-locks the engine (the pre-#229 `tap_reveal` path). Same
    /// replay event and analytics either way.
    private func revealPlane(
        _ icao: String, at now: Date, tapPoint: CGPoint?, reason: String
    ) {
        switch catchMode {
        case .frame:
            assertPlane(icao, at: now, tapPoint: tapPoint, reason: reason)
        case .legacy:
            revealedIcao = icao
            pinnedIcao = icao
            recorder.recordTapPin(icao24: icao, at: now, tapPoint: tapPoint)
            lockOn.forceLock(targetIcao24: icao, now: now)
            Analytics.capture("tap_reveal", [
                "icao24": .string(icao), "reason": .string(reason),
            ])
        }
    }

    /// LEGACY catch mode: pin a visible plane (a normal pin is a visible
    /// plane, not a reveal). `forceLock` is the only way into `.locked` —
    /// the user just pointed at this plane, so the engine jumps straight
    /// to a locked state.
    private func legacyPin(_ icao: String, at now: Date, tapPoint: CGPoint?, via: String) {
        pinnedIcao = icao
        revealedIcao = nil
        recorder.recordTapPin(icao24: icao, at: now, tapPoint: tapPoint)
        fireFirstLabelTap(via: via)
        lockOn.forceLock(targetIcao24: icao, now: now)
    }

    /// LEGACY catch mode: explicit "cancel". Both writes required — the
    /// `.onChange` housekeeping covers engine → view only; without `unpin()`
    /// the engine would still hold `.locked` until forced.
    private func legacyUnpin(at now: Date) {
        recorder.recordUnpin(at: now)
        pinnedIcao = nil
        revealedIcao = nil
        lockOn.unpin()
    }

    /// LEGACY catch mode: VoiceOver's route into pin/unpin — the same
    /// effect as a direct tap on a labeled plane minus the screen-geometry
    /// hit-test, which accessibility activation doesn't need: the element
    /// the user activated already names the plane.
    private func accessibilityTogglePin(icao: String) {
        let now = Date()
        if icao == pinnedIcao {
            legacyUnpin(at: now)
        } else {
            legacyPin(icao, at: now, tapPoint: nil, via: "voiceover")
        }
    }

    #if DEBUG
    /// The ONLY writer of the Debug catch-rule override (wrench-panel row);
    /// nil = follow the PostHog flag. Persisted via `@AppStorage`; Release
    /// builds never read it.
    private func setCatchModeOverride(_ mode: CatchMode?) {
        catchModeOverrideRaw = mode?.rawValue
        reconcileCatchMode()
    }
    #endif

    /// Clears the state the outgoing mode owns whenever the effective mode
    /// changes, so nothing leaks across: legacy's pin / reveal / engine
    /// lock / live detector target, frame's assertions. Called from
    /// `.onChange(of: catchMode)` (flag landed or wrench flip) and the 1 Hz
    /// tick, whose first run records the launch mode.
    private func reconcileCatchMode() {
        let mode = catchMode
        guard mode != appliedCatchMode else { return }
        defer { appliedCatchMode = mode }
        guard appliedCatchMode != nil else { return }
        pinnedIcao = nil
        revealedIcao = nil
        lockOn.unpin()
        visualConfirm.updateTarget(nil)
        assertedPlanes = [:]
        skippedPlanes = [:]
        pressHold.reset()
        Log.ui.notice("Catch mode → \(mode.label, privacy: .public)")
    }

    /// Spoken summary for a plane's AR label: callsign, airframe model
    /// when the metadata cache has it, rarity tier, and slant distance.
    private func planeAccessibilityLabel(
        _ obs: ObservedAircraft,
        metadata: AircraftMetadata?
    ) -> String {
        let callsign = obs.aircraft.callsign?
            .trimmingCharacters(in: .whitespaces)
            .nonEmpty
            ?? obs.aircraft.icao24.uppercased()
        let rarity = resolveAROverlayRarity(
            typecode: metadata?.typecode,
            manufacturer: metadata?.manufacturerName,
            model: metadata?.model,
            operatorName: metadata?.operatorName
        )
        let unit = UnitPreferences.shared.distance
        let range = unit.value(meters: obs.slantDistanceMeters)
        let distance = range < 9.95
            ? String(format: "%.1f", range)
            : String(Int(range.rounded()))
        var parts = [callsign]
        if let model = metadata?.model?.nonEmpty { parts.append(model) }
        parts.append(rarity.label.capitalized)
        // Only that it is notable, like the gold star: never who it is.
        if obs.aircraft.notable != nil { parts.append("Notable plane") }
        parts.append("\(distance) \(unit.spokenName) away")
        return parts.joined(separator: ", ")
    }

    /// Tap handler for the AR overlay (frame-is-the-catch): a tap is an
    /// ASSERTION, never a selection.
    ///   - Tapped near a faint-tier labeled plane → promote it ("I can
    ///     see it"): bright label, guaranteed press slot.
    ///   - Tapped near a bright plane → deliberate no-op (D7).
    ///   - Tapped empty sky → diagnose: `filtered` / `off-frame` planes
    ///     assert into the frame; grounded / far classes toast; truly
    ///     empty sky ripples.
    ///
    /// `tapZoneRadius` scales with the current zoom (`100 × zoom`, capped
    /// at half the smaller screen dimension). The reason: brackets are
    /// drawn at the geometric projection of each plane, but the compass
    /// heading has real-world error (typically 5–15° in coastal /
    /// bridge-heavy areas). At base zoom that error translates to ~35 px
    /// of bracket-vs-plane disagreement; at 4× zoom it's ~140 px,
    /// which would otherwise put the user's tap outside any fixed
    /// pixel radius — they couldn't catch a plane they could clearly see.
    /// Scaling keeps the *angular* tap tolerance constant across zoom.
    /// The cap protects against turning the lock-on into a no-op when
    /// the user zooms in dense traffic.
    private func handleTap(
        at point: CGPoint,
        in screenSize: CGSize,
        visible: [ObservedAircraft],
        phoneHeadingDeg: Double,
        phoneHeadingAccuracyDeg: Double?,
        cameraElevationDeg: Double,
        rollDeg: Double,
        hfovDeg: Double,
        vfovDeg: Double,
        now: Date
    ) {
        // Whole-frame not-sky suppression has no tap escape hatch in either
        // catch mode: an indoor wall/ceiling tap must not recreate a label or
        // catch target.
        guard !suppressAmbientLabels else { return }

        // Frame-is-the-catch tap model (2026-08-28): a tap never selects a
        // catch target — it asserts a plane the app isn't showing right.
        //   1. Tap on/near a labeled plane (≤100 px, zoom-scaled): a
        //      FAINT-tier plane promotes to bright ("I can see it"); a
        //      tap inside a LIT plane's bracket skips it, and a tap on a
        //      skipped plane restores it (2026-12-12, replacing D7's
        //      no-op; `resolveLabelTap` has the full table). A near miss
        //      on a lit plane is still a no-op.
        //   2. Otherwise diagnose the empty tap: `filtered` / `off-frame`
        //      planes are asserted into the frame (the rescue classes),
        //      grounded / beyond-eyeshot classes get their honest toasts,
        //      and truly empty sky ripples.
        //
        // LEGACY catch mode (the shipped spec § 3.1, four branches):
        //   1. Tap directly on a plane (≤100 px) → pin (toggle if same).
        //   2. Tap empty sky while pinned        → clear pin.
        //   3. Tap empty sky while not pinned    → widen radius to 250 px
        //      and pin the nearest visible plane to the tap.
        //   4. Truly empty frame                 → the shared diagnosis
        //      below (reveal → pin + force-lock; toasts; ripple).
        let cap = min(screenSize.width, screenSize.height) / 2
        let hitRadius = min(100 * zoom, cap)
        // Frame mode: a tapped-in plane draws a label even while the filter
        // hides it, so it must be hit-testable to be tapped out again.
        let tappedIn: Set<String> = catchMode == .frame ? Set(assertedPlanes.keys) : []
        if let icao = closestTargetIcao24(
            in: visible,
            at: point,
            phoneHeadingDeg: phoneHeadingDeg,
            cameraElevationDeg: cameraElevationDeg,
            rollDeg: rollDeg,
            screenSize: screenSize,
            hfovDeg: hfovDeg,
            vfovDeg: vfovDeg,
            lockZoneRadius: hitRadius,
            alsoHitTesting: tappedIn
        ) {
            switch catchMode {
            case .frame:
                fireFirstLabelTap(via: "direct")
                // Is the tap inside this plane's own bracket? Taking a
                // plane OUT needs that; a near miss stays a no-op.
                let insideBracket = closestTargetIcao24(
                    in: visible,
                    at: point,
                    phoneHeadingDeg: phoneHeadingDeg,
                    cameraElevationDeg: cameraElevationDeg,
                    rollDeg: rollDeg,
                    screenSize: screenSize,
                    hfovDeg: hfovDeg,
                    vfovDeg: vfovDeg,
                    lockZoneRadius: labelSkipTapRadius,
                    alsoHitTesting: tappedIn
                ) == icao
                applyLabelTap(icao, obs: visible.first { $0.aircraft.icao24 == icao },
                              insideBracket: insideBracket, at: now, tapPoint: point)
            case .legacy:
                if icao == pinnedIcao {
                    legacyUnpin(at: now)
                } else {
                    legacyPin(icao, at: now, tapPoint: point, via: "direct")
                }
            }
            return
        }

        if catchMode == .legacy {
            // (legacy 2) Empty sky while pinned → clear the pin.
            if pinnedIcao != nil {
                legacyUnpin(at: now)
                return
            }
            // (legacy 3) Empty sky, no pin → "try harder": widen to 250 px
            // and pin the nearest visible plane (if any falls inside).
            let wideRadius = min(250 * zoom, cap)
            if let icao = closestTargetIcao24(
                in: visible,
                at: point,
                phoneHeadingDeg: phoneHeadingDeg,
                cameraElevationDeg: cameraElevationDeg,
                rollDeg: rollDeg,
                screenSize: screenSize,
                hfovDeg: hfovDeg,
                vfovDeg: vfovDeg,
                lockZoneRadius: wideRadius
            ) {
                legacyPin(icao, at: now, tapPoint: nil, via: "widened")
                return
            }
        }

        // (2) No labeled plane under the tap. Diagnose the nearest in-data
        // plane (ALL tiers, including hidden) and record the miss signal —
        // the frustrated tap is the most honest miss signal we have
        // (2026-06-12, after three field misses). If that nearest plane is one
        // the tap should REVEAL (`shouldTapReveal`), pin + force-lock it so it
        // labels and becomes catchable — the explicit tap is the intent the
        // ambient filter/frame lacks, without loosening the filter for everyone:
        //   - FILTERED (2026-06-19): airborne but hidden by the precision band
        //     (the FDX1268 class, inseparable from the MLAT firehose).
        //   - OFF-FRAME (2026-07-11): a visible-tier plane projected outside the
        //     frame — typically a compass/heading error (or high zoom) rotated
        //     the sky-model off where the plane visually sits, so no label drew
        //     even though the user was pointed right at it (the DAL972 field
        //     case: ~17° heading error at ±17° reported accuracy, 2.4× zoom).
        let diagnosis = recordEmptySkyTapDiagnosis(
            at: point, in: screenSize,
            phoneHeadingDeg: phoneHeadingDeg,
            phoneHeadingAccuracyDeg: phoneHeadingAccuracyDeg,
            cameraElevationDeg: cameraElevationDeg,
            rollDeg: rollDeg, hfovDeg: hfovDeg, vfovDeg: vfovDeg, now: now
        )
        // GROUNDED beats filtered: a parked plane is never revealed (never
        // labeled, locked, or catchable) — the tap gets the playful toast
        // instead, and the attempt feeds the "Ground Stop" secret badge.
        // Only a NEARBY parked plane (within `groundedToastMaxSlantMeters`)
        // classifies "grounded" — a distant one is "grounded-far", which the
        // subject rescue may already have replaced with an airborne plane in
        // the cone; unrescued it falls through to the plain empty ripple
        // below (the OAK-behind-the-Bay-Bridge case, 2026-08-26).
        if let d = diagnosis, d.reason == "grounded" {
            presentGroundedTapToast(icao24: d.obs.aircraft.icao24)
            return
        }
        // FILTERED-FAR (2026-07-12): airborne and hidden, but past plausible
        // reveal reach (or below the horizon) — the NYC couch case, where 110
        // in-data planes meant every tap "found" something 27–76 km away.
        // No reveal, no lock: an honest toast with the distance instead.
        // Honest means honest (2026-07-20, the Dumbarton drive): the toast
        // only shows when NOTHING airborne in data is within reveal reach,
        // and it quotes the distance-nearest plane, not the angular winner —
        // otherwise a heading error in a moving car turns it into "nearest
        // plane is 52 km out" with a 6 km arrival plainly in sight.
        if let d = diagnosis, d.reason == "filtered-far" {
            let airborne = adsb.observed
                .filter { !$0.grounded }
                .map { (slantMeters: $0.slantDistanceMeters,
                        plausiblyRevealable: $0.isPlausiblyRevealable) }
            if let slant = farTapToastSlantMeters(airborne: airborne) {
                presentFarTapToast(slantMeters: slant)
            } else {
                showEmptyTapRipple(at: point)
            }
            return
        }
        if let d = diagnosis, shouldTapReveal(reason: d.reason) {
            revealPlane(d.obs.aircraft.icao24, at: now, tapPoint: point, reason: d.reason)
            return
        }

        // Truly nothing reachable under the tap — brief NO PLANES HERE
        // ripple at the tap point.
        showEmptyTapRipple(at: point)
    }

    /// Build + record the empty-sky-tap diagnosis: score EVERY in-data
    /// aircraft (including hidden tiers — that is the point) by angular
    /// offset from the tapped direction, pick the subject via
    /// `chooseEmptySkyTapSubject` (angular-nearest, with the filtered-far
    /// rescue), classify it, write a replay event (when recording) and
    /// an analytics event (always; angles + ids only, no location).
    ///
    /// Returns the chosen plane + its classification so the caller can act
    /// on it (tap-to-reveal a `filtered` plane). Returns nil only when no
    /// aircraft are in data at all.
    @discardableResult
    private func recordEmptySkyTapDiagnosis(
        at point: CGPoint, in screenSize: CGSize,
        phoneHeadingDeg: Double, phoneHeadingAccuracyDeg: Double?,
        cameraElevationDeg: Double,
        rollDeg: Double, hfovDeg: Double, vfovDeg: Double, now: Date
    ) -> (obs: ObservedAircraft, reason: String)? {
        let basis = Geo.cameraBasis(
            headingDeg: phoneHeadingDeg,
            cameraElevationDeg: cameraElevationDeg,
            rollDeg: rollDeg
        )
        // Tap direction as angular offsets from the view axis.
        let tapAzDeg = (Double(point.x) / Double(screenSize.width) - 0.5) * hfovDeg
        let tapElDeg = (0.5 - Double(point.y) / Double(screenSize.height)) * vfovDeg

        var candidates: [EmptySkyTapCandidate] = []
        candidates.reserveCapacity(adsb.observed.count)
        for (i, obs) in adsb.observed.enumerated() {
            let v = Geo.cameraFrameVector(
                targetBearingDeg: obs.bearingDeg,
                targetElevationDeg: obs.elevationDeg,
                basis: basis
            )
            // Camera-frame angles (forward = +z); behind-camera planes get a
            // large synthetic offset so they lose to anything in front.
            let azDeg = atan2(v.x, max(v.z, 1e-6)) * 180 / .pi
            let elDeg = atan2(v.y, max(v.z, 1e-6)) * 180 / .pi
            let off = v.z <= 0
                ? 180.0
                : ((azDeg - tapAzDeg) * (azDeg - tapAzDeg)
                    + (elDeg - tapElDeg) * (elDeg - tapElDeg)).squareRoot()
            candidates.append(EmptySkyTapCandidate(
                index: i,
                offsetDeg: off,
                onScreen: obs.screenPosition(
                    basis: basis, in: screenSize, hfovDeg: hfovDeg, vfovDeg: vfovDeg
                ) != nil,
                grounded: obs.grounded,
                slantMeters: obs.slantDistanceMeters,
                tier: obs.visibilityTier,
                plausiblyRevealable: obs.isPlausiblyRevealable,
                aboveHorizon: obs.elevationDeg > 0
            ))
        }

        let choice = chooseEmptySkyTapSubject(candidates)
        let best = choice.map {
            (obs: adsb.observed[$0.candidate.index], offsetDeg: $0.candidate.offsetDeg)
        }
        let reason = choice?.reason ?? "nothing-nearby"

        let tap = ReplayEvent.EmptyTap(
            timestamp: now,
            x: Double(point.x), y: Double(point.y),
            nearestIcao24: best?.obs.aircraft.icao24,
            nearestCallsign: best?.obs.aircraft.callsign,
            nearestSlantMeters: best?.obs.slantDistanceMeters,
            nearestElevationDeg: best?.obs.elevationDeg,
            nearestAngularOffsetDeg: best?.offsetDeg,
            reason: reason,
            headingAccuracyDeg: phoneHeadingAccuracyDeg
        )
        recorder.recordEmptyTap(tap)
        #if DEBUG
        // Aim eval (Debug builds only): the tap is where the plane really
        // was, so log it with everything needed to re-score the projection.
        AimLog.record(.make(
            kind: .emptyTap, at: now, observed: adsb.observed,
            subjectIcao: best?.obs.aircraft.icao24,
            pose: .init(
                headingDeg: phoneHeadingDeg, headingAccuracyDeg: phoneHeadingAccuracyDeg,
                cameraElevationDeg: cameraElevationDeg, rollDeg: rollDeg, zoom: Double(zoom)
            ),
            view: .init(
                screenWidth: Double(screenSize.width), screenHeight: Double(screenSize.height),
                baseHfovDeg: Self.baseHfovDeg, baseVfovDeg: Self.baseVfovDeg
            ),
            truth: point,
            predicted: best?.obs.screenPosition(
                basis: basis, in: screenSize, hfovDeg: hfovDeg, vfovDeg: vfovDeg
            ),
            outcome: reason, catchMode: catchMode.rawValue
        ))
        #endif

        var props: [String: AnalyticsValue] = ["reason": .string(reason)]
        // True when the angular-nearest plane classified filtered-far but a
        // revealable/visible plane also sat in the tap cone and took over as
        // the subject — the Dumbarton-drive signature (a car-corrupted
        // heading letting a 50 km stranger beat the 6 km plane in sight).
        if choice?.rescued == true { props["rescued"] = .bool(true) }
        // Compass quality at the miss — a large value marks a magnetic-error
        // (off-frame) miss. -1 = OS says invalid; omit it then.
        if let acc = phoneHeadingAccuracyDeg, acc >= 0 {
            props["heading_accuracy_deg"] = .double(acc)
        }
        if let b = best {
            props["nearest_icao24"] = .string(b.obs.aircraft.icao24)
            if let cs = b.obs.aircraft.callsign { props["nearest_callsign"] = .string(cs) }
            props["nearest_slant_km"] = .double(b.obs.slantDistanceMeters / 1000)
            props["nearest_elevation_deg"] = .double(b.obs.elevationDeg)
            props["nearest_offset_deg"] = .double(b.offsetDeg)
        }
        Analytics.capture("empty_sky_tap", props)

        return best.map { ($0.obs, reason) }
    }

    /// Trigger a brief NO PLANES HERE ripple at the given tap
    /// location. Auto-clears after 1.0 s.
    private func showEmptyTapRipple(at point: CGPoint) {
        let now = Date()
        emptyRipple = (point, now)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if let r = emptyRipple, r.1 == now {
                emptyRipple = nil
            }
        }
    }
}

/// Softens the handoff from the live AR view to the two content-heavy primary
/// sheets. The brand background paints immediately, then the finished sheet
/// content fades in during the native presentation instead of appearing as a
/// hard late frame. Kept outside `ContentView.body` because that expression is
/// already near Swift's type-check budget.
private struct PrimarySheetReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var contentVisible = false
    let isReady: Bool

    func body(content: Content) -> some View {
        ZStack {
            Brand.Color.bgPrimary
                .ignoresSafeArea()
            content
                .opacity(reduceMotion || contentVisible ? 1 : 0)
        }
        .onChange(of: isReady, initial: true) { _, ready in
            guard ready, !contentVisible else { return }
            if !reduceMotion {
                withAnimation(.easeOut(duration: 0.22)) {
                    contentVisible = true
                }
            }
        }
    }
}

/// Lives in the presenting view, below the native sheet. The sheet exposes its
/// presenter during the opening transition and around its rounded top edge, so
/// this wash makes the live camera fade to the app background before the
/// capture session is stopped. On dismissal it remains opaque until the camera
/// has had the entire native transition to restart, then fades away.
private struct PrimarySheetBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isOpaque: Bool

    var body: some View {
        Brand.Color.bgPrimary
            .ignoresSafeArea()
            .opacity(isOpaque ? 1 : 0)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.32),
                value: isOpaque
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Reports the actual lifecycle of SwiftUI's native sheet host. SwiftUI does
/// not expose presentation start/completion callbacks, and view-level
/// `onAppear` runs while the sheet is still being prepared offscreen.
private struct PrimarySheetPresentationObserver: UIViewControllerRepresentable {
    let onWillAppear: () -> Void
    let onDidAppear: () -> Void
    let onWillDisappear: () -> Void
    let onDidDisappear: () -> Void

    func makeUIViewController(context: Context) -> ObserverViewController {
        let controller = ObserverViewController()
        controller.view.backgroundColor = .clear
        controller.onWillAppear = onWillAppear
        controller.onDidAppear = onDidAppear
        controller.onWillDisappear = onWillDisappear
        controller.onDidDisappear = onDidDisappear
        return controller
    }

    func updateUIViewController(_ controller: ObserverViewController, context: Context) {
        controller.onWillAppear = onWillAppear
        controller.onDidAppear = onDidAppear
        controller.onWillDisappear = onWillDisappear
        controller.onDidDisappear = onDidDisappear
    }

    final class ObserverViewController: UIViewController {
        var onWillAppear: (() -> Void)?
        var onDidAppear: (() -> Void)?
        var onWillDisappear: (() -> Void)?
        var onDidDisappear: (() -> Void)?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            onWillAppear?()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onDidAppear?()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            onWillDisappear?()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            onDidDisappear?()
        }
    }
}

// MARK: - Empty-sky-tap classification

/// Angular radius (degrees off the tapped direction) inside which the
/// nearest in-data plane counts as "what the user was pointing at" — the
/// tap-reveal radius. Beyond it the tap is truly empty sky.
let emptySkyTapMaxOffsetDeg: Double = 40

/// Angular radius (degrees) inside which a tap on a hidden plane BEYOND
/// reveal reach still reveals it — the precision-tap escape hatch
/// (2026-09-05, Berkeley): a Western Global 747 freighter at cruise
/// (10.7 km altitude, 33 km slant, 18.7° elevation, contrail-visible) sat
/// 4 km past `revealReachMeters`, and six taps landing 0.5–3.5° from its
/// projection all dead-ended in the empty ripple. A tap that tight, that
/// far out, is not a guess: the user sees a plane exactly where the sky
/// model says one is. The distance band stays authoritative for AMBIENT
/// labels; only the explicit, precisely-aimed tap overrides it.
///
/// Sized against the recorded miss sessions: the WGN211 taps measured
/// 0.5–1.0° at 3.9× zoom and 1.8–3.5° unzoomed; the Dumbarton-drive taps
/// (2026-07-19) were all ≥ 9.6° off; and of the 12 NYC couch taps
/// (2026-07-12, indoors, nothing visible) 11 were ≥ 5.3° off and one
/// (N7571P, 45.7 km) was 1.8°. 2.5° admits that single couch tap — an
/// accepted trade, since a wrongly revealed plane still has to survive the
/// catch-time gates and the Keep/Discard confirm, whereas a refused real
/// sighting is a lost catch with no recourse. Tunable.
let precisionTapRevealMaxOffsetDeg: Double = 2.5

/// Slant bound (meters) inside which a grounded angular winner counts as
/// "the parked plane you are actually looking at" and earns the playful
/// toast. Beyond it the parked plane is invisible scenery — the Bay Bridge
/// field case (2026-08-26): freighters parked at OAK, 18 km away and dead
/// on the horizon line, beat the airborne plane in sight on angle and
/// turned every tap into the grounded toast. A far parked plane classifies
/// `grounded-far` instead: eligible for the rescue, never for the toast.
let groundedToastMaxSlantMeters: Double = 1_000

/// Classify the nearest in-data plane found under an empty-sky tap.
/// Extracted from `recordEmptySkyTapDiagnosis` so the branch that decides
/// toast-vs-reveal-vs-ripple is unit-testable without a SwiftUI view
/// (same free-function precedent as `resolveAROverlayRarity`).
///
///   - "grounded"       → parked plane under the tap, near enough to be the
///                         thing the user is looking at (within
///                         `groundedToastMaxSlantMeters`): playful toast,
///                         never a reveal (checked BEFORE the tier — a
///                         grounded plane is also `.hidden`, and reveal must
///                         lose).
///   - "grounded-far"    → parked plane under the tap but beyond the slant
///                         bound — invisible airport scenery on the horizon
///                         (the OAK-behind-the-Bay-Bridge case, 2026-08-26),
///                         not something the user can be aiming at. Subject
///                         to the same rescue as `filtered-far`; unrescued
///                         it falls through to the plain empty ripple.
///   - "filtered"        → airborne, hidden by the precision band, but within
///                         plausible reveal reach: tap-to-reveal (the FDX1268
///                         affordance).
///   - "filtered-far"    → airborne and hidden, but beyond
///                         `revealReachMeters` (or below the horizon) — not
///                         plausibly visible from here, so the tap gets the
///                         beyond-eyeshot hint instead of a reveal (the NYC
///                         couch session, 2026-07-12: 110 planes in data,
///                         nearest-tap planes 27–76 km out). Subject to the
///                         `chooseEmptySkyTapSubject` rescue and the
///                         `farTapToastSlantMeters` honesty guard — see both
///                         (the Dumbarton drive, 2026-07-20).
///   - "filtered-precise" → would be `filtered-far`, but the tap landed
///                         within `precisionTapRevealMaxOffsetDeg` of an
///                         airborne, above-horizon plane: the user is
///                         pointing straight at it, so it reveals (the
///                         WGN211 747 at 33 km, 2026-09-05). Never applies
///                         below the horizon or to a grounded plane.
///   - "off-frame"       → visible tier but projected outside the screen.
///   - "on-screen"       → visible and on screen (tap just missed it).
///   - "nothing-nearby"  → nearest plane is too far off the tap direction.
///
/// Deliberately NOT `nonisolated`: it consumes `visibilityTier`, whose
/// enclosing types are MainActor-isolated (the repo default); every caller
/// (the tap handler, tests) is already on the MainActor, so this costs
/// nothing — the same trade `applyVisibilityHysteresis` documents.
func classifyEmptySkyTapNearest(
    offsetDeg: Double,
    grounded: Bool,
    slantMeters: Double,
    tier: ObservedAircraft.VisibilityTier,
    onScreen: Bool,
    plausiblyRevealable: Bool,
    aboveHorizon: Bool = false
) -> String {
    guard offsetDeg <= emptySkyTapMaxOffsetDeg else { return "nothing-nearby" }
    if grounded {
        return slantMeters <= groundedToastMaxSlantMeters ? "grounded" : "grounded-far"
    }
    if tier == .hidden {
        if plausiblyRevealable { return "filtered" }
        // Precision tap: past reveal reach, but the tap sits right on the
        // plane's projection. `aboveHorizon` defaults false so a caller
        // that doesn't know the elevation opts OUT of the override.
        if aboveHorizon && offsetDeg <= precisionTapRevealMaxOffsetDeg {
            return "filtered-precise"
        }
        return "filtered-far"
    }
    if !onScreen { return "off-frame" }
    return "on-screen"
}

/// Per-plane snapshot for empty-sky-tap subject selection — the minimal
/// facts `chooseEmptySkyTapSubject` needs, extracted from `ObservedAircraft`
/// so the selection rule is unit-testable without building full observations
/// (same free-function precedent as `classifyEmptySkyTapNearest`).
struct EmptySkyTapCandidate {
    /// Caller's index into its source array (`adsb.observed`).
    let index: Int
    /// Angular offset from the tapped direction; 180 = behind the camera.
    let offsetDeg: Double
    let onScreen: Bool
    let grounded: Bool
    /// Slant distance to the plane — bounds the grounded toast (a parked
    /// plane 18 km away is scenery, not a tap subject).
    let slantMeters: Double
    let tier: ObservedAircraft.VisibilityTier
    let plausiblyRevealable: Bool
    /// Strictly above the horizon (`elevationDeg > 0`) — the precondition
    /// for the precision-tap override. Defaults false: a caller that
    /// doesn't supply it gets the pre-2026-09-05 behavior (no override).
    let aboveHorizon: Bool

    init(
        index: Int, offsetDeg: Double, onScreen: Bool, grounded: Bool,
        slantMeters: Double, tier: ObservedAircraft.VisibilityTier,
        plausiblyRevealable: Bool, aboveHorizon: Bool = false
    ) {
        self.index = index
        self.offsetDeg = offsetDeg
        self.onScreen = onScreen
        self.grounded = grounded
        self.slantMeters = slantMeters
        self.tier = tier
        self.plausiblyRevealable = plausiblyRevealable
        self.aboveHorizon = aboveHorizon
    }

    /// Whether the precision-tap override applies to this candidate on its
    /// own facts (airborne, above horizon, tap within the precision radius).
    var isPrecisionRevealable: Bool {
        !grounded && aboveHorizon && offsetDeg <= precisionTapRevealMaxOffsetDeg
    }
}

/// Pick the plane an empty-sky tap is ABOUT. Normally the angular-nearest —
/// but selection is no longer blind to tier (the Dumbarton-drive bug,
/// 2026-07-20): in a moving car the compass error rotates the sky model tens
/// of degrees, so the 6 km arrival the user is looking at can project far
/// from the tap while some 50 km hidden-tier stranger lands angularly
/// nearer. Picking the stranger produced a "Nearest plane is 52 km out"
/// toast with a plane plainly in sight.
///
/// Rule: take the angular-nearest; if (and only if) it classifies
/// `filtered-far` or `grounded-far`, look for the angular-nearest plane in
/// the tap cone that the tap could actually act on — airborne AND
/// (visible-tier OR plausibly revealable OR precision-revealable) — and make
/// THAT the subject instead (`rescued: true`). Its own classification then
/// drives the normal branch: `filtered`/`filtered-precise`/`off-frame`
/// reveal, `on-screen` ripples. (Precision-revealable alternatives only
/// matter when the primary is a below-horizon plane angularly nearer than
/// the above-horizon one under the tap — the primary is otherwise already
/// `filtered-precise` itself.)
///
/// `grounded-far` joined the rescue on 2026-08-26 (the Bay Bridge case):
/// freighters parked at OAK — 18 km out, exactly on the horizon line the
/// user was aiming along — won the angular race against the airborne plane
/// plainly in sight, and every tap dead-ended in the parked-plane toast.
/// A parked plane the user cannot possibly see must not outrank one they
/// can.
///
/// Deliberately NOT rescued:
///   - "grounded" primary (within `groundedToastMaxSlantMeters`) — the
///     parked-plane toast/easter egg must win: a deliberate tap on a parked
///     plane the user is looking at shouldn't reveal a plane 30° away.
///   - The NYC couch case — nothing revealable in the cone, so the rescue
///     finds no alternative and `filtered-far` stands.
func chooseEmptySkyTapSubject(
    _ candidates: [EmptySkyTapCandidate]
) -> (candidate: EmptySkyTapCandidate, reason: String, rescued: Bool)? {
    func classify(_ c: EmptySkyTapCandidate) -> String {
        classifyEmptySkyTapNearest(
            offsetDeg: c.offsetDeg, grounded: c.grounded,
            slantMeters: c.slantMeters, tier: c.tier,
            onScreen: c.onScreen, plausiblyRevealable: c.plausiblyRevealable,
            aboveHorizon: c.aboveHorizon
        )
    }
    guard let primary = candidates.min(by: { $0.offsetDeg < $1.offsetDeg }) else {
        return nil
    }
    let primaryReason = classify(primary)
    guard primaryReason == "filtered-far" || primaryReason == "grounded-far" else {
        return (primary, primaryReason, false)
    }
    let alt = candidates
        .filter {
            $0.offsetDeg <= emptySkyTapMaxOffsetDeg && !$0.grounded
                && ($0.tier != .hidden || $0.plausiblyRevealable || $0.isPrecisionRevealable)
        }
        .min(by: { $0.offsetDeg < $1.offsetDeg })
    guard let alt else { return (primary, primaryReason, false) }
    return (alt, classify(alt), true)
}

/// Whether the beyond-eyeshot toast may show, and with what distance.
/// The toast claims "Nearest plane is X km out" — so it must only appear
/// when that is literally TRUE of the whole in-data sky: no airborne plane
/// anywhere (any direction, not just the tap cone) is within plausible
/// reveal reach. When one is, the honest response to a far-only tap
/// direction is the plain empty ripple — asserting "nearest is 52 km"
/// while a 6 km plane sits in the data (and usually in the debug list the
/// user is cross-checking) reads as a bug, because it is one.
///
/// Returns the DISTANCE-nearest airborne slant (what "nearest" means to a
/// reader), never the angular winner's — or nil when the toast must not
/// show. `airborne` is the non-grounded in-data set.
func farTapToastSlantMeters(
    airborne: [(slantMeters: Double, plausiblyRevealable: Bool)]
) -> Double? {
    guard !airborne.contains(where: \.plausiblyRevealable) else { return nil }
    return airborne.map(\.slantMeters).min()
}

/// Whether an empty-sky tap should REVEAL its nearest in-data plane — pin +
/// force-lock so it labels and becomes catchable, the explicit-intent escape
/// hatch the ambient filter/frame lacks. Two `classifyEmptySkyTapNearest`
/// reasons qualify:
///   - "filtered"  → airborne but hidden by the precision band (FDX1268).
///   - "off-frame" → a visible-tier plane projected outside the frame, usually
///                   because a compass/heading error (or high zoom) rotated the
///                   sky-model off where the plane visually sits (DAL972,
///                   2026-07-11). The user is pointed at it; the tap grabs it.
///   - "filtered-precise" → past reveal reach, but the tap landed within
///                   `precisionTapRevealMaxOffsetDeg` of the plane's projection
///                   (WGN211, a 747 at 33 km / 18.7°, 2026-09-05). Pointing
///                   that precisely at a plane the model can place is the
///                   strongest intent signal the app receives.
/// "grounded" is handled earlier (a parked plane is never revealed);
/// "filtered-far" gets the beyond-eyeshot hint (a hidden plane past plausible
/// reveal reach must NOT become catchable on a loose tap — the NYC couch
/// session caught a Piper 75.8 km away through a wall); "grounded-far",
/// "on-screen" and "nothing-nearby" fall through to the empty-tap ripple.
func shouldTapReveal(reason: String) -> Bool {
    reason == "filtered" || reason == "filtered-precise" || reason == "off-frame"
}

// MARK: - AR-overlay rarity resolution

/// Resolves the rarity tier for a live AR-overlay label, matching the
/// single-source precedence of `Catch.resolvedRarity`:
///
///   1. Typecode → `AircraftNaming.rarity(forTypecode:)` from the
///      activity-based AircraftTypes.json table. This matches the
///      post-catch tier so the HUD and the Hangar agree, except for the
///      few airframes in `AircraftNaming.legendaryAirframes` and the
///      callsigns in `legendaryCallsigns` (Air Force One and Two). Those
///      keep their type's tier here ON PURPOSE: the label
///      must not give the plane away before the catch. Don't "fix" it.
///   2. No typecode → a single conservative default (`.common`).
///
/// SINGLE-SOURCE RULE: rarity comes only from the typecode table. The
/// string classifier (still the no-typecode TYPE source) no longer supplies
/// a rarity — its curated ladder diverged from the activity model, so the
/// no-typecode path is a flat `.common`, not a second tier ladder. The
/// `manufacturer`/`model`/`operatorName` params are retained on the
/// signature for the stable test/caller API even though rarity no longer
/// reads them.
///
/// Extracted as a free function so it can be unit-tested without
/// instantiating a SwiftUI view (divergence-a fix, 2026-06-11).
nonisolated func resolveAROverlayRarity(
    typecode: String?,
    manufacturer: String?,
    model: String?,
    operatorName: String?
) -> Rarity {
    AircraftNaming.rarity(forTypecode: typecode) ?? .common
}

// MARK: - Per-plane ambient label

/// Per-plane label rendered above the aircraft's projected screen
/// position. Every visible plane gets one: faint cyan corner brackets
/// + a small "CALLSIGN · RARITY" pill. The pinned plane (if any) swaps
/// to the bright/expanded variant — thicker, larger brackets and an
/// expanded pill that includes the rarity's base-point award.
///
/// `.allowsHitTesting(false)` so taps fall through to the underlying
/// gesture layer in ContentView (which handles pin/unpin). The
/// dim/bright pin contrast is the only signal that a tap landed.
///
/// A plane the server flags as notable (NotablePlane.swift) gets a small
/// gold star at the front of its pill, and nothing else: no name and no
/// category before the catch. Who it is stays the reveal's surprise.
///
/// Internal (not private) only so the label snapshot tests can render it.
struct PlaneLabel: View {
    /// Label states under frame-is-the-catch (D3·2):
    ///   `chosen` — in the press: full-bright brackets, expanded label
    ///              with points. What you see full-bright is exactly
    ///              what the capture button catches.
    ///   `quiet`  — bright-tier but past the `maxCatchTargets` cap.
    ///              Only ever exists on a >3-bright frame; steps down so
    ///              the ×N badge always equals the full-bright count.
    ///   `faint`  — beyond-confidence tier (2026-06-12 doctrine): in the
    ///              data, not in the press. Tap to promote.
    ///   `pinned` — LEGACY catch mode only: the tap-pinned plane, at the
    ///              shipped weight (larger than `chosen`: 140 pt box,
    ///              3.5 pt strokes) with the expanded points label.
    ///   `skipped` — the user tapped this plane out of the press: grey
    ///              brackets, struck callsign, SKIPPED. Tap to restore.
    enum Style: Equatable { case chosen, quiet, faint, pinned, skipped }

    let aircraft: ObservedAircraft
    let position: CGPoint
    let style: Style
    /// Cached metadata for this plane, if available. Drives the
    /// rarity classification — without metadata the classifier
    /// falls back to (.common, .narrow).
    let metadata: AircraftMetadata?

    var body: some View {
        let rarity = resolveAROverlayRarity(
            typecode: metadata?.typecode,
            manufacturer: metadata?.manufacturerName,
            model: metadata?.model,
            operatorName: metadata?.operatorName
        )
        let callsign = aircraft.aircraft.callsign?
            .trimmingCharacters(in: .whitespaces)
            .nonEmpty
            ?? aircraft.aircraft.icao24.uppercased()
        let isChosen = style == .chosen || style == .pinned
        let bracketBoxSize: CGFloat = style == .pinned ? 140 : (isChosen ? 110 : 96)
        // Wider cyan strokes so the blue reads as the focus. The dark
        // halo in `LockBrackets` is drawn at `lineWidth + 2 * haloWidth`,
        // so a ~1.5 px black outline still rings the thicker blue and
        // keeps the bracket legible against a bright sky.
        let bracketLineWidth: CGFloat = style == .pinned ? 3.5 : (isChosen ? 3 : 2.0)
        let bracketOpacity: Double = isChosen ? 1.0 : 0.55
        // Dim applies to FOREGROUND strokes/text only — never to the pill's
        // dark scrim or the brackets' halo. A whole-view .opacity multiplied
        // the 0.55 scrim down to ~0.19, leaving dimmed 8–9 pt cyan text
        // nearly scrim-less over a bright sky (and defeated the halo's
        // "held at full opacity" design).
        // Legacy's pinned plane keeps the faint-tier dim, as shipped.
        let dimFactor: Double =
            style == .faint || (style == .pinned && aircraft.visibilityTier == .faint) ? 0.35 : 1.0

        let isSkipped = style == .skipped
        // Skipped reads as "off", not as "faint": neutral grey instead of
        // cyan, so it can't be mistaken for a plane the app left out.
        let skippedInk = Brand.Color.textPrimary.opacity(0.8)

        VStack(spacing: 2) {
            LockBrackets(
                boxSize: bracketBoxSize,
                color: isSkipped ? Brand.Color.textPrimary : Brand.Color.cyan,
                opacity: bracketOpacity * dimFactor,
                lineWidth: bracketLineWidth
            )
            HStack(spacing: 4) {
                if isSkipped {
                    Text(callsign)
                        .font(Brand.Font.mono(size: 9, weight: .bold))
                        .strikethrough(true, color: skippedInk)
                        .foregroundStyle(skippedInk)
                    Text("· SKIPPED")
                        .font(Brand.Font.mono(size: 8, weight: .semibold))
                        .foregroundStyle(skippedInk)
                } else {
                if aircraft.aircraft.notable != nil {
                    Image(systemName: "star.fill")
                        .font(.system(size: isChosen ? 9 : 8, weight: .bold))
                        .foregroundStyle(Brand.Color.ledgerGold)
                }
                Text(callsign)
                    .font(Brand.Font.mono(size: isChosen ? 11 : 9, weight: .bold))
                    .foregroundStyle(Brand.Color.cyan)
                if isChosen {
                    Text("· \(rarity.label) +\(rarity.basePoints)")
                        .font(Brand.Font.mono(size: 9, weight: .semibold))
                        .foregroundStyle(rarity.tint)
                } else {
                    Text("· \(rarity.label)")
                        .font(Brand.Font.mono(size: 8, weight: .semibold))
                        .foregroundStyle(rarity.tint)
                }
                }
            }
            // Opacity BEFORE the background so only the text fades; the
            // scrim drawn behind it stays at its full 0.55.
            .opacity(dimFactor)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Brand.Color.bgPrimary.opacity(0.55),
                        in: .rect(cornerRadius: 4))
        }
        .position(position)
        .allowsHitTesting(false)
    }
}

/// The plane label's VoiceOver semantics, one modifier for both catch
/// modes so the label's modifier chain stays the same length either
/// way (ContentView.body is at the type-check budget).
///   - frame mode (`legacyPinToggle == nil`): D7 — activation carries no
///     behavior; a chosen plane says "In the catch." in its value.
///   - legacy mode: the label is a (selected) button whose action toggles
///     the pin, exactly as shipped.
private struct PlaneLabelAccessibility: ViewModifier {
    let style: PlaneLabel.Style
    let legacyPinToggle: (() -> Void)?
    var frameToggle: (() -> Void)? = nil

    func body(content: Content) -> some View {
        if let legacyPinToggle {
            let isPinned = style == .pinned
            content
                .accessibilityAddTraits(isPinned ? [.isButton, .isSelected] : .isButton)
                .accessibilityHint(isPinned ? "Unpins this plane."
                                            : "Pins this plane for the catch.")
                .accessibilityAction { legacyPinToggle() }
        } else if let frameToggle, style == .chosen || style == .skipped {
            // Frame mode: a lit plane can be skipped and a skipped one
            // restored, the same flip a tap makes.
            content
                .accessibilityValue(style == .chosen ? "In the catch." : "Skipped.")
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(style == .chosen ? "Leaves this plane out of the catch."
                                                    : "Puts this plane back in the catch.")
                .accessibilityAction { frameToggle() }
        } else {
            content
                .accessibilityValue(style == .chosen ? "In the catch." : "")
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Lock-on bracket shapes

/// Four L-shaped corner brackets around a center point, sized to
/// boxSize. Drawn as four separate strokes so the arms have round
/// caps and don't render a closed-rectangle look.
/// Internal (not private): `OnboardingFlow`'s welcome-step AR mock renders
/// the REAL bracket so the first thing a new user sees matches the HUD
/// (2026-07-20 onboarding feedback).
struct LockBrackets: View {
    let boxSize: CGFloat
    let color: Color
    let opacity: Double
    var armLength: CGFloat { max(8, boxSize * 0.22) }
    var lineWidth: CGFloat = 2
    /// Dark outline drawn behind the colored strokes so the brackets stay
    /// legible against a bright sky. Held at full opacity even when `opacity`
    /// fades the colored strokes, so a faint bracket keeps a crisp dark edge.
    var haloColor: Color = Brand.Color.hudBracketHalo
    var haloWidth: CGFloat = 1.5

    var body: some View {
        ZStack {
            // Halo: wider dark under-stroke, full opacity.
            corners(stroke: haloColor, width: lineWidth + 2 * haloWidth)
            // Colored brackets: faded by `opacity`; the halo behind stays crisp.
            corners(stroke: color, width: lineWidth)
                .opacity(opacity)
        }
        .frame(width: boxSize, height: boxSize)
    }

    /// The four L-shaped corner brackets stroked in one color + width.
    /// Factored out so the halo pass and the colored pass share one definition.
    private func corners(stroke: Color, width: CGFloat) -> some View {
        let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        return ZStack {
            CornerBracket(armLength: armLength, corner: .topLeft).stroke(stroke, style: style)
            CornerBracket(armLength: armLength, corner: .topRight).stroke(stroke, style: style)
            CornerBracket(armLength: armLength, corner: .bottomLeft).stroke(stroke, style: style)
            CornerBracket(armLength: armLength, corner: .bottomRight).stroke(stroke, style: style)
        }
    }
}

enum BracketCorner { case topLeft, topRight, bottomLeft, bottomRight }

struct CornerBracket: Shape {
    let armLength: CGFloat
    let corner: BracketCorner

    func path(in rect: CGRect) -> Path {
        var p = Path()
        switch corner {
        case .topLeft:
            p.move(to: CGPoint(x: 0, y: armLength))
            p.addLine(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: armLength, y: 0))
        case .topRight:
            p.move(to: CGPoint(x: rect.width - armLength, y: 0))
            p.addLine(to: CGPoint(x: rect.width, y: 0))
            p.addLine(to: CGPoint(x: rect.width, y: armLength))
        case .bottomLeft:
            p.move(to: CGPoint(x: 0, y: rect.height - armLength))
            p.addLine(to: CGPoint(x: 0, y: rect.height))
            p.addLine(to: CGPoint(x: armLength, y: rect.height))
        case .bottomRight:
            p.move(to: CGPoint(x: rect.width - armLength, y: rect.height))
            p.addLine(to: CGPoint(x: rect.width, y: rect.height))
            p.addLine(to: CGPoint(x: rect.width, y: rect.height - armLength))
        }
        return p
    }
}

// MARK: - Empty-sky pulse

/// The AR HUD's low status pill: pulsing dot + mono ALL-CAPS readout on a
/// translucent capsule. One view for the empty-sky / error states and the
/// first-catch steering pill, so they can't drift apart, and so the
/// snapshot harness renders the shipping pill rather than a copy. The mono
/// face is `Font.custom(_:size:)`, which scales with Dynamic Type relative
/// to body, so at accessibility sizes the pill can wrap (centred, below).
struct HUDStatusPill: View {
    let text: String
    let tint: Color
    let pulsing: Bool
    /// SF Symbol that replaces the breathing dot when the pill is giving
    /// an instruction (the steering pill's arrow). nil = the passive dot.
    var glyph: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let glyph {
                // A pointing arrow, steady (no pulse): the direction is the
                // instruction, and the text already says it for VoiceOver.
                Image(systemName: glyph)
                    // Sized off the same scaled mono font as the label, so
                    // the arrow grows with Dynamic Type instead of shrinking
                    // beside two lines of large text.
                    .font(Brand.Font.mono(size: 11, weight: .bold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                    .modifier(EmptyPulse(active: pulsing))
            }
            Text(text)
                .font(Brand.Font.mono(size: 10, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(tint)
                // At the accessibility sizes the longer pills wrap, so
                // keep both lines centred.
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        // 0.75 fill + hairline, matching the bottom-bar chips: at 0.55 the
        // pill composited to a flat grey smear on a bright day sky.
        .background(Brand.Color.bgPrimary.opacity(0.75), in: .capsule)
        .overlay(
            Capsule()
                .strokeBorder(Brand.Color.textPrimary.opacity(0.08), lineWidth: 1)
        )
    }
}

/// Slow 0.4 → 1.0 opacity breathe at ~1 Hz. Used on the empty-sky
/// status dot so it telegraphs "actively scanning" without being
/// a radar sweep. Disabled (`active: false`) when the pill is
/// surfacing an error string — at that point we don't want the
/// liveness signal contradicting the message. Reduce Motion: a
/// steady full-opacity dot, no TimelineView ticking.
private struct EmptyPulse: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if active && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0/30.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                // Cosine breathing: 0.4 → 1.0 → 0.4 once per ~1.4 s.
                let phase = (cos(t * 4.5) + 1) / 2     // 0…1
                content.opacity(0.4 + 0.6 * phase)
            }
        } else {
            content
        }
    }
}

// MARK: - Empty-tap ripple

/// Brief NO PLANES HERE feedback at the tap point. Shown when the
/// user taps an area with no nearby visible aircraft (after the
/// widened 250 px search has also come up empty). Expands a thin
/// cyan ring from 20 → 100 pt over ~0.8 s and fades both ring and
/// caption to zero. `since` is the trigger timestamp — read by the
/// inner `TimelineView` to drive the animation off the date diff
/// rather than `.withAnimation`, so the view is self-contained.
private struct EmptyTapRippleView: View {
    let at: CGPoint
    let since: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            // Reduce Motion: no expanding ring — a static ring + caption
            // at the tap point; the parent's 1 s auto-clear still removes it.
            ZStack {
                Circle()
                    .stroke(Brand.Color.cyan.opacity(0.7), lineWidth: 1.5)
                    .frame(width: 44, height: 44)
                Text("NO PLANES HERE")
                    .font(Brand.Font.mono(size: 9, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(Brand.Color.cyan.opacity(0.9))
                    .padding(.top, 60)
            }
            .position(at)
        } else {
            TimelineView(.animation) { ctx in
                let dt = ctx.date.timeIntervalSince(since)
                let progress = min(1.0, dt / 0.8)
                ZStack {
                    Circle()
                        .stroke(Brand.Color.cyan.opacity(1.0 - progress),
                                lineWidth: 1.5)
                        .frame(width: CGFloat(20 + progress * 80),
                               height: CGFloat(20 + progress * 80))
                    if progress < 0.95 {
                        Text("NO PLANES HERE")
                            .font(Brand.Font.mono(size: 9, weight: .semibold))
                            .tracking(1.2)
                            .foregroundStyle(Brand.Color.cyan.opacity(1.0 - progress))
                            .padding(.top, 60)
                    }
                }
                .position(at)
            }
        }
    }
}

/// The catch haptics, bundled: pipeline-end success and tap-time impact.
/// One `.modifier` call instead of separate chain links because `ContentView.body`
/// is a single expression sitting at the compiler's type-check budget —
/// growing the chain there times out the build (2026-08-13).
private struct CaptureFeedback: ViewModifier {
    let catchHaptic: Int
    let tapHaptic: Int

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.success, trigger: catchHaptic)
            .sensoryFeedback(.impact(weight: .medium), trigger: tapHaptic)
    }
}

// MARK: - Top toast kinds

/// The transient top-capsule toasts `ContentView` can show — one at a time,
/// through the shared `topToast` slot. Keeping them in one type is what
/// makes "only one visible" a property of the design rather than a thing
/// three independent overlays have to remember.
nonisolated enum TopToast: Equatable {
    /// Parked-plane easter egg: the tapped plane is on the ground.
    case grounded
    /// Beyond-eyeshot empty-sky tap, with the nearest slant distance.
    case farTap(slantMeters: Double)
    /// The post-catch `save()` threw — data loss.
    case saveFail
    /// A streak-reminder tap landed; the line names the streak at stake.
    case streak(line: String)
    /// An invite link opened while the Challenges kill switch is on.
    case challengesUnavailable

    /// `distanceUnit` phrases the far-tap line; the enum is nonisolated so
    /// the MainActor preference is read by the caller, not here.
    func message(distanceUnit: DistanceUnit) -> String {
        switch self {
        case .grounded:
            return "Tailspot only works with planes in the air"
        case .farTap(let slantMeters):
            let range = Int(distanceUnit.value(meters: slantMeters).rounded())
            return "Nearest plane is \(range) \(distanceUnit.symbol) out — beyond eyeshot"
        case .saveFail:
            return "That catch didn't save — try again."
        case .streak(let line):
            return line
        case .challengesUnavailable:
            return "Challenges aren't available right now."
        }
    }
}

extension TopToast {
    @MainActor
    var borderColor: Color {
        switch self {
        case .grounded, .farTap: return Brand.Color.alertCaution.opacity(0.45)
        case .saveFail:          return Brand.Color.alertWarning.opacity(0.55)
        case .streak:            return Brand.Color.alertCaution.opacity(0.5)
        case .challengesUnavailable:
            return Brand.Color.alertCaution.opacity(0.45)
        }
    }
}

#Preview {
    ContentView()
}
