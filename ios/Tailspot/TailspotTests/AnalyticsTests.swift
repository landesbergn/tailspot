//
//  AnalyticsTests.swift
//  TailspotTests
//
//  Swift Testing suite for the Analytics facade (Analytics.swift).
//
//  Analytics is now a thin facade over the PostHog SDK behind an
//  `AnalyticsSink` seam. The SDK itself is process-global and not injectable,
//  so these tests substitute a recording `AnalyticsSink` via `Analytics._testSink`
//  and assert that `capture`/`identify`/`flush` forward faithfully. The previous
//  REST queue/transport/batch tests were removed with that pipeline (consolidated
//  onto the SDK, 2026-06-27).
//
//  `Analytics._testSink` is process-global, so the facade suite is `.serialized`.
//

import Foundation
import MessageUI
import Testing
import UserNotifications
@testable import Tailspot

// MARK: - AnalyticsValue encoding

@Suite("AnalyticsValue")
struct AnalyticsValueTests {

    @Test func stringValueRoundTrips() throws {
        #expect(AnalyticsValue.string("hello").jsonValue as? String == "hello")
    }

    @Test func intValueRoundTrips() throws {
        #expect(AnalyticsValue.int(42).jsonValue as? Int == 42)
    }

    @Test func doubleValueRoundTrips() throws {
        #expect(abs((AnalyticsValue.double(3.14).jsonValue as? Double ?? 0) - 3.14) < 1e-9)
    }

    @Test func boolValueRoundTrips() throws {
        #expect(AnalyticsValue.bool(true).jsonValue as? Bool == true)
        #expect(AnalyticsValue.bool(false).jsonValue as? Bool == false)
    }

    @Test func jsonSerializationPreservesAllTypes() throws {
        // Mirrors what PostHogAnalyticsSink hands the SDK: properties mapped to
        // their jsonValue must survive JSON round-trip with types intact.
        let props: [String: AnalyticsValue] = [
            "name":   .string("vapor_trail"),
            "count":  .int(7),
            "ratio":  .double(0.5),
            "active": .bool(true),
        ]
        let obj = props.mapValues { $0.jsonValue }
        let data = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(decoded?["name"] as? String == "vapor_trail")
        #expect(decoded?["count"] as? Int == 7)
        #expect(decoded?["active"] as? Bool == true)
    }
}

// MARK: - Recording sink

/// Records every facade call. `@unchecked Sendable` + a lock because the
/// `AnalyticsSink` methods are synchronous and may be called off the test thread.
private final class RecordingSink: AnalyticsSink, @unchecked Sendable {
    struct Captured: Sendable { let event: String; let properties: [String: AnalyticsValue] }

    private let lock = NSLock()
    private var _captured: [Captured] = []
    private var _identifies: [(id: String, handle: String?)] = []
    private var _flushes = 0

    var captured: [Captured] { lock.lock(); defer { lock.unlock() }; return _captured }
    var identifies: [(id: String, handle: String?)] { lock.lock(); defer { lock.unlock() }; return _identifies }
    var flushes: Int { lock.lock(); defer { lock.unlock() }; return _flushes }

    func capture(_ event: String, _ properties: [String: AnalyticsValue]) {
        lock.lock(); _captured.append(.init(event: event, properties: properties)); lock.unlock()
    }
    func identify(_ distinctId: String, handle: String?) {
        lock.lock(); _identifies.append((distinctId, handle)); lock.unlock()
    }
    func flush() { lock.lock(); _flushes += 1; lock.unlock() }
}

// MARK: - Facade forwarding

/// The only suite that touches `Analytics._testSink` (process-global), so it is
/// `.serialized` to avoid races with itself across tests.
@Suite("Analytics facade", .serialized)
struct AnalyticsFacadeTests {

    private func withSink(_ body: (RecordingSink) -> Void) {
        let sink = RecordingSink()
        let previous = Analytics._testSink
        defer { Analytics._testSink = previous }
        Analytics._testSink = sink
        body(sink)
    }

