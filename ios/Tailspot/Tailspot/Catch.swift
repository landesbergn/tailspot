//
//  Catch.swift
//  Tailspot
//
//  The persisted record of "user tapped Catch on this aircraft."
//
//  Stored via SwiftData. SwiftData is Apple's modern persistence
//  framework (iOS 17+): you annotate a class with @Model and it
//  generates the database schema, change tracking, and query API
//  for you. Compared to Core Data it removes the boilerplate
//  (xcdatamodeld file, NSManagedObject subclasses) and integrates
//  natively with SwiftUI's @Query / .modelContainer modifiers.
//
//  v1 keeps the schema flat and stores everything we know at catch
//  time — including the metadata snapshot — so the Hangar list view
//  doesn't have to re-fetch anything. Future migrations can split
//  this into joined tables if it grows.
//
//  @Model classes are reference types (final class) and isolated to
//  the actor of the ModelContext that holds them. The repo's
//  MainActor-default isolation under Xcode 26 means Catch instances
//  are MainActor — which matches reality: every write happens on the
//  main context. The off-main readers (HangarBackgroundWork,
//  GuessRecreditReader) use their own contexts and hand back plain values.
//

import Foundation
import CoreGraphics
import SwiftData

@Model
final class Catch {
    var icao24: String
    var callsign: String?
    var model: String?
    var manufacturer: String?
    /// Airline / operator name as reported by the backend's metadata
    /// endpoint at catch time. Added in Hangar v0 so the collection
    /// can group by airline as well as aircraft type. Optional and
    /// nullable — older rows written before this field existed simply
    /// have nil here (SwiftData lightweight migration).
    var operatorName: String?
    /// Filename (not full path) of the camera frame captured at the
    /// moment of the catch, saved at
    /// `Documents/catches/<filename>.jpg`. Optional — catches written
    /// before auto-catch shipped have nil; catches where the camera
    /// capture failed also have nil. The file-on-disk approach keeps
    /// photo bytes out of the SwiftData store so the DB doesn't bloat
    /// as the collection grows.
    var photoFilename: String?
    var caughtAt: Date
    /// The local calendar day this catch belongs to ("yyyy-MM-dd"), frozen
    /// in the device's timezone at insert. Streak math prefers this over
    /// re-deriving from `caughtAt` so changing timezones later can't
    /// reshuffle which day a catch counts for (see Streaks.swift, rule 1).
    /// Optional + nil-default for SwiftData lightweight migration;
    /// pre-existing rows fall back to current-zone derivation on read.
    /// Stamped in `init`, which also covers the Hangar-restore path
    /// (best-effort from the restored `caughtAt` — the original zone is
    /// unrecoverable there).
    var caughtDayKey: String?
    var observerLat: Double
    var observerLon: Double
    var slantDistanceMeters: Double
    /// Rarity tier snapshotted at catch time. Persisted as the raw
    /// string value so SwiftData doesn't care about the Swift enum.
    /// Optional + nil-by-default so lightweight migration covers
    /// pre-existing rows; the `resolvedRarity` computed property
    /// backfills via the classifier when nil.
    var rarity: String?
    /// Pokédex-style aircraft type snapshotted at catch time. Same
    /// storage strategy as `rarity` — raw string, optional, backfilled
    /// by the classifier when nil.
    var aircraftType: String?
    /// Tail number (registration) from the live feed or backend metadata at catch time —
    /// or recovered later by the detail view's backfill (registration
    /// is a property of the airframe, not the moment). Added 2026-06,
    /// optional + nil-default for lightweight migration.
    var registration: String?
    /// ICAO type designator ("B77W") — the key into AircraftNaming's
    /// DOC 8643 table. Same migration strategy as `registration`.
    var typecode: String?
    /// ADS-B emitter category as broadcast at the catch moment (e.g. "A5"
    /// heavy, "A7" rotorcraft). As-observed from the live feed — the FAA-only
    /// metadata endpoint doesn't carry it, so there's no backfill source; old
    /// rows stay nil. Its job is authoritative rotorcraft tagging (A7 → the
    /// "helicopter" tag / Whirlybird trophy) without guessing from brand
    /// strings. Added 2026-06 — optional + nil-default for lightweight migration.
    var category: String?
    /// Aircraft altitude (m MSL) at the catch moment. NEVER backfilled
    /// — the moment is unrecoverable; old rows render "—".
    var altitudeMeters: Double?
    /// Aircraft ground speed (m/s) at the catch moment. Same rules as
    /// `altitudeMeters`.
    var velocityMps: Double?
    /// ICAO airport code (4-letter, e.g. "KSFO") of the flight's ORIGIN at the
    /// catch moment, when the live feed carried a route. Recorded as-observed;
    /// a FULLY-nil route may later heal via `CatchBackfill`'s per-callsign
    /// lookup (2026-07-04, best-effort current filing — see the
    /// frozen-moment exceptions in .claude/rules/ios-catch-model.md). nil for the many routeless catches
    /// (GA/military). Added 2026-06 — optional + nil-default for SwiftData
    /// lightweight migration.
    var originIcao: String?
    /// ICAO airport code (4-letter, e.g. "EGLL") of the flight's DESTINATION at
    /// the catch moment. Same source/semantics/migration as `originIcao`.
    var destIcao: String?
    /// IATA display code (3-letter, e.g. "HND") of the origin, when the route
    /// source carried it — what travelers read; display goes through
    /// `displayOrigin`, which prefers this and falls back to the ICAO code.
    /// Added 2026-07-05 — optional + nil-default for lightweight migration.
    var originIata: String?
    /// IATA display code of the destination. Same as `originIata`.
    var destIata: String?
    /// Human-readable origin airport / city (e.g. "Tokyo Narita"), when the
    /// route source provided it. Same optional/nil-default lightweight-migration
    /// lifecycle as `originIcao`; shown under the ICAO code in the reveal.
    var originName: String?
    /// Human-readable destination airport / city (e.g. "San Francisco").
    var destName: String?
    /// Reverse-geocoded observer place, e.g. "Berkeley, CA". Filled
    /// post-save at catch time (never blocks the catch) or by the
    /// detail-view backfill.
    var placeName: String?
    /// Reverse-geocoded observer COUNTRY — a stable key (ISO country code
    /// when available, else the country display name), e.g. "US". Same
    /// fill-if-nil lifecycle as `placeName` (post-save at catch time or the
    /// detail-view backfill). Drives the Mr. Worldwide trophy (catch in 2+
    /// countries). Added 2026-06 — optional + nil-default for lightweight
    /// migration; pre-existing rows backfill on a later detail-view open.
    var country: String?
    /// Stable per-device UUID for this catch, used as the server-side
    /// idempotency key when uploading to `POST /v1/catches`. Assigned
    /// lazily by `CatchUploader` (not at insert time) so existing rows
    /// stay valid; once set it is never regenerated, so a retry after a
    /// network failure replays the SAME uuid and the server dedupes.
    /// Added WP 1.7 — optional + nil-default for lightweight migration.
    var serverUuid: String?
    /// When this catch was successfully accepted by the backend (fresh
    /// insert OR server-confirmed duplicate). `nil` → still pending
    /// upload; `CatchUploader.uploadPending` fetches exactly the nil
    /// rows. Added WP 1.7 — optional + nil-default for lightweight
    /// migration (every pre-WP-1.7 row is "pending" and uploads on the
    /// next launch, which is the intended backfill behavior).
    var uploadedAt: Date?
    /// Legacy marker written by the retired post-catch authenticity review.
    /// Kept for lightweight schema compatibility; new catches leave it nil
    /// and `CatchUploader` intentionally ignores it so old pending rows can
    /// upload. Added 2026-07-04 — optional + nil-default for migration.
    var suspectReason: String?
    /// Where the caught plane sits inside the saved catch photo, as
    /// NORMALIZED photo coordinates (0…1, top-left origin) — the same point
    /// the composer draws the lock-on bracket around. Lets every photo
    /// display (settled card, reveal, share) anchor its aspect-fill crop on
    /// the plane instead of the frame center, so an off-center plane isn't
    /// cropped out of the hero. nil (pre-field rows / compose failures) →
    /// center crop, the old behavior. Added 2026-07-05 — optional +
    /// nil-default for lightweight migration.
    var photoFocusX: Double?
    var photoFocusY: Double?
    /// Which bonus-round question this catch was asked and ANSWERED —
    /// `"route"` / `"type"` (`GuessKind.rawValue`). nil = the round never
    /// fired for this catch or the user hit SKIP. Written once at answer
    /// time (game-layer PR3) and shipped with the deferred upload, never
    /// mutated after. Like `serverUuid`, not exposed on the init — the
    /// guess happens after the row is born. Added 2026-07 (game-layer
    /// PR2) — optional + nil-default for lightweight migration.
    var guessKind: String?
    /// The guessed VALUE, frozen at answer time: an ICAO airport ident
    /// ("VHHH") for route guesses, an ICAO typecode ("B738") for type
    /// guesses. This — never a verdict — is what `POST /v1/catches`
    /// carries; the server verifies it against its own truth. Same
    /// lifecycle/migration as `guessKind`.
    var guessValue: String?
    /// The LOCAL verdict, frozen at answer time — drives the reveal
    /// ledger and guess trophies offline. The server independently
    /// re-verifies at upload (`UploadCatchResponse.guessCorrect`);
    /// rare drift is accepted (plan §A4, D9 optimistic). Same
    /// lifecycle/migration as `guessKind`.
    var guessCorrect: Bool?
    /// Capture-time targeting context as a JSON `CatchCaptureDiagnostics`
    /// blob: the camera pose, compass accuracy, the caught plane's crosshair
    /// offset, and the other candidates the selector passed over. PURE
    /// DEBUGGING — never read by scoring/display/gates; lets a "wrong plane"
    /// mis-catch be diagnosed from the row (the A319 field case, 2026-07-13)
    /// without a live replay. Written once at catch time, like `serverUuid`
    /// not exposed on the init. Added 2026-07-13 — optional + nil-default for
    /// SwiftData lightweight migration; old rows simply have nil.
    var captureDiagnosticsJSON: String?
    /// When the one-time guess re-credit sweep finished with this row
    /// (`GuessRecreditSweep`): the server re-credited the guess, already
    /// had one, or said it never will. nil = not sent yet. Clients 1.1.0 to
    /// 1.2.2 uploaded each catch before its bonus-round guess resolved, so
    /// the server never saw the guess; the sweep sends it once. Added
    /// 2026-10 — optional + nil-default for lightweight migration.
    var guessRecreditedAt: Date?
    /// How many FRESH planes the shutter press that made this row caught,
    /// this one included (scoring v10, 2026-11-13). 2 or more earns the
    /// multi-catch bonus (`ScoringBonuses.multiCatchBonus`); nil or 1 is a
    /// lone catch. Written once at catch time; rows from before this field
    /// are filled by `CatchBackfill.backfillPressSizes`, which counts the
    /// distinct airframes sharing a `caughtAt` (every row of one press is
    /// stamped with the same instant), the same rule the server uses. Not
    /// on the init. Optional + nil-default for lightweight migration.
    var pressSize: Int?
    /// The server's notable-airframe flag for this plane (NotablePlane.swift):
    /// `notableKind` is the machine category ("team", "government", ...; an
    /// open string), `notableLabel` the user-facing category ("Team plane"),
    /// `notableName` who it is, when known. All nil = not notable. Filled at
    /// catch time from the live feed, and only then: a catch made before the
    /// feature never gains the flag. The upload sends it as `notableClaim`,
    /// and the response confirms or clears it (`applyNotable`: an object
    /// sets, an explicit null clears, a missing key leaves the row alone).
    /// A Hangar restore reads back what the server stored. Read through
    /// `notableInfo`. Not on the init. Added 2026-11, optional + nil-default
    /// for lightweight migration.
    var notableKind: String?
    var notableLabel: String?
    var notableName: String?
    /// The SERVER'S answer for this catch (cards follow the server,
    /// 2026-12-13; ServerScore.swift). The server's registry is the one
    /// answer for a plane's type, and the points a card shows must add up
    /// to what the leaderboard counts. Written by `applyServerScore` from
    /// the upload reply, the daily `ServerScoreReconcile` pass over
    /// `GET /v1/catches`, and a Hangar restore. `serverSyncedAt == nil`
    /// means no reply has landed yet (offline catch, upload pending), and
    /// every reader falls back to the phone's own values.
    ///   - `serverTypecode` / `serverRarity`: the server's resolved type and
    ///     tier (either can be nil: an airframe the server can't resolve
    ///     scores as unknown → common).
    ///   - `serverPoints`: the server's total for the catch, every bonus in.
    ///   - `serverFirstOfType` / `serverGuessCorrect` / `serverPressSize`:
    ///     the flags those points were scored with (press size is nil when
    ///     the source didn't carry it).
    ///   - `serverSyncedAt`: when the server values were last written (the
    ///     first reply, or the last time one of them changed).
    /// Optional + nil-default for lightweight migration.
    var serverTypecode: String?
    var serverRarity: String?
    var serverPoints: Int?
    var serverFirstOfType: Bool?
    var serverGuessCorrect: Bool?
    var serverPressSize: Int?
    var serverSyncedAt: Date?
    /// What the phone recorded for the airframe before the server's type
    /// replaced it (audit only; nothing displays these). Written once, the
    /// first time `applyServerScore` changes `typecode`; "" stands for "the
    /// phone had none". Optional + nil-default for lightweight migration.
    var phoneTypecode: String?
    var phoneModel: String?
    var phoneManufacturer: String?
    var phoneAircraftType: String?

