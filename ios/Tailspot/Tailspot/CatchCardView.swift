//
//  CatchCardView.swift
//  Tailspot
//
//  `CardPlane`, the value object every catch card draws from (the
//  reveal, the settled card, the share cards and the card back), and
//  its builders from a stored Catch or a live aircraft. The standalone
//  card view this file was named for is gone; the name stays so history
//  follows the file.
//

import SwiftUI

// MARK: - Value object

/// Pure presentational input for the catch card. Built from a Catch
/// (most reliable, since it's a frozen snapshot) or from a live
/// ObservedAircraft + AircraftMetadata pair (for the AR catch
/// moment, before persistence). All optionality lives here; the
/// view falls back to em-dashes / hidden lines when fields are nil.
struct CardPlane: Equatable {
    /// What the card names the plane by: the flight callsign, else the tail
    /// number (`Callsign.cardIdentifier`). Display only. It can hold a
    /// registration, so never feed it to an airline or route lookup.
    let callsign: String?
    let model: String?
    let carrier: String?
    let rarity: Rarity
    let type: AircraftType
    /// Optional bits shown in the stat-chip row. Strings (already
    /// formatted) so the view doesn't have to know units.
    let altText: String?
    let speedText: String?
    let distText: String?
    /// Optional URL for a hero photo. When nil we render a striped
    /// placeholder in the rarity tint (matches the design's
    /// PhotoPlaceholder when Planespotters hasn't returned).
    let photoURL: URL?
    /// Where the plane sits in the local catch photo (normalized 0…1;
    /// `Catch.photoFocus`) — anchors the hero's aspect-fill crop on the
    /// plane. nil → center crop (pre-focus rows, remote photos).
    let photoFocus: CGPoint?
    /// Route DISPLAY codes, when the catch carried a route. Builders pass
    /// the traveler-readable code (IATA preferred — "HND" — falling back to
    /// ICAO "RJTT"; see `Catch.displayOrigin`): CardPlane is a presentation
    /// model, so the field keeps its historical name but holds whichever
    /// code should render. The optional human-readable names ("Tokyo" /
    /// "San Francisco") render under them. nil route → slant distance.
    let originIcao: String?
    let destIcao: String?
    let originName: String?
    let destName: String?
    /// Whether this is the observer's first catch of this typecode.
    /// Drives the reveal's "FIRST OF TYPE" ledger line. Display-only —
    /// the backend is authoritative for the awarded bonus.
    let isFirstOfType: Bool
    /// The bonus-round question this catch answered CORRECTLY (game-layer
    /// PR3; route-only per Noah 2026-07-09) — drives the reveal's
    /// "25% ROUTE BONUS +N" ledger line. nil when no round fired, was skipped,
    /// or was wrong (a wrong guess shows no reveal line — the guess screen
    /// already flashed the miss). Mirrors `isFirstOfType`: display-only,
    /// computed off the frozen `Catch` row; the backend re-verifies and is
    /// authoritative for the awarded bonus.
    let guessKind: GuessKind?
    /// The guess bonus amount to show in the ledger, 0 when none/wrong.
    /// Computed off the row's live base via `ScoringBonuses.guessBonus` so it
    /// re-tiers with the base like `firstOfType` does.
    let guessBonusPoints: Int
    /// How many fresh planes the press that made this catch caught (1 = a
    /// lone catch). Drives the "DOUBLE CATCH +N" ledger line via
    /// `ScoringBonuses.multiCatchBonus`. Display-only, like `isFirstOfType`.
    let pressSize: Int
    /// The server's notable-airframe flag, when this plane carries one.
    /// Drives the gold notable plate and the "NOTABLE PLANE +N" ledger line.
    let notable: NotablePlane?
    /// The airframe's hex id, when the builder knows it. The share copy's
    /// fallback for a callsign-less catch ("Caught A1B2C3 · Cessna 172"),
    /// so every share path names the plane the way the Hangar detail does.
    let icao24: String?
    /// The server's total for this catch, once it has answered
    /// (`Catch.syncedServerPoints`). When set, the ledger's TOTAL is this
    /// number and the breakdown lines are fitted to it (`PointsLedger`);
    /// nil (the reveal at catch time, an offline catch) keeps the phone's
    /// own sum.
    let serverPoints: Int?
    /// When the catch happened, for the guess line's era. nil = now (the
    /// reveal).
    let caughtAt: Date?
    /// False when `pressSize` is only the phone's count and the server's
    /// answer hasn't confirmed the press (`Catch.multiCatchConfirmed`): the
    /// ledger fit then drops the multi-catch line first.
    let multiCatchConfirmed: Bool
    /// The tail number on its own, when the catch has one. `callsign` shows
    /// it only for a flight with no callsign; the photo share image prints
    /// it next to the operator either way.
    let registration: String?
    /// Where the catch was made ("Berkeley, CA"; `Catch.placeName`). nil
    /// until the reverse geocode has answered, and for the reveal shell.
    /// `var` so the reveal can add a place that landed after its snapshot
    /// was built (`CatchRevealView.sharePlane`).
    var placeName: String?

