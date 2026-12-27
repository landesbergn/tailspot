//
//  TailspotAccountClient.swift
//  Tailspot
//
//  HTTP client for the Tailspot account + leaderboard API (WP 1.7).
//  Handles device registration, handle claiming, catch upload, and
//  leaderboard queries.
//
//  Conventions mirror TailspotBackendClient.swift exactly:
//    - nonisolated struct — pure value type, safe across actors.
//    - Separate wire DTOs (named inner types) insulated from app models.
//    - Errors typed as AccountError (separate from the ADS-B sources'
//      `ADSBSourceError` because `handleTaken` is specific to this layer).
//    - baseURL injectable for tests / local dev.
//
//  Device token is stored in the system Keychain (kSecClassGenericPassword,
//  service "com.landesberg.tailspot", account "deviceToken") via the
//  KeychainStore helper below. Device ID (a UUID string, not a secret) is
//  stored via DeviceID — Keychain source of truth (account "deviceId") with a
//  UserDefaults mirror — so it survives reinstall. The token is never written
//  to UserDefaults; it is a credential and must not be plist-exportable.
//

import Foundation
import Security

// MARK: - KeychainStore

/// Minimal Keychain wrapper for a single stored secret. Nonisolated so
/// it can be called from any isolation context. Errors are swallowed
/// into optionals — the caller decides whether a nil read is fatal.
///
/// Layout: kSecClassGenericPassword, service = "com.landesberg.tailspot",
/// account = supplied `account` argument (e.g. "deviceToken").
nonisolated enum KeychainStore {
    static let service = "com.landesberg.tailspot"

    /// Write `secret` to the Keychain. Overwrites any existing value for the same account.
    /// Returns true on success.
    @discardableResult
    static func save(secret: String, account: String) -> Bool {
        let data = Data(secret.utf8)
        // Delete any existing item first (an Add after an existing item returns errSecDuplicateItem).
        let deleteQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        let addQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecValueData: data,
            // Accessible after first unlock — survives device restarts while
            // the app is backgrounded; appropriate for a long-lived bearer token.
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    /// Read the secret for `account`. Returns nil if not found or on error.
    static func load(account: String) -> String? {
        loadWithStatus(account: account).value
    }

    /// Like `load`, but also returns the raw `OSStatus` so callers can tell a
    /// genuine not-found (`errSecItemNotFound`) from a locked/unavailable read
    /// (e.g. `errSecInteractionNotAllowed` before first unlock). `DeviceID`
    /// needs this distinction so a locked read never triggers id regeneration.
    static func loadWithStatus(account: String) -> (value: String?, status: OSStatus) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let string = String(data: data, encoding: .utf8) else {
            return (nil, status)
        }
        return (string, status)
    }

    /// Delete the stored secret for `account`. Safe to call when absent.
    static func delete(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Wire DTOs

/// Response from POST /v1/devices. Internal, not private, so the contract
/// test can decode the backend's recorded reply with this exact type.
nonisolated struct RegisterDeviceResponse: Decodable {
    let deviceId: String
    let deviceToken: String
}

/// Request body for PUT /v1/devices/me/handle. A named type so the contract
/// test encodes the same body `claimHandle` sends.
nonisolated struct ClaimHandleRequest: Encodable {
    let handle: String
}

/// Response from GET /v1/handles/suggestions.
nonisolated struct SuggestHandlesResponse: Decodable {
    let suggestions: [String]
}

/// Request body for POST /v1/catches.
nonisolated struct UploadCatchRequest: Encodable {
    struct Observer: Encodable {
        let lat: Double
        let lon: Double
        let headingDeg: Double?
        let elevationDeg: Double?
        let headingAccuracyDeg: Double?

        // Emit EXPLICIT JSON null for nil pose angles. The synthesized Encodable
        // omits nil optionals (encodeIfPresent), but the backend rejects an
        // ABSENT pose key as malformed (422) — it accepts only a number or an
        // explicit null. Omitting these was the catch-upload 422 storm: every
        // catch sends nil pose (the Catch model never stored it), so every
        // upload was rejected and the leaderboard silently never filled.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(lat, forKey: .lat)
            try c.encode(lon, forKey: .lon)
            if let headingDeg { try c.encode(headingDeg, forKey: .headingDeg) }
            else { try c.encodeNil(forKey: .headingDeg) }
            if let elevationDeg { try c.encode(elevationDeg, forKey: .elevationDeg) }
            else { try c.encodeNil(forKey: .elevationDeg) }
            if let headingAccuracyDeg { try c.encode(headingAccuracyDeg, forKey: .headingAccuracyDeg) }
            else { try c.encodeNil(forKey: .headingAccuracyDeg) }
        }

        enum CodingKeys: String, CodingKey {
            case lat, lon, headingDeg, elevationDeg, headingAccuracyDeg
        }
    }

    /// The caught plane's position, as the backend's catch validator wants it:
    /// lat/lon/altitudeMeters are REQUIRED numbers, `positionTimestamp` is a
    /// number or an explicit null (unix seconds of the ADS-B fix). The server
    /// correlates this against the observer pose to decide plausible /
    /// implausible / unverifiable — see backend/src/catches/validateCatch.ts.
    struct Aircraft: Encodable, Equatable, Sendable {
        let lat: Double
        let lon: Double
        let altitudeMeters: Double
        let positionTimestamp: Double?
        /// Ground track (degrees true) and vertical rate (m/s, climb
        /// positive) at the fix. Optional and OMITTED when nil (additive
        /// 2026-12-12; the server treats absent as unknown). Only the
        /// route-guess check reads them.
        var trackDeg: Double? = nil
        var verticalRateMps: Double? = nil

        // Same explicit-null rule as the pose angles: the backend accepts
        // `positionTimestamp` as a number OR null, and the synthesized
        // Encodable would omit a nil. Spell it out.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(lat, forKey: .lat)
            try c.encode(lon, forKey: .lon)
            try c.encode(altitudeMeters, forKey: .altitudeMeters)
            if let positionTimestamp { try c.encode(positionTimestamp, forKey: .positionTimestamp) }
            else { try c.encodeNil(forKey: .positionTimestamp) }
            try c.encodeIfPresent(trackDeg, forKey: .trackDeg)
            try c.encodeIfPresent(verticalRateMps, forKey: .verticalRateMps)
        }

        enum CodingKeys: String, CodingKey {
            case lat, lon, altitudeMeters, positionTimestamp, trackDeg, verticalRateMps
        }
    }

    /// The bonus-round guess (game-layer PR2): the VALUE the user picked —
    /// an ICAO airport ident for `kind: "route"`, a typecode for
    /// `kind: "type"` — NEVER a verdict. The server verifies it against
    /// its own truth and awards the bonus itself; there is no
    /// "guessedRight" boolean on the wire by design.
    struct Guess: Encodable {
        let kind: String
        let value: String
        /// What the reveal showed the player (additive 2026-12-12). NOT a
        /// claim: the server ignores it for scoring and only logs when its
        /// own verdict differs. Omitted when nil.
        var localCorrect: Bool? = nil
    }

    let catchUuid: String
    let icao24: String
    let callsign: String?
    /// Unix seconds at which the catch occurred.
    let caughtAt: Double
    let observer: Observer
    /// The caught plane's ADS-B position at shutter press, when the row
    /// recorded one. Nil for rows captured before the app stored it (and for
    /// a catch whose plane had dropped out of the observed set) — the server
    /// distinguishes explicit null (accept, verdict "unverifiable") from an
    /// ABSENT key (422), so nil is encoded as null below, never omitted.
    let aircraft: Aircraft?
    /// Optional guess block. Unlike the pose angles (whose ABSENCE is 422),
    /// the backend treats an absent `guess` key as "no guess" — so nil here
    /// is correctly OMITTED, not encoded as null.
    let guess: Guess?
    /// True only for a catch the phone recorded as notable at catch time
    /// (`Catch.claimsNotable`). Sent as `"notableClaim": true`, and the key
    /// is OMITTED otherwise. The server pays the notable bonus only when the
    /// claim is present and its own list confirms the airframe.
    var notableClaim = false

    // Custom Encodable so `aircraft` is either a full object or an EXPLICIT
    // JSON null — never an absent key (the backend 422s that).
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(catchUuid, forKey: .catchUuid)
        try container.encode(icao24, forKey: .icao24)
        // Explicit null, never an absent key: backends before 2026-10-10 422'd
        // a missing callsign, which stranded every catch of a plane with no
        // flight id (military MLAT, much GA) on the phone, retrying forever.
        if let callsign { try container.encode(callsign, forKey: .callsign) }
        else { try container.encodeNil(forKey: .callsign) }
        try container.encode(caughtAt, forKey: .caughtAt)
        try container.encode(observer, forKey: .observer)
        // Present → the object; absent → explicit JSON null (the backend
        // distinguishes `null` from a missing key; null = "no position
        // recorded, still accept, verdict unverifiable").
        if let aircraft { try container.encode(aircraft, forKey: .aircraft) }
        else { try container.encodeNil(forKey: .aircraft) }
        // Guess is the opposite: absent key = "no guess" (the common case);
        // present only when the user actually answered a bonus round.
        try container.encodeIfPresent(guess, forKey: .guess)
        if notableClaim { try container.encode(true, forKey: .notableClaim) }
    }

    enum CodingKeys: String, CodingKey {
        case catchUuid, icao24, callsign, caughtAt, observer, aircraft, guess, notableClaim
    }
}

