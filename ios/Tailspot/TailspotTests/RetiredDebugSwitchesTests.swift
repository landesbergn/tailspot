import Foundation
import Testing
@testable import Tailspot

#if DEBUG
@Suite("Retired debug switches")
struct RetiredDebugSwitchesTests {
    private func scratch() -> UserDefaults {
        let name = "retired-switches-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func clearsEveryStoredValueOnTheFirstRun() {
        let defaults = scratch()
        defaults.set("legacy", forKey: RetiredDebugSwitches.catchModeKey)
        defaults.set(false, forKey: VisualConfirmationPipeline.enabledKey)
        defaults.set(true, forKey: NotableDebug.forceKey)
        defaults.set(5, forKey: StreakDebug.daysKey)
        defaults.set("kept", forKey: "tailspot.debug.somethingElse")

        #expect(RetiredDebugSwitches.clearStoredOnce(defaults: defaults))
        for key in RetiredDebugSwitches.keys {
            #expect(defaults.object(forKey: key) == nil, "\(key) survived")
        }
        #expect(defaults.string(forKey: "tailspot.debug.somethingElse") == "kept")
    }

    @Test func aSecondRunTouchesNothing() {
        let defaults = scratch()
        #expect(RetiredDebugSwitches.clearStoredOnce(defaults: defaults))
        defaults.set("frame", forKey: RetiredDebugSwitches.catchModeKey)
        #expect(!RetiredDebugSwitches.clearStoredOnce(defaults: defaults))
        #expect(defaults.string(forKey: RetiredDebugSwitches.catchModeKey) == "frame")
    }
}
#endif
