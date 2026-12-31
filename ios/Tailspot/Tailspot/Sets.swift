//
//  Sets.swift
//  Tailspot
//
//  Collectible card sets. Each set is a curated list of airframes
//  identified by a model substring + a "canonical model name" the
//  set page displays. The Hangar's Sets tab shows the make/model
//  FAMILIES (`CardSets.families`, "Boeing 737 · 3 of 9 variants").
//  The older per-`AircraftType` sets (`CardSets.all`) no longer have a
//  screen; trophy and rarity tests still read them.
//
//  Curation philosophy: a set is a complete-able quest, not a tier
//  list. Common types still belong (a 737-800 should appear in the
//  Narrow set) because filling a set IS the achievement. Tier
//  affects scoring, not membership.
//

import Foundation

/// One slot in a set — a specific airframe the user can fill by
/// catching anything whose model matches `modelTokens`.
nonisolated struct CardSetEntry: Identifiable, Hashable, Sendable {
    let id: String                  // dedupe key
    let canonicalName: String       // how the slot reads in the grid
    /// Curated fallback tier — used only for entries with no resolvable
    /// typecode. Typecoded entries derive rarity from the activity table
    /// (see `rarity`), so a re-tier in generate-aircraft-types.py can
    /// never drift from Sets.swift.
    let curatedRarity: Rarity
    let modelTokens: [String]       // case-insensitive substring match
    let summary: String             // tap-to-reveal blurb
    /// Exact ICAO special designators that are not concrete aircraft rows in
    /// AircraftTypes.json (for example GLID). These match without replacing a
    /// catch's more-specific registry make/model with generic catalog copy.
    let exactTypecodes: [String]
    /// Other MODELS that share this slot (the ASW 28 in the "ASW 24 / ASW 28"
    /// slot). They fill it exactly like `exactTypecodes`, but each is its own
    /// aircraft, so its card back shows its own typecode record instead of
    /// the slot's article (`TypeInfoStore.info(for:)`).
    let groupedTypecodes: [String]
    /// Opt-in fallback for catches with no usable typecode or model identity.
    /// Kept explicit so an unknown catch cannot accidentally fill a real model.
    let matchesUnidentified: Bool
    /// A representative ICAO typecode for this entry — the one used
    /// when cross-referencing the activity-rarity table in tests
    /// (divergence-b fix, 2026-06-11). Optional for entries with no
    /// resolvable typecode (homebuilts, retired types not in DOC 8643).
    let representativeTypecode: String?
    /// True when `representativeTypecode` is shared by more than one real
    /// aircraft (RV6: ICAO assigns it to the AIEP Air Beetle, and Van's
    /// RV-6/6A catches carry it too). The code still drives the slot's
    /// rarity, but nothing derived from it can place a catch here — not the
    /// code itself, and not the display name the naming table builds FROM
    /// the code — so the slot matches `modelTokens` against the catch's own
    /// recorded model string only.
    let ambiguousTypecode: Bool
    /// ICAO typecodes that can never fill this slot, checked before any other
    /// match path. For a broad token that a different airframe's name also
    /// contains: the vintage T-6 slot's "texan" would otherwise swallow the
    /// TEX2 turboprop now that its canonical name is "T-6 Texan 2".
    let excludedTypecodes: [String]
    /// Individual airframes (lowercase ICAO hex) that fill this slot whatever
    /// their typecode or model text says. For a slot that is about specific
    /// aircraft: the VC-25 slot takes the presidential airframes, one of
    /// which is a 747-8 (the VC-25B Bridge) that no model token would catch.
    /// Only hexes in `AircraftNaming.legendaryAirframes` can match (see
    /// `CatchMatchKey.listedAirframe`).
    let airframes: [String]

    /// Tier that colors the locked silhouette. Derives from the single
    /// source of truth (the activity table) when a typecode resolves;
    /// falls back to the curated tier only for typecode-less entries.
    var rarity: Rarity {
        if let tc = representativeTypecode,
           let derived = AircraftNaming.rarity(forTypecode: tc) {
            return derived
        }
        return curatedRarity
    }

    init(id: String, canonicalName: String, rarity: Rarity,
         modelTokens: [String], summary: String,
         exactTypecodes: [String] = [],
         groupedTypecodes: [String] = [],
         representativeTypecode: String? = nil,
         ambiguousTypecode: Bool = false,
         excludedTypecodes: [String] = [],
         airframes: [String] = [],
         matchesUnidentified: Bool = false) {
        self.id = id
        self.canonicalName = canonicalName
        self.curatedRarity = rarity
        self.modelTokens = modelTokens
        self.summary = summary
        self.exactTypecodes = exactTypecodes
        self.groupedTypecodes = groupedTypecodes
        self.representativeTypecode = representativeTypecode
        self.ambiguousTypecode = ambiguousTypecode
        self.excludedTypecodes = excludedTypecodes
        self.airframes = airframes
        self.matchesUnidentified = matchesUnidentified
    }
}

nonisolated struct CardSet: Identifiable, Hashable, Sendable {
    let id: String
    let type: AircraftType
    let title: String
    let entries: [CardSetEntry]
}