/// Response from POST /v1/catches (201 or 200).
///
/// `firstOfType` / `guessCorrect` are ADDITIVE keys: older backend payloads
/// (and fixtures) simply lack them, and the synthesized Decodable's
/// `decodeIfPresent` makes them nil — pinned by a decode-regression test so
/// a future "tidy up" can never turn missing-key into a decode failure
/// (the PR #65 old-payload pattern).
nonisolated struct UploadCatchResponse: Decodable {
    let catchId: String
    let points: Int
    let rarity: String?
    let typecode: String?
    let duplicate: Bool
    /// Whether the server counted this as the device's first catch of its
    /// typecode (+50% bonus already included in `points`). Sent by the
    /// backend since the first-of-type regime; decoded since game-layer PR2.
    let firstOfType: Bool?
    /// The SERVER'S verdict on the uploaded guess (nil when the backend
    /// predates game-layer PR1 or no guess was sent — the backend echoes
    /// false for guess-less catches, which is fine: the local ledger reads
    /// the frozen `Catch.guessCorrect`, not this).
    let guessCorrect: Bool?
    /// What the server stored for this catch's notable flag (scoring v11:
    /// `points` already includes its +50% of base). Three states (see
    /// `NotableVerdict`): an object (claim confirmed, bonus paid), an
    /// explicit null (no claim or not confirmed, no bonus), or no key at
    /// all (a backend that predates the feature). The uploader makes the
    /// row's notable fields match it.
    var notable: NotableVerdict = .unknown
    /// Distinct airframes in this catch's shutter press AS OF this call
    /// (scoring v10; `points` already includes the multi-catch bonus for
    /// it). The first row of a press to arrive reports 1, and the server
    /// raises it (and its points) when the siblings land. nil on a backend
    /// that predates the key.
    var pressSize: Int? = nil
}

