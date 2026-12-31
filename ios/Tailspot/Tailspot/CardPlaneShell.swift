//
//  CardPlaneShell.swift
//  Tailspot
//
//  The plane an early reveal shell shows: tap-time feed data, before any
//  `Catch` row exists. Outside ContentView so its one hard rule (no route)
//  has a test.
//

import Foundation

extension CardPlane {
    /// Tap-time `CardPlane` for the early reveal SHELL — built from the live
    /// observation plus whatever metadata is already cached, BEFORE any row
    /// exists (CardPlane's documented pre-persistence path). Mirrors
    /// ContentView's `cardPlane(from:observed:)` field-for-field where the
    /// data exists at tap time; photo and guess fields start empty, and the
    /// loader swaps in the full row-built snapshot when the pipeline finishes.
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
    /// `isFirstOfType` is asked with the resolved typecode. `pressSize` is the
    /// multi-catch shell's override: each fresh plane of a run shows its
    /// multi-catch bonus from the start.
    static func shell(
        observed: ObservedAircraft, metadata: AircraftMetadata?,
        isFirstOfType: (String?) -> Bool, pressSize: Int = 1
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
            isFirstOfType: isFirstOfType(typecode),
            pressSize: pressSize,
            notable: aircraft.notable,
            icao24: aircraft.icao24,
            registration: aircraft.registration ?? metadata?.registration
        )
    }
}
