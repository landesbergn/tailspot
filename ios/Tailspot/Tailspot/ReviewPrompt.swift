//
//  ReviewPrompt.swift
//  Tailspot
//
//  The in-app App Store review ask (v1.1 R7): request the system rating
//  sheet at a high moment — right after a catch's reveal closes, once the
//  user's Hangar says they're sticky — never during capture or the reveal.
//
//  Split like the trophy machinery: `ReviewPromptPolicy` is the pure,
//  directly-testable decision ("is this user sticky, and may this version
//  still ask?"), and `ReviewPrompter` is the @MainActor side-effect owner
//  (UserDefaults stamp + analytics + the StoreKit call, injectable for
//  tests).
//
//  "Sticky" is data-derived (prod catches table, 2026-08-25, 39 devices):
//  the later-day return rate flattens at ~91% from the 2nd–3rd catch on,
//  so the floor is 3 total catches — BUT 14 of 33 devices hit their 3rd
//  catch in a single day (an airport rapid-fire triple), and a first
//  session isn't stickiness however hot it runs. Requiring a 2nd distinct
//  catch-day makes "they came back" true by construction; the day-1 triple
//  crowd is simply deferred to their next catch day, which ~91% reach.
//
//  Timing contract: the ONLY trigger is the post-reveal moment funnel in
//  ContentView (`presentPostRevealMomentIfNeeded`), and the ask is that
//  funnel's LOWEST priority — the save-failure toast, the streak
//  pre-prompt and a jump to the Hangar all
//  claim the moment first. A contested
//  moment DROPS the ask rather than queueing it; eligibility is durable,
//  so it simply re-tries when the next catch's reveal closes.
//  The exception (Noah, 2026-12-11): a pending trophy celebration DEFERS
//  the ask instead of dropping it, and dismissing the celebration hands
//  off to the ask (`postRevealAction`, trigger `post_trophy_celebration`).
//
//  Apple's own throttle (at most 3 displays per 365 days, and the sheet
//  may be silently suppressed) sits under ours; StoreKit never reports
//  whether the sheet actually appeared, so the version stamp commits on
//  REQUEST, not on display — at most one ask per public release, even if
//  the OS swallowed it.
//
//  Spacing (Noah, 2026-10-23): on top of once-per-version, asks are at
//  least `minimumSpacingDays` (120) apart, from a stored request date.
//  Five versions shipped in seven weeks, so once-per-version alone spent
//  Apple's 3-per-365 budget on patch releases. Devices asked before the
//  date stamp existed have a version stamp but no date: the first eligible
//  moment SEEDS the date instead of asking, so they wait a full 120 days
//  from upgrade (the safe reading of "at least 120 days").
//

import Foundation
import StoreKit
import UIKit
import os

/// Pure eligibility decision — free of I/O so it unit-tests directly.
nonisolated enum ReviewPromptPolicy {

    /// Floor before the app is allowed to ask at all. See the header for
    /// the prod-data derivation (later-day return flattens ~91% here).
    static let minimumCatches = 3

    /// Catches on at least this many distinct local days (`Streaks.dayKey`
    /// buckets) — the comeback, not the first-session hot streak, is the
    /// stickiness signal (42% of devices reach 3 catches on day 1).
    static let minimumCatchDays = 2

    /// Minimum gap between two asks, measured from the last REQUEST.
    static let minimumSpacingDays = 120

    /// One ask per public release (eligible again only after
    /// `MARKETING_VERSION` moves past the stamped one) AND at least
    /// `minimumSpacingDays` since the last ask. `lastPromptedAt` nil means
    /// never asked under the dated stamp.
    static func shouldRequest(
        totalCatches: Int,
        distinctCatchDays: Int,
        currentVersion: String,
        lastPromptedVersion: String?,
        lastPromptedAt: Date? = nil,
        now: Date = Date()
    ) -> Bool {
        guard totalCatches >= minimumCatches else { return false }
        guard distinctCatchDays >= minimumCatchDays else { return false }
        guard currentVersion != lastPromptedVersion else { return false }
        if let lastPromptedAt {
            let spacing = TimeInterval(minimumSpacingDays) * 86_400
            guard now.timeIntervalSince(lastPromptedAt) >= spacing else { return false }
        }
        return true
    }

    /// What the post-reveal moment does with the rating ask.
    enum PostRevealAction: Equatable {
        /// Nothing else wants the moment: ask now (if eligible).
        case ask
        /// A trophy celebration is about to play: ask when it is dismissed.
        case afterCelebration
        /// Contested: skip, and re-try on the next reveal.
        case drop
    }

    /// The ask is the moment's lowest priority, so anything that claimed
    /// it or is on screen drops the ask. A pending trophy celebration is
    /// the one thing that defers it instead: the ask follows the win. A
    /// near-miss nudge alone is not a win and still drops it.
    static func postRevealAction(
        momentClaimed: Bool,
        uiBusy: Bool,
        celebrationPending: Bool,
        nearMissPending: Bool
    ) -> PostRevealAction {
        if momentClaimed || uiBusy { return .drop }
        if celebrationPending { return .afterCelebration }
        if nearMissPending { return .drop }
        return .ask
    }

    /// A device stamped by the pre-spacing build: it has been asked (a
    /// version stamp) but we don't know when. Seed the date rather than ask.
    static func needsLegacySeed(lastPromptedVersion: String?, lastPromptedAt: Date?) -> Bool {
        lastPromptedVersion != nil && lastPromptedAt == nil
    }
}