    /// The card's points breakdown. `isFirstOfType` overrides the plane's
    /// own flag (SettledCatchCard takes it as a separate input).
    func ledger(isFirstOfType: Bool? = nil) -> PointsLedger {
        PointsLedger.make(
            base: rarity.basePoints,
            firstOfType: isFirstOfType ?? self.isFirstOfType,
            guess: guessKind.map { ($0, guessBonusPoints) },
            pressSize: pressSize,
            notable: notable != nil,
            serverTotal: serverPoints,
            multiCatchConfirmed: multiCatchConfirmed)
    }

    init(
        callsign: String?,
        model: String?,
        carrier: String?,
        rarity: Rarity,
        type: AircraftType,
        altText: String? = nil,
        speedText: String? = nil,
        distText: String? = nil,
        photoURL: URL? = nil,
        photoFocus: CGPoint? = nil,
        originIcao: String? = nil,
        destIcao: String? = nil,
        originName: String? = nil,
        destName: String? = nil,
        isFirstOfType: Bool = false,
        guessKind: GuessKind? = nil,
        guessBonusPoints: Int = 0,
        pressSize: Int = 1,
        notable: NotablePlane? = nil,
        icao24: String? = nil,
        serverPoints: Int? = nil,
        caughtAt: Date? = nil,
        multiCatchConfirmed: Bool = true,
        registration: String? = nil,
        placeName: String? = nil
    ) {
        self.callsign = callsign
        self.model = model
        self.carrier = carrier
        self.rarity = rarity
        self.type = type
        self.altText = altText
        self.speedText = speedText
        self.distText = distText
        self.photoURL = photoURL
        self.photoFocus = photoFocus
        self.originIcao = originIcao
        self.destIcao = destIcao
        self.originName = originName
        self.destName = destName
        self.isFirstOfType = isFirstOfType
        self.guessKind = guessKind
        self.guessBonusPoints = guessBonusPoints
        self.pressSize = pressSize
        self.notable = notable
        self.icao24 = icao24
        self.serverPoints = serverPoints
        self.caughtAt = caughtAt
        self.multiCatchConfirmed = multiCatchConfirmed
        self.registration = registration
        self.placeName = placeName
    }
}

// MARK: - CardPlane builders

extension CardPlane {
    /// "500 ft" (or "152 m") from meters MSL. Shared by the live catch reveal
    /// and the stored-catch builder so the two can't drift apart. `unit`
    /// defaults to the Settings → UNITS choice; reading it here inside a
    /// SwiftUI body registers the view with Observation, so a change in
    /// Settings re-formats every live card (see UnitPreferences.swift).
    static func altText(fromMeters m: Double?,
                        unit: AltitudeUnit = UnitPreferences.shared.altitude) -> String? {
        m.map { unit.format(meters: $0) }
    }

    /// "200 kt" (or "230 mph" / "370 km/h") from m/s ground speed.
    static func speedText(fromMps v: Double?,
                          unit: SpeedUnit = UnitPreferences.shared.speed) -> String? {
        v.map { unit.format(mps: $0) }
    }

    /// "12.3 km" (or "7.6 mi") from a slant distance — nil (→ the card's
    /// "—") when the distance is the 0 unknown-sentinel.
    /// `Catch.slantDistanceMeters` is non-optional, so rows the server
    /// restored (which never stored a distance) carry 0 instead of nil;
    /// "0.0 km" would read as a plane caught on your head. `unit` defaults
    /// to the Settings → UNITS choice like `altText`.
    static func distText(fromMeters m: Double,
                         unit: DistanceUnit = UnitPreferences.shared.distance) -> String? {
        m > 0 ? unit.format(meters: m) : nil
    }