/// One catch record from GET /v1/catches — the server's copy of a catch this
/// device uploaded, with the airframe joins (registration / clean names) the
/// Hangar-restore path needs to rebuild a `Catch` row. Every optional here is
/// a genuine server nullable (unresolved airframe, no callsign, no guess…);
/// there is deliberately NO photo field — photos were never uploaded.
nonisolated struct RestoredCatchRow: Decodable {
    /// The idempotency uuid the uploader minted (`Catch.serverUuid`) — the
    /// restore key: rows whose uuid already exists locally are skipped.
    let catchUuid: String
    let icao24: String
    let callsign: String?
    let typecode: String?
    /// The server's CURRENT tier for this catch (it re-scores rows after a
    /// registry correction). Cards follow it: see ServerScore.swift.
    let rarity: String?
    let points: Int
    let firstOfType: Bool
    let guessKind: String?
    let guessValue: String?
    let guessCorrect: Bool
    /// Unix seconds (same wire format the upload sent).
    let caughtAt: Double
    let observerLat: Double
    let observerLon: Double
    /// Null for nearly every row — the uploader sends `aircraft: null`.
    let aircraftAltitudeMeters: Double?
    let registration: String?
    let manufacturer: String?
    let model: String?
    /// The notable flag the server stored when this catch was uploaded:
    /// an object, or null / no key (decoded like the upload response, see
    /// `NotableVerdict`). The Hangar restore applies the object and treats
    /// the rest as "not notable".
    var notable: NotableVerdict = .unknown
    /// The press size the server scored this catch with, when the server
    /// sends it (an additive key; nil on servers that predate it).
    var pressSize: Int? = nil
}

