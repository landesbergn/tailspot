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
//  The code that READS the values stays: a launch argument such as
//  `-tailspot.debug.catchMode frame` still drives each one for Simulator
//  runs and screenshots, and launch arguments are not touched here.
//

#if DEBUG
import Foundation

nonisolated enum RetiredDebugSwitches {
    static let doneKey = "tailspot.debug.retiredSwitches.2026-12-25"

    /// Every stored value the removed controls could have left behind.
    static let keys: [String] = [
        CatchMode.storageKey,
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