/// Owns the ask's side effects: the once-per-version stamp, the analytics
/// breadcrumb, and the StoreKit request. `request` is injectable so tests
/// observe the fire without touching StoreKit.
@MainActor
final class ReviewPrompter {

    static let shared = ReviewPrompter()

    private static let lastVersionKey = "reviewPromptLastVersion"
    /// When the last ask was REQUESTED (a Date). Read by the 120-day
    /// spacing and by the notification re-offer's 20-second separation.
    static let lastRequestedAtKey = "reviewPromptLastRequestedAt"

    private let defaults: UserDefaults
    private let currentVersion: String
    // @MainActor on the closure type, not just the class: the default value
    // (`presentSystemSheet`, a static on this @MainActor class) is itself
    // MainActor-isolated, and storing it as a plain `() -> Void` erases that
    // — a Swift 6 language-mode error the Release build flags today.
    private let request: @MainActor () -> Void
    private let now: () -> Date

    init(
        defaults: UserDefaults = .standard,
        currentVersion: String = Bundle.main
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0",
        now: @escaping () -> Date = Date.init,
        request: @escaping @MainActor () -> Void = ReviewPrompter.presentSystemSheet
    ) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        self.now = now
        self.request = request
    }

    var lastPromptedVersion: String? {
        defaults.string(forKey: Self.lastVersionKey)
    }

    var lastRequestedAt: Date? {
        defaults.object(forKey: Self.lastRequestedAtKey) as? Date
    }

    /// The post-reveal hook (see the timing contract above): a catch's
    /// reveal closed and nothing else claimed the moment. Both counts come
    /// from the caller's live Hangar snapshot.
    ///
    /// `present` is the view-side presenter — ContentView passes SwiftUI's
    /// `\.requestReview` environment action (Apple's canonical plumbing in
    /// a SwiftUI app; the raw scene-based call proved unreliable on-device,
    /// 2026-08-25). The scene-based `presentSystemSheet` stays only as the
    /// fallback when no presenter is supplied.
    func catchMomentEnded(
        totalCatches: Int,
        distinctCatchDays: Int,
        trigger: String = "post_catch_reveal",
        present: (() -> Void)? = nil
    ) {
        let now = now()
        if ReviewPromptPolicy.needsLegacySeed(
            lastPromptedVersion: lastPromptedVersion, lastPromptedAt: lastRequestedAt
        ) {
            defaults.set(now, forKey: Self.lastRequestedAtKey)
        }
        guard ReviewPromptPolicy.shouldRequest(
            totalCatches: totalCatches,
            distinctCatchDays: distinctCatchDays,
            currentVersion: currentVersion,
            lastPromptedVersion: lastPromptedVersion,
            lastPromptedAt: lastRequestedAt,
            now: now
        ) else { return }
        // Stamp BEFORE the request: StoreKit gives no shown/suppressed
        // signal, so the invariant is at-most-one REQUEST per version
        // and per 120 days.
        defaults.set(currentVersion, forKey: Self.lastVersionKey)
        defaults.set(now, forKey: Self.lastRequestedAtKey)
        Analytics.capture("review_prompt_requested", [
            "trigger": .string(trigger),
            "total_catches": .int(totalCatches),
            "distinct_catch_days": .int(distinctCatchDays),
        ])
        Log.ui.info("review ask: requesting rating sheet (catches \(totalCatches, privacy: .public), days \(distinctCatchDays, privacy: .public))")
        (present ?? request)()
    }

    /// Waits out a dismiss transition (0.8 s) and then says whether the
    /// screen is still free for the rating sheet. `isBlocked` is read AFTER
    /// the wait, on purpose: a shutter press or a trophy inside the wait must
    /// drop the ask before `catchMomentEnded` spends the 120-day stamp.
    static func screenStaysFree(
        after wait: () async -> Void = { try? await Task.sleep(for: .milliseconds(800)) },
        isBlocked: () -> Bool
    ) async -> Bool {
        await wait()
        return !isBlocked()
    }

    /// The real ask: the system rating sheet over the foreground scene.
    /// Display is the OS's call — it may quietly decline (its 3-per-365
    /// budget, or the user disabled in-app rating requests system-wide).
    ///
    /// The call DEFERS ~0.8 s: the trigger runs inside the reveal cover's
    /// `onDismiss`, and a request made mid-dismiss-transition is silently
    /// dropped by iOS (observed on-device 2026-08-25 — the analytics event
    /// fired, no sheet; Apple's docs likewise say to avoid requesting
    /// during UI transitions). The stamp/analytics upstream stay immediate
    /// — deferral is presentation-only, so the once-per-version invariant
    /// is unaffected.
    private static func presentSystemSheet() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
            else { return }
            AppStore.requestReview(in: scene)
        }
    }
}