/// Response from GET /v1/catches.
nonisolated struct RestoredCatchesResponse: Decodable {
    /// The device's FULL catch count (not the page size) — sizes the restore
    /// prompt and tells the pager when it has everything.
    let total: Int
    let catches: [RestoredCatchRow]
}

/// One row in GET /v1/leaderboard's `entries` array.
nonisolated struct LeaderboardEntry: Decodable, Identifiable {
    let rank: Int
    let handle: String
    let points: Int
    let catches: Int

    var id: String { handle }
}

/// Time window for GET /v1/leaderboard (dynamic-leaderboards PR2). Raw
/// values are the wire values for the `window` query param. The pre-windows
/// backend ignores the param and returns the all-time board — see
/// `LeaderboardResponse.supportsWindows` for the fail-soft detection.
nonisolated enum LeaderboardWindow: String, CaseIterable, Identifiable, Sendable {
    case week, month, all

    var id: String { rawValue }

    /// Segmented-control label (mono ALL-CAPS style).
    var label: String {
        switch self {
        case .week:  return "WEEK"
        case .month: return "MONTH"
        case .all:   return "ALL TIME"
        }
    }
}

/// The caller's own standing in GET /v1/leaderboard (`me` key).
///
/// `weeklyWins` / `monthlyWins` / `everToppedAllTime` are ADDITIVE keys (dynamic-leaderboards
/// backend PR1): old payloads simply lack them and `decodeIfPresent` makes
/// them nil — same old-payload contract as `UploadCatchResponse.firstOfType`.
nonisolated struct MyStanding: Decodable {
    let rank: Int
    let points: Int
    /// How many weekly-champion crowns this device has accumulated — feeds
    /// the Profile laurel ("WEEKLY CHAMPION ×3"). Nil on the old backend.
    let weeklyWins: Int?
    /// How many monthly-champion crowns this device has accumulated. Nil on
    /// backends that predate monthly champion history.
    let monthlyWins: Int?
    /// Whether this device has ever held #1 on the all-time board (fuel for
    /// the PR3 winner trophies; decoded now so the contract is pinned).
    let everToppedAllTime: Bool?
    /// Week window only: this device's FINAL rank in the last closed week
    /// (0 = no points that week). Nil on other windows and older backends.
    /// Read by the weekly recap.
    let lastWeekRank: Int?
    let lastWeekPoints: Int?

    init(rank: Int,
         points: Int,
         weeklyWins: Int? = nil,
         monthlyWins: Int? = nil,
         everToppedAllTime: Bool? = nil,
         lastWeekRank: Int? = nil,
         lastWeekPoints: Int? = nil) {
        self.rank = rank
        self.points = points
        self.weeklyWins = weeklyWins
        self.monthlyWins = monthlyWins
        self.everToppedAllTime = everToppedAllTime
        self.lastWeekRank = lastWeekRank
        self.lastWeekPoints = lastWeekPoints
    }
}