    init(
        icao24: String,
        callsign: String?,
        model: String?,
        manufacturer: String?,
        operatorName: String? = nil,
        photoFilename: String? = nil,
        caughtAt: Date,
        observerLat: Double,
        observerLon: Double,
        slantDistanceMeters: Double,
        registration: String? = nil,
        typecode: String? = nil,
        category: String? = nil,
        altitudeMeters: Double? = nil,
        velocityMps: Double? = nil,
        originIcao: String? = nil,
        destIcao: String? = nil,
        originIata: String? = nil,
        destIata: String? = nil,
        originName: String? = nil,
        destName: String? = nil,
        placeName: String? = nil,
        country: String? = nil,
        rarity: Rarity? = nil,
        aircraftType: AircraftType? = nil,
        suspectReason: String? = nil,
        photoFocusX: Double? = nil,
        photoFocusY: Double? = nil
    ) {
        self.suspectReason = suspectReason
        self.photoFocusX = photoFocusX
        self.photoFocusY = photoFocusY
        self.originIata = originIata
        self.destIata = destIata
        self.icao24 = icao24
        self.callsign = callsign
        self.model = model
        self.manufacturer = manufacturer
        self.operatorName = operatorName
        self.photoFilename = photoFilename
        self.caughtAt = caughtAt
        self.caughtDayKey = Streaks.dayKey(for: caughtAt)
        self.observerLat = observerLat
        self.observerLon = observerLon
        self.slantDistanceMeters = slantDistanceMeters
        self.registration = registration
        self.typecode = typecode
        self.category = category
        self.altitudeMeters = altitudeMeters
        self.velocityMps = velocityMps
        self.originIcao = originIcao
        self.destIcao = destIcao
        self.originName = originName
        self.destName = destName
        self.placeName = placeName
        self.country = country
        // If the caller didn't explicitly classify, run the classifier
        // at insert time so the row is born with a stable (rarity, type)
        // pair. Rows written before this field existed end up with nil
        // and get backfilled on read via `resolvedRarity` / `resolvedType`.
        let (autoRarity, autoType) = AircraftClassifier.classify(
            manufacturer: manufacturer,
            model: model,
            operatorName: operatorName
        )
        self.rarity = (rarity ?? autoRarity).rawValue
        self.aircraftType = (aircraftType ?? autoType).rawValue
    }

