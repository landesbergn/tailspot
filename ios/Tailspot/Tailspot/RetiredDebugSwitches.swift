//
//  RetiredDebugSwitches.swift
//  Tailspot
//
//  The wrench panel lost four controls on 2026-12-25 (Noah: "a lot there
//  that isn't super necessary"): "New catch rule", "Live plane tracking",
//  "Every plane is notable" and the streak tools. Each kept its setting in
//  UserDefaults, so a phone that had one switched would be stuck that way
//  with no switch left to undo it. This clears those stored values once.
//
//  For the last three, the code that READS the value stays: a launch
//  argument still drives each one for Simulator runs and screenshots, and
//  launch arguments are not touched here. "New catch rule" has no reader
//  left: the frame rule became the only rule on 2026-12-31 and its
//  override went with the old one. Its key stays in the list so a phone
//  that skipped the builds in between still gets it cleared.
//

#if DEBUG
import Foundation

nonisolated enum RetiredDebugSwitches {
    static let doneKey = "tailspot.debug.retiredSwitches.2026-12-25"

    /// The removed catch-rule override ("frame" / "legacy").
    static let catchModeKey = "tailspot.debug.catchMode"

    /// Every stored value the removed controls could have left behind.
    static let keys: [String] = [
        catchModeKey,
        VisualConfirmationPipeline.enabledKey,
        NotableDebug.forceKey,
        StreakDebug.daysKey, StreakDebug.bestKey, StreakDebug.caughtTodayKey,
    ]

    /// Removes the stored values the first time it runs on an install.
    /// Returns true on that first run, so the caller can finish the job
    /// (test stars on catches, the streak reminder plan).
    @discardableResult
    static func clearStoredOnce(defaults: UserDefaults = .standard) -> Bool {
        guard !defaults.bool(forKey: doneKey) else { return false }
        for key in keys { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: doneKey)
        return true
    }
}
#endif