/// One crowned champion from last week (GET /v1/leaderboard `champions`).
/// The array can carry MULTIPLE entries — a shared crown on a points tie.
nonisolated struct LeaderboardChampion: Decodable {
    /// Nil when the champion never claimed a handle → display
    /// "anonymous spotter", never a bare "@".
    let handle: String?
    let points: Int
    /// ISO calendar date ("2026-06-29") — the Monday the crowned week began.
    let weekStart: String?
    /// ISO calendar date for a monthly crown (the first of the won month).
    let monthStart: String?

    init(handle: String?,
         points: Int,
         weekStart: String? = nil,
         monthStart: String? = nil) {
        self.handle = handle
        self.points = points
        self.weekStart = weekStart
        self.monthStart = monthStart
    }
}

/// Full leaderboard response.
///
/// `window` / `resetsAt` / `champions` are ADDITIVE (dynamic-leaderboards
/// backend PR1). **Fail-soft rule:** when `window` is absent the backend
/// predates windows — the tabs hide entirely and the board renders as the
/// single all-time board it always was.
nonisolated struct LeaderboardResponse: Decodable {
    static let displayLimit = 50
    let entries: [LeaderboardEntry]
    /// Public catchers with >0 points in this window, before the row limit.
    /// Optional so older servers still load without an invented count.
    let totalCatchers: Int?

    var displayedEntries: [LeaderboardEntry] {
        Array(entries.lazy.filter { $0.points > 0 }.prefix(Self.displayLimit))
    }

    var additionalCatchers: Int {
        guard let totalCatchers, totalCatchers > Self.displayLimit else { return 0 }
        return totalCatchers - Self.displayLimit
    }
    /// Present when a valid bearer token was sent, even handle-less.
    let me: MyStanding?
    /// "week" | "month" | "all". Absent on the pre-windows backend.
    let window: String?
    /// ISO-8601 instant the current window resets. Null for all-time,
    /// absent on the old backend. Kept as the raw wire string; use
    /// `resetsAtDate` for display math.
    let resetsAt: String?
    /// Last completed week's champion(s). Semantics are three-valued:
    /// nil = old backend or a non-week window (no banner at all);
    /// empty = the week ended with zero catches (the quiet no-champion
    /// line); one-or-more = crowned (shared crown when > 1).
    let champions: [LeaderboardChampion]?
    /// Last completed month's champion(s). Same three-valued semantics as
    /// `champions`, but only populated on the month window.
    let monthlyChampions: [LeaderboardChampion]?

    init(entries: [LeaderboardEntry],
         me: MyStanding?,
         window: String? = nil,
         resetsAt: String? = nil,
         champions: [LeaderboardChampion]? = nil,
         monthlyChampions: [LeaderboardChampion]? = nil,
         totalCatchers: Int? = nil) {
        self.totalCatchers = totalCatchers
        self.entries = entries
        self.me = me
        self.window = window
        self.resetsAt = resetsAt
        self.champions = champions
        self.monthlyChampions = monthlyChampions
    }

    /// The fail-soft signal: the windows-aware backend always echoes
    /// `window`; the old backend never sends it.
    var supportsWindows: Bool { window != nil }

    /// `resetsAt` parsed as an instant (fractional seconds per the pinned
    /// contract, plain ISO-8601 accepted too). Nil when absent/null/unparseable.
    var resetsAtDate: Date? {
        guard let resetsAt else { return nil }
        return Self.fractionalISO8601.date(from: resetsAt)
            ?? Self.plainISO8601.date(from: resetsAt)
    }

    // ISO8601DateFormatter is documented thread-safe; shared statics are fine.
    private static let fractionalISO8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plainISO8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

// MARK: - Client

/// Errors specific to the account API layer.
nonisolated enum AccountError: Error, LocalizedError {
    /// PUT /v1/devices/me/handle returned 409 — the handle is taken.
    case handleTaken
    /// PUT /v1/devices/me/handle returned 422 — the handle failed server
    /// validation (format or profanity blocklist). Terminal for THIS handle:
    /// callers must surface it and never persist/retry the handle (the old
    /// generic-catch path stored rejected handles locally and HandleSyncer
    /// re-claimed them every foreground, forever — GA hardening 2026-07-20).
    case handleNotAllowed
    /// The server returned an unexpected HTTP status.
    case http(status: Int)
    /// A URLSession transport error.
    case transport(Error)
    /// Response body couldn't be decoded.
    case decoding(Error)
    /// No device token available (registration never completed).
    case notRegistered

    var errorDescription: String? {
        switch self {
        case .handleTaken:       return "Handle already taken"
        case .handleNotAllowed:  return "Handle not allowed"
        case .http(let s):       return "HTTP \(s)"
        case .transport(let e):  return "Network error: \(e.localizedDescription)"
        case .decoding(let e):   return "Decode error: \(e.localizedDescription)"
        case .notRegistered:     return "Device not registered — call ensureRegistered() first"
        }
    }
}

// `nonisolated` is required on these file-scope constants: Xcode 26's
// MainActor default isolation makes top-level lets implicitly main-actor-
// bound, and the nonisolated TailspotAccountClient below references them —
// an error under Swift 6 language mode (caught in Noah's IDE build).
/// Keychain account name for the device bearer token.
nonisolated private let deviceTokenKeychainAccount = "deviceToken"

nonisolated struct TailspotAccountClient {
    /// Production API base URL.
    static let defaultBaseURL = URL(string: "https://api.tailspot.app")!

    let baseURL: URL
    private let session: URLSession

    init(baseURL: URL = TailspotAccountClient.defaultBaseURL,
         session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    // MARK: - Stored credentials (token → Keychain, id → UserDefaults)

    /// The device bearer token stored in the Keychain, or nil if not yet registered.
    var storedToken: String? {
        KeychainStore.load(account: deviceTokenKeychainAccount)
    }

    /// The persisted device ID (Keychain-backed via `DeviceID`, with a
    /// UserDefaults mirror), or nil if none is established yet. Read-only — it
    /// does not generate one, so the registration short-circuit reflects true
    /// presence.
    var storedDeviceId: String? {
        DeviceID.currentIfPresent()
    }

    // MARK: - ensureRegistered

    /// Register this device with the backend, persisting the token to Keychain
    /// and the device ID to UserDefaults. Idempotent: if a token is already in
    /// the Keychain the network call is skipped entirely. Returns the device ID.
    ///
    /// Call once on first launch (or after a Keychain wipe). Subsequent calls
    /// return instantly from the Keychain/UserDefaults cache.
    @discardableResult
    func ensureRegistered() async throws -> String {
        // Short-circuit: if both the token (Keychain) and deviceId (UserDefaults)
        // are already present, we're already registered.
        if let existingToken = storedToken,
           let existingId = storedDeviceId,
           !existingToken.isEmpty, !existingId.isEmpty {
            return existingId
        }

        // POST /v1/devices — no auth, no body.
        let url = baseURL.appendingPathComponent("v1/devices")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)

        let data = try await perform(request, expectedStatus: 201)
        let response: RegisterDeviceResponse
        do {
            response = try JSONDecoder().decode(RegisterDeviceResponse.self, from: data)
        } catch {
            throw AccountError.decoding(error)
        }

        // Persist: token → Keychain (secret); id → DeviceID (Keychain source of
        // truth + UserDefaults mirror) so it survives reinstall.
        KeychainStore.save(secret: response.deviceToken, account: deviceTokenKeychainAccount)
        DeviceID.set(response.deviceId)
        // Bridge analytics identity to the canonical server device id the instant
        // it first exists. The PostHog SDK has been capturing under its own
        // anonymous id; this single identify() aliases that anonymous activity
        // into the server-id person (one person, canonical id == backend device
        // id == catches/leaderboard). FIRST registration only — subsequent calls
        // short-circuit above, and identify is call-once, so this never swaps a
        // live identity. The handle is `$set` later at claim / launch self-heal.
        Analytics.identify(response.deviceId)

        return response.deviceId
    }

    // MARK: - claimHandle

    /// Claim or replace the caller's public handle. The backend enforces
    /// case-insensitive uniqueness, the 3–20 char [A-Za-z0-9_] format, and
    /// the profanity blocklist. Throws `AccountError.handleTaken` on 409 and
    /// `AccountError.handleNotAllowed` on 422 (validation/profanity).
    func claimHandle(_ handle: String) async throws {
        guard let token = storedToken else { throw AccountError.notRegistered }

        let url = baseURL.appendingPathComponent("v1/devices/me/handle")
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        request.httpBody = try JSONEncoder().encode(ClaimHandleRequest(handle: handle))

        _ = try await perform(request, expectedStatus: 200,
                              on409: .handleTaken, on422: .handleNotAllowed)
    }

    // MARK: - uploadCatch

    /// Upload a single catch to the backend. `catchUuid` is the caller-supplied
    /// idempotency key — sending the same UUID twice returns the original result
    /// with `duplicate: true`.
    ///
    /// `headingDeg`/`elevationDeg`/`headingAccuracyDeg` and `aircraft` are the
    /// anti-cheat inputs: the observer pose at shutter press and the caught
    /// plane's ADS-B fix. All optional — a row that recorded none of them
    /// sends nulls and validates as "unverifiable", which is exactly what
    /// every catch did before the app started recording them.
    ///
    /// `guessKind`/`guessValue` are the frozen bonus-round guess from the Catch
    /// row (game-layer PR2). The `guess` block is sent only when BOTH are
    /// present and non-empty — the backend 422s a malformed block, and a
    /// half-recorded guess is a bug we'd rather surface as "no guess" than a
    /// rejected catch.
    func uploadCatch(
        catchUuid: String,
        icao24: String,
        callsign: String?,
        caughtAt: Date,
        observerLat: Double,
        observerLon: Double,
        headingDeg: Double?,
        elevationDeg: Double?,
        headingAccuracyDeg: Double?,
        aircraft: UploadCatchRequest.Aircraft? = nil,
        guessKind: String? = nil,
        guessValue: String? = nil,
        guessLocalCorrect: Bool? = nil,
        notableClaim: Bool = false
    ) async throws -> UploadCatchResponse {
        guard let token = storedToken else { throw AccountError.notRegistered }

        let url = baseURL.appendingPathComponent("v1/catches")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let guess: UploadCatchRequest.Guess? = {
            guard let kind = guessKind, !kind.isEmpty,
                  let value = guessValue, !value.isEmpty else { return nil }
            return .init(kind: kind, value: value, localCorrect: guessLocalCorrect)
        }()

        let payload = UploadCatchRequest(
            catchUuid: catchUuid,
            icao24: icao24,
            callsign: callsign,
            caughtAt: caughtAt.timeIntervalSince1970,
            observer: .init(
                lat: observerLat,
                lon: observerLon,
                headingDeg: headingDeg,
                elevationDeg: elevationDeg,
                headingAccuracyDeg: headingAccuracyDeg
            ),
            aircraft: aircraft,
            guess: guess,
            notableClaim: notableClaim
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let data = try await perform(request, expectedStatus: 201, alsoAccept: 200)
        do {
            return try JSONDecoder().decode(UploadCatchResponse.self, from: data)
        } catch {
            throw AccountError.decoding(error)
        }
    }

    // MARK: - fetchCatches (Hangar restore)

    /// Fetch one page of this device's server-stored catches (auth required —
    /// the bearer token scopes the listing to exactly this device). Pages are
    /// oldest-first; `total` on the response tells the caller when it has
    /// everything. Powers the Hangar restore flow (issue #58).
    func fetchCatches(limit: Int = 500, offset: Int = 0) async throws -> RestoredCatchesResponse {
        guard let token = storedToken else { throw AccountError.notRegistered }

        var comps = URLComponents(
            url: baseURL.appendingPathComponent("v1/catches"),
            resolvingAgainstBaseURL: false
        )
        comps?.queryItems = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        guard let url = comps?.url else { throw AccountError.http(status: -1) }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let data = try await perform(request, expectedStatus: 200)
        do {
            return try JSONDecoder().decode(RestoredCatchesResponse.self, from: data)
        } catch {
            throw AccountError.decoding(error)
        }
    }

    // MARK: - leaderboard

    /// Fetch the global leaderboard. Passes the bearer token when available
    /// (fills `me`); anonymous if not registered. `window` scopes the board
    /// (week/month/all) on the windows-aware backend; the old backend ignores
    /// the param and returns the all-time board (fail-soft — see
    /// `LeaderboardResponse.supportsWindows`). Nil sends no param at all.
    func leaderboard(window: LeaderboardWindow? = nil, limit: Int = 50) async throws -> LeaderboardResponse {
        var comps = URLComponents(
            url: baseURL.appendingPathComponent("v1/leaderboard"),
            resolvingAgainstBaseURL: false
        )
        var queryItems = [URLQueryItem(name: "limit", value: String(limit))]
        if let window {
            queryItems.append(URLQueryItem(name: "window", value: window.rawValue))
        }
        comps?.queryItems = queryItems
        guard let url = comps?.url else { throw AccountError.http(status: -1) }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        // Auth is optional for this endpoint — include token when available.
        if let token = storedToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let data = try await perform(request, expectedStatus: 200)
        do {
            return try JSONDecoder().decode(LeaderboardResponse.self, from: data)
        } catch {
            throw AccountError.decoding(error)
        }
    }

    // MARK: - suggestHandles

    /// Fetch up to `count` handle suggestions that the backend has verified are
    /// FREE to claim (filtered against the devices table). Anonymous — no device
    /// token required, so it can run before `ensureRegistered()`. The onboarding
    /// flow falls back to a local randomized set on any failure (offline, or the
    /// endpoint not yet deployed), so a throw here is non-fatal to onboarding.
    func suggestHandles(count: Int = 4) async throws -> [String] {
        var comps = URLComponents(
            url: baseURL.appendingPathComponent("v1/handles/suggestions"),
            resolvingAgainstBaseURL: false
        )
        comps?.queryItems = [URLQueryItem(name: "count", value: String(count))]
        guard let url = comps?.url else { throw AccountError.http(status: -1) }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        let data = try await perform(request, expectedStatus: 200)
        do {
            return try JSONDecoder().decode(SuggestHandlesResponse.self, from: data).suggestions
        } catch {
            throw AccountError.decoding(error)
        }
    }

    // MARK: - Shared transport

    /// Perform a URLRequest, return the body on success, throw on errors.
    /// `alsoAccept` allows a second success status (e.g. 200 as well as 201).
    /// `on409` maps a 409 conflict to a specific AccountError.
    private func perform(
        _ request: URLRequest,
        expectedStatus: Int,
        alsoAccept: Int? = nil,
        on409: AccountError? = nil,
        on422: AccountError? = nil
    ) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AccountError.transport(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw AccountError.http(status: -1)
        }
        if http.statusCode == expectedStatus || http.statusCode == alsoAccept {
            return data
        }
        if http.statusCode == 409, let mapped = on409 {
            throw mapped
        }
        if http.statusCode == 422, let mapped = on422 {
            throw mapped
        }
        throw AccountError.http(status: http.statusCode)
    }
}