    /// What `POST /v1/catches` sends as `notableClaim`: true only for a
    /// catch recorded as notable at catch time. The server pays the bonus
    /// only when this is sent and its own list confirms the airframe, so a
    /// catch from before the feature, re-uploaded by this build, earns none.
    /// A Debug test flag never claims: it would look like a forged claim.
    var claimsNotable: Bool { notableKind != nil && notableKind != NotablePlane.testKind }

    /// The notable flag as one value, or nil for an ordinary plane.
    var notableInfo: NotablePlane? {
        let info = NotablePlane(kind: notableKind, label: notableLabel, name: notableName)
        #if !DEBUG
        // A test flag left by a Debug build is not a notable plane.
        if info?.isDebugTest == true { return nil }
        #endif
        return info
    }

    /// Write (or clear, with nil) the notable flag. Returns true when the
    /// row changed, so callers save only when there is something to save.
    @discardableResult
    func setNotable(_ info: NotablePlane?) -> Bool {
        guard info != notableInfo else { return false }
        notableKind = info?.kind
        notableLabel = info?.label
        notableName = info?.name
        return true
    }

    /// Apply the upload response's answer for this catch: an object sets or
    /// corrects the flag, an explicit null clears it (no bonus was paid, so
    /// the card must not show one), and silence (`.unknown`, an older
    /// server) leaves the row alone. Only the three notable fields ever
    /// change. Returns true when the row changed.
    @discardableResult
    func applyNotable(_ verdict: NotableVerdict) -> Bool {
        switch verdict {
        case .unknown: return false
        case .notNotable:
            #if DEBUG
            // A Debug test flag (`NotableDebug`) survives the server's "no",
            // so the test catch can be looked at.
            if notableKind == NotableDebug.testKind { return false }
            #endif
            return setNotable(nil)
        case .notable(let plane): return setNotable(plane)
        }
    }