    /// Run `body` with the stored spotter handle set to `handle` (or cleared),
    /// restoring whatever was there before. The facade reads the handle from
    /// UserDefaults, so these tests have to drive that same global.
    private func withStoredHandle(_ handle: String?, _ body: () -> Void) {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: SpotterHandle.storageKey)
        defer {
            if let previous { defaults.set(previous, forKey: SpotterHandle.storageKey) }
            else { defaults.removeObject(forKey: SpotterHandle.storageKey) }
        }
        if let handle { defaults.set(handle, forKey: SpotterHandle.storageKey) }
        else { defaults.removeObject(forKey: SpotterHandle.storageKey) }
        body()
    }

    // MARK: - handle stamping (the facade WIRING, not the pure decorator)

    // AnalyticsIdentityTests covers withHandleProperty in isolation. These pin
    // the seam it hangs off: that Analytics.capture actually reads the stored
    // handle and hands the decorated properties to the sink. Without these the
    // decorator could be perfect and still never run in production.

    /// The rating ask reports which moment triggered it, so the
    /// trophy-celebration handoff can be counted apart from the plain
    /// post-reveal ask. Lives here because this suite owns the test sink.
    @MainActor @Test func reviewAskReportsItsTrigger() {
        func triggers(_ trigger: String?) -> [String?] {
            var out: [String?] = []
            withSink { sink in
                let prompter = ReviewPrompter(
                    defaults: UserDefaults(suiteName: "test.review.trigger.\(UUID().uuidString)")!,
                    currentVersion: "1.3.0", request: {})
                if let trigger {
                    prompter.catchMomentEnded(totalCatches: 5, distinctCatchDays: 3, trigger: trigger)
                } else {
                    prompter.catchMomentEnded(totalCatches: 5, distinctCatchDays: 3)
                }
                out = sink.captured.filter { $0.event == "review_prompt_requested" }
                    .map { $0.properties["trigger"]?.jsonValue as? String }
            }
            return out
        }
        #expect(triggers(nil) == ["post_catch_reveal"])
        #expect(triggers("post_trophy_celebration") == ["post_trophy_celebration"])
    }

    @Test func captureStampsHandleOnCatchSpineEvents() {
        withStoredHandle("mach_6415") {
            withSink { sink in
                Analytics.capture("catch_uploaded", ["icao24": .string("a1b2c3")])
                let props = sink.captured.first?.properties
                #expect(props?["handle"]?.jsonValue as? String == "mach_6415")
                #expect(props?["icao24"]?.jsonValue as? String == "a1b2c3")
            }
        }
    }

    @Test func captureStampsHandleOnEveryDeclaredEvent() {
        withStoredHandle("mach_6415") {
            withSink { sink in
                for event in AnalyticsIdentity.eventsCarryingHandle {
                    Analytics.capture(event)
                }
                #expect(sink.captured.count == AnalyticsIdentity.eventsCarryingHandle.count)
                for row in sink.captured {
                    #expect(row.properties["handle"]?.jsonValue as? String == "mach_6415",
                            "\(row.event) lost the handle through the facade")
                }
            }
        }
    }

    @Test func captureLeavesUndeclaredEventsUntouched() {
        withStoredHandle("mach_6415") {
            withSink { sink in
                Analytics.capture("catch_local_gate", ["verdict": .string("pass")])
                let props = sink.captured.first?.properties
                #expect(props?["handle"] == nil)
                #expect(props?.count == 1)
            }
        }
    }

    @Test func captureNeverStampsThePlaceholderHandle() {
        withStoredHandle(SpotterHandle.defaultPlaceholder) {
            withSink { sink in
                Analytics.capture("catch_uploaded")
                #expect(sink.captured.first?.properties["handle"] == nil)
            }
        }
    }

    @Test func captureOmitsHandleWhenNoneStored() {
        withStoredHandle(nil) {
            withSink { sink in
                Analytics.capture("catch_uploaded")
                #expect(sink.captured.first?.properties["handle"] == nil)
            }
        }
    }

    @Test func captureForwardsEventAndProperties() {
        withSink { sink in
            Analytics.capture("app_opened", ["app_build": .string("99"), "n": .int(3)])
            #expect(sink.captured.count == 1)
            #expect(sink.captured.first?.event == "app_opened")
            #expect(sink.captured.first?.properties["app_build"]?.jsonValue as? String == "99")
            #expect(sink.captured.first?.properties["n"]?.jsonValue as? Int == 3)
        }
    }

    @Test func captureWithNoPropertiesForwardsEmpty() {
        withSink { sink in
            Analytics.capture("leaderboard_viewed")
            #expect(sink.captured.first?.event == "leaderboard_viewed")
            #expect(sink.captured.first?.properties.isEmpty == true)
        }
    }

    @Test func identifyForwardsIdAndHandle() {
        withSink { sink in
            Analytics.identify("e28e8d13-server-id", handle: "mach_6415")
            #expect(sink.identifies.count == 1)
            #expect(sink.identifies.first?.id == "e28e8d13-server-id")
            #expect(sink.identifies.first?.handle == "mach_6415")
        }
    }

    @Test func identifyWithoutHandleForwardsNilHandle() {
        withSink { sink in
            Analytics.identify("e28e8d13-server-id")
            #expect(sink.identifies.first?.id == "e28e8d13-server-id")
            #expect(sink.identifies.first?.handle == nil)
        }
    }

    @Test func flushForwards() {
        withSink { sink in
            Analytics.flush()
            #expect(sink.flushes == 1)
        }
    }

    // MARK: - challenge_reminder_scheduled (lives here on purpose)

    // `Analytics._testSink` is process-global, and this suite is the ONE
    // `.serialized` owner of it — a sink swap from a suite running in
    // parallel would both lose these events and pollute the assertions
    // above. So the scheduler's analytics contract is asserted here rather
    // than in ChallengeReminderSchedulerTests, which never touches the sink.

    /// Async twin of `withSink` — the scheduler's work is `async`.
    private func withSinkAsync(_ body: (RecordingSink) async -> Void) async {
        let sink = RecordingSink()
        let previous = Analytics._testSink
        defer { Analytics._testSink = previous }
        Analytics._testSink = sink
        await body(sink)
    }

    private static let remindersNow = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor
    private func upcomingChallenge(id: String = "c1") -> ChallengeSummary {
        ChallengeFixtures.summary(
            id: id, name: "Weekend Flyoff", creator: "noah", code: nil,
            startsAt: Self.remindersNow.addingTimeInterval(600),
            endsAt: Self.remindersNow.addingTimeInterval(600 + 3600 * 24),
            preset: "24h", status: .upcoming, participantCount: 2, isCreator: true)
    }

    @MainActor
    private func makeScheduler(_ center: FakeChallengeNotificationCenter) -> ChallengeReminderScheduler {
        ChallengeReminderScheduler(
            center: center,
            defaults: UserDefaults(suiteName: "ChallengeReminderAnalytics.\(UUID().uuidString)")!,
            now: { Self.remindersNow },
            timeZone: { .gmt }, registerForRemoteNotifications: {})
    }

    /// Only this test's own events. `Analytics._testSink` is global, and
    /// other suites (the scheduler's own, ActivationTelemetry) fire into
    /// whichever sink happens to be installed — so count events for a
    /// challenge id no other test uses, never every event in the sink.
    private func reminderEvents(_ sink: RecordingSink, challengeId: String) -> [RecordingSink.Captured] {
        sink.captured.filter {
            $0.event == "challenge_reminder_scheduled"
                && $0.properties["challenge_id"]?.jsonValue as? String == challengeId
        }
    }

    /// The first sync of a challenge schedules its four moments and says so
    /// once each; a second sync re-upserts the same identifiers and says
    /// nothing, because nothing new was scheduled.
    @MainActor
    @Test func reminderScheduledFiresOncePerIdentifierNotPerSync() async {
        let id = "analytics-\(UUID().uuidString)"
        await withSinkAsync { sink in
            let center = FakeChallengeNotificationCenter()
            let scheduler = makeScheduler(center)

            await scheduler.sync(open: [upcomingChallenge(id: id)])
            let first = reminderEvents(sink, challengeId: id)
            #expect(first.count == 4)
            #expect(Set(first.compactMap { $0.properties["moment"]?.jsonValue as? String })
                    == ["starts", "midway", "ending_soon", "finished"])

            await scheduler.sync(open: [upcomingChallenge(id: id)])
            #expect(reminderEvents(sink, challengeId: id).count == 4, "a re-sync scheduled nothing new")
        }
    }

    // MARK: - push_registration_failed (also here, for the sink)

    /// Both stages say which one they are, so "iOS wouldn't give us a
    /// token" and "the backend wouldn't take it" stop being the same row.
    @Test func pushFailuresCarryTheirStage() async {
        await withSinkAsync { sink in
            let defaults = UserDefaults(suiteName: "PushFailure.\(UUID().uuidString)")!
            PushFailureReporter.report(stage: .apns, reason: "no network", defaults: defaults)
            PushFailureReporter.report(stage: .upload, reason: "HTTP 500", defaults: defaults)

            let events = sink.captured.filter { $0.event == PushFailureReporter.eventName }
            #expect(events.count == 2)
            #expect(events.map { $0.properties["stage"]?.jsonValue as? String } == ["apns", "upload"])
            #expect(events.first?.properties["reason"]?.jsonValue as? String == "no network")
        }
    }

    /// The APNs stage is throttled to once a local day. Registration fails
    /// on every launch with no network, and one event per offline app open
    /// is a graph of how often that person opened the app in a tunnel.
    @Test func theApnsStageReportsOncePerDay() async {
        await withSinkAsync { sink in
            let defaults = UserDefaults(suiteName: "PushFailure.\(UUID().uuidString)")!
            let monday = Date(timeIntervalSince1970: 1_800_000_000)

            #expect(PushFailureReporter.report(
                stage: .apns, reason: "offline", defaults: defaults, now: monday))
            // Three more launches the same day, all silent.
            for hour in 1...3 {
                #expect(PushFailureReporter.report(
                    stage: .apns, reason: "offline", defaults: defaults,
                    now: monday.addingTimeInterval(Double(hour) * 3600)) == false)
            }
            // Tomorrow it speaks again.
            #expect(PushFailureReporter.report(
                stage: .apns, reason: "offline", defaults: defaults,
                now: monday.addingTimeInterval(86_400 * 2)))

            #expect(sink.captured.filter { $0.event == PushFailureReporter.eventName }.count == 2)
        }
    }

    /// The upload stage is NOT throttled: it only runs when there is a
    /// genuinely new token to send, which is rare, and losing one of those
    /// would hide a real backend failure.
    @Test func theUploadStageIsNotThrottled() async {
        await withSinkAsync { sink in
            let defaults = UserDefaults(suiteName: "PushFailure.\(UUID().uuidString)")!
            let monday = Date(timeIntervalSince1970: 1_800_000_000)
            for _ in 0..<3 {
                #expect(PushFailureReporter.report(
                    stage: .upload, reason: "HTTP 500", defaults: defaults, now: monday))
            }
            #expect(sink.captured.filter { $0.event == PushFailureReporter.eventName }.count == 3)
        }
    }

    @Test func theApnsThrottleRuleIsPure() {
        #expect(PushFailureReporter.shouldReportAPNsFailure(dayKey: "2026-09-26", lastReported: nil))
        #expect(!PushFailureReporter.shouldReportAPNsFailure(
            dayKey: "2026-09-26", lastReported: "2026-09-26"))
        #expect(PushFailureReporter.shouldReportAPNsFailure(
            dayKey: "2026-09-27", lastReported: "2026-09-26"))
    }

    /// A reminder iOS REFUSED is not a reminder that was scheduled. The
    /// event used to fire before `add`, so a full 64-request pool produced
    /// a clean-looking count of notifications that do not exist.
    @MainActor
    @Test func reminderScheduledDoesNotFireWhenTheAddIsRefused() async {
        struct PoolFull: Error {}
        let id = "analytics-\(UUID().uuidString)"
        await withSinkAsync { sink in
            let center = FakeChallengeNotificationCenter()
            center.addError = PoolFull()
            let scheduler = makeScheduler(center)

            await scheduler.sync(open: [upcomingChallenge(id: id)])

            #expect(center.added.isEmpty)
            #expect(reminderEvents(sink, challengeId: id).isEmpty,
                    "a refused add must not report a scheduled reminder")

            // And once iOS accepts them, the events arrive as normal.
            center.addError = nil
            await scheduler.sync(open: [upcomingChallenge(id: id)])
            #expect(reminderEvents(sink, challengeId: id).count == 4)
        }
    }

    /// Two syncs racing each other — Settings' toggle re-sync against a
    /// foreground refresh, or a create against the permission ask that
    /// follows it. The scheduler serializes them, so the second one reads a
    /// pending list that already contains the first one's reminders and
    /// fires nothing. With a slow `add` and no serialization this reported
    /// six scheduled reminders for three notifications.
    @MainActor
    @Test func overlappingSyncsDoNotDoubleReportScheduledReminders() async {
        let id = "analytics-\(UUID().uuidString)"
        await withSinkAsync { sink in
            let center = FakeChallengeNotificationCenter()
            center.addDelayNanoseconds = 20_000_000   // 20 ms per add
            let scheduler = makeScheduler(center)

            async let a: Void = scheduler.sync(open: [upcomingChallenge(id: id)])
            async let b: Void = scheduler.sync(open: [upcomingChallenge(id: id)])
            _ = await (a, b)

            #expect(reminderEvents(sink, challengeId: id).count == 4)
            #expect(Set(center.pending.map(\.identifier)).count == 4)
        }
    }

    // MARK: - Catch share funnel (CatchShareAnalytics)

    /// Every step of the share funnel lands under its own name, with the
    /// step's fields plus the shared rarity / has_photo context. The plane is
    /// legendary with a photo so other suites' share events (the snapshot
    /// sheet uses a common, photo-less plane) can't be mistaken for these.
    @Test func catchShareFunnelEventsCarryTheirFieldsAndContext() {
        withSink { sink in
            let plane = CardPlane(callsign: "RCH4521", model: "KC-10A", carrier: "USAF",
                                  rarity: .legendary, type: .mil)
            let a = CatchShareAnalytics(plane: plane, hasCatchPhoto: true, source: .reveal)
            a.sheetOpened()
            a.formatSelected(.story, via: "swipe")
            a.destinationTapped("save_photos", format: .story)
            a.completed("save_photos", format: .story, method: "saved")
            a.cancelled("more", format: .post)
            a.failed("save_photos", format: .story, reason: "photos_denied")
            a.sheetClosed(shared: true, formatsViewed: 2, lastFormat: .story)

            let mine = sink.captured.filter {
                $0.event.hasPrefix("catch_share_")
                    && $0.properties["rarity"]?.jsonValue as? String == Rarity.legendary.label
                    && $0.properties["has_photo"]?.jsonValue as? Bool == true
            }
            func props(_ event: String) -> [String: Any]? {
                mine.first { $0.event == event }?.properties.mapValues(\.jsonValue)
            }
            #expect(mine.map(\.event) == [
                "catch_share_opened", "catch_share_format_selected",
                "catch_share_destination_tapped",
                "catch_share_completed", "catch_share_cancelled",
                "catch_share_failed", "catch_share_closed",
            ])
            #expect(props("catch_share_format_selected")?["format"] as? String == "story")
            #expect(props("catch_share_format_selected")?["via"] as? String == "swipe")
            #expect(props("catch_share_destination_tapped")?["destination"] as? String == "save_photos")
            #expect(props("catch_share_completed")?["method"] as? String == "saved")
            #expect(props("catch_share_completed")?["format"] as? String == "story")
            #expect(props("catch_share_cancelled")?["destination"] as? String == "more")
            #expect(props("catch_share_failed")?["reason"] as? String == "photos_denied")
            #expect(props("catch_share_closed")?["shared"] as? Bool == true)
            #expect(props("catch_share_closed")?["formats_viewed"] as? Int == 2)
            #expect(props("catch_share_closed")?["last_format"] as? String == "story")
            // Every step names the screen that opened the sheet.
            #expect(mine.allSatisfy { $0.properties["source"]?.jsonValue as? String == "reveal" })
        }
    }

    /// The DEBUG simulated reveal's share funnel is muted: nothing captured.
    @Test func mutedCatchShareSendsNothing() {
        withSink { sink in
            let plane = CardPlane(callsign: "SIM0001", model: "Sim", carrier: nil,
                                  rarity: .epic, type: .mil)
            let a = CatchShareAnalytics(plane: plane, hasCatchPhoto: false, source: .reveal, muted: true)
            a.sheetOpened()
            a.formatSelected(.story, via: "swipe")
            a.sheetClosed(shared: false, formatsViewed: 1, lastFormat: .story)
            #expect(!sink.captured.contains {
                $0.event.hasPrefix("catch_share_")
                    && $0.properties["rarity"]?.jsonValue as? String == Rarity.epic.label
            })
        }
    }

    /// The three entry points report distinct `source` values.
    @Test func catchShareOpenedCarriesItsSource() {
        withSink { sink in
            let plane = CardPlane(callsign: "RCH4522", model: "KC-46A", carrier: "USAF",
                                  rarity: .legendary, type: .mil)
            for source in [CatchShareAnalytics.Source.detail, .reveal, .multiReveal] {
                CatchShareAnalytics(plane: plane, hasCatchPhoto: false, source: source).sheetOpened()
            }
            let sources = sink.captured
                .filter { $0.event == "catch_share_opened"
                    && $0.properties["rarity"]?.jsonValue as? String == Rarity.legendary.label
                    && $0.properties["has_photo"]?.jsonValue as? Bool == false }
                .compactMap { $0.properties["source"]?.jsonValue as? String }
            #expect(sources == ["detail", "reveal", "multi_reveal"])
        }
    }

    /// A roster-bump reseed fires `trophy_unlocked` (via "reseed") for each
    /// trophy it newly acknowledges, and only those — so the fix landing is
    /// visible in analytics even though no toast is shown. The achievement
    /// ids are unique to this test (the sink is global).
    @MainActor
    @Test func rosterReseedFiresTrophyUnlockedViaReseed() {
        let tag = "reseed-\(UUID().uuidString.prefix(8))"
        let old = Achievement(id: "\(tag)-old", title: "Old", summary: "", tiers: [.init(tier: .gold, at: 1)], progress: { $0.totalCatches })
        let added = Achievement(id: "\(tag)-new", title: "New", summary: "", tiers: [.init(tier: .gold, at: 1)], progress: { $0.totalCatches })
        let ledger = UserDefaultsTrophyLedger(defaults: UserDefaults(suiteName: "test.\(tag)")!)
        let suite = UserDefaults(suiteName: "test.\(tag).facts")!
        let events = TrophyEventStore(defaults: suite)
        let standing = LeaderboardStandingCache(defaults: suite)
        let hangar = [Catch(icao24: "abc123", callsign: nil, model: nil, manufacturer: nil,
                            caughtAt: Date(timeIntervalSince1970: 1_716_000_000),
                            observerLat: 0, observerLon: 0, slantDistanceMeters: 0)]
        withSink { sink in
            TrophyUnlockCenter(ledger: ledger, roster: [old], events: events, standing: standing,
                               rosterVersion: 1).enqueueNewUnlocks(from: hangar)
            let new = TrophyUnlockCenter(ledger: ledger, roster: [old, added], events: events,
                                         standing: standing, rosterVersion: 2)
            new.enqueueNewUnlocks(from: hangar)
            // The reseed queues the grant as a normal card; presenting it must
            // NOT fire a second `trophy_unlocked` (the tier is already acknowledged).
            #expect(new.pendingEvents.map(\.achievementID) == ["\(tag)-new"])
            new.markShown(new.head!)
            let mine = sink.captured.filter {
                $0.event == "trophy_unlocked"
                    && ($0.properties["achievement"]?.jsonValue as? String)?.hasPrefix(tag) == true
            }
            #expect(mine.map { $0.properties["achievement"]?.jsonValue as? String } == ["\(tag)-new"])
            #expect(mine.first?.properties["via"]?.jsonValue as? String == "reseed")
        }
    }

    /// More than three reseed grants become one recap, but analytics still
    /// fires `trophy_unlocked` (via "reseed") once per grant.
    @MainActor
    @Test func bigRosterReseedRecapsButStillFiresOncePerGrant() {
        let tag = "bigreseed-\(UUID().uuidString.prefix(8))"
        func ach(_ n: String) -> Achievement {
            Achievement(id: "\(tag)-\(n)", title: n, summary: "", tiers: [.init(tier: .gold, at: 1)], progress: { $0.totalCatches })
        }
        let old = ach("old")
        let added = ["a", "b", "c", "d"].map(ach)
        let ledger = UserDefaultsTrophyLedger(defaults: UserDefaults(suiteName: "test.\(tag)")!)
        let suite = UserDefaults(suiteName: "test.\(tag).facts")!
        let events = TrophyEventStore(defaults: suite)
        let standing = LeaderboardStandingCache(defaults: suite)
        let hangar = [Catch(icao24: "abc123", callsign: nil, model: nil, manufacturer: nil,
                            caughtAt: Date(timeIntervalSince1970: 1_716_000_000),
                            observerLat: 0, observerLon: 0, slantDistanceMeters: 0)]
        withSink { sink in
            TrophyUnlockCenter(ledger: ledger, roster: [old], events: events, standing: standing,
                               rosterVersion: 1).enqueueNewUnlocks(from: hangar)
            let new = TrophyUnlockCenter(ledger: ledger, roster: [old] + added, events: events,
                                         standing: standing, rosterVersion: 2)
            new.enqueueNewUnlocks(from: hangar)
            #expect(new.pendingEvents.isEmpty)
            #expect(new.pendingRecap?.achievements.map(\.id) == added.map(\.id))
            let mine = sink.captured.filter {
                $0.event == "trophy_unlocked"
                    && ($0.properties["achievement"]?.jsonValue as? String)?.hasPrefix(tag) == true
            }
            #expect(mine.count == 4)
            #expect(mine.allSatisfy { $0.properties["via"]?.jsonValue as? String == "reseed" })
        }
    }

    // MARK: - reveal_dismissed (lives here for the same reason)

    @Test @MainActor func revealDismissedSendsOnceAndMutedSendsNothing() {
        withSink { sink in
            let appeared = Date(timeIntervalSince1970: 1_000)
            RevealDismissAnalytics.capture(method: .viewInHangar, appearedAt: appeared,
                                           now: appeared.addingTimeInterval(2), muted: false)
            RevealDismissAnalytics.capture(method: .continue, appearedAt: appeared,
                                           now: appeared.addingTimeInterval(2), muted: true)
            let mine = sink.captured.filter { $0.event == "reveal_dismissed" }
            #expect(mine.count == 1)
            #expect(mine.first?.properties["method"]?.jsonValue as? String == "view_in_hangar")
            #expect(mine.first?.properties["dwell_ms"]?.jsonValue as? Int == 2000)
        }
    }

    @Test func messagesComposerResultMapsToFunnelOutcome() {
        #expect(CatchShareAnalytics.outcome(.sent) == .completed)
        #expect(CatchShareAnalytics.outcome(.cancelled) == .cancelled)
        #expect(CatchShareAnalytics.outcome(.failed) == .failed)
    }
}

// MARK: - No-op when keyless

@Suite("Analytics keyless no-op", .serialized)
struct AnalyticsKeylessTests {
    // With no _testSink installed and no PostHogAPIKey in the test bundle, the
    // production sink is nil — every call must be a silent no-op (no crash).
    @Test func captureAndIdentifyAreNoOpWithoutKey() {
        let previous = Analytics._testSink
        defer { Analytics._testSink = previous }
        Analytics._testSink = nil

        Analytics.capture("keyless_event", ["should": .string("drop")])
        Analytics.identify("keyless-id", handle: "nobody")
        Analytics.flush()
        // Absence of crash IS the test.
    }
}
