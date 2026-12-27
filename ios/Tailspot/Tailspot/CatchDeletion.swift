//
//  CatchDeletion.swift
//  Tailspot
//
//  Deleting one catch, the single path both Hangar delete sites use (the
//  row's long-press menu and the detail screen's trash button).
//
//  It deletes exactly the catch you are looking at. A Hangar row can hold
//  several catches of one airframe (Southwest flies one 737 under many
//  flight numbers), and both surfaces show only the most recent one, so
//  until 2026-11-05 a delete silently took the earlier, unseen catches and
//  their photos with it.
//

import Foundation
import SwiftData
import os

enum CatchDeletion {
    /// Removes `c`'s photo file, its SwiftData row, and (queued, retried
    /// offline) its server copy. Returns false if the local save failed.
    /// `deleteRemotely` is injectable so tests don't touch the network.
    /// `fireEvent` is a test seam; nil sends the real `catch_deleted`.
    @discardableResult
    static func delete(
        _ c: Catch,
        in context: ModelContext,
        deleteRemotely: (([String]) -> Void)? = nil,
        fireEvent: ((Catch) -> Void)? = nil
    ) -> Bool {
        // The real sender is resolved here, not as a default argument: a
        // default argument is evaluated outside the main actor, which the
        // compiler warns about (an error in the Swift 6 language mode).
        let deleteRemotely = deleteRemotely ?? { CatchDeletionSync.deleteRemotely($0) }
        // Catch-confirmation telemetry (north-star): a delete is the
        // strongest "didn't keep/trust it" signal. It lives here so both
        // delete buttons send it; until 2026-11-05 the long-press menu
        // didn't, and the metric missed most deletes (one phone: 7 of 21).
        if let fireEvent {
            fireEvent(c)
        } else {
            CatchTelemetry.fireDeleted(icao24: c.icao24, count: 1,
                                       rarity: c.resolvedRarity.rawValue,
                                       source: .hangarDelete)
        }
        // Read everything we need BEFORE the delete — a deleted model's
        // properties can't be read afterwards.
        let serverUuid = c.serverUuid
        let icao24 = c.icao24
        // Drop the photo with the row: deleting only the model orphaned
        // JPEGs in Documents/catches, and rows pointing at dead files
        // rendered placeholder stripes.
        CatchPhotoStore.delete(filename: c.photoFilename)
        // Multi-catch: a plane deleted BEFORE it uploaded never reaches the
        // server, so the server's press is one smaller and the planes caught
        // with it earn a smaller bonus (or none). Lower their stored size to
        // match. A plane that did upload is different: the server keeps the
        // others' bonus after a delete, and so do we.
        if c.uploadedAt == nil, (c.pressSize ?? 1) >= 2 {
            let key = CatchBackfill.pressKey(c.caughtAt)
            let lo = c.caughtAt.addingTimeInterval(-0.002)
            let hi = c.caughtAt.addingTimeInterval(0.002)
            let near = FetchDescriptor<Catch>(
                predicate: #Predicate { $0.caughtAt >= lo && $0.caughtAt <= hi })
            for sibling in (try? context.fetch(near)) ?? []
            where sibling !== c && CatchBackfill.pressKey(sibling.caughtAt) == key {
                guard let size = sibling.pressSize, size >= 2 else { continue }
                sibling.pressSize = size > 2 ? size - 1 : nil
            }
        }
        context.delete(c)
        var saved = true
        do { try context.save() } catch {
            saved = false
            Log.adsb.error("Catch delete failed for \(icao24, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        // Off the server too, so it stops counting toward the leaderboard
        // and challenge scores.
        if let serverUuid { deleteRemotely([serverUuid]) }
        return saved
    }
}