    /// The airport code to DISPLAY for the origin: the IATA code when we
    /// have it ("HND" — what travelers actually read), falling back to the
    /// ICAO ident ("RJTT"). Every route display site goes through this pair
    /// rather than reading `originIcao` directly (Noah, 2026-07-05).
    var displayOrigin: String? { originIata ?? originIcao }
    /// Display code for the destination. Same preference as `displayOrigin`.
    var displayDest: String? { destIata ?? destIcao }

    /// This catch's `serverUuid`, minted now if it has none. Once set it is
    /// never regenerated, so minting early is safe: the uploader, the guess
    /// hold and analytics all end up holding the same key. Analytics sends it
    /// as `catch_uuid` from the catch moment on (2026-10-31), which is what
    /// lets `catch_card_turned` join back to `catch_performed` in PostHog.
    /// The caller saves; an unsaved uuid is re-minted only if the app dies
    /// before the next save, and then nothing was uploaded under it yet.
    @discardableResult
    func ensureServerUuid() -> String {
        if let serverUuid { return serverUuid }
        let minted = UUID().uuidString
        serverUuid = minted
        return minted
    }

    /// The photo focus as a CGPoint, or nil when either axis is missing
    /// (pre-field rows) — callers treat nil as "center crop".
    var photoFocus: CGPoint? {
        guard let x = photoFocusX, let y = photoFocusY else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// The rarity tier for this airframe. Resolved live from the
    /// typecode (authoritative, like `resolvedType`); when there is NO
    /// typecode it resolves to a single conservative default (`.common`).
    ///
    /// SINGLE-SOURCE RULE: rarity has exactly ONE source — the per-typecode
    /// `rarity` in AircraftTypes.json (`AircraftNaming.rarity(forTypecode:)`).
    /// The exceptions are by airframe and by callsign: the few hexes in
    /// `AircraftNaming.legendaryAirframes` (Air Force One) and a catch whose
    /// callsign is in `AircraftNaming.legendaryCallsigns` (AF1, AF2) are
    /// Legendary whatever their type, matching what the server scores.
    /// The string classifier no longer supplies a rarity here: its curated
    /// ladder diverged from the activity table, so the no-typecode path is a
    /// flat `.common` rather than a second tier ladder. (The classifier still
    /// provides the no-typecode TYPE — see `resolvedType`; only its rarity
    /// output stopped being a rarity source.)
    ///
    /// NOTE: unlike `resolvedType`, this does NOT read the stored
    /// `rarity` snapshot. Rarity floats with the activity table so
    /// re-tiering corrects prior catches on read (spec 2026-06-08) —
    /// the deliberate exception to the frozen-moment rule. The stored
    /// `rarity` string is kept only as an as-caught audit value.
    ///
    /// SERVER FIRST (2026-12-13): once the server has answered for this
    /// catch (`serverSyncedAt`), its tier wins outright, so the card, the
    /// Hangar, trophies and the leaderboard all agree. A nil or unknown
    /// server tier is what the server scored as "unknown" (10 points), so
    /// it reads as `.common`. The live table lookup below is the fallback
    /// only until the first reply lands.
    nonisolated var resolvedRarity: Rarity {
        if serverSyncedAt != nil {
            return serverRarity.flatMap { Rarity(rawValue: $0.lowercased()) } ?? .common
        }
        if let r = AircraftNaming.rarity(forTypecode: typecode, icao24: icao24, callsign: callsign) {
            return r
        }
        return .common
    }

    /// The aircraft type for this airframe.
    ///
    /// Priority:
    ///   1. Typecode → DOC 8643/FAA-derived type from the bundled table.
    ///      Read-time lookup so backfilled catches re-bucket automatically
    ///      when the table is regenerated, without a schema migration.
    ///   2. Stored snapshot (`aircraftType` raw string) — a stable frozen
    ///      value written at catch time from the classifier.
    ///   3. String classifier fallback for pre-typecode rows.
    var resolvedType: AircraftType {
        // Authoritative: typecode → DOC 8643/FAA-derived type.
        if let t = AircraftNaming.aircraftType(forTypecode: typecode) { return t }
        if let raw = aircraftType, let t = AircraftType(rawValue: raw) { return t }
        return AircraftClassifier.classify(
            manufacturer: manufacturer,
            model: model,
            operatorName: operatorName
        ).type
    }

    /// Normalised flight key for the duplicate rule: trimmed + uppercased,
    /// with blank treated as absent. Callsign is the flight identity we can
    /// rely on at catch time — route data arrives late or not at all.
    nonisolated static func flightKey(_ callsign: String?) -> String? {
        Callsign.clean(callsign)?.uppercased()
    }

    /// Returns true when this sighting is a DUPLICATE of one already in the
    /// Hangar (v1.1 narrowed rule, scope R11/R12 — replaces the old
    /// lifetime-per-airframe gate).
    ///
    /// A sighting is a duplicate only when the SAME airframe was already
    /// caught with the SAME callsign on the SAME local calendar day. Any
    /// other repeat — the same airframe tomorrow, or this evening under a
    /// new flight number — is a full catch with its own row, photo, points
    /// and upload. That is what makes a catch streak honest: a regular
    /// spotter's sky repeats tails constantly, and under the old lifetime
    /// gate a day of familiar planes recorded nothing at all.
    ///
    /// Missing callsigns compare as a match (R11/AE8): with no flight
    /// identity on either side there is nothing to distinguish two same-day
    /// sightings of one airframe, and counting them as separate catches
    /// would let a single parked-in-view plane be farmed all afternoon.
    ///
    /// Day identity comes from `Streaks.dayKey(for:)` — the frozen
    /// insert-time label, so a timezone change can't reshuffle which day a
    /// stored row belongs to (Streaks.swift, rule 1). Rows are filtered in
    /// Swift rather than in the `#Predicate` because that frozen-key
    /// fallback isn't expressible in a predicate; the fetch is narrowed to
    /// one icao24 first, so it reads a handful of rows at most.
    nonisolated static func isDuplicate(
        icao24: String,
        callsign: String?,
        on dayKey: String,
        in context: ModelContext
    ) -> Bool {
        let key = icao24.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }
        let predicate = #Predicate<Catch> { $0.icao24 == key }
        let rows = (try? context.fetch(FetchDescriptor<Catch>(predicate: predicate))) ?? []
        let incoming = flightKey(callsign)
        return rows.contains { row in
            guard Streaks.dayKey(for: row) == dayKey else { return false }
            guard let stored = flightKey(row.callsign), let incoming else { return true }
            return stored == incoming
        }
    }

