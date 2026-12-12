//
//  HangarRestoreDeclineTests.swift
//  TailspotTests
//
//  "Not now" on the restore offer is remembered across launches. Before
//  this the full-screen offer came back on every cold launch for as long as
//  the Hangar stayed empty.
//

import Testing
import Foundation
import SwiftData
@testable import Tailspot

@Suite("Hangar restore decline")
@MainActor
struct HangarRestoreDeclineTests {

    private func makeSuite() -> (name: String, defaults: UserDefaults) {
        let name = "test.restoredecline.\(UUID().uuidString)"
        return (name, UserDefaults(suiteName: name)!)
    }

    @Test func neverDeclinedMayOffer() {
        #expect(HangarRestoreManager.mayOffer(declinedAt: nil, now: Date()))
    }

    @Test func aRecentDeclineKeepsTheOfferAway() {
        let declined = Date(timeIntervalSince1970: 1_760_000_000)
        #expect(!HangarRestoreManager.mayOffer(declinedAt: declined, now: declined.addingTimeInterval(60)))
        #expect(!HangarRestoreManager.mayOffer(declinedAt: declined, now: declined.addingTimeInterval(6.9 * 86_400)))
    }

    /// The launch prompt is still the only way to restore, so it has to
    /// come back eventually.
    @Test func theOfferReturnsAfterTheQuietPeriod() {
        let declined = Date(timeIntervalSince1970: 1_760_000_000)
        let later = declined.addingTimeInterval(Double(HangarRestoreManager.declineQuietDays) * 86_400)
        #expect(HangarRestoreManager.mayOffer(declinedAt: declined, now: later))
    }

    @Test func aDeclineInTheFutureDoesNotSilenceTheOffer() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        #expect(HangarRestoreManager.mayOffer(declinedAt: now.addingTimeInterval(86_400), now: now))
    }

    @Test func notNowOnTheOfferIsPersisted() {
        let (name, defaults) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let manager = HangarRestoreManager(defaults: defaults)
        manager._setPhaseForSnapshot(.offer(total: 4_000))
        manager.decline()
        #expect(manager.phase == .idle)
        #expect(defaults.object(forKey: HangarRestoreManager.declinedAtKey) is Date)
    }

    /// Dismissing a FAILED restore is not a "no": the user wanted their
    /// catches back, so the next launch offers again.
    @Test func dismissingAFailedRestoreIsNotADecline() {
        let (name, defaults) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let manager = HangarRestoreManager(defaults: defaults)
        manager._setPhaseForSnapshot(.failed(total: 4_000))
        manager.decline()
        #expect(manager.phase == .idle)
        #expect(defaults.object(forKey: HangarRestoreManager.declinedAtKey) == nil)
    }

    /// A row deleted while the background press-size scan ran must be
    /// skipped when the fixes are applied, not read.
    @Test func pressSizeFixForADeletedRowIsSkipped() async throws {
        let container = try ModelContainer(
            for: Catch.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        TestContainerRetention.retain(container)
        let context = container.mainContext
        let press = Date(timeIntervalSince1970: 1_760_000_000)
        let rows = ["aaa001", "aaa002"].map {
            Catch(icao24: $0, callsign: nil, model: nil, manufacturer: nil, caughtAt: press,
                  observerLat: 37.87, observerLon: -122.27, slantDistanceMeters: 8_000)
        }
        rows.forEach(context.insert)
        try context.save()
        let fixes = await HangarBackgroundWork.pressSizeFixes(in: container)
        #expect(fixes.count == 2)
        context.delete(rows[0])
        try context.save()
        HangarBackgroundWork.apply(fixes, in: context)
        let left = try context.fetch(FetchDescriptor<Catch>())
        #expect(left.map(\.icao24) == ["aaa002"])
        #expect(left.first?.pressSize == 2)
    }
}