nonisolated enum CardSets {

    /// Concrete sets per type. Hand-curated, not exhaustive — the
    /// goal is "ladder of recognizable airframes" not "every model
    /// ever produced." Add to this over time.
    static let all: [CardSet] = [
        .init(
            id: "narrow", type: .narrow, title: "Narrow-body",
            entries: [
                .init(id: "n-737-800",  canonicalName: "Boeing 737-800",    rarity: .common,
                      modelTokens: ["737-8", "737-800"],
                      summary: "Most-built airliner variant. Workhorse of every major US carrier.",
                      representativeTypecode: "B738"),
                // "max" token: union matching also scans canonical names —
                // K-Max/SeaMax could theoretically match, but need a typecode'd
                // catch of those airframes; acceptable.
                // Rarity: common (B38M) — one of the most-seen jets despite being "new".
                .init(id: "n-737-max",  canonicalName: "Boeing 737 MAX",    rarity: .common,
                      modelTokens: ["max"],
                      summary: "Re-engined 737 family. MAX 8/9 are the common spots.",
                      representativeTypecode: "B38M"),
                .init(id: "n-a320neo", canonicalName: "Airbus A320neo",     rarity: .common,
                      modelTokens: ["a320", "a319", "a321"],
                      summary: "European narrow-body counterpart to the 737 NG.",
                      representativeTypecode: "A20N"),
                .init(id: "n-a220",    canonicalName: "Airbus A220",        rarity: .uncommon,
                      modelTokens: ["a220"],
                      summary: "Formerly Bombardier C-series. Quiet, fuel-efficient.",
                      representativeTypecode: "BCS3"),
                // Rarity: common (B752) — still flying daily on cargo/charter routes.
                .init(id: "n-757",     canonicalName: "Boeing 757",         rarity: .common,
                      modelTokens: ["757"],
                      summary: "Increasingly retired. Distinctive long fuselage + tall gear.",
                      representativeTypecode: "B752"),
                // Rarity: uncommon (E190/E195) — narrowbody but smaller presence than 737/A320.
                .init(id: "n-e190",    canonicalName: "Embraer E190",       rarity: .uncommon,
                      modelTokens: ["e190", "e195"],
                      summary: "Larger Embraer family. Often regional + low-cost duties.",
                      representativeTypecode: "E190"),
            ]
        ),
        .init(
            id: "wide", type: .wide, title: "Wide-body",
            entries: [
                // Rarity: uncommon (B77W) — workhorse widebody per activity model.
                .init(id: "w-777",     canonicalName: "Boeing 777",        rarity: .uncommon,
                      modelTokens: ["777", "boeing 777f"],
                      summary: "Long-haul workhorse. Twin GE90s — biggest jet engines flying.",
                      representativeTypecode: "B77W"),
                // Rarity: uncommon (B788) — workhorse widebody per activity model.
                .init(id: "w-787",     canonicalName: "Boeing 787",        rarity: .uncommon,
                      modelTokens: ["787"],
                      summary: "Composite fuselage. Distinctive raked wingtips.",
                      representativeTypecode: "B788"),
                // Rarity: uncommon (A35K) — workhorse widebody per activity model.
                .init(id: "w-a350",    canonicalName: "Airbus A350",       rarity: .uncommon,
                      modelTokens: ["a350"],
                      summary: "Curved cockpit window mask. Newer than the 787.",
                      representativeTypecode: "A35K"),
                .init(id: "w-a330",    canonicalName: "Airbus A330",       rarity: .uncommon,
                      modelTokens: ["a330"],
                      summary: "Mid-life refresh keeps it competitive vs the 787.",
                      representativeTypecode: "A332"),
                .init(id: "w-767",     canonicalName: "Boeing 767",        rarity: .uncommon,
                      modelTokens: ["767"],
                      summary: "Twin-aisle, mostly cargo / military tanker now.",
                      representativeTypecode: "B763"),
                .init(id: "w-747",     canonicalName: "Boeing 747",        rarity: .rare,
                      modelTokens: ["747"],
                      summary: "The Queen of the Skies. Passenger 747s are nearly extinct.",
                      representativeTypecode: "B744"),
                .init(id: "w-a380",    canonicalName: "Airbus A380",       rarity: .epic,
                      modelTokens: ["a380"],
                      summary: "Largest passenger airliner. Full double-decker.",
                      representativeTypecode: "A388"),
                .init(id: "w-747-8",   canonicalName: "Boeing 747-8",      rarity: .epic,
                      modelTokens: ["747-8"],
                      summary: "Stretched 747 with all-new engines. Rare in passenger service.",
                      representativeTypecode: "B748"),
            ]
        ),
        .init(
            id: "regional", type: .regional, title: "Regional jets & turboprops",
            entries: [
                .init(id: "r-e175",    canonicalName: "Embraer E175",      rarity: .common,
                      modelTokens: ["e175", "e170", "embraer 175"],
                      summary: "Sole feeder jet for most US legacy carriers.",
                      representativeTypecode: "E75L"),
                .init(id: "r-crj-700", canonicalName: "Bombardier CRJ-700",rarity: .common,
                      modelTokens: ["crj-7", "crj7"],
                      summary: "Stretched CRJ family. T-tail, two rear engines.",
                      representativeTypecode: "CRJ7"),
                // Rarity: common (DH8D) — turboprop but high daily volume in PNW/Canada.
                .init(id: "r-dash-8",  canonicalName: "De Havilland Dash 8",rarity: .common,
                      modelTokens: ["dash 8"],
                      summary: "Twin turboprop. Tall stilted gear. Common in PNW.",
                      representativeTypecode: "DH8D"),
                // Rarity: common (AT72) — active in regional ops.
                .init(id: "r-atr",     canonicalName: "ATR 72",            rarity: .common,
                      modelTokens: ["atr"],
                      summary: "European twin turboprop. Rare west of the Mississippi.",
                      representativeTypecode: "AT72"),
            ]
        ),
        .init(
            id: "biz", type: .biz, title: "Business jets",
            entries: [
                // Rarity: uncommon (C525) — bizjets rarely airborne vs. narrowbodies.
                .init(id: "b-citation", canonicalName: "Cessna Citation",  rarity: .uncommon,
                      modelTokens: ["citation"],
                      summary: "Best-selling biz-jet family. Many variants.",
                      representativeTypecode: "C525"),
                // Rarity: uncommon (E55P) — bizjet default per activity model.
                .init(id: "b-phenom",   canonicalName: "Embraer Phenom",   rarity: .uncommon,
                      modelTokens: ["phenom"],
                      summary: "Entry-level biz jets. Often charter.",
                      representativeTypecode: "E55P"),
                // Rarity: uncommon (F2TH) — bizjet default per activity model.
                .init(id: "b-falcon",   canonicalName: "Dassault Falcon",  rarity: .uncommon,
                      modelTokens: ["falcon"],
                      summary: "Tri-jets and twins. French heritage.",
                      representativeTypecode: "F2TH"),
                // Rarity: rare (GLF6) — heavy bizjet, scarce in the air.
                .init(id: "b-g650",     canonicalName: "Gulfstream G650",  rarity: .rare,
                      modelTokens: ["g650"],
                      summary: "Long-range top tier. Distinctive winglet.",
                      representativeTypecode: "GLF6"),
                // Rarity: rare (GL7T) — heavy bizjet, scarce in the air.
                .init(id: "b-global",   canonicalName: "Bombardier Global",rarity: .rare,
                      modelTokens: ["global 7500", "global 6500"],
                      summary: "Largest of the Globals. Three-zone cabin.",
                      representativeTypecode: "GL7T"),
                // Rarity: uncommon (H25B) — mid-size fleet still large in the US.
                .init(id: "b-hawker",   canonicalName: "Hawker 800",       rarity: .uncommon,
                      modelTokens: ["hawker 800", "hawker 750", "hawker 900", "800xp"],
                      summary: "Midsize British-born twin. Hundreds still working.",
                      representativeTypecode: "H25B"),
                // One slot for the whole marque — any Learjet fills it.
                .init(id: "b-learjet",  canonicalName: "Learjet",          rarity: .uncommon,
                      modelTokens: ["learjet"],
                      summary: "The name that meant bizjet. 35s and 60s still fly hard.",
                      representativeTypecode: "LJ60"),
            ]
        ),
        .init(
            id: "mil", type: .mil, title: "Military",
            entries: [
                .init(id: "m-c130",  canonicalName: "Lockheed C-130 Hercules", rarity: .rare,
                      modelTokens: ["c-130"],
                      summary: "Four-engine turboprop. Tactical airlift workhorse.",
                      representativeTypecode: "C130"),
                .init(id: "m-c17",   canonicalName: "Boeing C-17 Globemaster",  rarity: .rare,
                      modelTokens: ["c-17"],
                      summary: "Strategic airlift. Distinctive winglets + T-tail.",
                      representativeTypecode: "C17"),
                // Rarity: uncommon (K35E) — tanker fleet is large; many are airborne daily.
                .init(id: "m-kc135", canonicalName: "Boeing KC-135 Stratotanker",rarity: .uncommon,
                      modelTokens: ["kc-135"],
                      summary: "Aerial refueling tanker. Based on the 707.",
                      representativeTypecode: "K35E"),
                // No typecode in DOC 8643 table — KC-46 is recent / sparsely catalogued.
                .init(id: "m-kc46",  canonicalName: "Boeing KC-46 Pegasus",      rarity: .rare,
                      modelTokens: ["kc-46"],
                      summary: "Newer tanker, 767-based. Replacing the KC-135 slowly.",
                      representativeTypecode: nil),
                // Rarity: epic (B52) — 8-engine strategic bomber, one of the rarest active types.
                .init(id: "m-b52",   canonicalName: "Boeing B-52 Stratofortress",rarity: .epic,
                      modelTokens: ["b-52"],
                      summary: "Long-serving strategic bomber. Eight engines.",
                      representativeTypecode: "B52"),
                // No typecode of its own (the VC-25As are B742, the VC-25B
                // Bridge is B748), so the slot is filled by airframe: the
                // presidential 747s in `AircraftNaming.legendaryAirframes`.
                // The "vc-25" token stays for a catch whose model text says so.
                .init(id: "m-vc25",  canonicalName: "Boeing VC-25 (Air Force One)",rarity: .legendary,
                      modelTokens: ["vc-25"],
                      summary: "The presidential 747s: two 747-200s and a 747-8. Whichever carries the President is Air Force One.",
                      representativeTypecode: nil,
                      airframes: Array(AircraftNaming.legendaryAirframes)),
            ]
        ),
        .init(
            id: "ga", type: .ga, title: "General aviation",
            entries: [
                .init(id: "ga-c172", canonicalName: "Cessna 172", rarity: .common,
                      modelTokens: ["172", "skyhawk"],
                      summary: "Most-built aircraft ever. Universal training plane.",
                      representativeTypecode: "C172"),
                .init(id: "ga-c182", canonicalName: "Cessna 182", rarity: .common,
                      modelTokens: ["182", "skylane"],
                      summary: "Higher-power four-seater. Bigger sibling of the 172.",
                      representativeTypecode: "C182"),
                // Rarity: common (C152) — GA piston, still widely owned.
                .init(id: "ga-c152", canonicalName: "Cessna 152", rarity: .common,
                      modelTokens: ["152", "cessna 150"],
                      summary: "Two-seat trainer. Older, smaller cousin of the 172.",
                      representativeTypecode: "C152"),
                .init(id: "ga-pa28", canonicalName: "Piper PA-28", rarity: .common,
                      modelTokens: ["pa-28", "piper cherokee", "cherokee"],
                      summary: "Low-wing trainer alternative to the 172.",
                      representativeTypecode: "P28A"),
                // No typecode in DOC 8643 table (Piper J-3 / L-4 are homebuilt-era).
                .init(id: "ga-piper-cub", canonicalName: "Piper Cub", rarity: .uncommon,
                      modelTokens: ["j-3", "piper cub", "super cub"],
                      summary: "Yellow taildragger. Classic American light aircraft.",
                      representativeTypecode: nil),
                .init(id: "ga-sr22", canonicalName: "Cirrus SR22", rarity: .common,
                      modelTokens: ["sr22"],
                      summary: "Composite single. Whole-aircraft parachute system.",
                      representativeTypecode: "SR22"),
                // Rarity: common (SR20) — GA piston, widely flown.
                .init(id: "ga-sr20", canonicalName: "Cirrus SR20", rarity: .common,
                      modelTokens: ["sr20"],
                      summary: "Lower-powered Cirrus. Same airframe as the SR22, smaller engine.",
                      representativeTypecode: "SR20"),
                // Rarity: common (BE35) — GA piston long-tail.
                .init(id: "ga-bonanza", canonicalName: "Beechcraft Bonanza", rarity: .common,
                      modelTokens: ["bonanza", "be-36", "be-35", "v-tail"],
                      summary: "V-tail or straight-tail single. In production since 1947.",
                      representativeTypecode: "BE35"),
                // Rarity: common (M20P) — niche but not scarce; GA piston default.
                .init(id: "ga-mooney", canonicalName: "Mooney M20", rarity: .common,
                      modelTokens: ["m20", "mooney"],
                      summary: "Distinctive forward-canted tail. Fast for a piston single.",
                      representativeTypecode: "M20P"),
                // Rarity: common (DA40) — composite trainer, common at flight schools.
                .init(id: "ga-da40", canonicalName: "Diamond DA40", rarity: .common,
                      modelTokens: ["da40", "da 40", "diamond star"],
                      summary: "Composite low-wing. Common modern trainer.",
                      representativeTypecode: "DA40"),
                // Rarity: common (DA42) — multi-engine trainer, common at ATP schools.
                .init(id: "ga-da42", canonicalName: "Diamond DA42", rarity: .common,
                      modelTokens: ["da42", "da 42", "twin star"],
                      summary: "Twin-engine diesel. Multi-engine trainer.",
                      representativeTypecode: "DA42"),
                // Rarity: uncommon (PC12) — turboprop single; 16 catches in prod
                // with no slot before this (2026-08-12 histogram audit).
                .init(id: "ga-pc12", canonicalName: "Pilatus PC-12", rarity: .uncommon,
                      modelTokens: ["pc-12", "pc12"],
                      summary: "Single-engine turboprop workhorse. Freight, medevac, charter.",
                      representativeTypecode: "PC12"),
                // No typecode in DOC 8643 table (homebuilt / experimental category).
                .init(id: "ga-rv", canonicalName: "Van's RV-series", rarity: .uncommon,
                      modelTokens: ["van's rv", "vans rv", "rv-7", "rv-8", "rv-9", "rv-10", "rv-12", "rv-14"],
                      summary: "Homebuilt kit aircraft. Often aerobatic-capable.",
                      representativeTypecode: nil),
                // Rarity: uncommon (R44) — rotorcraft default.
                .init(id: "ga-r44", canonicalName: "Robinson R44", rarity: .uncommon,
                      modelTokens: ["r44", "robinson"],
                      summary: "Light piston helicopter. Very common trainer rotorcraft.",
                      representativeTypecode: "R44"),
            ]
        ),
        .init(
            id: "heritage", type: .heritage, title: "Heritage & special-mission",
            entries: [
                // Rarity: common (DC3) — DOC 8643 classifies it as common; a handful
                // are still airborne worldwide. The "legendary" collector feel stays in
                // the set's summary / editorial copy.
                .init(id: "h-dc3",       canonicalName: "Douglas DC-3",         rarity: .common,
                      modelTokens: ["dc-3", "c-47"],
                      summary: "1930s twin-radial. A few still flying.",
                      representativeTypecode: "DC3"),
                // No typecode in DOC 8643 table (Constellation is museum-only).
                .init(id: "h-connie",    canonicalName: "Lockheed Constellation",rarity: .legendary,
                      modelTokens: ["constellation", "l-1049"],
                      summary: "Distinctive triple-tail. Pre-jet flagship.",
                      representativeTypecode: nil),
                // Rarity: rare (B74S = 747SP) — decommissioned, essentially uncatchable.
                .init(id: "h-sofia",     canonicalName: "NASA SOFIA (747SP)",   rarity: .rare,
                      modelTokens: ["747sp"],
                      summary: "Stratospheric Observatory. Decommissioned 2022.",
                      representativeTypecode: "B74S"),
                // No typecode in DOC 8643 table (Concorde is retired/museum).
                .init(id: "h-concorde",  canonicalName: "Concorde",             rarity: .legendary,
                      modelTokens: ["concorde"],
                      summary: "Retired 2003. For the wishful thinker.",
                      representativeTypecode: nil),
            ]
        ),
    ]

    /// Make/model FAMILY sets — the second collection lens. Where `all`
    /// groups by broad type (every narrow-body together), `families` groups
    /// by airframe lineage: every 737 variant, every A320 variant, etc. A
    /// family is the most natural "complete the collection" unit — a bounded,
    /// recognizable set of variants you can realistically fill.
    ///
    /// Each entry carries its real ICAO `representativeTypecode`, so matching
    /// is precise (B738 → 737-800, A20N → A320neo) via the typecode path in
    /// `matches`. Rarity mirrors `AircraftTypes.json` for that typecode
    /// (pinned by FamilySetsTests, same contract as the type sets). The
    /// `type` field drives the family's tint/glyph in the browser.
    private static let familiesCore: [CardSet] = [
        .init(id: "fam-737", type: .narrow, title: "Boeing 737", entries: [
            // One slot for the -300/-400/-500 generation — mostly freighters
            // now, so variant-level slots would be near-impossible quests.
            .init(id: "f737-classic", canonicalName: "737 Classic", rarity: .common,
                  modelTokens: ["737-300", "737-400", "737-500", "737-3", "737-4", "737-5"],
                  summary: "The -300/-400/-500 generation. Mostly night freight now.",
                  representativeTypecode: "B734"),
            .init(id: "f737-600", canonicalName: "737-600", rarity: .common,
                  modelTokens: ["737-6", "737-600"],
                  summary: "The rarest NG. Barely anyone ordered it.",
                  representativeTypecode: "B736"),
            .init(id: "f737-700", canonicalName: "737-700", rarity: .common,
                  modelTokens: ["737-7", "737-700"],
                  summary: "Shortest current-gen 737. Southwest's backbone.",
                  representativeTypecode: "B737"),
            .init(id: "f737-800", canonicalName: "737-800", rarity: .common,
                  modelTokens: ["737-8", "737-800"],
                  summary: "The definitive 737. Most-built variant of the family.",
                  representativeTypecode: "B738"),
            .init(id: "f737-900", canonicalName: "737-900", rarity: .common,
                  modelTokens: ["737-9", "737-900"],
                  summary: "Stretched NG. Common on US legacy carriers.",
                  representativeTypecode: "B739"),
            .init(id: "f737-max8", canonicalName: "737 MAX 8", rarity: .common,
                  modelTokens: ["max 8", "737 max 8", "737-8 max"],
                  summary: "Re-engined NG. Split-tip winglets are the tell.",
                  representativeTypecode: "B38M"),
            .init(id: "f737-max9", canonicalName: "737 MAX 9", rarity: .common,
                  modelTokens: ["max 9", "737 max 9", "737-9 max"],
                  summary: "Stretched MAX. United and Alaska fly the most.",
                  representativeTypecode: "B39M"),
            .init(id: "f737-max10", canonicalName: "737 MAX 10", rarity: .common,
                  modelTokens: ["max 10", "737 max 10", "737-10 max"],
                  summary: "The longest 737 MAX. Built for high-capacity routes.",
                  representativeTypecode: "B3XM"),
        ]),
        .init(id: "fam-a320", type: .narrow, title: "Airbus A320", entries: [
            // Classic ceo variants are TYPECODE-ONLY (empty tokens): the neo
            // canonical names contain "a320" etc., so a token would let a neo
            // catch bleed into the classic slot. The typecode (A320 vs A20N)
            // is the unambiguous variant identity.
            .init(id: "fa319", canonicalName: "A319", rarity: .common,
                  modelTokens: [], summary: "Shortened A320. Same cockpit, fewer rows.",
                  representativeTypecode: "A319"),
            .init(id: "fa320", canonicalName: "A320", rarity: .common,
                  modelTokens: [], summary: "The baseline of Airbus's narrow-body family.",
                  representativeTypecode: "A320"),
            .init(id: "fa321", canonicalName: "A321", rarity: .common,
                  modelTokens: [], summary: "Stretched A320. Longest of the ceo family.",
                  representativeTypecode: "A321"),
            .init(id: "fa319neo", canonicalName: "A319neo", rarity: .common,
                  modelTokens: ["a319neo"], summary: "New-engine A319. Rare — most orders went larger.",
                  representativeTypecode: "A19N"),
            .init(id: "fa320neo", canonicalName: "A320neo", rarity: .common,
                  modelTokens: ["a320neo"], summary: "New-engine option. Bigger fan, sharklets.",
                  representativeTypecode: "A20N"),
            .init(id: "fa321neo", canonicalName: "A321neo", rarity: .common,
                  modelTokens: ["a321neo"], summary: "Longest, longest-range narrow-body Airbus.",
                  representativeTypecode: "A21N"),
        ]),
        .init(id: "fam-777", type: .wide, title: "Boeing 777", entries: [
            .init(id: "f777-200", canonicalName: "777-200", rarity: .uncommon,
                  modelTokens: ["777-200", "777-2"], summary: "Original 777. Twin GE90s.",
                  representativeTypecode: "B772",
                  // "777-200" is a prefix of the 777-200LR's name; B77L has its own slot.
                  excludedTypecodes: ["B77L"]),
            .init(id: "f777-200lr", canonicalName: "777-200LR", rarity: .uncommon,
                  modelTokens: ["777-200lr", "777lr"], summary: "Ultra-long-range. 'Worldliner'.",
                  representativeTypecode: "B77L"),
            // Typecode-only: "777-300" is a substring of "777-300ER", so a
            // token would let a -300ER catch bleed into the -300 slot.
            .init(id: "f777-300", canonicalName: "777-300", rarity: .uncommon,
                  modelTokens: [], summary: "Stretched 777, original engines.",
                  representativeTypecode: "B773"),
            .init(id: "f777-300er", canonicalName: "777-300ER", rarity: .uncommon,
                  modelTokens: ["777-300er", "777er"], summary: "The workhorse long-hauler. Raked wingtips.",
                  representativeTypecode: "B77W"),
            .init(id: "f777-9", canonicalName: "777-9", rarity: .common,
                  modelTokens: ["boeing 777-9"],
                  summary: "Largest 777X variant, with folding wingtips and new-generation engines.",
                  representativeTypecode: "B779"),
        ]),
        .init(id: "fam-787", type: .wide, title: "Boeing 787", entries: [
            .init(id: "f787-8", canonicalName: "787-8", rarity: .uncommon,
                  modelTokens: ["787-8"], summary: "First Dreamliner. Composite fuselage.",
                  representativeTypecode: "B788"),
            .init(id: "f787-9", canonicalName: "787-9", rarity: .uncommon,
                  modelTokens: ["787-9"], summary: "Stretched, longer-range. The common 787.",
                  representativeTypecode: "B789"),
            .init(id: "f787-10", canonicalName: "787-10", rarity: .uncommon,
                  modelTokens: ["787-10"], summary: "Longest Dreamliner. Regional long-haul.",
                  representativeTypecode: "B78X"),
        ]),
        .init(id: "fam-a330", type: .wide, title: "Airbus A330", entries: [
            .init(id: "fa330-200", canonicalName: "A330-200", rarity: .uncommon,
                  modelTokens: ["a330-2", "a330-200"], summary: "Shorter, longer-range A330.",
                  representativeTypecode: "A332"),
            .init(id: "fa330-beluga-xl", canonicalName: "Airbus BelugaXL", rarity: .common,
                  modelTokens: ["airbus a330-700 beluga xl", "airbus belugaxl"],
                  summary: "A330-derived outsized freighter built to move Airbus aircraft sections.",
                  representativeTypecode: "A337"),
            .init(id: "fa330-300", canonicalName: "A330-300", rarity: .uncommon,
                  modelTokens: ["a330-3", "a330-300"], summary: "Original stretched A330.",
                  representativeTypecode: "A333"),
            .init(id: "fa330-800", canonicalName: "A330-800neo", rarity: .uncommon,
                  modelTokens: ["a330-800"], summary: "Re-engined neo, shorter. Rare.",
                  representativeTypecode: "A338"),
            .init(id: "fa330-900", canonicalName: "A330-900neo", rarity: .uncommon,
                  modelTokens: ["a330-900"], summary: "Re-engined neo, the common one.",
                  representativeTypecode: "A339"),
        ]),
        .init(id: "fam-a350", type: .wide, title: "Airbus A350", entries: [
            .init(id: "fa350-900", canonicalName: "A350-900", rarity: .uncommon,
                  modelTokens: ["a350-900", "a350-9"], summary: "Curved cockpit mask. Carbon long-hauler.",
                  representativeTypecode: "A359"),
            .init(id: "fa350-1000", canonicalName: "A350-1000", rarity: .uncommon,
                  modelTokens: ["a350-1000", "a350-10"], summary: "Stretched A350. Six-wheel main gear.",
                  representativeTypecode: "A35K"),
        ]),
        // Rare-hunt quest: the last quads in scheduled service, retiring fast.
        .init(id: "fam-a340", type: .wide, title: "Airbus A340", entries: [
            .init(id: "fa340-200", canonicalName: "A340-200", rarity: .epic,
                  modelTokens: ["a340-200", "a340-2"], summary: "Original short-fuselage A340. Only a handful remain active.",
                  representativeTypecode: "A342"),
            .init(id: "fa340-300", canonicalName: "A340-300", rarity: .rare,
                  modelTokens: ["a340-300", "a340-3"], summary: "Four engines, CFM56s. The common A340 — for now.",
                  representativeTypecode: "A343"),
            .init(id: "fa340-600", canonicalName: "A340-600", rarity: .rare,
                  modelTokens: ["a340-600", "a340-6"], summary: "Stretched quad on RR Trents. Once the longest airliner.",
                  representativeTypecode: "A346"),
        ]),
        .init(id: "fam-747", type: .wide, title: "Boeing 747", entries: [
            .init(id: "f747-400", canonicalName: "747-400", rarity: .rare,
                  modelTokens: ["747-400", "747-4"], summary: "The classic Queen. Mostly cargo now.",
                  representativeTypecode: "B744"),
            .init(id: "f747-8", canonicalName: "747-8", rarity: .epic,
                  modelTokens: ["747-8"], summary: "Final, stretched 747. New engines + wing.",
                  representativeTypecode: "B748"),
            .init(id: "f747-sp", canonicalName: "747SP", rarity: .rare,
                  modelTokens: ["747sp"], summary: "Stubby long-range special. Vanishingly rare.",
                  representativeTypecode: "B74S"),
        ]),
        .init(id: "fam-767", type: .wide, title: "Boeing 767", entries: [
            .init(id: "f767-200", canonicalName: "767-200", rarity: .uncommon,
                  modelTokens: ["767-200", "767-2"], summary: "Original twin-aisle 767.",
                  representativeTypecode: "B762"),
            .init(id: "f767-300", canonicalName: "767-300", rarity: .uncommon,
                  modelTokens: ["767-300", "767-3"], summary: "Stretched 767. Heavy on cargo routes.",
                  representativeTypecode: "B763"),
            .init(id: "f767-400", canonicalName: "767-400", rarity: .uncommon,
                  modelTokens: ["767-400", "767-4"], summary: "Longest 767. Delta + United only.",
                  representativeTypecode: "B764"),
        ]),
        .init(id: "fam-ejet", type: .regional, title: "Embraer E-Jet", entries: [
            .init(id: "fe170", canonicalName: "E170", rarity: .common,
                  modelTokens: ["e170", "e-170", "erj 170"], summary: "Smallest E-Jet. Four-abreast regional.",
                  representativeTypecode: "E170"),
            // "embraer 175": the short-winglet E75S resolves to canonical
            // "Embraer 175", which no e175/e-175 token substring-matches —
            // 2 prod catches fell through (2026-08-12 histogram audit).
            .init(id: "fe175", canonicalName: "E175", rarity: .common,
                  modelTokens: ["e175", "e-175", "erj 175", "embraer 175"], summary: "The US regional-jet standard.",
                  representativeTypecode: "E75L"),
            .init(id: "fe190", canonicalName: "E190", rarity: .uncommon,
                  modelTokens: ["erj 190"], summary: "Larger E-Jet. Mainline-feel regional.",
                  representativeTypecode: "E190"),
            .init(id: "fe195", canonicalName: "E195", rarity: .uncommon,
                  modelTokens: ["erj 195"], summary: "Longest classic E-Jet.",
                  representativeTypecode: "E195"),
            .init(id: "fe190-e2", canonicalName: "E190-E2", rarity: .uncommon,
                  modelTokens: ["e190-e2", "e-190-e2"], summary: "New wing and geared turbofans. The shorter E2.",
                  representativeTypecode: "E290"),
            .init(id: "fe195-e2", canonicalName: "E195-E2", rarity: .uncommon,
                  modelTokens: ["e195-e2", "e-195-e2"], summary: "The largest E-Jet. Up to 146 seats.",
                  representativeTypecode: "E295"),
        ]),
        .init(id: "fam-crj", type: .regional, title: "Bombardier CRJ", entries: [
            .init(id: "fcrj100", canonicalName: "CRJ-100", rarity: .common,
                  modelTokens: ["bombardier crj-100", "canadair crj-100", "crj100", "crj 100"],
                  summary: "The first Canadair Regional Jet and the start of the CRJ family.",
                  representativeTypecode: "CRJ1",
                  // "bombardier crj-100" is a prefix of "crj-1000"; CRJX has its own slot.
                  excludedTypecodes: ["CRJX"]),
            .init(id: "fcrj200", canonicalName: "CRJ-200", rarity: .common,
                  modelTokens: ["crj-2", "crj200", "crj 200"], summary: "The original 50-seat regional jet.",
                  representativeTypecode: "CRJ2"),
            .init(id: "fcrj700", canonicalName: "CRJ-700", rarity: .common,
                  modelTokens: ["crj-7", "crj700", "crj 700"], summary: "Stretched CRJ. 70 seats.",
                  representativeTypecode: "CRJ7"),
            .init(id: "fcrj900", canonicalName: "CRJ-900", rarity: .common,
                  modelTokens: ["crj-9", "crj900", "crj 900"], summary: "90-seat CRJ. US regional staple.",
                  representativeTypecode: "CRJ9"),
            .init(id: "fcrj1000", canonicalName: "CRJ-1000", rarity: .common,
                  modelTokens: ["crj-1000", "crj1000", "crj 1000"], summary: "Longest CRJ. Rare in the US.",
                  representativeTypecode: "CRJX"),
        ]),
        // Citation is the messiest family (16 typecodes). Slots are grouped by
        // variant series with broad numeric/name tokens (avoiding ambiguous
        // Roman-numeral substrings like "citation v" ⊂ "citation vii") so any
        // Citation lands somewhere — all variants are .uncommon in the catalog.
        .init(id: "fam-citation", type: .biz, title: "Cessna Citation", entries: [
            .init(id: "fc-cj", canonicalName: "CitationJet / CJ", rarity: .uncommon,
                  modelTokens: ["citationjet", "citation cj", "cj1", "cj2", "cj3", "cj4",
                                "525 citation", "525a", "525b", "525c"],
                  summary: "The 525 light-jet line — CitationJet through CJ4.",
                  representativeTypecode: "C525"),
            .init(id: "fc-classic", canonicalName: "Citation II / V", rarity: .uncommon,
                  modelTokens: ["500 citation", "501 citation", "550 citation", "551 citation",
                                "560 citation", "citation bravo", "citation ultra", "citation encore"],
                  summary: "The classic straight-wing Citations (500/550/560).",
                  representativeTypecode: "C560"),
            .init(id: "fc-xls", canonicalName: "Citation Excel / XLS", rarity: .uncommon,
                  modelTokens: ["xls", "560xl", "excel"], summary: "Best-selling midsize Citation.",
                  representativeTypecode: "C56X",
                  // "excel" also names the Inpaer Excel kitplane.
                  excludedTypecodes: ["INEC"]),
            .init(id: "fc-sovereign", canonicalName: "Citation Sovereign / Latitude", rarity: .uncommon,
                  modelTokens: ["sovereign", "latitude", "680 citation"], summary: "Midsize, transcontinental range.",
                  representativeTypecode: "C680"),
            .init(id: "fc-longitude", canonicalName: "Citation X / Longitude", rarity: .uncommon,
                  modelTokens: ["longitude", "cessna citation x", "citation 10", "650 citation", "700 citation", "750 citation"],
                  summary: "The fast, long-range top of the line.",
                  representativeTypecode: "C700"),
            // "citation mustang", not bare "mustang" — a P-51 resolves to
            // canonical "P-51 Mustang" and would bleed into this slot.
            .init(id: "fc-mustang", canonicalName: "Citation Mustang", rarity: .uncommon,
                  modelTokens: ["citation mustang", "510 citation"], summary: "Entry-level very-light Citation.",
                  representativeTypecode: "C510"),
        ]),
        .init(id: "fam-gulfstream", type: .biz, title: "Gulfstream", entries: [
            .init(id: "fg-astra", canonicalName: "Astra / Gulfstream G100", rarity: .uncommon,
                  modelTokens: ["iai 1125 astra", "gulfstream 100"],
                  summary: "Israeli-built midsize jet that became the Gulfstream G100.",
                  representativeTypecode: "ASTR"),
            .init(id: "fg-150", canonicalName: "Gulfstream G150", rarity: .uncommon,
                  modelTokens: ["gulfstream g150", "g-150"], summary: "Mid-size Gulfstream from the Israeli-built Astra line.",
                  representativeTypecode: "G150"),
            .init(id: "fg-ii", canonicalName: "Gulfstream II", rarity: .uncommon,
                  modelTokens: ["gulfstream ii", "g-1159 gulfstream 2"],
                  summary: "The original large-cabin Gulfstream business jet.",
                  representativeTypecode: "GLF2"),
            .init(id: "fg-iv", canonicalName: "Gulfstream IV", rarity: .uncommon,
                  modelTokens: ["gulfstream iv", "g-iv", "giv"], summary: "Classic large-cabin Gulfstream.",
                  representativeTypecode: "GLF4"),
            // G200 folded in (2026-08-24 coverage audit: a GALX catch had no
            // slot) — same Israeli super-midsize line, predecessor to the G280.
            .init(id: "fg-280", canonicalName: "G200 / G280", rarity: .uncommon,
                  modelTokens: ["g280", "g-280", "g200", "g-200", "galaxy g200"], summary: "Super-midsize. Israeli-built.",
                  representativeTypecode: "G280",
                  // G200 is the Akrotech G-200 aerobatic kit; the Gulfstream G200 is GALX.
                  excludedTypecodes: ["G200"]),
            .init(id: "fg-550", canonicalName: "Gulfstream G550", rarity: .uncommon,
                  modelTokens: ["g550", "g-550"], summary: "Long-range large cabin. Ubiquitous at the top.",
                  representativeTypecode: "GLF5"),
            .init(id: "fg-600", canonicalName: "G500 / G600", rarity: .rare,
                  modelTokens: ["g500", "g-500", "g600", "g-600"], summary: "New-generation large cabin. Fly-by-wire.",
                  representativeTypecode: "GA6C",
                  // "g-600" is also in the AVIC AG-600 amphibian and the Gogetair G-600 kit.
                  excludedTypecodes: ["AG60", "ONE"]),
            .init(id: "fg-650", canonicalName: "Gulfstream G650", rarity: .rare,
                  modelTokens: ["g650", "g-650"], summary: "Flagship ultra-long-range. The status jet.",
                  representativeTypecode: "GLF6"),
            .init(id: "fg-700", canonicalName: "G700 / G800", rarity: .rare,
                  modelTokens: ["g700", "g-700", "g800", "g-800"], summary: "The new flagships. Longest cabins flying.",
                  representativeTypecode: "GA7C"),
        ]),
    ]

    // Gap-filling families so common catches (GA pistons, turboprops, other
    // jet makers) have a home — broadly MECE for what you'll realistically
    // catch. As of the 2026-08-24 coverage audit (gap chunk C), every type
    // observed in prod lands in at least one family. Split into chunks so
    // the Swift type-checker handles each literal quickly.
    private static let familiesGapA: [CardSet] = [
        .init(id: "fam-a220", type: .narrow, title: "Airbus A220", entries: [
            .init(id: "fa220-100", canonicalName: "A220-100", rarity: .uncommon,
                  modelTokens: ["a220-100", "bcs1", "cs100"], summary: "Shorter A220 (ex-Bombardier CS100).",
                  representativeTypecode: "BCS1"),
            .init(id: "fa220-300", canonicalName: "A220-300", rarity: .uncommon,
                  modelTokens: ["a220-300", "a220", "bcs3", "cs300"], summary: "The common A220. Quiet, efficient.",
                  representativeTypecode: "BCS3",
                  // The bare "a220" token also matches the A220-100, which has its own slot.
                  excludedTypecodes: ["BCS1"]),
        ]),
        .init(id: "fam-a380", type: .wide, title: "Airbus A380", entries: [
            .init(id: "fa380", canonicalName: "A380-800", rarity: .epic,
                  modelTokens: ["a380"], summary: "Full double-decker. The largest airliner flying.",
                  representativeTypecode: "A388"),
        ]),
        .init(id: "fam-a300", type: .wide, title: "Airbus A300", entries: [
            .init(id: "fa300", canonicalName: "A300", rarity: .epic,
                  modelTokens: ["a300"], summary: "The first twin-engine widebody. Cargo keeps it flying.",
                  representativeTypecode: "A306"),
        ]),
        .init(id: "fam-757", type: .narrow, title: "Boeing 757", entries: [
            .init(id: "f757-200", canonicalName: "757-200", rarity: .common,
                  modelTokens: ["757-200", "757-2"], summary: "The common 757. Tall gear, long fuselage.",
                  representativeTypecode: "B752"),
            .init(id: "f757-300", canonicalName: "757-300", rarity: .common,
                  modelTokens: ["757-300", "757-3"], summary: "Stretched 757. Rare; mostly charter.",
                  representativeTypecode: "B753"),
        ]),
        // The Long Beach narrow-body family tree, one slot per generation:
        // DC-9 → MD-80 → MD-90 → 717 (né MD-95, the only one delivered as
        // a Boeing). The MD-80 slot spans all five variants (81/82/83/87/88)
        // — MD-83s fly cargo today and used to fall through the old
        // per-variant tokens. The MD-11/DC-10 wide-bodies live next door in
        // fam-md-heavies.
        .init(id: "fam-md", type: .narrow, title: "McDonnell Douglas", entries: [
            .init(id: "fdc9", canonicalName: "DC-9", rarity: .epic,
                  modelTokens: ["dc-9", "dc9"], summary: "Where the line began. A handful still fly.",
                  representativeTypecode: "DC93"),
            .init(id: "fmd80", canonicalName: "MD-80 series", rarity: .rare,
                  modelTokens: ["md-81", "md-82", "md-83", "md-87", "md-88",
                                "md81", "md82", "md83", "md87", "md88"],
                  summary: "The Mad Dog. Any MD-81 through MD-88 counts.",
                  representativeTypecode: "MD82"),
            .init(id: "fmd90", canonicalName: "MD-90", rarity: .epic,
                  modelTokens: ["md-90", "md90"], summary: "Re-engined MD-80 stretch. Very scarce.",
                  representativeTypecode: "MD90"),
            .init(id: "f717", canonicalName: "Boeing 717", rarity: .rare,
                  modelTokens: ["717"], summary: "The final MD-95, sold as the 717.",
                  representativeTypecode: "B712"),
        ]),
        .init(id: "fam-md-heavies", type: .wide, title: "McDonnell Douglas Heavies", entries: [
            .init(id: "fdc10", canonicalName: "DC-10", rarity: .epic,
                  modelTokens: ["dc-10", "dc10"], summary: "First Long Beach tri-jet. Fire bombers now.",
                  representativeTypecode: "DC10"),
            .init(id: "fmd11", canonicalName: "MD-11", rarity: .epic,
                  modelTokens: ["md-11", "md11"], summary: "Tri-jet widebody. Night freighters now.",
                  representativeTypecode: "MD11"),
        ]),
        .init(id: "fam-comac", type: .narrow, title: "Comac", entries: [
            .init(id: "fc919", canonicalName: "C919", rarity: .common,
                  modelTokens: ["c919", "c-919"], summary: "China's narrow-body answer to the 737/A320.",
                  representativeTypecode: "C919"),
            .init(id: "farj21", canonicalName: "ARJ21 / C909", rarity: .common,
                  modelTokens: ["c909", "c-909", "arj21", "arj-21"], summary: "Comac's regional jet.",
                  representativeTypecode: "AJ27"),
        ]),
        .init(id: "fam-erj", type: .regional, title: "Embraer ERJ", entries: [
            .init(id: "ferj135", canonicalName: "ERJ-135", rarity: .common,
                  modelTokens: ["erj-135", "erj135", "emb-135"], summary: "37-seat original ERJ.",
                  representativeTypecode: "E135"),
            .init(id: "ferj145", canonicalName: "ERJ-145", rarity: .common,
                  modelTokens: ["erj-145", "erj145", "emb-145"], summary: "Stretched ERJ. Pre-E-Jet regional.",
                  representativeTypecode: "E145"),
        ]),
        .init(id: "fam-atr", type: .regional, title: "ATR", entries: [
            .init(id: "fatr42", canonicalName: "ATR 42", rarity: .uncommon,
                  modelTokens: ["atr 42", "atr-42", "atr42"], summary: "Short twin turboprop.",
                  representativeTypecode: "AT45"),
            .init(id: "fatr72", canonicalName: "ATR 72", rarity: .common,
                  modelTokens: ["atr 72", "atr-72", "atr72"], summary: "Stretched ATR. The common one.",
                  representativeTypecode: "AT76"),
        ]),
        .init(id: "fam-dash8", type: .regional, title: "Bombardier Dash 8", entries: [
            .init(id: "fdash8-100", canonicalName: "Dash 8-100", rarity: .common,
                  modelTokens: ["dash 8-100", "dhc-8-100", "dh8a"], summary: "Original 37-seat Dash 8.",
                  representativeTypecode: "DH8A"),
            .init(id: "fdash8-200", canonicalName: "Dash 8-200", rarity: .common,
                  modelTokens: ["dash 8-200", "dhc-8-200"],
                  summary: "Higher-performance 39-seat Dash 8 for regional routes.",
                  representativeTypecode: "DH8B"),
            .init(id: "fdash8-300", canonicalName: "Dash 8-300", rarity: .common,
                  modelTokens: ["dash 8-300", "dhc-8-300", "dh8c"], summary: "Stretched 50-seat Dash 8.",
                  representativeTypecode: "DH8C"),
            .init(id: "fdash8-400", canonicalName: "Dash 8-400 (Q400)", rarity: .common,
                  modelTokens: ["dash 8-400", "q400", "dhc-8-400", "dh8d"], summary: "Fast 78-seat Q400.",
                  representativeTypecode: "DH8D"),
        ]),
        .init(id: "fam-dornier-328", type: .regional, title: "Dornier 328", entries: [
            .init(id: "fd328-turboprop", canonicalName: "Dornier 328", rarity: .rare,
                  modelTokens: ["dornier 328"],
                  summary: "Thirty-seat regional turboprop and foundation of the later 328JET.",
                  representativeTypecode: "D328",
                  excludedTypecodes: ["J328"]),
            .init(id: "fd328-jet", canonicalName: "Dornier 328JET", rarity: .common,
                  modelTokens: ["fairchild dornier 328jet", "dornier 328jet"],
                  summary: "Thirty-seat regional jet built around the Dornier 328.",
                  representativeTypecode: "J328"),
        ]),
        .init(id: "fam-avro-rj", type: .regional, title: "BAe 146 / Avro RJ", entries: [
            .init(id: "farj85", canonicalName: "Avro RJ85", rarity: .rare,
                  modelTokens: ["avro rj-85 avroliner", "british aerospace rj-85"],
                  summary: "Four-engine regional jet developed from the BAe 146-200.",
                  representativeTypecode: "RJ85"),
        ]),
        .init(id: "fam-fokker", type: .regional, title: "Fokker jets", entries: [
            .init(id: "ffk-70-100", canonicalName: "Fokker 70 / 100", rarity: .rare,
                  modelTokens: ["fokker 70", "fokker 100"],
                  summary: "Dutch T-tail twin with engines at the back. The 70 is the short one.",
                  groupedTypecodes: ["F70"],
                  representativeTypecode: "F100"),
        ]),
    ]

    private static let familiesGapB: [CardSet] = [
        .init(id: "fam-cessna", type: .ga, title: "Cessna", entries: [
            .init(id: "fc140", canonicalName: "Cessna 140", rarity: .common,
                  modelTokens: ["cessna 140"],
                  summary: "Postwar two-seat taildragger that helped define Cessna's light-aircraft line.",
                  representativeTypecode: "C140"),
            .init(id: "fc152", canonicalName: "Cessna 150 / 152", rarity: .common,
                  modelTokens: ["cessna 152", "c152", "152", "cessna 150"], summary: "Two-seat trainer.",
                  representativeTypecode: "C152",
                  // "152" is a substring of the Max Holste MH-1521 Broussard.
                  excludedTypecodes: ["BROU"]),
            .init(id: "fc162", canonicalName: "Cessna 162 Skycatcher", rarity: .common,
                  modelTokens: ["cessna 162", "skycatcher"],
                  summary: "Light-sport two-seat trainer with a high wing and glass cockpit.",
                  representativeTypecode: "C162"),
            .init(id: "fc170", canonicalName: "Cessna 170", rarity: .common,
                  modelTokens: ["cessna 170", "c170"],
                  summary: "Postwar four-seat taildragger. The 172's immediate predecessor.",
                  representativeTypecode: "C170"),
            .init(id: "fc172", canonicalName: "Cessna 172", rarity: .common,
                  modelTokens: ["cessna 172", "c172", "172", "skyhawk"], summary: "Most-built aircraft ever.",
                  representativeTypecode: "C172",
                  // "skyhawk" also names the Douglas A-4 Skyhawk jet.
                  excludedTypecodes: ["A4"]),
            .init(id: "fc177", canonicalName: "Cessna 177 Cardinal", rarity: .common,
                  modelTokens: ["cardinal", "177"], summary: "The strutless, sleeker 172 sibling.",
                  representativeTypecode: "C77R",
                  // "177" is a substring of the Aerodynos JA-177 Pingouin.
                  excludedTypecodes: ["J177"]),
            .init(id: "fc182", canonicalName: "Cessna 182", rarity: .common,
                  modelTokens: ["cessna 182", "c182", "182", "skylane"], summary: "Higher-power four-seater.",
                  representativeTypecode: "C182",
                  // "skylane" also names the Airlony Skylane microlight.
                  excludedTypecodes: ["ALSL"]),
            .init(id: "fc185", canonicalName: "Cessna 180 / 185", rarity: .common,
                  modelTokens: ["skywagon", "cessna 180", "cessna 185"], summary: "Taildragger workhorse. Bush and floats.",
                  representativeTypecode: "C185",
                  // The 207 is also marketed as a Skywagon; it belongs in the 206 / 207 slot.
                  excludedTypecodes: ["C207"]),
            .init(id: "fc195", canonicalName: "Cessna 195", rarity: .common,
                  modelTokens: ["cessna 195", "195 (lc-126)"],
                  summary: "Postwar radial-engine cabin single with a classic tailwheel stance.",
                  representativeTypecode: "C195"),
            .init(id: "fc206", canonicalName: "Cessna 206 / 207", rarity: .common,
                  modelTokens: ["cessna 206", "c206", "206", "stationair", "cessna 207"], summary: "Hauler / floatplane single.",
                  representativeTypecode: "C206",
                  // The bare "206" token also matches "Bell 206 JetRanger" and the
                  // 206LT TwinRanger, which belong in the Helicopters family, and the
                  // Beagle B-206 (BASS), a British light twin.
                  excludedTypecodes: ["B06", "B06T", "BASS"]),
            .init(id: "fc208", canonicalName: "Cessna 208 Caravan", rarity: .common,
                  modelTokens: ["caravan", "c208", "208"], summary: "Single turboprop utility hauler.",
                  representativeTypecode: "C208",
                  // "208" is a substring of the SIAI-Marchetti S-208.
                  excludedTypecodes: ["S208"]),
            .init(id: "fc210", canonicalName: "Cessna 210 Centurion", rarity: .common,
                  modelTokens: ["cessna 210", "c210", "centurion"], summary: "Fast retractable-gear six-seat single.",
                  representativeTypecode: "C210"),
            // The twin the singles-only lineup skipped (field report 2026-08-12:
            // a Cape Air 402 catch had no slot to fill).
            .init(id: "fc402", canonicalName: "Cessna 402", rarity: .common,
                  modelTokens: ["cessna 402", "c402", "402"], summary: "Twin-piston commuter. Cape Air's workhorse.",
                  representativeTypecode: "C402",
                  // The bare "402" token also matches the Champion 402 Lancer and the
                  // Falcon Air 402. (C02T, the AJI turboprop conversion of the 402, stays.)
                  excludedTypecodes: ["CH40", "F402"]),
            // "cessna 310" (canonical-only), never bare "310" — an Airbus
            // A310's canonical name contains "310" and would bleed in.
            .init(id: "fc310", canonicalName: "Cessna 310", rarity: .common,
                  modelTokens: ["cessna 310", "c310"], summary: "Sleek tip-tank twin. Sky King's ride.",
                  representativeTypecode: "C310"),
            .init(id: "fc320", canonicalName: "Cessna 320 Skyknight", rarity: .common,
                  modelTokens: ["cessna 320", "320 skyknight"],
                  summary: "Cabin-class piston twin developed from the Cessna 310 line.",
                  representativeTypecode: "C320"),
            .init(id: "fc340", canonicalName: "Cessna 340", rarity: .uncommon,
                  modelTokens: ["cessna 340"],
                  summary: "Pressurized six-seat piston twin, a step up from the 310.",
                  representativeTypecode: "C340"),
            .init(id: "fc337", canonicalName: "Cessna 337 Super Skymaster", rarity: .common,
                  modelTokens: ["cessna 337", "337 super skymaster", "super skymaster"],
                  summary: "Push-pull twin with one engine in the nose and one behind the cabin.",
                  representativeTypecode: "C337"),
            .init(id: "fc414", canonicalName: "Cessna 414 Chancellor", rarity: .common,
                  modelTokens: ["cessna 414", "414 chancellor"],
                  summary: "Pressurized cabin-class piston twin for business and personal transport.",
                  representativeTypecode: "C414"),
            .init(id: "fc421", canonicalName: "Cessna 421 Golden Eagle", rarity: .common,
                  modelTokens: ["cessna 421", "421 golden eagle", "421 executive commuter"],
                  summary: "Pressurized piston twin built for executive and commuter flying.",
                  representativeTypecode: "C421"),
            .init(id: "fc425", canonicalName: "Cessna 425 Corsair", rarity: .common,
                  modelTokens: ["cessna 425", "425 corsair", "425 conquest 1"],
                  summary: "Twin-turboprop member of Cessna's Conquest business-aircraft line.",
                  representativeTypecode: "C425"),
            .init(id: "fc441", canonicalName: "Cessna 441 Conquest II", rarity: .common,
                  modelTokens: ["cessna 441", "441 conquest"],
                  summary: "Pressurized twin-turboprop flagship of the Conquest line.",
                  representativeTypecode: "C441"),
            .init(id: "fc400", canonicalName: "Cessna 400 Corvalis", rarity: .common,
                  modelTokens: ["cessna 400", "400 corvalis", "columbia 400"],
                  summary: "Composite high-performance single that became the Cessna Corvalis TT.",
                  representativeTypecode: "COL4"),
        ]),
        .init(id: "fam-cirrus", type: .ga, title: "Cirrus", entries: [
            .init(id: "fsr20", canonicalName: "Cirrus SR20", rarity: .common,
                  modelTokens: ["sr20", "sr-20"], summary: "Composite single. Whole-plane parachute.",
                  representativeTypecode: "SR20"),
            .init(id: "fsr22", canonicalName: "Cirrus SR22", rarity: .common,
                  modelTokens: ["sr22", "sr-22"], summary: "The best-selling GA single.",
                  representativeTypecode: "SR22"),
            .init(id: "fsf50", canonicalName: "Cirrus Vision Jet", rarity: .uncommon,
                  modelTokens: ["sf50", "vision jet"], summary: "Single-engine personal jet.",
                  representativeTypecode: "SF50"),
        ]),
        .init(id: "fam-piper", type: .ga, title: "Piper", entries: [
            .init(id: "fpa28", canonicalName: "Piper PA-28 Cherokee", rarity: .common,
                  modelTokens: ["pa-28", "cherokee", "p28a"], summary: "Low-wing trainer staple.",
                  representativeTypecode: "P28A"),
            .init(id: "fpa32", canonicalName: "Piper PA-32", rarity: .common,
                  modelTokens: ["pa-32", "p32", "saratoga", "cherokee six"], summary: "Six-seat single.",
                  representativeTypecode: "PA32"),
            .init(id: "fpa44", canonicalName: "Piper PA-44 Seminole", rarity: .common,
                  modelTokens: ["pa-44", "seminole"], summary: "Light twin trainer.",
                  representativeTypecode: "PA44"),
            .init(id: "fpa34", canonicalName: "Piper PA-34 Seneca", rarity: .common,
                  modelTokens: ["pa-34", "seneca"], summary: "Six-seat twin. Trainer and light hauler.",
                  representativeTypecode: "PA34"),
            .init(id: "fpa46", canonicalName: "PA-46 / M-Class", rarity: .common,
                  modelTokens: ["pa-46", "malibu", "m350", "m500", "m600", "meridian"],
                  summary: "Pressurized single — Malibu through M600.",
                  representativeTypecode: "PA46"),
            .init(id: "fpa23", canonicalName: "Apache / Aztec / Pawnee", rarity: .common,
                  modelTokens: ["pa-23", "apache", "aztec", "pa-25", "pawnee"],
                  summary: "Vintage Pipers — 50s twins and the cropduster.",
                  representativeTypecode: "PA23",
                  // "apache" also names the AH-64 attack helicopter.
                  excludedTypecodes: ["H64"]),
            .init(id: "fpa12", canonicalName: "Piper PA-12 Super Cruiser", rarity: .common,
                  modelTokens: ["pa-12 super cruiser", "piper pa-12"],
                  summary: "Postwar cabin descendant of the Cub line.",
                  representativeTypecode: "PA12"),
            .init(id: "fpa22", canonicalName: "Piper PA-22", rarity: .common,
                  modelTokens: ["piper pa-22", "pa-22 tri-pacer", "pa-22 caribbean", "pa-22 colt"],
                  summary: "Four-seat Pacer derivative spanning the Tri-Pacer, Caribbean, and Colt.",
                  representativeTypecode: "PA22"),
            .init(id: "fpa31", canonicalName: "Piper PA-31 Navajo", rarity: .common,
                  modelTokens: ["pa-31-300 navajo", "pa-31-310 navajo", "pa-31-325 navajo",
                                "pa-31-350 chieftain", "pressurized navajo"],
                  summary: "Cabin-class piston twin — Navajo through Chieftain.",
                  representativeTypecode: "PA31"),
            .init(id: "fpa60", canonicalName: "Piper PA-60 Aerostar", rarity: .common,
                  modelTokens: ["aerostar 600", "aerostar 601", "pa-60 aerostar"],
                  summary: "High-performance piston twin, later produced as the Piper PA-60.",
                  representativeTypecode: "AEST"),
            .init(id: "fpay2", canonicalName: "Piper Cheyenne II", rarity: .common,
                  modelTokens: ["pa-31t-620 cheyenne", "cheyenne 2", "cheyenne ii"],
                  summary: "Twin-turboprop development of the PA-31 family.",
                  representativeTypecode: "PAY2"),
            .init(id: "fpa30", canonicalName: "Piper PA-30 Twin Comanche", rarity: .common,
                  modelTokens: ["piper pa-30 twin comanche", "pa-30 twin comanche", "pa-39 twin comanche"],
                  summary: "Twin-engine development of Piper's Comanche touring aircraft.",
                  representativeTypecode: "PA30"),
            .init(id: "fpa24", canonicalName: "Piper PA-24 Comanche", rarity: .common,
                  modelTokens: ["piper pa-24 comanche", "pa-24 comanche"],
                  summary: "Retractable-gear touring single that anchored Piper's late-1950s lineup.",
                  representativeTypecode: "PA24"),
        ]),
        .init(id: "fam-beech", type: .ga, title: "Beechcraft", entries: [
            .init(id: "fbe36", canonicalName: "Beechcraft Bonanza", rarity: .common,
                  modelTokens: ["bonanza", "be36", "be-36", "be35"], summary: "Iconic single — in production since 1947.",
                  representativeTypecode: "BE36"),
            .init(id: "fbe58", canonicalName: "Beechcraft Baron", rarity: .common,
                  modelTokens: ["baron", "be58", "be-58"], summary: "Cabin-class light twin.",
                  representativeTypecode: "BE58"),
            .init(id: "fbe60", canonicalName: "Beechcraft 60 Duke", rarity: .common,
                  modelTokens: ["beechcraft 60 duke", "hawker beechcraft 60 duke"],
                  summary: "Pressurized high-performance piston twin from the Beechcraft line.",
                  representativeTypecode: "BE60"),
            .init(id: "fbe20", canonicalName: "King Air 200", rarity: .uncommon,
                  modelTokens: ["king air 200", "super king air", "be20", "b200"], summary: "The ubiquitous business turboprop.",
                  representativeTypecode: "BE20",
                  // The King Air 350 is a "Super King Air" too; B350 has its own slot.
                  // BE30 (the 300, a 200 derivative) deliberately stays here:
                  // it has no slot of its own and SetsCoverageTests requires one.
                  excludedTypecodes: ["B350"]),
            .init(id: "fb350", canonicalName: "King Air 350", rarity: .uncommon,
                  modelTokens: ["king air 350", "b350"], summary: "Stretched King Air.",
                  representativeTypecode: "B350"),
            // DOC 8643 word order is "90/100 King Air" — tokens match that,
            // not the colloquial "King Air 90".
            .init(id: "fbe10", canonicalName: "King Air 90 / 100", rarity: .common,
                  modelTokens: ["90 king air", "100 king air", "king air 90", "king air 100", "be9l"],
                  summary: "The original small King Airs.",
                  representativeTypecode: "BE10"),
            .init(id: "fbe76", canonicalName: "Travel Air / Duchess", rarity: .common,
                  modelTokens: ["travel air", "duchess"],
                  summary: "Beech's classic light twins.",
                  representativeTypecode: "BE76",
                  // "travel air" also names the 1920s Travel Air company biplanes.
                  excludedTypecodes: ["TVL4", "TVLB"]),
            .init(id: "fbt34", canonicalName: "Beechcraft T-34 Mentor", rarity: .common,
                  modelTokens: ["t-34 mentor", "t-34c turbo mentor", "45 mentor", "beechcraft mentor"],
                  summary: "Military trainer derived from the Bonanza.",
                  representativeTypecode: "T34P"),
        ]),
        .init(id: "fam-diamond", type: .ga, title: "Diamond", entries: [
            .init(id: "fda20", canonicalName: "Diamond DA20", rarity: .common,
                  modelTokens: ["diamond da-20", "diamond da20"],
                  summary: "Two-seat composite trainer and light tourer from Diamond's earliest certified line.",
                  representativeTypecode: "DV20"),
            .init(id: "fda40", canonicalName: "Diamond DA40", rarity: .common,
                  modelTokens: ["da40", "da-40", "diamond star"], summary: "Composite low-wing trainer.",
                  representativeTypecode: "DA40"),
            .init(id: "fda42", canonicalName: "Diamond DA42", rarity: .common,
                  modelTokens: ["da42", "da-42", "twin star"], summary: "Diesel light twin trainer.",
                  representativeTypecode: "DA42"),
            .init(id: "fda50", canonicalName: "Diamond DA50", rarity: .rare,
                  modelTokens: ["diamond da50", "diamond da-50"],
                  summary: "Five-seat single with a wide composite cabin and retractable gear.",
                  representativeTypecode: "DA50"),
            .init(id: "fda62", canonicalName: "Diamond DA62", rarity: .common,
                  modelTokens: ["da62", "da-62"], summary: "Larger seven-seat twin.",
                  representativeTypecode: "DA62"),
        ]),
        // Rotorcraft finally get a home: 33 heli catches in prod had zero
        // set slots before this (2026-08-12 histogram audit — B407 alone
        // was the single most-caught uncovered typecode at 17).
        .init(id: "fam-heli", type: .ga, title: "Helicopters", entries: [
            .init(id: "fh-r44", canonicalName: "Robinson R44", rarity: .uncommon,
                  modelTokens: ["r44", "robinson"], summary: "Light piston heli. The rotorcraft trainer.",
                  representativeTypecode: "R44"),
            // DOC 8643 names the 206 series "406", so token matching can't
            // key on the model string (bare "406" would also catch a Cessna
            // 406) — the B06 typecode is the reliable identity here.
            .init(id: "fh-b206", canonicalName: "Bell 206", rarity: .uncommon,
                  modelTokens: ["bell 206", "jetranger", "longranger"],
                  summary: "JetRanger / LongRanger. Tours and TV news.",
                  representativeTypecode: "B06"),
            .init(id: "fh-b505", canonicalName: "Bell 505", rarity: .uncommon,
                  modelTokens: ["bell 505", "505 jet ranger x", "jet ranger x"],
                  summary: "Modern light single. Utility, training, and tours.",
                  representativeTypecode: "B505"),
            .init(id: "fh-b407", canonicalName: "Bell 407", rarity: .uncommon,
                  modelTokens: ["bell 407", "b407"], summary: "News, EMS, charter — the utility standard.",
                  representativeTypecode: "B407"),
            .init(id: "fh-b412", canonicalName: "Bell 412", rarity: .uncommon,
                  modelTokens: ["bell 412", "ab-412", "ch-146 griffon"],
                  summary: "Twin-engine medium utility helicopter for rescue, transport, and firefighting.",
                  representativeTypecode: "B412"),
            .init(id: "fh-b429", canonicalName: "Bell 429", rarity: .uncommon,
                  modelTokens: ["bell 429", "b429", "globalranger"],
                  summary: "Modern light twin. EMS and police.",
                  representativeTypecode: "B429"),
            .init(id: "fh-h500", canonicalName: "MD 500 / 530", rarity: .uncommon,
                  modelTokens: ["md 500", "md500", "md 530", "md530", "hughes 369"],
                  summary: "Compact turbine workhorse. Scout, utility, and film ship.",
                  representativeTypecode: "H500"),
            .init(id: "fh-h125", canonicalName: "Airbus H125", rarity: .uncommon,
                  modelTokens: ["h-125", "h125", "as350", "as 350", "as-350"],
                  summary: "The AStar. Tour and utility single.",
                  representativeTypecode: "AS50"),
            // AS50 also includes the single-engine AS550 Fennec, so avoid a
            // bare "Fennec" token here. AS55 is the twin-engine AS355/AS555.
            .init(id: "fh-as355", canonicalName: "Airbus AS355 / AS555", rarity: .uncommon,
                  modelTokens: ["as-355 ecureuil 2", "as355 ecureuil 2", "as-355 twinstar", "as355 twinstar",
                                "as-555 fennec", "as555 fennec"],
                  summary: "Twin-engine Ecureuil / TwinStar and military Fennec.",
                  representativeTypecode: "AS55"),
            .init(id: "fh-h120", canonicalName: "Airbus H120 Colibri", rarity: .uncommon,
                  modelTokens: ["h-120 colibri", "ec-120 colibri"],
                  summary: "Quiet light single-engine helicopter, originally introduced as the EC120 Colibri.",
                  representativeTypecode: "EC20"),
            .init(id: "fh-gazelle", canonicalName: "Aerospatiale Gazelle", rarity: .uncommon,
                  modelTokens: ["sa-341 gazelle", "sa-342 gazelle", "sa-341/342 gazelle"],
                  summary: "Fast light military helicopter built in the SA341 and SA342 series.",
                  representativeTypecode: "GAZL"),
            // No "ec-130" token here or on H130 below: Lockheed's EC-130
            // Hercules variant canonicalizes to "EC-130 …" and would bleed in.
            .init(id: "fh-h130", canonicalName: "Airbus H130", rarity: .uncommon,
                  modelTokens: ["h-130", "h130"],
                  summary: "Wide-cabin tour single. Quiet fenestron tail.",
                  representativeTypecode: "EC30"),
            .init(id: "fh-h135", canonicalName: "Airbus H135", rarity: .uncommon,
                  modelTokens: ["h-135", "h135", "ec135", "ec 135", "ec-135"],
                  summary: "Twin-engine EMS staple.",
                  representativeTypecode: "EC35"),
            .init(id: "fh-h145", canonicalName: "Airbus H145", rarity: .uncommon,
                  modelTokens: ["h-145", "h145", "ec145", "ec 145", "ec-145", "bk117", "bk 117"],
                  summary: "Police and rescue twin. Five-blade rotor on the D3.",
                  representativeTypecode: "EC45"),
            .init(id: "fh-s76", canonicalName: "Sikorsky S-76", rarity: .uncommon,
                  modelTokens: ["s-76", "s76"], summary: "Executive and offshore twin.",
                  representativeTypecode: "S76",
                  // "s-76" is a substring of the Morane-Saulnier MS-760 Paris jet.
                  excludedTypecodes: ["MS76"]),
            .init(id: "fh-s64", canonicalName: "Sikorsky S-64 / CH-54", rarity: .uncommon,
                  modelTokens: ["sikorsky s-64", "s-64 skycrane", "ch-54 tarhe"],
                  summary: "Heavy-lift flying crane built for oversized external loads.",
                  representativeTypecode: "S64"),
            .init(id: "fh-s92", canonicalName: "Sikorsky S-92", rarity: .uncommon,
                  modelTokens: ["sikorsky s-92", "sikorsky s92"],
                  summary: "Heavy twin-engine transport helicopter for offshore, SAR, and head-of-state missions.",
                  representativeTypecode: "S92"),
            .init(id: "fh-aw139", canonicalName: "Leonardo AW139", rarity: .uncommon,
                  modelTokens: ["aw139", "aw-139", "aw 139"], summary: "Medium twin. SAR, offshore, VIP.",
                  representativeTypecode: "A139"),
            .init(id: "fh-a109", canonicalName: "Leonardo AW109", rarity: .uncommon,
                  modelTokens: ["a109", "a-109", "aw109", "aw-109"], summary: "Sleek light twin. EMS and VIP.",
                  representativeTypecode: "A109",
                  // "a-109" is also the Beagle A-109 Airedale, a 1960s light single.
                  excludedTypecodes: ["AIRD"]),
            .init(id: "fh-a119", canonicalName: "Leonardo AW119", rarity: .uncommon,
                  modelTokens: ["agusta a-119 koala", "aw-119 koala", "aw119 koala"],
                  summary: "Light single-engine utility helicopter. Koala lineage, modern AW119 variants.",
                  representativeTypecode: "A119"),
            .init(id: "fh-a169", canonicalName: "Leonardo AW169", rarity: .uncommon,
                  modelTokens: ["agustawestland aw-169", "leonardo aw169", "leonardo aw-169"],
                  summary: "Intermediate twin-engine helicopter for EMS, utility, and passenger missions.",
                  representativeTypecode: "A169"),
            .init(id: "fh-exec", canonicalName: "RotorWay Exec", rarity: .uncommon,
                  modelTokens: ["rotorway exec", "huzhou taixiang exec"],
                  summary: "Two-seat piston kit helicopter from the RotorWay Exec line.",
                  representativeTypecode: "EXEC"),
            .init(id: "fh-h160", canonicalName: "Airbus H160", rarity: .uncommon,
                  modelTokens: ["h-160", "h160"], summary: "The newest Airbus medium. Biplane stabilizer.",
                  representativeTypecode: "H160"),
            .init(id: "fh-g2ca", canonicalName: "Guimbal Cabri G2", rarity: .uncommon,
                  modelTokens: ["guimbal cabri", "g-2 cabri", "cabri g2"],
                  summary: "Compact two-seat piston trainer with a fenestron tail.",
                  representativeTypecode: "G2CA"),
            .init(id: "fh-w3", canonicalName: "PZL W-3 Sokół", rarity: .uncommon,
                  modelTokens: ["pzl-swidnik w-3"],
                  summary: "Polish medium twin, at work in rescue, police and firefighting.",
                  representativeTypecode: "W3"),
        ]),
        // Sailplanes (2026-12-21). ICAO DOC 8643 lists no gliders, so these
        // codes come from the generator's own SAILPLANES table. Every slot
        // matches by typecode only (no model tokens): "discus", "nimbus" and
        // "arcus" are ordinary words other makers use. A slot that groups
        // several models keeps the commonest as its representative (which
        // sets the tier) and lists the rest in `groupedTypecodes`.
        .init(id: "fam-sailplanes", type: .ga, title: "Sailplanes", entries: [
            .init(id: "fsp-ask21", canonicalName: "Schleicher ASK 21", rarity: .rare,
                  modelTokens: [], summary: "Two-seat fiberglass trainer. The glider most clubs teach in.",
                  representativeTypecode: "AS21"),
            .init(id: "fsp-asw20", canonicalName: "Schleicher ASW 20", rarity: .uncommon,
                  modelTokens: [], summary: "Flapped 15-metre racer from the late 1970s, built in the hundreds.",
                  representativeTypecode: "AS20"),
            .init(id: "fsp-asw24", canonicalName: "Schleicher ASW 24 / ASW 28", rarity: .rare,
                  modelTokens: [], summary: "Standard class single-seaters: 15 metres, no flaps.",
                  groupedTypecodes: ["AS28"],
                  representativeTypecode: "AS24"),
            .init(id: "fsp-asw27", canonicalName: "Schleicher ASW 27 / ASG 29", rarity: .uncommon,
                  modelTokens: [], summary: "Flapped racer, flown at 15 or 18 metres.",
                  representativeTypecode: "AS29"),
            .init(id: "fsp-ash", canonicalName: "Schleicher ASH / ASW 22", rarity: .rare,
                  modelTokens: [],
                  summary: "The long wings: 18 metres on the ASH 26 and 31, 26.5 on the two-seat ASH 30.",
                  groupedTypecodes: ["AS22", "AS25", "AS26", "AS30"],
                  representativeTypecode: "AS31"),
            .init(id: "fsp-as33", canonicalName: "Schleicher ASG 32 / AS 33 / AS 34", rarity: .rare,
                  modelTokens: [], summary: "Schleicher's current line. Most carry an engine that folds away.",
                  groupedTypecodes: ["A33E", "A33P", "A34E"],
                  representativeTypecode: "A32P"),
            .init(id: "fsp-discus", canonicalName: "Schempp-Hirth Discus", rarity: .uncommon,
                  modelTokens: [], summary: "The standard class benchmark since 1984.",
                  representativeTypecode: "DISC"),
            .init(id: "fsp-duo", canonicalName: "Schempp-Hirth Duo Discus / Arcus", rarity: .rare,
                  modelTokens: [], summary: "20-metre two-seaters built for cross-country flying.",
                  groupedTypecodes: ["ARCE", "ARCP"],
                  representativeTypecode: "DUOD"),
            .init(id: "fsp-ventus", canonicalName: "Schempp-Hirth Ventus", rarity: .uncommon,
                  modelTokens: [], summary: "Flapped racer, now in its third generation.",
                  groupedTypecodes: ["VNTE"],
                  representativeTypecode: "VENT"),
            .init(id: "fsp-nimbus", canonicalName: "Schempp-Hirth Nimbus / Janus", rarity: .rare,
                  modelTokens: [], summary: "The open class Nimbus and the two-seat Janus.",
                  groupedTypecodes: ["JANU"],
                  representativeTypecode: "NIMB"),
            .init(id: "fsp-g103", canonicalName: "Grob G 103 Twin Astir", rarity: .uncommon,
                  modelTokens: [], summary: "Sturdy two-seat club trainer.",
                  representativeTypecode: "G103"),
            .init(id: "fsp-dg", canonicalName: "DG sailplanes", rarity: .rare,
                  modelTokens: [],
                  summary: "Glaser-Dirks and its successor DG Flugzeugbau, from the DG-400 to the DG-1000.",
                  groupedTypecodes: ["DG40", "DG50", "DG60", "DG80"],
                  representativeTypecode: "DG1T"),
            .init(id: "fsp-ls", canonicalName: "Rolladen-Schneider LS8 / LS10", rarity: .rare,
                  modelTokens: [], summary: "Standard class LS8 and the flapped LS10 that DG finished.",
                  groupedTypecodes: ["LS10"],
                  representativeTypecode: "LS8"),
            .init(id: "fsp-jonker", canonicalName: "Jonker JS1 / JS3", rarity: .rare,
                  modelTokens: [], summary: "South African racers, many with a jet or electric sustainer.",
                  groupedTypecodes: ["JS1J", "JS3J"],
                  representativeTypecode: "JS3E"),
            // Was "Sailplane" in Sport & classics (GLID only); the id is kept
            // for its card-back record. GLID and GLIM are ICAO's generic
            // glider designators and have no table row, so this slot has no
            // representative typecode and keeps a curated tier.
            .init(id: "fsc-glider", canonicalName: "Other sailplane", rarity: .common,
                  modelTokens: [],
                  summary: "Every other glider: the generic designators and the rare makes.",
                  exactTypecodes: ["GLID", "GLIM"],
                  groupedTypecodes: ["EB29", "LK17", "LK7E", "S12S", "SF27", "SOLI", "TFK2"]),
        ]),
        .init(id: "fam-bombardier-biz", type: .biz, title: "Bombardier Business Jets", entries: [
            .init(id: "fcl35", canonicalName: "Challenger 350", rarity: .uncommon,
                  modelTokens: ["challenger 3", "cl35", "cl30"], summary: "Super-midsize Challenger.",
                  representativeTypecode: "CL35"),
            .init(id: "fcl60", canonicalName: "Challenger 650", rarity: .uncommon,
                  modelTokens: ["challenger 6", "cl60", "challenger 604", "challenger 650"], summary: "Large-cabin Challenger.",
                  representativeTypecode: "CL60"),
            .init(id: "fglex", canonicalName: "Global 6000", rarity: .rare,
                  modelTokens: ["global 6000", "global express", "glex"], summary: "Long-range Global.",
                  representativeTypecode: "GLEX"),
            .init(id: "fgl5t", canonicalName: "Global 5000", rarity: .rare,
                  modelTokens: ["global 5000", "gl5t"], summary: "Long-range Global with a shorter cabin.",
                  representativeTypecode: "GL5T"),
            .init(id: "fgl7t", canonicalName: "Global 7500", rarity: .rare,
                  modelTokens: ["global 7500", "global 7000", "gl7t"], summary: "Ultra-long-range flagship.",
                  representativeTypecode: "GL7T"),
        ]),
        .init(id: "fam-falcon", type: .biz, title: "Dassault Falcon", entries: [
            .init(id: "ffa20", canonicalName: "Falcon 20", rarity: .uncommon,
                  modelTokens: ["mystère 20", "mystere 20", "fan jet falcon"],
                  summary: "The original Falcon business jet, also known as the Mystère 20.",
                  representativeTypecode: "FA20"),
            .init(id: "ffa50", canonicalName: "Falcon 50", rarity: .uncommon,
                  modelTokens: ["falcon 50", "fa50"], summary: "The first transoceanic Falcon tri-jet.",
                  representativeTypecode: "FA50"),
            .init(id: "ff2th", canonicalName: "Falcon 2000", rarity: .uncommon,
                  modelTokens: ["falcon 2000", "f2th"], summary: "Twin-engine large-cabin Falcon.",
                  representativeTypecode: "F2TH"),
            .init(id: "ff900", canonicalName: "Falcon 900", rarity: .uncommon,
                  modelTokens: ["falcon 900", "f900"], summary: "Three-engine widebody-cabin Falcon.",
                  representativeTypecode: "F900"),
            .init(id: "ffa6x", canonicalName: "Falcon 6X", rarity: .uncommon,
                  modelTokens: ["falcon 6x", "fa6x"], summary: "Ultra-widebody long-range Falcon twinjet.",
                  representativeTypecode: "FA6X"),
            .init(id: "ffa7x", canonicalName: "Falcon 7X", rarity: .uncommon,
                  modelTokens: ["falcon 7x", "fa7x"], summary: "Tri-jet, fly-by-wire flagship.",
                  representativeTypecode: "FA7X"),
            .init(id: "ffa8x", canonicalName: "Falcon 8X", rarity: .uncommon,
                  modelTokens: ["falcon 8x", "fa8x"], summary: "Longest-range Falcon tri-jet.",
                  representativeTypecode: "FA8X"),
        ]),
        .init(id: "fam-embraer-exec", type: .biz, title: "Embraer Executive", entries: [
            .init(id: "fe50p", canonicalName: "Phenom 100", rarity: .uncommon,
                  modelTokens: ["phenom 100", "e50p"], summary: "Entry-level very-light jet.",
                  representativeTypecode: "E50P"),
            .init(id: "fe55p", canonicalName: "Phenom 300", rarity: .uncommon,
                  modelTokens: ["phenom 300", "e55p"], summary: "Best-selling light jet.",
                  representativeTypecode: "E55P"),
            // "legacy 450"/"e545": the EMB-545 (Legacy 450 → Praetor 500)
            // resolves to canonical "EMB-545 Legacy 450", which none of the
            // old tokens matched — 3 prod catches fell through (2026-08-12).
            .init(id: "fe550", canonicalName: "Praetor 500", rarity: .uncommon,
                  modelTokens: ["praetor", "legacy 500", "legacy 450", "e550", "e545"], summary: "Midsize Embraer business jet.",
                  representativeTypecode: "E550"),
            .init(id: "fe35l", canonicalName: "Legacy 600", rarity: .uncommon,
                  modelTokens: ["legacy 600", "legacy 650", "e35l"], summary: "ERJ-derived large-cabin jet.",
                  representativeTypecode: "E35L"),
        ]),
    ]

    // Third gap chunk (2026-08-24 coverage audit vs. the full prod catch
    // census): turboprops, commuters, military, light/classic bizjets,
    // vintage, and sport types — 49 typecodes (~6% of catches) previously
    // matched NO family set. With these, every type observed in prod lands
    // somewhere; `SetsCoverageTests` pins that against a census snapshot.
    private static let familiesGapC: [CardSet] = [
        .init(id: "fam-turboprop-singles", type: .ga, title: "Turboprop singles", entries: [
            .init(id: "ftp-epic", canonicalName: "Epic LT / E1000", rarity: .rare,
                  modelTokens: ["epic lt", "e1000", "e-1000"],
                  summary: "Carbon-composite speedster. Kit-built LT to certified E1000.",
                  representativeTypecode: "EPIC"),
            .init(id: "ftp-pc12", canonicalName: "Pilatus PC-12", rarity: .uncommon,
                  modelTokens: ["pc-12", "pc12"], summary: "The Swiss do-everything single. Charter king.",
                  representativeTypecode: "PC12"),
            .init(id: "ftp-tbm", canonicalName: "Daher TBM", rarity: .uncommon,
                  modelTokens: ["tbm"], summary: "Fast personal turboprop — 700 through 960.",
                  representativeTypecode: "TBM9",
                  // The WWII Grumman "TBM Avenger" (TBM) shares the token.
                  excludedTypecodes: ["TBM"]),
            .init(id: "ftp-kodiak", canonicalName: "Kodiak 100", rarity: .common,
                  modelTokens: ["kodiak"], summary: "Short-field utility single. Floats optional.",
                  representativeTypecode: "K100"),
            .init(id: "ftp-beaver", canonicalName: "DHC-2 Beaver", rarity: .common,
                  modelTokens: ["dhc-2", "beaver"], summary: "The classic bush plane. Often on floats.",
                  representativeTypecode: "DHC2",
                  // "beaver" also names the ASAP Beaver ultralight.
                  excludedTypecodes: ["BEVR"]),
        ]),
        .init(id: "fam-avanti", type: .ga, title: "Piaggio Avanti", entries: [
            .init(id: "fav-p180", canonicalName: "Piaggio P.180 Avanti", rarity: .rare,
                  modelTokens: ["p-180 avanti", "p.180 avanti"],
                  summary: "Twin pusher-prop business aircraft with three lifting surfaces.",
                  representativeTypecode: "P180"),
        ]),
        .init(id: "fam-mu2", type: .biz, title: "Mitsubishi MU-2", entries: [
            .init(id: "fmu2", canonicalName: "Mitsubishi MU-2", rarity: .uncommon,
                  modelTokens: ["mitsubishi mu-2", "mitsubishi mu 2", "mu-2 marquise", "mu-2 solitaire"],
                  summary: "Fast twin-turboprop business and utility aircraft built in short- and long-body variants.",
                  representativeTypecode: "MU2"),
        ]),
        .init(id: "fam-twin-commander", type: .biz, title: "Twin Commander", entries: [
            .init(id: "ftc-690", canonicalName: "Twin Commander 690 / JetProp 840", rarity: .common,
                  modelTokens: ["gulfstream 690 jetprop commander 840", "gulfstream 690 jetprop commander 900",
                                "rockwell 690 turbo commander 690", "rockwell 690 jetprop commander 840"],
                  summary: "Pressurized twin-turboprop business family spanning the 690 and JetProp 840/900.",
                  representativeTypecode: "AC90"),
        ]),
        .init(id: "fam-commuter-props", type: .regional, title: "Commuter props", entries: [
            .init(id: "fcp-islander", canonicalName: "BN-2 Islander", rarity: .uncommon,
                  modelTokens: ["bn-2", "islander"], summary: "Boxy island-hopper. Ten seats, two pistons.",
                  representativeTypecode: "BN2P"),
            .init(id: "fcp-twinotter", canonicalName: "DHC-6 Twin Otter", rarity: .uncommon,
                  modelTokens: ["dhc-6", "twin otter"], summary: "STOL twin. Skis, floats, gravel bars.",
                  representativeTypecode: "DHC6"),
            .init(id: "fcp-saab340", canonicalName: "Saab 340", rarity: .common,
                  modelTokens: ["saab 340", "sf34"], summary: "Swedish 30-seater. Freight and regionals now.",
                  representativeTypecode: "SF34"),
            .init(id: "fcp-e120", canonicalName: "Embraer EMB-120 Brasilia", rarity: .common,
                  modelTokens: ["embraer emb-120 brasilia", "emb-120 brasilia"],
                  summary: "Thirty-seat regional turboprop built for short feeder routes.",
                  representativeTypecode: "E120"),
            .init(id: "fcp-l410", canonicalName: "L-410 Turbolet", rarity: .uncommon,
                  modelTokens: ["l-410", "turbolet"], summary: "Czech 19-seat commuter twin.",
                  representativeTypecode: "L410"),
            .init(id: "fcp-be99", canonicalName: "Beech 99", rarity: .rare,
                  modelTokens: ["99 airliner", "be99"], summary: "Small feeder liner. Cargo runs today.",
                  representativeTypecode: "BE99"),
            .init(id: "fcp-b190", canonicalName: "Beechcraft 1900", rarity: .common,
                  modelTokens: ["beechcraft 1900", "beech 1900", "raytheon 1900"],
                  summary: "Nineteen-seat twin-turboprop commuter developed from the King Air family.",
                  representativeTypecode: "B190"),
            .init(id: "fcp-p2012", canonicalName: "Tecnam P-2012 Traveller", rarity: .rare,
                  modelTokens: ["p-2012", "p2012"], summary: "Modern 11-seat commuter twin. A small but growing fleet.",
                  representativeTypecode: "P212"),
            .init(id: "fcp-js32", canonicalName: "Jetstream Super 31", rarity: .common,
                  modelTokens: ["bae-3200 jetstream super 31", "jetstream super 31"],
                  summary: "British twin-turboprop feeder airliner built for short regional sectors.",
                  representativeTypecode: "JS32"),
            .init(id: "fcp-metro", canonicalName: "Fairchild Swearingen Metro", rarity: .common,
                  modelTokens: ["fairchild sa-227 metro", "fairchild swearingen sa-227 metro",
                                "fairchild dornier sa-227 metro", "swearingen sa-227 metro"],
                  summary: "Twin-turboprop Metro and Expediter family built for short commuter and cargo routes.",
                  representativeTypecode: "SW4"),
            .init(id: "fcp-short330", canonicalName: "Short 330", rarity: .rare,
                  modelTokens: ["short 330"],
                  summary: "Thirty-seat twin-turboprop commuter and cargo aircraft, also flown as the C-23 Sherpa.",
                  representativeTypecode: "SH33"),
        ]),
        .init(id: "fam-military", type: .mil, title: "Military", entries: [
            .init(id: "fm-p8", canonicalName: "Boeing P-8 Poseidon", rarity: .epic,
                  modelTokens: ["boeing p-8 poseidon"],
                  summary: "Maritime patrol and reconnaissance aircraft derived from the Boeing 737.",
                  representativeTypecode: "P8"),
            .init(id: "fm-t33", canonicalName: "Lockheed T-33 Shooting Star", rarity: .epic,
                  modelTokens: ["lockheed t-33 shooting star"],
                  summary: "Two-seat jet trainer developed from the P-80 Shooting Star.",
                  representativeTypecode: "T33"),
            .init(id: "fm-a400m", canonicalName: "Airbus A400M Atlas", rarity: .epic,
                  modelTokens: ["airbus a400m atlas", "airbus a400m"],
                  summary: "Four-engine tactical and strategic military airlifter.",
                  representativeTypecode: "A400"),
            .init(id: "fm-e6", canonicalName: "Boeing E-6 Mercury", rarity: .legendary,
                  modelTokens: ["boeing e-6 mercury"],
                  summary: "Airborne strategic command post and submarine communications relay.",
                  representativeTypecode: "E6"),
            // E3TF is the USAF/NATO E-3A/B/C/G; E3CF is the CFM56-engined
            // E-3D/F (RAF, France, Saudi). Full "e-3x sentry" tokens, never
            // bare "sentry" — the Sentry 4T ultralight would bleed in.
            .init(id: "fm-e3", canonicalName: "Boeing E-3 Sentry", rarity: .legendary,
                  modelTokens: ["e-3 sentry", "e-3a sentry", "e-3b sentry", "e-3c sentry",
                                "e-3d sentry", "e-3f sentry", "e-3g sentry"],
                  summary: "AWACS. A 707 airframe carrying a 30-foot rotating radar dome.",
                  exactTypecodes: ["E3CF"],
                  representativeTypecode: "E3TF"),
            .init(id: "fm-f5", canonicalName: "Northrop F-5 Tiger II", rarity: .legendary,
                  modelTokens: ["northrop f-5 tiger 2", "northrop f-5 tiger ii", "northrop f-5 freedom fighter",
                                "northrop f 5f"],
                  summary: "Light supersonic fighter used for training, aggressor, and allied service.",
                  representativeTypecode: "F5"),
            // Both designators: F18H (A–D Hornet) and F18S (E/F Super Hornet,
            // the Blue Angels since 2021). "f/a-18", never bare "hornet" —
            // the DH.87 Hornet Moth and homebuilt Hornets would bleed in.
            .init(id: "fm-hornet", canonicalName: "F/A-18 Hornet / Super Hornet", rarity: .legendary,
                  modelTokens: ["f/a-18"],
                  summary: "Carrier strike fighter. The Blue Angels fly the Super Hornet.",
                  exactTypecodes: ["F18H"],
                  representativeTypecode: "F18S"),
            .init(id: "fm-t38", canonicalName: "Northrop T-38 Talon", rarity: .epic,
                  modelTokens: ["northrop t-38 talon"],
                  summary: "Twin-engine supersonic advanced trainer used for fighter and bomber pilot preparation.",
                  representativeTypecode: "T38"),
            .init(id: "fm-texan2", canonicalName: "Beechcraft T-6 Texan II", rarity: .common,
                  modelTokens: ["beechcraft t-6 texan 2", "hawker beechcraft t-6 texan 2",
                                "raytheon t-6 texan 2", "t-6a texan ii"],
                  summary: "Single-engine turboprop primary trainer used by the U.S. Air Force and Navy.",
                  representativeTypecode: "TEX2"),
            .init(id: "fm-l39", canonicalName: "Aero L-39 Albatros", rarity: .rare,
                  modelTokens: ["aero l-39 albatros"],
                  summary: "Czech jet trainer used for military flight instruction and light attack.",
                  representativeTypecode: "L39"),
            .init(id: "fm-c130", canonicalName: "C-130 Hercules", rarity: .epic,
                  modelTokens: ["c-130", "hercules"], summary: "Four-turboprop airlifter. Sixty years of Herc.",
                  representativeTypecode: "C130"),
            .init(id: "fm-c17", canonicalName: "C-17 Globemaster", rarity: .epic,
                  modelTokens: ["c-17", "globemaster"], summary: "Heavy airlifter. T-tail, four huge turbofans.",
                  representativeTypecode: "C17"),
            .init(id: "fm-c27j", canonicalName: "C-27J Spartan", rarity: .epic,
                  modelTokens: ["c-27j spartan"], summary: "Twin-turboprop tactical airlifter built for short, rough strips.",
                  representativeTypecode: "C27J"),
            .init(id: "fm-cn235", canonicalName: "CASA CN-235", rarity: .common,
                  modelTokens: ["casa cn-235"],
                  summary: "Twin-turboprop tactical transport used for airlift, patrol, and surveillance.",
                  representativeTypecode: "CN35"),
            .init(id: "fm-kc135", canonicalName: "KC-135 Stratotanker", rarity: .epic,
                  modelTokens: ["kc-135", "stratotanker", "c-135"], summary: "The 707's tanker sibling. Still everywhere.",
                  representativeTypecode: "K35R"),
            .init(id: "fm-c5", canonicalName: "C-5 Galaxy", rarity: .epic,
                  modelTokens: ["c-5m", "super galaxy"], summary: "The biggest airlifter in the US fleet.",
                  representativeTypecode: "C5M"),
            .init(id: "fm-uh60", canonicalName: "UH-60 Black Hawk", rarity: .epic,
                  modelTokens: ["uh-60", "black hawk", "s-70", "h-60"], summary: "The military utility helicopter.",
                  representativeTypecode: "H60",
                  // "h-60" is a substring of the de Havilland DH-60 Moth biplane.
                  excludedTypecodes: ["DH60"]),
            .init(id: "fm-uh1", canonicalName: "Bell UH-1 Iroquois", rarity: .epic,
                  modelTokens: ["uh-1 iroquois", "bell 204", "bell 205", "huey"],
                  summary: "The iconic Huey utility helicopter, built around the Bell 204/205 family.",
                  representativeTypecode: "UH1"),
            .init(id: "fm-ch47", canonicalName: "CH-47 Chinook", rarity: .epic,
                  modelTokens: ["ch-47", "chinook", "vertol"], summary: "Tandem-rotor heavy lifter.",
                  representativeTypecode: "H47",
                  // "chinook" also names an ASAP ultralight, and "vertol" matches the
                  // H-21 Work Horse and the CH-46 Sea Knight, which are different helicopters.
                  excludedTypecodes: ["CHIN", "H21", "H46"]),
            // "ah-64", never bare "apache" — the Piper PA-23 Apache has its own slot.
            .init(id: "fm-ah64", canonicalName: "AH-64 Apache", rarity: .epic,
                  modelTokens: ["ah-64"], summary: "Army attack helicopter. Tandem seats, chin gun, stub wings.",
                  representativeTypecode: "H64"),
            // Both designators: H53S is the three-engine CH-53E/K (the usual
            // catch), H53 the twin-engine CH-53A/D and MH-53.
            .init(id: "fm-ch53", canonicalName: "CH-53 Sea Stallion / Super Stallion", rarity: .epic,
                  modelTokens: ["ch-53", "mh-53", "sikorsky s-80", "sikorsky s-65"],
                  summary: "Marine and Navy heavy lifter. The Super Stallion adds a third engine and a seventh blade.",
                  exactTypecodes: ["H53"],
                  representativeTypecode: "H53S"),
            // "grumman e-2", never bare "e-2" — too short to be safe as a substring.
            .init(id: "fm-e2", canonicalName: "Grumman E-2 Hawkeye", rarity: .epic,
                  modelTokens: ["grumman e-2", "e-2 hawkeye", "e-2c hawkeye", "e-2d hawkeye"],
                  summary: "Carrier airborne early warning. Twin turboprops under a radar dish.",
                  representativeTypecode: "E2"),
            .init(id: "fm-hh65", canonicalName: "HH-65 Dolphin", rarity: .uncommon,
                  modelTokens: ["hh-65", "dauphin", "dolphin"], summary: "Coast Guard orange. Fenestron tail.",
                  representativeTypecode: "AS65"),
            .init(id: "fm-hawk", canonicalName: "BAE Systems Hawk", rarity: .common,
                  modelTokens: ["bae systems hawk", "hawker siddeley hawk"],
                  summary: "Advanced jet trainer used by air forces around the world.",
                  representativeTypecode: "HAWK"),
            .init(id: "fm-pc21", canonicalName: "Pilatus PC-21", rarity: .epic,
                  modelTokens: ["pilatus pc-21", "pilatus e-27"],
                  summary: "High-performance turboprop trainer built for modern military pilot training.",
                  representativeTypecode: "PC21"),
            .init(id: "fm-pc7", canonicalName: "Pilatus PC-7", rarity: .common,
                  modelTokens: ["pilatus pc-7 astra", "pilatus pc-7 turbo trainer"],
                  summary: "Turboprop basic trainer used to prepare military pilots for advanced aircraft.",
                  representativeTypecode: "PC7"),
            .init(id: "fm-u2", canonicalName: "Lockheed U-2 Dragon Lady", rarity: .legendary,
                  modelTokens: ["lockheed u-2", "lockheed u-2s dragon lady"],
                  summary: "Single-engine high-altitude reconnaissance and surveillance aircraft.",
                  representativeTypecode: "U2"),
        ]),
        .init(id: "fam-classic-biz", type: .biz, title: "Classic bizjets", entries: [
            .init(id: "fcb-sabreliner", canonicalName: "North American Sabreliner 40 / 60", rarity: .uncommon,
                  modelTokens: ["rockwell na-265 sabre 40", "rockwell sabre 40",
                                "north american sabreliner 40", "north american sabreliner 60"],
                  summary: "Early American twin-engine business jet, also flown as the military T-39.",
                  representativeTypecode: "SBR1"),
            .init(id: "fcb-learjet", canonicalName: "Learjet", rarity: .uncommon,
                  modelTokens: ["learjet"], summary: "THE bizjet name. 35 through 75, all slim and fast.",
                  representativeTypecode: "LJ60"),
            .init(id: "fcb-hawker", canonicalName: "Hawker 800", rarity: .uncommon,
                  modelTokens: ["hawker 8", "800xp", "hs-125", "bae 125"], summary: "British midsize. Decades of the same good shape.",
                  representativeTypecode: "H25B"),
            .init(id: "fcb-beechjet", canonicalName: "Beechjet 400", rarity: .uncommon,
                  modelTokens: ["beechjet", "hawker 400"], summary: "Light twin jet — Mitsubishi design, Wichita badge.",
                  representativeTypecode: "BE40",
                  // "hawker 400" is a prefix of "Hawker 4000", a much larger jet.
                  excludedTypecodes: ["HA4T"]),
            .init(id: "fcb-hawker4000", canonicalName: "Hawker 4000", rarity: .uncommon,
                  modelTokens: ["hawker 4000"],
                  summary: "Super-midsize with a composite fuselage. The last new Hawker.",
                  representativeTypecode: "HA4T"),
        ]),
        .init(id: "fam-light-jets", type: .biz, title: "Light jets", entries: [
            .init(id: "flj-hondajet", canonicalName: "HondaJet", rarity: .uncommon,
                  modelTokens: ["hondajet", "ha-420"], summary: "Engines over the wing. Yes, that Honda.",
                  representativeTypecode: "HDJT"),
            .init(id: "flj-pc24", canonicalName: "Pilatus PC-24", rarity: .uncommon,
                  modelTokens: ["pc-24", "pc24"], summary: "A jet that lands on grass. Swiss practicality.",
                  representativeTypecode: "PC24"),
            .init(id: "flj-eclipse", canonicalName: "Eclipse 500", rarity: .uncommon,
                  modelTokens: ["eclipse"], summary: "The very-light-jet dream, tiny and efficient.",
                  representativeTypecode: "EA50",
                  // "eclipse" also names the ELA-10 autogyro and the Aerosette MH-46.
                  excludedTypecodes: ["EL10", "MH46"]),
            .init(id: "flj-premier", canonicalName: "Beechcraft Premier I", rarity: .uncommon,
                  modelTokens: ["hawker beechcraft 390 premier 1", "raytheon 390 premier 1"],
                  summary: "Composite-fuselage light business jet developed as the Model 390.",
                  representativeTypecode: "PRM1"),
        ]),
        .init(id: "fam-vintage", type: .heritage, title: "Vintage & warbirds", entries: [
            .init(id: "fv-dh82", canonicalName: "de Havilland DH.82 Tiger Moth / Queen Bee", rarity: .common,
                  modelTokens: ["de havilland dh-82 tiger moth", "de havilland dh-82 queen bee"],
                  summary: "1930s biplane trainer family that includes the radio-controlled Queen Bee.",
                  representativeTypecode: "DH82"),
            .init(id: "fv-safir", canonicalName: "Saab 91 Safir", rarity: .rare,
                  modelTokens: ["saab 91", "91 safir"], summary: "Swedish four-seat trainer from the 1940s.",
                  representativeTypecode: "SB91"),
            .init(id: "fv-stearman", canonicalName: "Stearman Kaydet", rarity: .common,
                  modelTokens: ["stearman", "kaydet"], summary: "Open-cockpit biplane trainer. Barnstormer look.",
                  representativeTypecode: "ST75",
                  // Stearman's pre-Kaydet C-3, Junior Speedmail and YPT-9, and the
                  // Podesva Stearman, are not Kaydets.
                  excludedTypecodes: ["PSTM", "ST3", "ST4", "ST6"]),
            .init(id: "fv-great-lakes", canonicalName: "Great Lakes Sport Trainer", rarity: .common,
                  modelTokens: ["great lakes 2t-1 sport", "great lakes sport trainer"],
                  summary: "Classic two-seat aerobatic biplane descended from the 1929 Sport Trainer.",
                  representativeTypecode: "G2T1"),
            .init(id: "fv-cub", canonicalName: "Piper Cub", rarity: .common,
                  modelTokens: ["super cub", "j-3 cub", "ne cub", "carbon cub"], summary: "Yellow, slow, beloved. The original trainer.",
                  representativeTypecode: "J3",
                  // "super cub" also names the Light Miniature LM-5 scale replica.
                  excludedTypecodes: ["LM5X"]),
            .init(id: "fv-luscombe8", canonicalName: "Luscombe 8 Silvaire", rarity: .common,
                  modelTokens: ["luscombe 8", "luscombe 8 silvaire"],
                  summary: "Classic light single known through the long-running Model 8 and Silvaire line.",
                  representativeTypecode: "L8"),
            .init(id: "fv-dc3", canonicalName: "Douglas DC-3", rarity: .rare,
                  modelTokens: ["dc-3"], summary: "The airliner that made airlines. Still working.",
                  representativeTypecode: "DC3"),
            .init(id: "fv-t6", canonicalName: "T-6 Texan", rarity: .rare,
                  modelTokens: ["texan", "harvard", "at-6"], summary: "WWII advanced trainer. The airshow growl.",
                  representativeTypecode: "T6",
                  // "at-6" is also a substring of the Air Tractor AT-602 and the
                  // FMA IA-63 Pampa ("AT-63"); "harvard" and "texan" also name the E-Z
                  // Harvard replica kit and the Fly Synthesis Texan microlight.
                  excludedTypecodes: ["TEX2", "AT6T", "IA63", "EZHV", "TEXA"]),
            .init(id: "fv-cj6", canonicalName: "Nanchang CJ-6", rarity: .rare,
                  modelTokens: ["nanchang cj-6", "hongdu cj-6", "hongdu bt-6"],
                  summary: "Chinese military trainer now commonly flown as a warbird.",
                  representativeTypecode: "CJ6"),
            .init(id: "fv-p149", canonicalName: "Focke-Wulf FWP-149", rarity: .common,
                  modelTokens: ["focke-wulf fwp-149", "focke-wulf fwp 149"],
                  summary: "1950s liaison aircraft and primary trainer built for the German air force.",
                  representativeTypecode: "P149"),
            // "p-51" only, never "mustang" — the Citation Mustang would
            // bleed into this slot (and vice versa; see fc-mustang).
            .init(id: "fv-p51", canonicalName: "P-51 Mustang", rarity: .rare,
                  modelTokens: ["p-51", "tf-51"], summary: "The WWII fighter. Merlin sound included.",
                  representativeTypecode: "P51",
                  // "p-51" also matches scale replicas and a P-51-shaped Cameron hot-air
                  // balloon. They are not Mustangs.
                  excludedTypecodes: ["FE51", "FS51", "GR51", "MJ7"]),
            // The Avenger's home now that the Daher TBM slot excludes it
            // (FAA raw models read "TBM-3E" and used to fill that slot).
            .init(id: "fv-tbm", canonicalName: "Grumman TBM Avenger", rarity: .rare,
                  modelTokens: ["tbm avenger", "tbm-3"],
                  summary: "WWII carrier torpedo bomber. The biggest single-engine warbird you'll see.",
                  representativeTypecode: "TBM"),
            // "p4y", never bare "privateer" — the Privateer amphibian (PVTR)
            // and the Arctic S-4 Privateer are different aircraft.
            .init(id: "fv-p4y", canonicalName: "Consolidated PB4Y-2 Privateer", rarity: .epic,
                  modelTokens: ["p4y", "pb4y"],
                  summary: "WWII Navy patrol bomber, a single-tail B-24. Flew on as a fire tanker.",
                  representativeTypecode: "P4Y"),
            .init(id: "fv-birddog", canonicalName: "Cessna O-1 Bird Dog", rarity: .uncommon,
                  modelTokens: ["bird dog"],
                  summary: "Army observation plane of Korea and Vietnam. High wing, big windows.",
                  representativeTypecode: "O1"),
        ]),
        .init(id: "fam-sport-classics", type: .ga, title: "Sport & classics", entries: [
            .init(id: "fsc-tailwind", canonicalName: "Wittman Tailwind", rarity: .uncommon,
                  modelTokens: ["wittman tailwind", "wittman w-8 tailwind"],
                  summary: "Steve Wittman's fast two-seat homebuilt, first flown in the 1950s.",
                  representativeTypecode: "TAIL"),
            .init(id: "fsc-aquila-a210", canonicalName: "Aquila A210", rarity: .common,
                  modelTokens: ["aquila a-210", "aquila a210"],
                  summary: "Composite two-seat trainer and tourer from Aquila Aviation.",
                  representativeTypecode: "A210"),
            .init(id: "fsc-alarus", canonicalName: "AMD Alarus", rarity: .common,
                  modelTokens: ["amd ch-2000 alarus", "amd alarus", "zenair ch-2000 alarus"],
                  summary: "Two-seat light trainer from the CH-2000 Zenith line.",
                  representativeTypecode: "CH2T"),
            .init(id: "fsc-mt03", canonicalName: "AutoGyro MT-03", rarity: .uncommon,
                  modelTokens: ["autogyro mt-03", "rotorsport mt-03"],
                  summary: "Tandem two-seat gyroplane that preceded the MTOsport.",
                  representativeTypecode: "MT"),
            .init(id: "fsc-sf25", canonicalName: "Scheibe SF-25 Falke", rarity: .common,
                  modelTokens: ["scheibe sf-25 falke", "sportavia-putzer sf-25 falke"],
                  summary: "Two-seat touring motor glider from the long-running Falke family.",
                  representativeTypecode: "SF25"),
            .init(id: "fsc-mooney", canonicalName: "Mooney M20", rarity: .common,
                  modelTokens: ["mooney"], summary: "Backwards tail, forward speed.",
                  representativeTypecode: "M20P"),
            .init(id: "fsc-fk9", canonicalName: "B&F FK9", rarity: .common,
                  modelTokens: ["b & f technik fk-9", "b&f technik fk-9", "fk aircraft fk9"],
                  summary: "Two-seat high-wing light aircraft for touring, training, and glider towing.",
                  representativeTypecode: "FK9"),
            .init(id: "fsc-risen", canonicalName: "Porto Risen", rarity: .common,
                  modelTokens: ["porto risen", "porto aviation risen"],
                  summary: "High-performance two-seat composite ultralight built for efficient touring.",
                  representativeTypecode: "RISN"),
            .init(id: "fsc-wt9", canonicalName: "Aerospool WT9 Dynamic", rarity: .common,
                  modelTokens: ["aerospool wt-9 dynamic", "aerospool dynamic wt9"],
                  summary: "Two-seat light sport tourer offered with fixed or retractable landing gear.",
                  representativeTypecode: "WT9"),
            .init(id: "fsc-aurora", canonicalName: "Sunward SA60 Aurora", rarity: .common,
                  modelTokens: ["sunward sa60 aurora", "sunward sa70 aurora"],
                  summary: "Two-seat composite light-sport aircraft for touring and flight training.",
                  representativeTypecode: "AURA"),
            .init(id: "fsc-extra400", canonicalName: "Extra EA-400", rarity: .common,
                  modelTokens: ["extra ea-400", "aerospace composites ea 400"],
                  summary: "Pressurized single-engine composite tourer from Extra's EA-400 line.",
                  representativeTypecode: "E400"),
            .init(id: "fsc-extra300", canonicalName: "Extra EA-300", rarity: .common,
                  modelTokens: ["extra ea-300", "extra 300", "extra ea-330", "extra 330", "extra ea-350", "extra 350"],
                  summary: "Purpose-built aerobatic family spanning the EA-300, EA-330, and EA-350.",
                  representativeTypecode: "E300"),
            .init(id: "fsc-lancair-legacy", canonicalName: "Lancair Legacy", rarity: .common,
                  modelTokens: ["lancair legacy"],
                  summary: "Fast two-seat composite kit aircraft offered with fixed or retractable gear.",
                  representativeTypecode: "LEG2"),
            .init(id: "fsc-maule-m7", canonicalName: "Maule M-7 family", rarity: .common,
                  modelTokens: ["maule m-7", "maule mt-7", "maule mx-7", "maule mxt-7"],
                  summary: "Piston STOL utility family spanning tailwheel and tricycle-gear variants.",
                  representativeTypecode: "M7"),
            .init(id: "fsc-scout", canonicalName: "American Champion Scout", rarity: .common,
                  modelTokens: ["american champion 8 scout", "american champion scout",
                                "bellanca 8 scout", "bellanca scout"],
                  summary: "Rugged tandem-seat utility taildragger from the Champion and Bellanca lineage.",
                  representativeTypecode: "BL8"),
            .init(id: "fsc-sport-cub", canonicalName: "CubCrafters Sport Cub", rarity: .common,
                  modelTokens: ["cub crafters cc-11 sport cub", "cubcrafters cc-11 sport cub"],
                  summary: "Modern two-seat light-sport Cub designed for training and backcountry flying.",
                  representativeTypecode: "CC11"),
            .init(id: "fsc-sonaca200", canonicalName: "Sonaca 200", rarity: .common,
                  modelTokens: ["sonaca s-2", "sonaca 200"],
                  summary: "Belgian two-seat light aircraft designed for flight training and leisure flying.",
                  representativeTypecode: "SLG2"),
            .init(id: "fsc-flight-design-ct", canonicalName: "Flight Design CT", rarity: .common,
                  modelTokens: ["flight design ct"],
                  summary: "Composite light-sport family used for touring and flight training.",
                  representativeTypecode: "FDCT"),
            .init(id: "fsc-skyleader600", canonicalName: "Skyleader 600", rarity: .common,
                  modelTokens: ["jihlavan ja-600 rapid 600", "jihlavan ja-600 skyleader 600",
                                "skyleader 600"],
                  summary: "Two-seat Czech light aircraft designed for touring and pilot training.",
                  representativeTypecode: "J600"),
            .init(id: "fsc-tampico", canonicalName: "Socata TB-9 Tampico", rarity: .common,
                  modelTokens: ["socata tb-9 tampico", "socata tb 9 tampico"],
                  summary: "Four-seat piston trainer and tourer from Socata's TB family.",
                  representativeTypecode: "TAMP"),
            .init(id: "fsc-aa5", canonicalName: "Grumman AA-5", rarity: .common,
                  modelTokens: ["aa-5", "aa-1"], summary: "Sliding-canopy sport tourer.",
                  representativeTypecode: "AA5"),
            .init(id: "fsc-commander112", canonicalName: "Commander 112 / 114", rarity: .common,
                  modelTokens: ["rockwell 112 commander", "commander 112", "commander 114", "commander 115"],
                  summary: "Four-seat high-performance touring single from the Rockwell Commander line.",
                  representativeTypecode: "AC11",
                  // "commander 112" is a prefix of the "1121 Jet Commander" business jet.
                  excludedTypecodes: ["JCOM"]),
            .init(id: "fsc-ercoupe", canonicalName: "ERCO 415 Ercoupe", rarity: .common,
                  modelTokens: ["erco 415 ercoupe", "415 ercoupe", "f-1 aircoupe", "a-2 aircoupe"],
                  summary: "Postwar light classic designed around simple, coordinated controls.",
                  representativeTypecode: "ERCO"),
            .init(id: "fsc-globe-swift", canonicalName: "Globe GC-1 Swift", rarity: .common,
                  modelTokens: ["globe gc-1 swift", "gc-1 swift"],
                  summary: "Postwar all-metal two-seat classic with retractable landing gear.",
                  representativeTypecode: "GC1"),
            .init(id: "fsc-zodiac", canonicalName: "Zodiac CH-600 / 601 / 602", rarity: .common,
                  modelTokens: ["roland z-602", "z-602 zodiac", "zenair ch-600 zodiac",
                                "zenair ch-601 zodiac", "zenith ch-601 zodiac"],
                  summary: "Light two-seat Zodiac sport-aircraft family from Zenair and related builders.",
                  representativeTypecode: "CH60"),
            .init(id: "fsc-dimona", canonicalName: "Diamond HK36 Dimona", rarity: .common,
                  modelTokens: ["diamond hk-36 dimona", "diamond hk-36 super dimona",
                                "diamond hk-36 mpx", "hoffmann h-36 dimona"],
                  summary: "Two-seat touring motor glider at the roots of Diamond Aircraft.",
                  representativeTypecode: "DIMO"),
            .init(id: "fsc-faeta", canonicalName: "ATEC Faeta", rarity: .common,
                  modelTokens: ["atec 321 faeta", "atec 322 faeta"],
                  summary: "Czech composite two-seat light-sport aircraft for touring and training.",
                  representativeTypecode: "FAET"),
            .init(id: "fsc-remos-g3", canonicalName: "Remos G-3 Mirage", rarity: .common,
                  modelTokens: ["remos g-3 mirage", "remos g3 mirage"],
                  summary: "German two-seat ultralight and light-sport aircraft with composite construction.",
                  representativeTypecode: "G3"),
            .init(id: "fsc-pioneer300", canonicalName: "Alpi Pioneer 300", rarity: .common,
                  modelTokens: ["alpi pioneer 300", "alpi pioneer 330"],
                  summary: "Italian two-seat light aircraft built for fast touring and sport flying.",
                  representativeTypecode: "PNR3"),
            .init(id: "fsc-s18", canonicalName: "Sunderland S-18", rarity: .common,
                  modelTokens: ["s-18"],
                  summary: "Light single-engine sport aircraft sharing the T18 designator with the Thorp T-18.",
                  representativeTypecode: "T18",
                  ambiguousTypecode: true),
            .init(id: "fsc-sirius", canonicalName: "TL-3000 Sirius", rarity: .common,
                  modelTokens: ["tl-3000 sirius", "tl 3000 sirius"],
                  summary: "Czech high-wing composite ultralight designed for touring and flight training.",
                  representativeTypecode: "TL30"),
            .init(id: "fsc-sierra", canonicalName: "Musketeer / Sierra", rarity: .common,
                  modelTokens: ["musketeer", "sierra", "sundowner"], summary: "Beech's friendly low-wing singles.",
                  representativeTypecode: "BE24",
                  // "sierra" also names the Scaled Composites 401.
                  excludedTypecodes: ["S401"]),
            .init(id: "fsc-rv", canonicalName: "Van's RV", rarity: .common,
                  modelTokens: ["van's", "rv-"], summary: "The homebuilt that outsold the factories.",
                  representativeTypecode: "RV8",
                  // "rv-" is a substring of the unrelated ARV-1 Super 2.
                  excludedTypecodes: ["ARV1"]),
            .init(id: "fsc-pitts-s2", canonicalName: "Pitts S-2 Special", rarity: .common,
                  modelTokens: ["aerotek pitts s-2 special", "aviat pitts s-2", "pitts s-2 special"],
                  summary: "Two-seat aerobatic biplane from the Pitts Special lineage.",
                  representativeTypecode: "PTS2"),
            .init(id: "fsc-velocity", canonicalName: "Velocity", rarity: .common,
                  modelTokens: ["velocity lw", "velocity se", "velocity xl", "velocity v-twin"],
                  summary: "Fast composite canard homebuilt offered in single- and twin-engine variants.",
                  representativeTypecode: "VELO"),
            .init(id: "fsc-longez", canonicalName: "Rutan Long-EZ", rarity: .common,
                  modelTokens: ["rutan 61 long-ez", "long-ez", "longez"],
                  summary: "Two-seat composite canard homebuilt designed for efficient long-range touring.",
                  representativeTypecode: "LGEZ"),
            .init(id: "fsc-cozy", canonicalName: "Cozy / AeroCanard", rarity: .common,
                  modelTokens: ["aerocad aerocanard"],
                  summary: "Composite canard homebuilt in the Cozy-derived AeroCanard family.",
                  representativeTypecode: "COZY"),
            .init(id: "fsc-air-beetle", canonicalName: "AIEP Air Beetle", rarity: .common,
                  modelTokens: ["air beetle"],
                  summary: "Light single-engine sport aircraft assigned ICAO designator RV6.",
                  representativeTypecode: "RV6",
                  ambiguousTypecode: true),
            .init(id: "fsc-sonex", canonicalName: "Sonex", rarity: .common,
                  modelTokens: ["sonex sonex"],
                  summary: "Compact amateur-built sport aircraft from Sonex.",
                  groupedTypecodes: ["ONEX"],
                  representativeTypecode: "SONX"),
            .init(id: "fsc-searey", canonicalName: "Progressive Aerodyne SeaRey", rarity: .common,
                  modelTokens: ["progressive aerodyne searey"],
                  summary: "Two-seat light amphibious sport aircraft.",
                  representativeTypecode: "SREY"),
            .init(id: "fsc-lake-la4", canonicalName: "Lake LA-4", rarity: .common,
                  modelTokens: ["lake la-4", "revo lake la-4", "consolidated aeronautics lake la-4"],
                  summary: "Four-seat single-engine amphibious touring aircraft.",
                  representativeTypecode: "LA4"),
            .init(id: "fsc-catalina", canonicalName: "Fly Synthesis Catalina", rarity: .common,
                  modelTokens: ["fly synthesis catalina"],
                  summary: "Two-seat light amphibious aircraft for recreational flying.",
                  representativeTypecode: "CTLN"),
            .init(id: "fsc-dr400", canonicalName: "Robin DR400", rarity: .common,
                  modelTokens: ["robin dr-400", "robin dr-500"],
                  summary: "French light-aircraft family used for touring and flight training.",
                  representativeTypecode: "DR40"),
            .init(id: "fsc-harmony", canonicalName: "Evektor EV-97 Harmony", rarity: .common,
                  modelTokens: ["evektor ev-97 harmony", "evektor eurostar"],
                  summary: "Two-seat light sport aircraft used for touring and pilot training.",
                  representativeTypecode: "EV97"),
            .init(id: "fsc-skyfox", canonicalName: "Skyfox CA-25", rarity: .common,
                  modelTokens: ["ca-25 impala", "ca-25 gazelle"],
                  summary: "Australian two-seat light aircraft offered as the Impala and Gazelle.",
                  representativeTypecode: "FOX",
                  ambiguousTypecode: true),
            .init(id: "fsc-husky", canonicalName: "Aviat A-1 Husky", rarity: .common,
                  modelTokens: ["aviat a-1 husky"],
                  summary: "Tandem-seat utility taildragger designed for short-field work.",
                  representativeTypecode: "HUSK"),
            .init(id: "fsc-icon", canonicalName: "Icon A5", rarity: .common,
                  modelTokens: ["icon a-5", "icon a5"], summary: "Folding-wing amphibian jet-ski of the sky.",
                  representativeTypecode: "A5"),
            .init(id: "fsc-citabria", canonicalName: "Citabria Adventure", rarity: .common,
                  modelTokens: ["7gcaa", "citabria adventure"],
                  summary: "Tandem-seat taildragger built for training and light aerobatics.",
                  representativeTypecode: "CH7B"),
            .init(id: "fsc-gamebird", canonicalName: "GB-1 GameBird", rarity: .common,
                  modelTokens: ["gb-1 gamebird", "game composites gamebird"],
                  summary: "Carbon-composite two-seat aerobatic aircraft with cross-country range.",
                  representativeTypecode: "GB1"),
            .init(id: "fsc-mx2", canonicalName: "MX2", rarity: .common,
                  modelTokens: ["mx aircraft mx-2"],
                  summary: "Carbon-composite two-seat aerobatic and cross-country sport aircraft.",
                  representativeTypecode: "MX2"),
            .init(id: "fsc-bushcat", canonicalName: "Rainbow SkyReach BushCat", rarity: .common,
                  modelTokens: ["rainbow skyreach bushcat", "bushcat"],
                  summary: "Two-seat light sport aircraft built for short-field and backcountry flying.",
                  representativeTypecode: "BUSH"),
            .init(id: "fsc-sling4", canonicalName: "Sling 4", rarity: .uncommon,
                  modelTokens: ["sling 4"], summary: "Four-seat South African sport tourer.",
                  representativeTypecode: "SLG4",
                  excludedTypecodes: ["SLH4"]),
            .init(id: "fsc-sling-high-wing", canonicalName: "Sling 4 High Wing", rarity: .common,
                  modelTokens: ["sling aircraft 4 high wing", "sling 4 high wing"],
                  summary: "Four-seat high-wing Sling offered in tricycle and taildragger forms.",
                  representativeTypecode: "SLH4"),
            .init(id: "fsc-tecnam", canonicalName: "Tecnam light aircraft", rarity: .common,
                  modelTokens: ["astore", "p-92", "p-96", "p-2002", "p-2004", "p-2006", "p-2008", "p-2010"],
                  summary: "Italian light singles and twins — trainers, tourers, and sport aircraft.",
                  representativeTypecode: "SIRA"),
            .init(id: "fsc-bristell", canonicalName: "BRM Aero Bristell", rarity: .common,
                  modelTokens: ["brm aero bristell", "ng-5 bristell", "bristell hd"],
                  summary: "Czech all-metal low-wing sport aircraft.",
                  representativeTypecode: "NG5"),
            .init(id: "fsc-cavalon", canonicalName: "AutoGyro Cavalon", rarity: .uncommon,
                  modelTokens: ["autogyro cavalon", "rotorsport cavalon"],
                  summary: "Enclosed side-by-side touring gyroplane.",
                  representativeTypecode: "CLON"),
            .init(id: "fsc-ultralight", canonicalName: "Ultralight aircraft", rarity: .common,
                  modelTokens: [],
                  summary: "Ultralight aircraft using ICAO's generic ULAC designator.",
                  exactTypecodes: ["ULAC"]),
            .init(id: "fsc-glastar", canonicalName: "Glasair GlaStar / Sportsman", rarity: .common,
                  modelTokens: ["glasair glastar", "new glastar glastar"],
                  summary: "Two-seat kit-built sport aircraft designed for short-field versatility.",
                  groupedTypecodes: ["GLSP"],
                  representativeTypecode: "GLST"),
            .init(id: "fsc-c42", canonicalName: "Ikarus C-42", rarity: .common,
                  modelTokens: ["ikarus c-42"],
                  summary: "Light two-seat trainer and touring aircraft.",
                  representativeTypecode: "C42"),
            .init(id: "fsc-minicab", canonicalName: "GY-20 Minicab", rarity: .common,
                  modelTokens: ["cab gy-20 minicab", "gy-20 minicab"],
                  summary: "Compact French two-seat light-aircraft classic.",
                  representativeTypecode: "GY20"),
            .init(id: "fsc-p68", canonicalName: "Partenavia P.68", rarity: .common,
                  modelTokens: ["partenavia p-68", "vulcanair p-68"],
                  summary: "Italian light twin used for touring, utility, and observation work.",
                  representativeTypecode: "P68"),
            .init(id: "fsc-viking", canonicalName: "Bellanca 17 Viking", rarity: .common,
                  modelTokens: ["bellanca 17 viking", "bellanca 17 super viking"],
                  summary: "Four-seat high-performance piston tourer from the Bellanca Viking line.",
                  representativeTypecode: "BL17"),
            .init(id: "fsc-evolution", canonicalName: "Evolution Turbine", rarity: .common,
                  modelTokens: ["evolution evot-550", "evolution turbine"],
                  summary: "Pressurized composite kit aircraft powered by a PT6 turboprop.",
                  representativeTypecode: "EVOT",
                  // "evolution turbine" also names the JMB VL-3 microlight.
                  excludedTypecodes: ["VL3T"]),
            .init(id: "fsc-evolution-piston", canonicalName: "Lancair Evolution Piston", rarity: .common,
                  modelTokens: ["lancair evolution piston"],
                  summary: "Pressurized four-seat composite kit aircraft with Lycoming piston power.",
                  representativeTypecode: "EVOP"),
            .init(id: "fsc-airvan", canonicalName: "GippsAero GA8 Airvan", rarity: .common,
                  modelTokens: ["gippsaero ga-8 airvan", "gippsland ga-8 airvan"],
                  summary: "Eight-seat piston utility aircraft designed for short-field operations.",
                  representativeTypecode: "GA8"),
            .init(id: "fsc-xcub", canonicalName: "CubCrafters XCub", rarity: .uncommon,
                  modelTokens: ["cc-19 xcub"],
                  summary: "The fast one from the maker of the Carbon Cub. Backcountry two-seater.",
                  representativeTypecode: "CC19"),
            .init(id: "fsc-sportcruiser", canonicalName: "SportCruiser / PiperSport", rarity: .uncommon,
                  modelTokens: ["pipersport", "sportcruiser"],
                  summary: "Czech low-wing two-seater, briefly sold by Piper under its own name.",
                  representativeTypecode: "CRUZ"),
            .init(id: "fsc-sportstar", canonicalName: "Evektor SportStar", rarity: .uncommon,
                  modelTokens: ["evektor sportstar"],
                  summary: "Czech two-seat trainer, among the first certified light-sport aircraft.",
                  representativeTypecode: "EVSS"),
            .init(id: "fsc-glasair", canonicalName: "Glasair", rarity: .uncommon,
                  modelTokens: ["glasair glasair"],
                  summary: "Fast composite kitplane, molded in fiberglass since 1979.",
                  representativeTypecode: "GLAS"),
            .init(id: "fsc-navion", canonicalName: "Navion", rarity: .uncommon,
                  modelTokens: ["l-17 navion", "ryan navion"],
                  summary: "Postwar four-seater from the makers of the Mustang. Slide the canopy back.",
                  representativeTypecode: "NAVI"),
            .init(id: "fsc-pitts-s1", canonicalName: "Pitts S-1 Special", rarity: .uncommon,
                  modelTokens: ["pitts s-1 special"],
                  summary: "Single-seat aerobatic biplane, 17 feet of wingspan.",
                  representativeTypecode: "PTS1"),
            .init(id: "fsc-stinson108", canonicalName: "Stinson 108 Voyager", rarity: .uncommon,
                  modelTokens: ["stinson 108"],
                  summary: "Fabric-covered four-seater of the late 1940s, built in the thousands.",
                  representativeTypecode: "S108"),
            .init(id: "fsc-tl96", canonicalName: "TL-96 Star", rarity: .uncommon,
                  modelTokens: ["tl-96 star"],
                  summary: "Sleek Czech composite two-seater, also sold as the StingSport.",
                  representativeTypecode: "TL20"),
            .init(id: "fsc-turbine-legend", canonicalName: "Turbine Legend", rarity: .rare,
                  modelTokens: ["turbine legend"],
                  summary: "Two-seat turboprop kit that looks and climbs like a warbird.",
                  representativeTypecode: "TLEG"),
            .init(id: "fsc-ranger-r7", canonicalName: "Vashon Ranger R7", rarity: .uncommon,
                  modelTokens: ["vashon ranger"],
                  summary: "Washington-built two-seater with room to camp in the back.",
                  representativeTypecode: "VR7"),
            .init(id: "fsc-harmon-rocket", canonicalName: "Harmon Rocket", rarity: .common,
                  modelTokens: ["harmon rocket", "harmon rocket ii"],
                  summary: "High-performance amateur-built sport aircraft from the Harmon Rocket line.",
                  representativeTypecode: "HROC"),
        ]),
        .init(id: "fam-unidentified", type: .ga, title: "Unidentified aircraft", entries: [
            .init(id: "fu-unidentified", canonicalName: "Unidentified transponder", rarity: .common,
                  modelTokens: [],
                  summary: "A real catch whose transponder identity is privacy-blocked, stale, or not yet present in the aircraft registry.",
                  matchesUnidentified: true),
        ]),
    ]

    /// All make/model family sets — the Sets collection (the only lens).
    static let families: [CardSet] = familiesCore + familiesGapA + familiesGapB + familiesGapC

    /// The family whose slots define what counts as a sailplane.
    static let sailplaneFamilyID = "fam-sailplanes"

    /// Every typecode that fills a Sailplanes slot, uppercase. The sailplane
    /// trophies read this, so the set and the trophies can't disagree.
    static let sailplaneTypecodes: Set<String> = {
        guard let family = families.first(where: { $0.id == sailplaneFamilyID }) else { return [] }
        return Set(family.entries.flatMap { entry in
            entry.exactTypecodes + entry.groupedTypecodes + [entry.representativeTypecode].compactMap { $0 }
        }.map { $0.uppercased() })
    }()

    /// Slot status for a single entry against a catch list.
    enum SlotStatus: Equatable {
        case locked
        case caught(catchedExample: Catch)
    }

    /// A catch with its three match-relevant strings derived ONCE, up front.
    ///
    /// Why this exists (perf): matching is called for EVERY (catch, entry)
    /// pair — ~60 families × ~5 entries × N catches — and most entries are
    /// locked forever, so each one used to rescan the whole catch list. The
    /// old per-pair `matches(catch:entry:)` re-derived the same per-catch
    /// strings on every one of those scans: an `AircraftNaming.canonical()`
    /// lookup plus a few `.lowercased()` allocations, all of which depend
    /// only on the catch, not the entry. Precomputing them once per catch
    /// (see `matchKeys(for:)`) and reusing the key across every family/entry
    /// collapses tens of thousands of `canonical()` calls into N.
    ///
    /// Holds the `Catch` so `status` can still hand back the filling example.
    /// Deliberately NOT `Sendable` — it wraps a MainActor-bound `Catch`, same
    /// as `SlotStatus.caught` above; it's a within-actor scratch value, never
    /// crosses an actor boundary.
    struct CatchMatchKey {
        /// The catch this key was derived from — returned as the filling
        /// example when a slot matches.
        let source: Catch
        /// Raw `c.typecode`, UNMODIFIED. The precise path compares it with
        /// `caseInsensitiveCompare`, so we keep the original casing and let
        /// the comparison normalize — bit-for-bit as the per-pair path did.
        let typecode: String?
        /// `c.model?.lowercased() ?? ""` — the lowercased raw model string.
        let rawModelLowercased: String
        /// `AircraftNaming.canonical(...).displayName?.lowercased() ?? ""`.
        let canonicalLowercased: String
        /// The catch's lowercase ICAO hex, but ONLY when it is one of the few
        /// individually listed airframes (`AircraftNaming.legendaryAirframes`);
        /// nil for every other catch. Kept nil for ordinary planes so
        /// `distinctMatchKeys` still collapses a big Hangar to a few hundred
        /// keys instead of one per airframe.
        let listedAirframe: String?
    }

    /// Derive a `CatchMatchKey` for one catch — the single place the per-catch
    /// strings are computed. `matches(catch:entry:)` and `matchKeys(for:)` both
    /// route through this, so there's exactly one copy of the derivation.
    nonisolated static func matchKey(for c: Catch) -> CatchMatchKey {
        CatchMatchKey(
            source: c,
            typecode: c.typecode,
            rawModelLowercased: c.model?.lowercased() ?? "",
            canonicalLowercased: AircraftNaming.canonical(
                typecode: c.typecode,
                manufacturer: c.manufacturer,
                model: c.model
            ).displayName?.lowercased() ?? "",
            listedAirframe: {
                let hex = c.icao24.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return AircraftNaming.legendaryAirframes.contains(hex) ? hex : nil
            }()
        )
    }

    /// Derive the match keys for a whole catch list in ONE pass. Order is
    /// preserved (a plain `map`), so the keyed `status` below reproduces the
    /// same first-match-wins result as scanning `catches` directly.
    nonisolated static func matchKeys(for catches: [Catch]) -> [CatchMatchKey] {
        catches.map(matchKey(for:))
    }

    /// `matchKeys(for:)` minus every key whose match strings repeat an
    /// earlier key's. `matches(key:entry:)` reads only those strings, so
    /// first-match-wins over this list picks the same key (same `source`) as
    /// over the full one. It matters for big Hangars: a locked entry scans
    /// every key, and 4,600 catches × 238 entries was ~2.7 s per call — the
    /// whole cost of `Trophies.inputs` — when those catches are a few hundred
    /// distinct types at most.
    nonisolated static func distinctMatchKeys(for catches: [Catch]) -> [CatchMatchKey] {
        struct MatchStrings: Hashable {
            let typecode: String?
            let rawModel: String
            let canonical: String
            let listedAirframe: String?
        }
        var seen = Set<MatchStrings>()
        return matchKeys(for: catches).filter { key in
            seen.insert(MatchStrings(typecode: key.typecode, rawModel: key.rawModelLowercased,
                                     canonical: key.canonicalLowercased,
                                     listedAirframe: key.listedAirframe)).inserted
        }
    }

    /// Keyed twin of `matches(catch:entry:)` — the actual decision, reading
    /// the precomputed strings instead of re-deriving them per pair. Semantics
    /// are bit-for-bit identical to the legacy `[Catch]` path.
    ///
    /// Precise path (added for family sets, 2026-06-15): exact ICAO typecode
    /// equality. Family lenses distinguish variants the model string can't
    /// (A320 vs A320neo, 777-300 vs 777-300ER) — the typecode is the
    /// unambiguous variant identity, and the backend resolves it for virtually
    /// every airliner. This is a UNION with the token path below (membership
    /// can only gain), so existing type-set behavior is unchanged for
    /// token-matched catches.
    nonisolated static func matches(key: CatchMatchKey, entry: CardSetEntry) -> Bool {
        if entry.matchesUnidentified {
            return (key.typecode?.isEmpty ?? true)
                && key.rawModelLowercased.isEmpty
                && key.canonicalLowercased.isEmpty
        }
        if let ctc = key.typecode,
           entry.excludedTypecodes.contains(where: {
               $0.caseInsensitiveCompare(ctc) == .orderedSame
           }) {
            return false
        }
        if let hex = key.listedAirframe, entry.airframes.contains(hex) {
            return true
        }
        if let ctc = key.typecode,
           (entry.exactTypecodes + entry.groupedTypecodes).contains(where: {
               $0.caseInsensitiveCompare(ctc) == .orderedSame
           }) {
            return true
        }
        if !entry.ambiguousTypecode,
           let tc = entry.representativeTypecode,
           let ctc = key.typecode,
           !ctc.isEmpty,
           tc.caseInsensitiveCompare(ctc) == .orderedSame {
            return true
        }
        guard !key.rawModelLowercased.isEmpty || !key.canonicalLowercased.isEmpty else { return false }
        if entry.ambiguousTypecode {
            return entry.modelTokens.contains { key.rawModelLowercased.contains($0.lowercased()) }
        }
        return entry.modelTokens.contains { token in
            let t = token.lowercased()
            return key.rawModelLowercased.contains(t) || key.canonicalLowercased.contains(t)
        }
    }

    /// True when the catch's model matches any of the entry's `modelTokens` —
    /// checked against BOTH the raw recorded model string AND the canonical name
    /// (typecode-resolved). Union, not replacement: membership can only gain
    /// from canonicalization, never lose. Single source of truth for Catch →
    /// CardSetEntry. Thin wrapper: builds a one-catch key, then delegates to
    /// `matches(key:entry:)` (the decision lives there).
    nonisolated static func matches(catch c: Catch, entry: CardSetEntry) -> Bool {
        matches(key: matchKey(for: c), entry: entry)
    }

    #if DEBUG
    /// Counts the entry-by-key comparisons the set scans were asked for, so
    /// a test can pin the work instead of the clock. Set per task by tests.
    final class MatchWork {
        private(set) var comparisons = 0
        func add(_ count: Int) { comparisons += count }
    }
    @TaskLocal static var matchWork: MatchWork?
    #endif

    /// Walk a single set's entries against precomputed keys. First matching
    /// key (in key order) fills the slot — same first-match-wins rule as the
    /// `[Catch]` overload, since `matchKeys(for:)` preserves order.
    static func status(of set: CardSet, againstKeys keys: [CatchMatchKey]) -> [(CardSetEntry, SlotStatus)] {
        #if DEBUG
        matchWork?.add(set.entries.count * keys.count)
        #endif
        return set.entries.map { entry in
            let hit = keys.first { matches(key: $0, entry: entry) }
            return (entry, hit.map { SlotStatus.caught(catchedExample: $0.source) } ?? .locked)
        }
    }

    /// "N caught out of M" from precomputed keys.
    static func progress(of set: CardSet, againstKeys keys: [CatchMatchKey]) -> (caught: Int, total: Int) {
        let s = status(of: set, againstKeys: keys)
        return (s.filter { if case .caught = $0.1 { return true } else { return false } }.count, s.count)
    }

    /// Walk a single set's entries and resolve each against the caught planes.
    /// First matching catch (by `modelTokens` substring on `c.model`) fills the
    /// slot. Thin wrapper over the keyed overload — fine for one-off callers;
    /// callers that evaluate MANY sets against the SAME catches should build
    /// `matchKeys(for:)` once and use `status(of:againstKeys:)` to avoid
    /// rederiving per-catch strings for each set.
    static func status(of set: CardSet, against catches: [Catch]) -> [(CardSetEntry, SlotStatus)] {
        status(of: set, againstKeys: matchKeys(for: catches))
    }

    /// "N caught out of M" for the set browser tile. Thin wrapper — see the
    /// note on `status(of:against:)` about batching many sets via keys.
    static func progress(of set: CardSet, against catches: [Catch]) -> (caught: Int, total: Int) {
        progress(of: set, againstKeys: matchKeys(for: catches))
    }
}