    /// Returns true when this airframe is already in the Hangar at all,
    /// regardless of day or flight. NOT the duplicate gate — it drives
    /// "ENTRY #N", which counts UNIQUE airframes, so a second sighting of a
    /// known tail is a new row but not a new entry number.
    nonisolated static func airframeCaught(icao24: String, in context: ModelContext) -> Bool {
        let key = icao24.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }
        let predicate = #Predicate<Catch> { $0.icao24 == key }
        var descriptor = FetchDescriptor<Catch>(predicate: predicate)
        descriptor.fetchLimit = 1
        return ((try? context.fetch(descriptor).first) != nil)
    }

    /// The airframe field (typecode / registration) to persist on a new catch,
    /// preferring the LIVE position feed over the per-hex metadata endpoint.
    ///
    /// adsb.lol carries `t`/`r` for essentially every airframe — including the
    /// foreign-registered tails the backend's FAA-only `/v1/metadata` cannot
    /// resolve — so the feed value is both more available and as-observed. A
    /// blank string is treated as absent (returns nil) so the fill-only-if-nil
    /// Hangar backfill can still heal the field later from a richer source.
    nonisolated static func preferredAirframeField(feed: String?, metadata: String?) -> String? {
        func cleaned(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        return cleaned(feed) ?? cleaned(metadata)
    }
}