    /// Build a card from a persisted Catch. Reads the snapshotted
    /// rarity/type (or backfills via classifier when nil), resolves
    /// the model line to its canonical official name, and formats the
    /// alt/speed snapshotted at the catch moment (nil for rows from
    /// before those fields shipped → the card renders "—").
    init(catchRecord c: Catch) {
        let canonical = AircraftNaming.canonical(
            typecode: c.typecode,
            manufacturer: c.manufacturer,
            model: c.model
        )
        self.init(
            callsign: Callsign.cardIdentifier(callsign: c.callsign, registration: c.registration),
            model: canonical.displayName ?? c.model,
            carrier: c.operatorName,
            rarity: c.resolvedRarity,
            type: c.resolvedType,
            altText: Self.altText(fromMeters: c.altitudeMeters),
            speedText: Self.speedText(fromMps: c.velocityMps),
            distText: Self.distText(fromMeters: c.slantDistanceMeters),
            photoURL: c.photoFilename.flatMap { CatchPhotoStore.url(forFilename: $0) },
            // No Hangar here to say first-of-type; the server's flag when
            // it has answered, else none (the old behavior).
            isFirstOfType: c.firstOfTypeShown(local: false),
            guessKind: c.creditedGuessKind,
            guessBonusPoints: c.creditedGuessBonus,
            pressSize: c.scoredPressSize,
            notable: c.notableInfo,
            icao24: c.icao24,
            serverPoints: c.syncedServerPoints,
            caughtAt: c.caughtAt,
            multiCatchConfirmed: c.multiCatchConfirmed
        )
    }
}

extension CardPlane {
    /// The full card for a saved catch: route, place, server score. Used by
    /// the reveal, the Hangar's detail screen and Tailspot Wrapped, so one
    /// catch reads the same on all of them. Route display codes prefer IATA
    /// (`Catch.displayOrigin`/`displayDest`).
    ///
    /// `observed` is the reveal's live observation of the plane: its
    /// readouts and route win over the row's where it has them. It never
    /// touches the identity row (callsign, model, operator) or the notable
    /// flag: a catch not recorded as notable shows no plate.
    static func settled(_ c: Catch, photoURL: URL?, photoFocus: CGPoint?,
                        rarity: Rarity, type: AircraftType, isFirstOfType: Bool,
                        observed: ObservedAircraft? = nil) -> CardPlane {
        let canonical = AircraftNaming.canonical(
            typecode: c.typecode, manufacturer: c.manufacturer, model: c.model)
        let live = observed?.aircraft
        return CardPlane(
            callsign: Callsign.cardIdentifier(callsign: c.callsign, registration: c.registration),
            model: canonical.displayName ?? c.model,
            carrier: Airlines.operatorLabel(operatorName: c.operatorName, callsign: c.callsign),
            rarity: rarity,
            type: type,
            altText: altText(fromMeters: live?.altitudeMeters ?? c.altitudeMeters),
            speedText: speedText(fromMps: live?.velocityMps ?? c.velocityMps),
            distText: distText(fromMeters: observed?.slantDistanceMeters ?? c.slantDistanceMeters),
            photoURL: photoURL,
            photoFocus: photoFocus,
            originIcao: live?.originIata ?? live?.originIcao ?? c.displayOrigin,
            destIcao: live?.destIata ?? live?.destIcao ?? c.displayDest,
            originName: live?.originName ?? c.originName,
            destName: live?.destName ?? c.destName,
            isFirstOfType: isFirstOfType,
            // The points come from the server once it has answered
            // (ServerScore.swift): its guess verdict, press size and total.
            guessKind: c.creditedGuessKind,
            guessBonusPoints: c.creditedGuessBonus,
            pressSize: c.scoredPressSize,
            notable: c.notableInfo,
            icao24: c.icao24,
            serverPoints: c.syncedServerPoints,
            caughtAt: c.caughtAt,
            multiCatchConfirmed: c.multiCatchConfirmed,
            registration: c.registration,
            placeName: c.placeName
        )
    }
}