// MARK: - Photo file helpers

/// Filesystem helpers for catch photos. Catches don't ship the photo
/// bytes inside the SwiftData store — they ship a filename. The bytes
/// live in `Documents/catches/<filename>.jpg`, which `Documents/` puts
/// inside the app sandbox.
nonisolated enum CatchPhotoStore {
    /// The directory all catch photos live in. Created lazily.
    ///
    /// Resolved once per launch: this used to run (a Documents lookup plus
    /// a create-directory call) on every `url(forFilename:)`, which the
    /// Hangar's Recent list called on the main thread for every row render.
    /// If the first attempt fails it isn't cached, so a later call retries.
    static func directory() throws -> URL {
        if let resolvedDirectory { return resolvedDirectory }
        return try makeDirectory()
    }

    /// A `static let` is initialized lazily, once, and thread-safely, so it
    /// needs no lock even though this enum is `nonisolated`.
    private static let resolvedDirectory: URL? = try? makeDirectory()

    private static func makeDirectory() throws -> URL {
        let docs = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = docs.appendingPathComponent("catches", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Bake the bracket at `bracketAt` into the still, save it, and warm the
    /// reveal's decode cache. Returns the saved filename and where the plane
    /// sits in the photo (nil when no bracket was drawn).
    ///
    /// Runs detached: the 12 MP decode + bracket bake + JPEG re-encode + disk
    /// write were a synchronous MainActor block (~0.1–0.4 s) that froze the
    /// camera preview mid-capture. `write` is the save, injectable for tests.
    static func composeAndSave(
        _ data: Data, bracketAt position: CGPoint?, screenSize: CGSize,
        icao24: String, at timestamp: Date,
        write: @escaping @Sendable (Data, String, Date) -> String? = {
            CatchPhotoStore.save($0, icao24: $1, at: $2)
        }
    ) async -> (filename: String?, focus: CGPoint?) {
        await Task.detached(priority: .userInitiated) {
            () -> (filename: String?, focus: CGPoint?) in
            let toSave: Data
            var focus: CGPoint? = nil
            if let position {
                let overlay = CatchPhotoComposer.BracketOverlay(
                    screenPosition: position,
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
                // No bracket to bake (missing position or off-frame
                // target) — still normalize orientation and cap the size
                // so a raw 12 MP sensor still never lands in the Hangar
                // verbatim.
                toSave = CatchPhotoComposer.normalizedWithoutBracket(
                    jpegData: data) ?? data
            }
            let filename = write(toSave, icao24, timestamp)
            // Warm the reveal's decode cache while still off-main
            // so the early shell's photo swap-in is a cache hit,
            // not a ~12 MP main-thread decode mid-flap-animation.
            if let filename, let url = CatchPhotoStore.url(forFilename: filename) {
                await RevealPhoto.preloadDecoded(url: url)
            }
            return (filename, focus)
        }.value
    }

    /// Write `data` to a uniquely-named .jpg in the catches dir and
    /// return the bare filename to stash on the `Catch`. Filename
    /// embeds icao + epoch timestamp so it's grep-friendly during
    /// debugging. Returns nil on any file-system error — we never
    /// throw past this point; a Catch can exist without a photo.
    static func save(_ data: Data, icao24: String, at timestamp: Date) -> String? {
        do {
            let dir = try directory()
            // Re-create on every save, not just once per launch: the cached
            // URL doesn't prove the folder still exists, and a missing folder
            // would make every later catch this session photo-less, which
            // can't be recovered in a local-only Hangar. Saves are rare, so
            // the extra call costs nothing that matters.
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let filename = "\(icao24.lowercased())_\(Int(timestamp.timeIntervalSince1970)).jpg"
            let url = dir.appendingPathComponent(filename)
            try data.write(to: url, options: .atomic)
            return filename
        } catch {
            return nil
        }
    }

    /// Resolve a bare filename to the full on-disk URL. Returns nil if
    /// the file isn't present (e.g., user deleted Documents via Files
    /// or the app sandbox got cleared).
    static func url(forFilename filename: String) -> URL? {
        guard let dir = try? directory() else { return nil }
        let candidate = dir.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    /// Where `filename` would live, WITHOUT checking that it exists. For
    /// callers that read the file off the main thread and already handle a
    /// missing one (the list thumbnail: `PhotoThumbnailLoader` returns nil),
    /// so a scrolling row doesn't pay a filesystem check per render.
    static func fileURL(forFilename filename: String) -> URL? {
        (try? directory())?.appendingPathComponent(filename)
    }

    /// Delete the photo file for a Catch being removed, and its cached list
    /// thumbnail. Safe to call with a nil filename (no-op) or a missing
    /// file (no-op).
    static func delete(filename: String?) {
        guard let filename else { return }
        PhotoThumbnailLoader.removeDiskThumbnails(forFilename: filename)
        guard let url = url(forFilename: filename) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
