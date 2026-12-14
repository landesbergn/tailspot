//
//  SetsCoverageTests.swift
//  TailspotTests
//
//  Pins FAMILY-SET COVERAGE against the maintained aircraft catalog: every
//  type in the coverage fixture must land in at least one family set. The
//  fixture contains public ICAO typecode and aircraft-taxonomy facts only.
//
//  Each row is (typecode, DOC 8643 manufacturer, DOC 8643 model) exactly as
//  the backend resolves them — i.e. what `Catch.typecode` / `.manufacturer` /
//  `.model` carry after backfill. If a future set reshuffle orphans one of
//  these, this fails with the specific type that lost its home.
//
//  When an audit identifies another public typecode that needs coverage, add
//  it here without including any catch-level or user-activity data.
//

import Testing
import Foundation
@testable import Tailspot

@Suite("Sets coverage")
struct SetsCoverageTests {

    /// (typecode, manufacturer, model) — public coverage catalog.
    private static let coverageCatalog: [(String, String, String)] = [
        ("B738", "Boeing", "737-800"), ("E75L", "Embraer", "175"),
        ("CRJ9", "Bombardier", "CRJ-900"), ("A321", "Airbus", "A321"),
        ("A320", "Airbus", "A320"), ("B739", "Boeing", "737-900"),
        ("A21N", "Airbus", "A321neo"), ("BCS3", "Airbus", "A220-300"),
        ("B737", "Boeing", "737-700"), ("C172", "Cessna", "172"),
        ("B77W", "Boeing", "777-300ER"), ("E170", "Embraer", "170"),
        ("B763", "Boeing", "767-300"), ("B407", "Bell", "407"),
        ("A319", "Airbus", "A319"), ("B789", "Boeing", "787-9 Dreamliner"),
        ("PC12", "Pilatus", "PC-12"), ("P28A", "Piper", "PA-28 Cherokee"),
        ("A333", "Airbus", "A330-300"), ("A20N", "Airbus", "A320neo"),
        ("B38M", "Boeing", "737 MAX 8"), ("B772", "Boeing", "777-200"),
        ("B06", "Bell", "406"), ("B752", "Boeing", "757-200"),
        ("C208", "Cessna", "208 Caravan"), ("E55P", "Embraer", "EMB-505 Phenom 300"),
        ("CRJ7", "Bombardier", "CRJ-700"), ("S76", "Sikorsky", "S-76"),
        ("A359", "Airbus", "A350-900"), ("CL30", "Bombardier", "BD-100 Challenger 300"),
        ("B744", "Boeing", "747-400"), ("B764", "Boeing", "767-400"),
        ("B77L", "Boeing", "777-200LR"), ("B788", "Boeing", "787-8 Dreamliner"),
        ("E145", "Embraer", "ERJ-145"), ("C68A", "Cessna", "680A Citation Latitude"),
        ("C56X", "Cessna", "560XL Citation XLS"), ("CL60", "Bombardier", "Challenger 604"),
        ("C182", "Cessna", "182 Skylane"), ("A388", "Airbus", "A380-800"),
        ("SR22", "Cirrus", "SR-22"), ("DH8D", "Bombardier", "DHC-8-400 Dash 8"),
        ("C402", "Cessna", "402"), ("A339", "Airbus", "A330-900"),
        ("GLEX", "Bombardier", "BD-700 Global Express"), ("C700", "Cessna", "700 Citation Longitude"),
        ("A332", "Airbus", "A330-200"), ("A35K", "Airbus", "A350-1000"),
        ("AS50", "Airbus Helicopters", "H-125 Fennec"),
        ("AS55", "Airbus Helicopters", "AS-555 Fennec"),
        ("GLF4", "Gulfstream", "IV"),
        ("SR20", "Cirrus", "SR20"), ("E190", "Embraer", "190"),
        ("BCS1", "Airbus", "A220-100"), ("H25B", "Hawker", "800XP"),
        ("E545", "Embraer", "EMB-545 Legacy 450"), ("B753", "Boeing", "757-300"),
        ("GLF6", "Gulfstream", "G650"), ("S22T", "Cirrus", "SR-22T"),
        ("GLF5", "Gulfstream", "G550"), ("A139", "AgustaWestland", "AW-139"),
        ("R44", "Robinson", "R44"), ("B78X", "Boeing", "787-10 Dreamliner"),
        ("AT76", "ATR", "ATR-72-600"), ("B748", "Boeing", "747-8"),
        ("E75S", "Embraer", "175"), ("BE20", "Beechcraft", "200 Super King Air"),
        ("E295", "Embraer", "E195-E2"), ("B350", "Beechcraft", "350 Super King Air"),
        ("TBM7", "Socata", "TBM-700A"), ("B712", "Boeing", "717-200"),
        ("DA40", "Diamond", "DA-40 Katana"), ("C750", "Cessna", "750 Citation 10"),
        ("C150", "Cessna", "150"), ("AA5", "Grumman American", "AA-5 Tiger"),
        ("P28R", "Piper", "PA-28R-201 Arrow"), ("B429", "Bell", "429 GlobalRanger"),
        ("F2TH", "Dassault", "Falcon 2000"), ("C17", "Boeing", "C-17 Globemaster 3"),
        ("A109", "Agusta", "A-109"), ("PA18", "Piper", "PA-18 Super Cub"),
        ("CRJ2", "Bombardier", "CRJ-200"), ("EC45", "Airbus Helicopters-Kawasaki", "H-145"),
        ("C25C", "Cessna", "525C Citation CJ4"), ("LJ60", "Learjet", "60"),
        ("EC35", "Airbus Helicopters", "H-135"), ("C25B", "Cessna", "525B Citation CJ3"),
        ("BE36", "Beechcraft", "36 Bonanza 36"), ("C560", "Cessna", "560 Citation V"),
        ("SF50", "Cirrus", "SF50 Vision Jet"), ("PA46", "Piper", "PA-46-350P M350"),
        ("P32R", "Piper", "PA-32R-300 Lance"), ("A346", "Airbus", "A340-600"),
        ("LJ35", "Learjet", "35"), ("BE58", "Beechcraft", "58 Baron"),
        ("AS65", "Aerospatiale", "HH-65 Dolphin"), ("RV12", "Van's", "RV-12"),
        ("E135", "Embraer", "ERJ-135"), ("B734", "Boeing", "737-400"),
        ("PC24", "Pilatus", "PC-24"), ("B773", "Boeing", "777-300"),
        ("C206", "Cessna", "206 Stationair"), ("RV8", "Van's", "RV-8"),
        ("K100", "Daher", "Kodiak 100"), ("G280", "Gulfstream", "G280"),
        ("P212", "Tecnam", "P-2012 Traveller"), ("C310", "Cessna", "310"),
        ("C152", "Cessna", "152"), ("H160", "Airbus Helicopters", "H-160"),
        ("C25A", "Cessna", "525A Citation CJ2"), ("EC30", "Airbus Helicopters", "H-130"),
        ("GL7T", "Bombardier", "BD-700 Global 7000"), ("BN2P", "Britten-Norman", "BN-2 Islander"),
        ("ST75", "Boeing", "75 Kaydet"), ("DHC2", "De Havilland Canada", "DHC-2 Beaver"),
        ("PA25", "Piper", "PA-25 Pawnee"), ("BE30", "Beechcraft", "300 Super King Air"),
        ("B736", "Boeing", "737-600"), ("B39M", "Boeing", "737 MAX 9"),
        ("C07T", "Cessna", "207"), ("C5M", "Lockheed", "C-5 Super Galaxy"),
        ("BE76", "Beechcraft", "76 Duchess"), ("PA23", "Piper", "PA-23-150 Apache"),
        ("AT75", "ATR", "ATR-72-500"), ("HDJT", "Honda", "HA-420 HondaJet"),
        ("C551", "Cessna", "551 Citation 2SP"), ("CL35", "Bombardier", "BD-100 Challenger 350"),
        ("C77R", "Cessna", "177RG Cardinal"), ("E550", "Embraer", "EMB-550 Legacy 500"),
        ("AT45", "ATR", "ATR-42-500"), ("L410", "Let", "L-410 Turbolet"),
        ("B735", "Boeing", "737-500"), ("BE33", "Beechcraft", "33 Bonanza"),
        ("P28B", "Piper", "PA-28-236 Dakota"), ("PA32", "Piper", "PA-32 6X"),
        ("M20T", "Mooney", "M-20K 231"), ("H60", "Sikorsky", "S-70"),
        ("ASTO", "Tecnam", "Astore"), ("GA6C", "Gulfstream", "G600"),
        ("BE10", "Beechcraft", "100 King Air"), ("GALX", "Gulfstream", "G200"),
        ("H47", "Boeing Vertol", "114"), ("C185", "Cessna", "185 Skywagon"),
        ("PA34", "Piper", "PA-34 Seneca"), ("E195", "Embraer", "195"),
        ("F900", "Dassault", "Falcon 900"), ("DH8C", "De Havilland Canada", "DHC-8-300 Dash 8"),
        ("C550", "Cessna", "550 Citation II"), ("C680", "Cessna", "680 Citation Sovereign"),
        ("BE99", "Beechcraft", "99 Airliner"), ("GA7C", "Gulfstream", "G700"),
        ("BE95", "Beechcraft", "95 Travel Air"), ("BE24", "Beechcraft", "24 Sierra"),
        ("SF34", "Saab", "340"), ("MD11", "Boeing", "MD-11"),
        ("A5", "Icon", "A-5"),
        ("B505", "Bell", "505 Jet Ranger X"),
        // Public catalog coverage additions validated 2026-09-02.
        ("CH7B", "Champion", "7GCAA"),
        ("FA20", "Dassault", "Falcon 20"),
        ("GB1", "Game Composites", "GB-1 GameBird"),
        ("SLG4", "Airplane Factory", "Sling 4"),
        // Newly observed since the 2026-08-24 snapshot. Five required new
        // slots (A306/C210/EPIC/H500/SB91); the rest exercise existing broad
        // family tokens or exact typecode entries.
        ("A306", "Airbus", "A300B4-600"),
        ("A343", "Airbus", "A340-300"),
        ("B762", "Boeing", "767-200"),
        ("BE35", "Beechcraft", "35 Bonanza"),
        ("C170", "Cessna", "170"),
        ("C210", "Cessna", "210"),
        ("C30J", "Lockheed Martin", "C-130J Super Hercules"),
        ("EPIC", "Epic Aircraft", "Epic LT / E1000"),
        ("FA7X", "Dassault", "Falcon 7X"),
        ("H500", "MD Helicopters", "MD 500 / 530"),
        ("SB91", "Saab", "91 Safir"),
        ("T206", "Cessna", "T206 Stationair TC"),
        // Public catalog coverage additions validated 2026-08-30. Eight
        // require exact family slots; the rest exercise existing rules.
        ("BE23", "Beechcraft", "23 Musketeer"),
        ("BE9L", "Beechcraft", "90 King Air"),
        ("BN2T", "Britten-Norman", "BN-2T Defender 4000"),
        ("C177", "Cessna", "177"),
        ("C525", "Cessna", "525 CitationJet"),
        ("CLON", "Autogyro", "Cavalon"),
        ("DA42", "Diamond", "DA-42 Guardian"),
        ("DC3T", "Professional Aviation", "Jet Prop DC-3"),
        ("FA50", "Dassault", "Falcon 50"),
        ("G2CA", "Guimbal", "G-2 Cabri"),
        ("GL5T", "Bombardier", "BD-700 Global 5000"),
        ("M20P", "Mooney", "M20"),
        ("NG5", "Brm Aero", "Bristell HD"),
        ("P210", "Cessna", "P210 Centurion"),
        ("P28S", "Piper", "PA-28R-201T Turbo Arrow"),
        ("PA12", "Piper", "PA-12 Super Cruiser"),
        ("PAY2", "Piper", "PA-31T-620 Cheyenne"),
        ("RV9", "Van's", "RV-9"),
        ("T34P", "Beechcraft", "45 Mentor"),
        // Public catalog coverage additions validated 2026-09-05.
        ("AEST", "Aerostar", "600"),
        ("PA31", "Piper", "PA-31-300 Navajo"),
        // Public catalog coverage additions validated 2026-09-06.
        ("CJ6", "Hongdu", "BT-6"),
        ("GLID", "Glaser-Dirks", "DG 300"),
        ("P180", "Piaggio", "P-180 Avanti"),
        // Public catalog coverage additions validated 2026-09-07.
        ("A119", "Agusta", "A-119 Koala"),
        ("MX2", "Mx Aircraft", "MX-2"),
        // Public catalog coverage addition validated 2026-09-10.
        ("C27J", "Alenia Aermacchi", "C-27J Spartan"),
        // Public catalog coverage additions validated 2026-09-11.
        ("C162", "Cessna", "162 Skycatcher"),
        ("UH1", "Bell", "204"),
        // Public catalog coverage additions validated 2026-09-12.
        ("G150", "Gulfstream", "G150"),
        ("GLST", "Glasair", "GlaStar"),
        // Public catalog coverage additions validated 2026-09-13.
        ("AC11", "Rockwell", "112 Commander 112"),
        ("B412", "Bell", "412"),
        ("C320", "Cessna", "320 Skyknight"),
        ("C421", "Cessna", "421"),
        // Public catalog coverage additions validated 2026-09-14.
        ("COL4", "Cessna", "400"),
        ("ERCO", "Erco", "415 Ercoupe"),
        ("J3", "Piper", "NE Cub"),
        ("PRM1", "Hawker Beechcraft", "390 Premier 1"),
        // Public catalog coverage additions validated 2026-09-15.
        ("C195", "Cessna", "195"),
        ("M7", "Maule", "MX-7-180"),
        // Public catalog coverage additions validated 2026-09-16.
        ("ASTR", "IAI", "1125 Astra"),
        ("F5", "Northrop", "F-5 Tiger 2"),
        ("PTS2", "Aerotek", "Pitts S-2 Special"),
        ("VELO", "Velocity", "LW"),
        // Public catalog coverage additions validated 2026-09-21.
        ("C42", "Ikarus", "C-42"),
        ("C441", "Cessna", "441 Conquest"),
        ("DH8B", "De Havilland Canada", "DHC-8-200 Dash 8"),
        ("GY20", "Cab", "GY-20 Minicab"),
        ("HAWK", "BAE Systems", "Hawk"),
        ("JS32", "British Aerospace", "BAe-3200 Jetstream Super 31"),
        ("P68", "Partenavia", "P-68"),
        ("PC21", "Pilatus", "E-27"),
        // Public catalog coverage additions validated 2026-09-22.
        ("A169", "AgustaWestland", "AW-169"),
        ("CRJ1", "Bombardier", "CRJ-100"),
        ("EXEC", "Huzhou Taixiang", "Exec"),
        ("PC7", "Pilatus", "PC-7 Astra"),
        // Public catalog coverage additions validated 2026-09-24.
        ("E120", "Embraer", "EMB-120 Brasilia"),
        ("T34T", "Beechcraft", "T-34C Turbo Mentor"),
        // Public catalog coverage additions validated 2026-09-26.
        ("COZY", "Aerocad", "AeroCanard"),
        ("J328", "Fairchild Dornier", "328JET"),
        ("RV6", "Aiep", "Air Beetle"),
        ("SONX", "Sonex", "Sonex"),
        ("SREY", "Progressive Aerodyne", "SeaRey"),
        // Public catalog coverage additions validated 2026-09-27.
        ("BL17", "Bellanca", "17 Viking"),
        ("EVOT", "Evolution", "EVOT-550 Evolution"),
        // Public catalog coverage addition validated 2026-10-24.
        ("EVOP", "Lancair", "Evolution Piston"),
        // Public catalog coverage additions validated 2026-09-28.
        ("GA8", "Gippsaero", "GA-8 Airvan"),
        ("HROC", "Harmon", "Rocket"),
        ("PA24", "Piper", "PA-24 Comanche"),
        // Public catalog coverage additions validated 2026-09-29.
        ("AURA", "Sunward", "SA60 Aurora"),
        ("E400", "Extra", "EA-400"),
        ("G2T1", "Great Lakes", "2T-1 Sport"),
        ("LEG2", "Lancair", "Legacy"),
        ("T38", "Northrop", "T-38 Talon"),
        ("TEX2", "Hawker Beechcraft", "3000"),
        // Public catalog coverage additions validated 2026-10-02.
        ("C414", "Cessna", "414"),
        ("L8", "Luscombe", "8"),
        // Public catalog coverage additions validated 2026-10-03.
        ("B190", "Beechcraft", "1900"),
        ("GC1", "Globe", "GC-1 Swift"),
        // Public catalog coverage additions validated 2026-10-04.
        ("EC20", "Airbus Helicopters", "H-120 Colibri"),
        ("GAZL", "Aerospatiale", "SA-341/342 Gazelle"),
        // Public catalog coverage addition validated 2026-10-05.
        ("LGEZ", "Rutan", "61 Long-EZ"),
        // Public catalog coverage additions validated 2026-10-06.
        ("C140", "Cessna", "140"),
        ("E300", "Extra", "EA-300"),
        ("MU2", "Mitsubishi", "MU-2"),
        // Public catalog coverage additions validated 2026-10-07.
        ("CH60", "Roland", "Z-602"),
        ("DIMO", "Diamond", "HK-36 MPX"),
        ("FAET", "Atec", "321 Faeta"),
        // Public catalog coverage additions validated 2026-10-08.
        ("CTLN", "Fly Synthesis", "Catalina"),
        ("DR40", "Robin", "DR-400 2+2"),
        ("EV97", "Evektor", "EV-97 Harmony"),
        ("FOX", "Skyfox", "CA-25 Impala"),
        ("HUSK", "Aviat", "A-1 Husky"),
        ("P149", "Focke-Wulf", "FWP-149"),
        // Public catalog coverage additions validated 2026-10-09.
        ("AC90", "Gulfstream", "690 Jetprop Commander 840"),
        ("BL8", "American Champion", "8 Scout"),
        ("CC11", "Cub Crafters", "CC-11 Sport Cub"),
        ("CN35", "CASA", "CN-235"),
        ("SLG2", "Sonaca", "S-2"),
        // Public catalog coverage additions validated 2026-10-10.
        ("C425", "Cessna", "425 Corsair"),
        ("PA22", "Piper", "PA-22 Colt"),
        ("SBR1", "Rockwell", "Sabre 40"),
        // Public catalog coverage additions validated 2026-10-16.
        ("FDCT", "Flight Design", "CT"),
        ("J600", "Jihlavan", "JA-600 Rapid 600"),
        ("SW4", "Fairchild", "SA-227 Metro"),
        ("TAMP", "Socata", "TB-9 Tampico"),
        // Public catalog coverage additions validated 2026-10-15.
        ("B779", "Boeing", "777-9"),
        ("FK9", "B & F Technik", "FK-9"),
        ("RISN", "Porto", "Risen"),
        ("WT9", "Aerospool", "WT-9 Dynamic"),
        // Public catalog coverage additions validated 2026-10-14.
        ("A342", "Airbus", "A340-200"),
        ("G3", "Remos", "G-3 Mirage"),
        ("PNR3", "Alpi", "Pioneer 300"),
        ("T18", "Classic Sport", "S-18"),
        ("TL30", "Tl Ultralight", "TL-3000 Sirius"),
        // Public catalog coverage additions validated 2026-10-12.
        ("A210", "Aquila", "A-210"),
        ("CH2T", "Amd", "CH-2000 Alarus"),
        ("DV20", "Diamond", "DA-20 Falcon"),
        ("MT", "Autogyro", "MT-03"),
        ("P8", "Boeing", "P-8 Poseidon"),
        ("SF25", "Scheibe", "SF-25 Falke"),
        ("T33", "Lockheed", "T-33 Shooting Star"),
        // Public catalog coverage addition validated 2026-10-19.
        ("FA6X", "Dassault", "Falcon 6X"),
        // Public catalog coverage additions validated 2026-10-11.
        ("A337", "Airbus", "A330-700 Beluga XL"),
        ("A400", "Airbus", "A400M Atlas"),
        ("DH82", "De Havilland", "DH-82 Queen Bee"),
        ("E6", "Boeing", "E-6 Mercury"),
        ("L39", "Aero", "L-39 Albatros"),
        ("LA4", "Lake", "LA-4"),
        ("S92", "Sikorsky", "S-92"),
        ("U2", "Lockheed", "U-2"),
        // Public catalog coverage addition validated 2026-10-21.
        ("B3XM", "Boeing", "737 MAX 10"),
        // Public catalog coverage additions validated 2026-10-22.
        ("PA30", "Piper", "PA-30 Twin Comanche"),
        ("S64", "Sikorsky", "CH-54 Tarhe"),
        // Public catalog coverage additions validated 2026-10-23.
        ("BE60", "Beechcraft", "60 Duke"),
        ("RJ85", "Avro", "RJ-85 Avroliner"),
        // Caught military types that had no slot, added 2026-11-17.
        ("E3TF", "Boeing", "E-3B Sentry"),
        ("E3CF", "Boeing", "E-3D Sentry"),
        ("H64", "McDonnell Douglas", "AH-64 Apache"),
        ("H53S", "Sikorsky", "S-80"),
        ("H53", "Sikorsky", "S-65"),
        ("E2", "Grumman", "E-2 Daya"),
        ("P4Y", "Convair", "P4Y Privateer"),
        // Public catalog coverage additions validated 2026-10-25.
        ("BUSH", "Rainbow Skyreach", "BushCat"),
        ("C337", "Cessna", "337 Super Skymaster"),
        ("SLH4", "Sling Aircraft", "4 High Wing"),
        // Public catalog coverage addition validated 2026-11-01.
        ("GLF2", "Gulfstream", "II"),
        // Public catalog coverage addition validated 2026-11-24.
        ("SH33", "Short", "330"),
        // Public catalog coverage addition validated 2026-12-13.
        ("D328", "Dornier", "328"),
        // Public catalog coverage additions validated 2026-12-14.
        ("DA50", "Diamond", "DA-50"),
        ("TAIL", "Wittman", "W-8 Tailwind"),
    ]

    private func mk(_ row: (String, String, String)) -> Catch {
        Catch(icao24: "cov\(row.0.lowercased())",
              callsign: nil, model: row.2, manufacturer: row.1,
              caughtAt: Date(), observerLat: 0, observerLon: 0,
              slantDistanceMeters: 0, typecode: row.0)
    }

    /// The load-bearing assertion: every audited public typecode has a family.
    @Test func everyCoverageTypeFillsAtLeastOneFamilySlot() {
        for row in Self.coverageCatalog {
            let c = mk(row)
            let key = CardSets.matchKey(for: c)
            let slotted = CardSets.families.contains { set in
                set.entries.contains { CardSets.matches(key: key, entry: $0) }
            }
            #expect(slotted,
                    "\(row.0) (\(row.1) \(row.2)) matches NO family set")
        }
    }

    @Test func newlyCoveredTypesFillTheirIntendedFamilySlots() {
        let assignments: [((String, String, String), String, String)] = [
            (("B505", "Bell", "505 Jet Ranger X"), "fam-heli", "fh-b505"),
            (("AS55", "Airbus Helicopters", "AS-555 Fennec"), "fam-heli", "fh-as355"),
            (("CH7B", "Champion", "7GCAA"), "fam-sport-classics", "fsc-citabria"),
            (("FA20", "Dassault", "Falcon 20"), "fam-falcon", "ffa20"),
            (("GB1", "Game Composites", "GB-1 GameBird"), "fam-sport-classics", "fsc-gamebird"),
            (("SLG4", "Airplane Factory", "Sling 4"), "fam-sport-classics", "fsc-sling4"),
            (("CLON", "Autogyro", "Cavalon"), "fam-sport-classics", "fsc-cavalon"),
            (("FA50", "Dassault", "Falcon 50"), "fam-falcon", "ffa50"),
            (("G2CA", "Guimbal", "G-2 Cabri"), "fam-heli", "fh-g2ca"),
            (("GL5T", "Bombardier", "BD-700 Global 5000"), "fam-bombardier-biz", "fgl5t"),
            (("NG5", "Brm Aero", "Bristell HD"), "fam-sport-classics", "fsc-bristell"),
            (("PA12", "Piper", "PA-12 Super Cruiser"), "fam-piper", "fpa12"),
            (("PAY2", "Piper", "PA-31T-620 Cheyenne"), "fam-piper", "fpay2"),
            (("T34P", "Beechcraft", "45 Mentor"), "fam-beech", "fbt34"),
            (("AEST", "Aerostar", "600"), "fam-piper", "fpa60"),
            (("PA31", "Piper", "PA-31-300 Navajo"), "fam-piper", "fpa31"),
            (("CJ6", "Hongdu", "BT-6"), "fam-vintage", "fv-cj6"),
            (("GLID", "Glaser-Dirks", "DG 300"), "fam-sport-classics", "fsc-glider"),
            (("P180", "Piaggio", "P-180 Avanti"), "fam-avanti", "fav-p180"),
            (("A119", "Agusta", "A-119 Koala"), "fam-heli", "fh-a119"),
            (("MX2", "Mx Aircraft", "MX-2"), "fam-sport-classics", "fsc-mx2"),
            (("C27J", "Alenia Aermacchi", "C-27J Spartan"), "fam-military", "fm-c27j"),
            (("C162", "Cessna", "162 Skycatcher"), "fam-cessna", "fc162"),
            (("UH1", "Bell", "204"), "fam-military", "fm-uh1"),
            (("G150", "Gulfstream", "G150"), "fam-gulfstream", "fg-150"),
            (("GLST", "Glasair", "GlaStar"), "fam-sport-classics", "fsc-glastar"),
            (("AC11", "Rockwell", "112 Commander 112"), "fam-sport-classics", "fsc-commander112"),
            (("B412", "Bell", "412"), "fam-heli", "fh-b412"),
            (("C320", "Cessna", "320 Skyknight"), "fam-cessna", "fc320"),
            (("C421", "Cessna", "421"), "fam-cessna", "fc421"),
            (("COL4", "Cessna", "400"), "fam-cessna", "fc400"),
            (("ERCO", "Erco", "415 Ercoupe"), "fam-sport-classics", "fsc-ercoupe"),
            (("J3", "Piper", "NE Cub"), "fam-vintage", "fv-cub"),
            (("PRM1", "Hawker Beechcraft", "390 Premier 1"), "fam-light-jets", "flj-premier"),
            (("C195", "Cessna", "195"), "fam-cessna", "fc195"),
            (("M7", "Maule", "MX-7-180"), "fam-sport-classics", "fsc-maule-m7"),
            (("ASTR", "IAI", "1125 Astra"), "fam-gulfstream", "fg-astra"),
            (("F5", "Northrop", "F-5 Tiger 2"), "fam-military", "fm-f5"),
            (("PTS2", "Aerotek", "Pitts S-2 Special"), "fam-sport-classics", "fsc-pitts-s2"),
            (("VELO", "Velocity", "LW"), "fam-sport-classics", "fsc-velocity"),
            (("C42", "Ikarus", "C-42"), "fam-sport-classics", "fsc-c42"),
            (("C441", "Cessna", "441 Conquest"), "fam-cessna", "fc441"),
            (("DH8B", "De Havilland Canada", "DHC-8-200 Dash 8"), "fam-dash8", "fdash8-200"),
            (("GY20", "Cab", "GY-20 Minicab"), "fam-sport-classics", "fsc-minicab"),
            (("HAWK", "BAE Systems", "Hawk"), "fam-military", "fm-hawk"),
            (("JS32", "British Aerospace", "BAe-3200 Jetstream Super 31"), "fam-commuter-props", "fcp-js32"),
            (("P68", "Partenavia", "P-68"), "fam-sport-classics", "fsc-p68"),
            (("PC21", "Pilatus", "E-27"), "fam-military", "fm-pc21"),
            (("A169", "AgustaWestland", "AW-169"), "fam-heli", "fh-a169"),
            (("CRJ1", "Bombardier", "CRJ-100"), "fam-crj", "fcrj100"),
            (("EXEC", "Huzhou Taixiang", "Exec"), "fam-heli", "fh-exec"),
            (("PC7", "Pilatus", "PC-7 Astra"), "fam-military", "fm-pc7"),
            (("E120", "Embraer", "EMB-120 Brasilia"), "fam-commuter-props", "fcp-e120"),
            (("T34T", "Beechcraft", "T-34C Turbo Mentor"), "fam-beech", "fbt34"),
            (("COZY", "Aerocad", "AeroCanard"), "fam-sport-classics", "fsc-cozy"),
            (("J328", "Fairchild Dornier", "328JET"), "fam-dornier-328", "fd328-jet"),
            (("D328", "Dornier", "328"), "fam-dornier-328", "fd328-turboprop"),
            (("RV6", "Aiep", "Air Beetle"), "fam-sport-classics", "fsc-air-beetle"),
            (("SONX", "Sonex", "Sonex"), "fam-sport-classics", "fsc-sonex"),
            (("SREY", "Progressive Aerodyne", "SeaRey"), "fam-sport-classics", "fsc-searey"),
            (("BL17", "Bellanca", "17 Viking"), "fam-sport-classics", "fsc-viking"),
            (("EVOT", "Evolution", "EVOT-550 Evolution"), "fam-sport-classics", "fsc-evolution"),
            (("EVOP", "Lancair", "Evolution Piston"), "fam-sport-classics", "fsc-evolution-piston"),
            (("GA8", "Gippsaero", "GA-8 Airvan"), "fam-sport-classics", "fsc-airvan"),
            (("HROC", "Harmon", "Rocket"), "fam-sport-classics", "fsc-harmon-rocket"),
            (("PA24", "Piper", "PA-24 Comanche"), "fam-piper", "fpa24"),
            (("AURA", "Sunward", "SA60 Aurora"), "fam-sport-classics", "fsc-aurora"),
            (("E400", "Extra", "EA-400"), "fam-sport-classics", "fsc-extra400"),
            (("G2T1", "Great Lakes", "2T-1 Sport"), "fam-vintage", "fv-great-lakes"),
            (("LEG2", "Lancair", "Legacy"), "fam-sport-classics", "fsc-lancair-legacy"),
            (("T38", "Northrop", "T-38 Talon"), "fam-military", "fm-t38"),
            (("TEX2", "Hawker Beechcraft", "3000"), "fam-military", "fm-texan2"),
            (("C414", "Cessna", "414"), "fam-cessna", "fc414"),
            (("L8", "Luscombe", "8"), "fam-vintage", "fv-luscombe8"),
            (("B190", "Beechcraft", "1900"), "fam-commuter-props", "fcp-b190"),
            (("GC1", "Globe", "GC-1 Swift"), "fam-sport-classics", "fsc-globe-swift"),
            (("EC20", "Airbus Helicopters", "H-120 Colibri"), "fam-heli", "fh-h120"),
            (("GAZL", "Aerospatiale", "SA-341/342 Gazelle"), "fam-heli", "fh-gazelle"),
            (("LGEZ", "Rutan", "61 Long-EZ"), "fam-sport-classics", "fsc-longez"),
            (("C140", "Cessna", "140"), "fam-cessna", "fc140"),
            (("E300", "Extra", "EA-300"), "fam-sport-classics", "fsc-extra300"),
            (("MU2", "Mitsubishi", "MU-2"), "fam-mu2", "fmu2"),
            (("CH60", "Roland", "Z-602"), "fam-sport-classics", "fsc-zodiac"),
            (("DIMO", "Diamond", "HK-36 MPX"), "fam-sport-classics", "fsc-dimona"),
            (("FAET", "Atec", "321 Faeta"), "fam-sport-classics", "fsc-faeta"),
            (("CTLN", "Fly Synthesis", "Catalina"), "fam-sport-classics", "fsc-catalina"),
            (("DR40", "Robin", "DR-400 2+2"), "fam-sport-classics", "fsc-dr400"),
            (("EV97", "Evektor", "EV-97 Harmony"), "fam-sport-classics", "fsc-harmony"),
            (("FOX", "Skyfox", "CA-25 Impala"), "fam-sport-classics", "fsc-skyfox"),
            (("HUSK", "Aviat", "A-1 Husky"), "fam-sport-classics", "fsc-husky"),
            (("P149", "Focke-Wulf", "FWP-149"), "fam-vintage", "fv-p149"),
            (("AC90", "Gulfstream", "690 Jetprop Commander 840"), "fam-twin-commander", "ftc-690"),
            (("BL8", "American Champion", "8 Scout"), "fam-sport-classics", "fsc-scout"),
            (("CC11", "Cub Crafters", "CC-11 Sport Cub"), "fam-sport-classics", "fsc-sport-cub"),
            (("CN35", "CASA", "CN-235"), "fam-military", "fm-cn235"),
            (("SLG2", "Sonaca", "S-2"), "fam-sport-classics", "fsc-sonaca200"),
            (("C425", "Cessna", "425 Corsair"), "fam-cessna", "fc425"),
            (("PA22", "Piper", "PA-22 Colt"), "fam-piper", "fpa22"),
            (("SBR1", "Rockwell", "Sabre 40"), "fam-classic-biz", "fcb-sabreliner"),
            (("FDCT", "Flight Design", "CT"), "fam-sport-classics", "fsc-flight-design-ct"),
            (("J600", "Jihlavan", "JA-600 Rapid 600"), "fam-sport-classics", "fsc-skyleader600"),
            (("SW4", "Fairchild", "SA-227 Metro"), "fam-commuter-props", "fcp-metro"),
            (("TAMP", "Socata", "TB-9 Tampico"), "fam-sport-classics", "fsc-tampico"),
            (("B779", "Boeing", "777-9"), "fam-777", "f777-9"),
            (("FK9", "B & F Technik", "FK-9"), "fam-sport-classics", "fsc-fk9"),
            (("RISN", "Porto", "Risen"), "fam-sport-classics", "fsc-risen"),
            (("WT9", "Aerospool", "WT-9 Dynamic"), "fam-sport-classics", "fsc-wt9"),
            (("A342", "Airbus", "A340-200"), "fam-a340", "fa340-200"),
            (("G3", "Remos", "G-3 Mirage"), "fam-sport-classics", "fsc-remos-g3"),
            (("PNR3", "Alpi", "Pioneer 300"), "fam-sport-classics", "fsc-pioneer300"),
            (("T18", "Classic Sport", "S-18"), "fam-sport-classics", "fsc-s18"),
            (("TL30", "Tl Ultralight", "TL-3000 Sirius"), "fam-sport-classics", "fsc-sirius"),
            (("A210", "Aquila", "A-210"), "fam-sport-classics", "fsc-aquila-a210"),
            (("CH2T", "Amd", "CH-2000 Alarus"), "fam-sport-classics", "fsc-alarus"),
            (("DV20", "Diamond", "DA-20 Falcon"), "fam-diamond", "fda20"),
            (("MT", "Autogyro", "MT-03"), "fam-sport-classics", "fsc-mt03"),
            (("P8", "Boeing", "P-8 Poseidon"), "fam-military", "fm-p8"),
            (("SF25", "Scheibe", "SF-25 Falke"), "fam-sport-classics", "fsc-sf25"),
            (("T33", "Lockheed", "T-33 Shooting Star"), "fam-military", "fm-t33"),
            (("FA6X", "Dassault", "Falcon 6X"), "fam-falcon", "ffa6x"),
            (("A337", "Airbus", "A330-700 Beluga XL"), "fam-a330", "fa330-beluga-xl"),
            (("A400", "Airbus", "A400M Atlas"), "fam-military", "fm-a400m"),
            (("DH82", "De Havilland", "DH-82 Queen Bee"), "fam-vintage", "fv-dh82"),
            (("E6", "Boeing", "E-6 Mercury"), "fam-military", "fm-e6"),
            (("E3TF", "Boeing", "E-3B Sentry"), "fam-military", "fm-e3"),
            (("E3CF", "Boeing", "E-3D Sentry"), "fam-military", "fm-e3"),
            (("H64", "McDonnell Douglas", "AH-64 Apache"), "fam-military", "fm-ah64"),
            (("H53S", "Sikorsky", "S-80"), "fam-military", "fm-ch53"),
            (("H53", "Sikorsky", "S-65"), "fam-military", "fm-ch53"),
            (("E2", "Grumman", "E-2 Daya"), "fam-military", "fm-e2"),
            (("P4Y", "Convair", "P4Y Privateer"), "fam-vintage", "fv-p4y"),
            (("L39", "Aero", "L-39 Albatros"), "fam-military", "fm-l39"),
            (("LA4", "Lake", "LA-4"), "fam-sport-classics", "fsc-lake-la4"),
            (("S92", "Sikorsky", "S-92"), "fam-heli", "fh-s92"),
            (("U2", "Lockheed", "U-2"), "fam-military", "fm-u2"),
            (("B3XM", "Boeing", "737 MAX 10"), "fam-737", "f737-max10"),
            (("PA30", "Piper", "PA-30 Twin Comanche"), "fam-piper", "fpa30"),
            (("S64", "Sikorsky", "CH-54 Tarhe"), "fam-heli", "fh-s64"),
            (("BE60", "Beechcraft", "60 Duke"), "fam-beech", "fbe60"),
            (("RJ85", "Avro", "RJ-85 Avroliner"), "fam-avro-rj", "farj85"),
            (("BUSH", "Rainbow Skyreach", "BushCat"), "fam-sport-classics", "fsc-bushcat"),
            (("C337", "Cessna", "337 Super Skymaster"), "fam-cessna", "fc337"),
            (("SLH4", "Sling Aircraft", "4 High Wing"), "fam-sport-classics", "fsc-sling-high-wing"),
            (("GLF2", "Gulfstream", "II"), "fam-gulfstream", "fg-ii"),
            (("SH33", "Short", "330"), "fam-commuter-props", "fcp-short330"),
            (("DA50", "Diamond", "DA-50"), "fam-diamond", "fda50"),
            (("TAIL", "Wittman", "W-8 Tailwind"), "fam-sport-classics", "fsc-tailwind"),
        ]

        for (row, setID, entryID) in assignments {
            let key = CardSets.matchKey(for: mk(row))
            let set = CardSets.families.first { $0.id == setID }!
            let entry = set.entries.first { $0.id == entryID }!
            #expect(CardSets.matches(key: key, entry: entry),
                    "\(row.0) must fill \(setID)/\(entryID)")
        }
    }

    @Test func presidentialAirframesFillTheVC25SlotWhateverTheirModelSays() {
        func caught(_ hex: String, model: String?, typecode: String?) -> Catch {
            Catch(icao24: hex, callsign: nil, model: model, manufacturer: "Boeing",
                  caughtAt: Date(), observerLat: 0, observerLon: 0,
                  slantDistanceMeters: 0, typecode: typecode)
        }
        let military = CardSets.all.first { $0.id == "mil" }!
        let slot = military.entries.first { $0.id == "m-vc25" }!
        // The VC-25B Bridge: a 747-8 by typecode and model text.
        let bridge = caught("af83f3", model: "747-8", typecode: "B748")
        #expect(CardSets.matches(catch: bridge, entry: slot))
        #expect(CardSets.matches(catch: caught(" ADFDF8 ", model: nil, typecode: "B742"), entry: slot))
        // Any other 747-8 does not.
        let cargo = caught("a00001", model: "747-8", typecode: "B748")
        #expect(!CardSets.matches(catch: cargo, entry: slot))
        // De-duplication must not fold the presidential catch into an
        // earlier ordinary 747-8 with the same type and model strings.
        let keys = CardSets.distinctMatchKeys(for: [cargo, bridge])
        #expect(keys.contains { CardSets.matches(key: $0, entry: slot) })
    }

    @Test func dornier328VariantsStaySeparated() {
        let family = CardSets.families.first { $0.id == "fam-dornier-328" }!
        let turbopropEntry = family.entries.first { $0.id == "fd328-turboprop" }!
        let jetEntry = family.entries.first { $0.id == "fd328-jet" }!
        let turboprop = CardSets.matchKey(for: mk(("D328", "Dornier", "328")))
        let jet = CardSets.matchKey(for: mk(("J328", "Fairchild Dornier", "328JET")))

        #expect(CardSets.matches(key: turboprop, entry: turbopropEntry))
        #expect(!CardSets.matches(key: turboprop, entry: jetEntry))
        #expect(CardSets.matches(key: jet, entry: jetEntry))
        #expect(!CardSets.matches(key: jet, entry: turbopropEntry))
    }

    @Test func da50AndTailwindLookAlikesStaySeparated() {
        let diamond = CardSets.families.first { $0.id == "fam-diamond" }!
        let da50Entry = diamond.entries.first { $0.id == "fda50" }!
        let classics = CardSets.families.first { $0.id == "fam-sport-classics" }!
        let tailwindEntry = classics.entries.first { $0.id == "fsc-tailwind" }!

        let davisDA5 = CardSets.matchKey(for: mk(("DA5", "Davis", "DA-5")))
        let wittmanButtercup = CardSets.matchKey(for: mk(("W5BC", "Wittman", "W-5 Buttercup")))

        #expect(!CardSets.matches(key: davisDA5, entry: da50Entry))
        #expect(!CardSets.matches(key: wittmanButtercup, entry: tailwindEntry))
    }

    @Test func untypedPublicAliasesFillTheirEstablishedFamilySlots() {
        let longEZ = Catch(icao24: "alias-longez", callsign: nil,
                           model: "LongEZ", manufacturer: "Rutan",
                           caughtAt: Date(), observerLat: 0, observerLon: 0,
                           slantDistanceMeters: 0, typecode: nil)
        let f5f = Catch(icao24: "alias-f5f", callsign: nil,
                        model: "F 5F", manufacturer: "Northrop",
                        caughtAt: Date(), observerLat: 0, observerLon: 0,
                        slantDistanceMeters: 0, typecode: nil)
        let boeing777F = Catch(icao24: "alias-777f", callsign: nil,
                               model: "777F", manufacturer: "Boeing",
                               caughtAt: Date(), observerLat: 0, observerLon: 0,
                               slantDistanceMeters: 0, typecode: nil)
        let classics = CardSets.families.first { $0.id == "fam-sport-classics" }!
        let longEZEntry = classics.entries.first { $0.id == "fsc-longez" }!
        let military = CardSets.families.first { $0.id == "fam-military" }!
        let f5Entry = military.entries.first { $0.id == "fm-f5" }!
        let widebody = CardSets.all.first { $0.id == "wide" }!
        let boeing777Entry = widebody.entries.first { $0.id == "w-777" }!

        #expect(CardSets.matches(key: CardSets.matchKey(for: longEZ), entry: longEZEntry))
        #expect(CardSets.matches(key: CardSets.matchKey(for: f5f), entry: f5Entry))
        #expect(CardSets.matches(key: CardSets.matchKey(for: boeing777F), entry: boeing777Entry))

        let legend = mk(("LGND", "Aeropilot", "L-600"))
        let shenyangF5 = mk(("MG17", "Shenyang", "F-5"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: legend), entry: longEZEntry))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: shenyangF5), entry: f5Entry))
    }

    /// Guard the known bleed traps the token audit found: substring tokens
    /// must not let a look-alike fill the wrong slot.
    @Test func lookAlikeTokensDoNotBleed() {
        // An Airbus A310 must not fill the Cessna 310 slot.
        let a310 = mk(("A310", "Airbus", "A310"))
        let a310Key = CardSets.matchKey(for: a310)
        let cessnaSet = CardSets.families.first { $0.id == "fam-cessna" }!
        let c310Entry = cessnaSet.entries.first { $0.id == "fc310" }!
        #expect(!CardSets.matches(key: a310Key, entry: c310Entry),
                "An Airbus A310 must not fill the Cessna 310 slot")

        // A Lockheed C-130 (EC-130 variants included) must not fill the
        // Airbus H130 helicopter slot.
        let herc = mk(("C130", "Lockheed", "EC-130 Aya"))
        let hercKey = CardSets.matchKey(for: herc)
        let heliSet = CardSets.families.first { $0.id == "fam-heli" }!
        let h130Entry = heliSet.entries.first { $0.id == "fh-h130" }!
        #expect(!CardSets.matches(key: hercKey, entry: h130Entry),
                "A C-130 Hercules must not fill the H130 helicopter slot")

        // Other public aircraft named Swift must not fill the Globe GC-1 slot.
        let classicsSet = CardSets.families.first { $0.id == "fam-sport-classics" }!
        let globeSwift = classicsSet.entries.first { $0.id == "fsc-globe-swift" }!
        let skyetonSwift = mk(("SK10", "Skyeton", "K-10 Swift"))
        let scaledSwift = mk(("SWFT", "Scaled", "400 Swift"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: skyetonSwift), entry: globeSwift),
                "A Skyeton K-10 Swift must not fill the Globe GC-1 slot")
        #expect(!CardSets.matches(key: CardSets.matchKey(for: scaledSwift), entry: globeSwift),
                "A Scaled 400 Swift must not fill the Globe GC-1 slot")

        // Adjacent public designators and similarly numbered models must not
        // fill the newly added Cessna 140, Extra 300, or MU-2 slots.
        let c140Entry = cessnaSet.entries.first { $0.id == "fc140" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("A140", "Antonov", "An-140"))), entry: c140Entry),
                "An Antonov An-140 must not fill the Cessna 140 slot")
        let extra300Entry = classicsSet.entries.first { $0.id == "fsc-extra300" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("E400", "Extra", "EA-400"))), entry: extra300Entry),
                "An Extra EA-400 must not fill the Extra EA-300 slot")
        let mu2Entry = CardSets.families.first { $0.id == "fam-mu2" }!
            .entries.first { $0.id == "fmu2" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("MU23", "Akaflieg Munchen", "Mü-23 Saurier"))), entry: mu2Entry),
                "An Akaflieg Mü-23 must not fill the Mitsubishi MU-2 slot")

        let flySynthesisCatalina = classicsSet.entries.first { $0.id == "fsc-catalina" }!
        let pbyCatalina = mk(("CAT", "Consolidated", "PBY Catalina"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: pbyCatalina), entry: flySynthesisCatalina),
                "A PBY Catalina must not fill the Fly Synthesis Catalina slot")

        let skyfox = classicsSet.entries.first { $0.id == "fsc-skyfox" }!
        let kitfox = mk(("FOX", "Skystar", "Kitfox"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: kitfox), entry: skyfox),
                "The shared FOX designator must not make a Kitfox fill the Skyfox CA-25 slot")

        let sabreliner = CardSets.families.first { $0.id == "fam-classic-biz" }!
            .entries.first { $0.id == "fcb-sabreliner" }!
        // Old stored model and the 2026-10-11 canonical name, both directions.
        for sabre75 in [mk(("SBR2", "Rockwell", "Sabre 75")), mk(("SBR2", "Rockwell", "Sabre 75 / 80"))] {
            #expect(!CardSets.matches(key: CardSets.matchKey(for: sabre75), entry: sabreliner),
                    "A Sabre 75 must not fill the Sabreliner 40 / 60 slot")
        }
        #expect(CardSets.matches(key: CardSets.matchKey(for: mk(("SBR1", "North American", "Sabreliner 40 / 60"))),
                                 entry: sabreliner))

        // AS50 covers the single-engine AS350/AS550 family; AS55 is the
        // twin-engine AS355/AS555 family. Shared Fennec naming must not cross.
        let as50 = mk(("AS50", "Airbus Helicopters", "H-125 Fennec"))
        let as55Entry = heliSet.entries.first { $0.id == "fh-as355" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: as50), entry: as55Entry),
                "An AS50 single-engine Fennec must not fill the AS55 twin slot")

        // A P-51 (canonical "P-51 Mustang") must not fill Citation Mustang,
        // and a Citation Mustang must not fill the P-51 warbird slot.
        let p51 = mk(("P51", "North American", "P-51 Mustang"))
        let p51Key = CardSets.matchKey(for: p51)
        let citationSet = CardSets.families.first { $0.id == "fam-citation" }!
        let citMustang = citationSet.entries.first { $0.id == "fc-mustang" }!
        #expect(!CardSets.matches(key: p51Key, entry: citMustang),
                "A P-51 must not fill the Citation Mustang slot")
        let c510 = mk(("C510", "Cessna", "510 Citation Mustang"))
        let c510Key = CardSets.matchKey(for: c510)
        let vintageSet = CardSets.families.first { $0.id == "fam-vintage" }!
        let p51Entry = vintageSet.entries.first { $0.id == "fv-p51" }!
        #expect(!CardSets.matches(key: c510Key, entry: p51Entry),
                "A Citation Mustang must not fill the P-51 slot")

        // Falcon 20 uses exact typecode matching because the obvious model
        // token is a prefix of Falcon 2000 and would bleed into that slot.
        let falcon2000 = mk(("F2TH", "Dassault", "Falcon 2000"))
        let falcon2000Key = CardSets.matchKey(for: falcon2000)
        let falcon20Entry = CardSets.families.first { $0.id == "fam-falcon" }!
            .entries.first { $0.id == "ffa20" }!
        #expect(!CardSets.matches(key: falcon2000Key, entry: falcon20Entry),
                "A Falcon 2000 must not fill the Falcon 20 slot")

        // Exact Cessna tokens keep the C170 piston single and Embraer E170
        // regional jet in their own families despite their shared model number.
        let c170 = mk(("C170", "Cessna", "170"))
        let c170Key = CardSets.matchKey(for: c170)
        let c170Entry = cessnaSet.entries.first { $0.id == "fc170" }!
        let eJetSet = CardSets.families.first { $0.id == "fam-ejet" }!
        let e170Entry = eJetSet.entries.first { $0.id == "fe170" }!
        #expect(CardSets.matches(key: c170Key, entry: c170Entry))
        #expect(!CardSets.matches(key: c170Key, entry: e170Entry))

        // A Cessna 406 Caravan II must not fill the Bell 206 slot (DOC 8643
        // names the Bell 206 series "406" — the slot is typecode-driven).
        let c406 = mk(("F406", "Cessna", "406 Caravan 2"))
        let c406Key = CardSets.matchKey(for: c406)
        let b206Entry = heliSet.entries.first { $0.id == "fh-b206" }!
        #expect(!CardSets.matches(key: c406Key, entry: b206Entry),
                "A Cessna 406 must not fill the Bell 206 slot")

        // Bare numeric Cessna tokens must not absorb Airbus model names.
        let a320Key = CardSets.matchKey(for: mk(("A320", "Airbus", "A320")))
        let c320Entry = cessnaSet.entries.first { $0.id == "fc320" }!
        #expect(!CardSets.matches(key: a320Key, entry: c320Entry),
                "An Airbus A320 must not fill the Cessna 320 slot")

        // Cessna 195 must not absorb Embraer's E195 regional jet, and the
        // Maule MX-7 token must not absorb MX Aircraft's MX-2 aerobat.
        let c195Entry = cessnaSet.entries.first { $0.id == "fc195" }!
        let e195 = mk(("E195", "Embraer", "195"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: e195), entry: c195Entry),
                "An Embraer E195 must not fill the Cessna 195 slot")
        let mauleEntry = CardSets.families.first { $0.id == "fam-sport-classics" }!
            .entries.first { $0.id == "fsc-maule-m7" }!
        let mx2 = mk(("MX2", "Mx Aircraft", "MX-2"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mx2), entry: mauleEntry),
                "An MX Aircraft MX-2 must not fill the Maule M-7 slot")

        // The Short 330 slot is exact and manufacturer-qualified so neither
        // the larger Short 360 nor Schweizer's 330 helicopter can fill it.
        let short330Entry = CardSets.families.first { $0.id == "fam-commuter-props" }!
            .entries.first { $0.id == "fcp-short330" }!
        for lookalike in [
            mk(("SH36", "Short", "360")),
            mk(("S330", "Schweizer", "269D 330")),
        ] {
            #expect(!CardSets.matches(key: CardSets.matchKey(for: lookalike), entry: short330Entry),
                    "Adjacent 330/360 types must not fill the Short 330 slot")
        }

        // The new exact designators and manufacturer-qualified tokens must not
        // absorb adjacent codes or similarly abbreviated aircraft names.
        let astraEntry = CardSets.families.first { $0.id == "fam-gulfstream" }!
            .entries.first { $0.id == "fg-astra" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("ASTO", "Tecnam", "Astore"))), entry: astraEntry),
                "A Tecnam Astore must not fill the IAI Astra slot")
        let f5Entry = CardSets.families.first { $0.id == "fam-military" }!
            .entries.first { $0.id == "fm-f5" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("F50", "Fokker", "50"))), entry: f5Entry),
                "A Fokker 50 must not fill the F-5 slot")
        let pittsEntry = CardSets.families.first { $0.id == "fam-sport-classics" }!
            .entries.first { $0.id == "fsc-pitts-s2" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("PTSS", "Aviat", "S-1-11 Super Stinker"))), entry: pittsEntry),
                "A Pitts S-1-11 must not fill the Pitts S-2 slot")

        // GlaStar is a distinct ICAO type from the similarly named Glasair.
        let glasair = mk(("GLAS", "Glasair", "Glasair"))
        let glastarEntry = CardSets.families.first { $0.id == "fam-sport-classics" }!
            .entries.first { $0.id == "fsc-glastar" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: glasair), entry: glastarEntry),
                "A GLAS Glasair must not fill the GLST GlaStar slot")

        // Bellanca's 19 Skyrocket and Evektor's SportStar are distinct from
        // the Bellanca 17 Viking and Evolution families.
        let sportSet = CardSets.families.first { $0.id == "fam-sport-classics" }!
        let vikingEntry = sportSet.entries.first { $0.id == "fsc-viking" }!
        let evolutionEntry = sportSet.entries.first { $0.id == "fsc-evolution" }!
        let evolutionPistonEntry = sportSet.entries.first { $0.id == "fsc-evolution-piston" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("BL19", "Aviabellanca", "19 Skyrocket"))), entry: vikingEntry),
                "A Bellanca 19 Skyrocket must not fill the Bellanca 17 Viking slot")
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("EVSS", "Evektor", "SportStar"))), entry: evolutionEntry),
                "An Evektor SportStar must not fill the Evolution Turbine slot")
        let evolutionPiston = mk(("EVOP", "Lancair", "Evolution Piston"))
        let evolutionTurbine = mk(("EVOT", "Evolution", "EVOT-550 Evolution"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: evolutionPiston), entry: evolutionEntry),
                "The piston Evolution must not fill the Evolution Turbine slot")
        #expect(!CardSets.matches(key: CardSets.matchKey(for: evolutionTurbine), entry: evolutionPistonEntry),
                "The turbine Evolution must not fill the Evolution Piston slot")

        // Manufacturer-qualified tokens keep similarly named or coded public
        // aircraft out of the Airvan, Harmon Rocket, and Comanche slots.
        let airvanEntry = sportSet.entries.first { $0.id == "fsc-airvan" }!
        let gulfstreamG800 = mk(("GA8C", "Gulfstream", "G800"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: gulfstreamG800), entry: airvanEntry),
                "A Gulfstream G800 must not fill the GippsAero GA8 Airvan slot")
        let harmonRocketEntry = sportSet.entries.first { $0.id == "fsc-harmon-rocket" }!
        let rileyRocket = mk(("C310", "Riley", "Rocket"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: rileyRocket), entry: harmonRocketEntry),
                "A Riley Rocket must not fill the Harmon Rocket slot")
        let comancheEntry = CardSets.families.first { $0.id == "fam-piper" }!
            .entries.first { $0.id == "fpa24" }!
        let twinComanche = mk(("PA30", "Piper", "PA-30 Twin Comanche"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: twinComanche), entry: comancheEntry),
                "A PA-30 Twin Comanche must not fill the PA-24 Comanche slot")
        let twinComancheEntry = CardSets.families.first { $0.id == "fam-piper" }!
            .entries.first { $0.id == "fpa30" }!
        let singleComanche = mk(("PA24", "Piper", "PA-24 Comanche"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: singleComanche), entry: twinComancheEntry),
                "A PA-24 Comanche must not fill the PA-30 Twin Comanche slot")

        let skycraneEntry = CardSets.families.first { $0.id == "fam-heli" }!
            .entries.first { $0.id == "fh-s64" }!
        let sikorskyS76 = mk(("S76", "Sikorsky", "S-76"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: sikorskyS76), entry: skycraneEntry),
                "A Sikorsky S-76 must not fill the S-64 / CH-54 Skycrane slot")

        let dukeEntry = CardSets.families.first { $0.id == "fam-beech" }!
            .entries.first { $0.id == "fbe60" }!
        let beechBaron = mk(("BE58", "Beechcraft", "58 Baron"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: beechBaron), entry: dukeEntry),
                "A Beechcraft 58 Baron must not fill the Beechcraft 60 Duke slot")

        let avroRJ85Entry = CardSets.families.first { $0.id == "fam-avro-rj" }!
            .entries.first { $0.id == "farj85" }!
        for adjacentAvroRJ in [mk(("RJ70", "Avro", "RJ-70 Avroliner")),
                               mk(("RJ1H", "Avro", "RJ-100 Avroliner"))] {
            #expect(!CardSets.matches(key: CardSets.matchKey(for: adjacentAvroRJ), entry: avroRJ85Entry),
                    "An adjacent Avro RJ variant must not fill the RJ85 slot")
        }

        let gulfstreamIIEntry = CardSets.families.first { $0.id == "fam-gulfstream" }!
            .entries.first { $0.id == "fg-ii" }!
        let gulfstreamIV = mk(("GLF4", "Gulfstream", "IV"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: gulfstreamIV), entry: gulfstreamIIEntry),
                "A Gulfstream IV must not fill the Gulfstream II slot")

        let bushCatEntry = sportSet.entries.first { $0.id == "fsc-bushcat" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("BMAN", "Aak", "Bushman"))),
                                 entry: bushCatEntry),
                "The AAK Bushman must not fill the Rainbow SkyReach BushCat slot")

        let cessna337Entry = CardSets.families.first { $0.id == "fam-cessna" }!
            .entries.first { $0.id == "fc337" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("A337", "Airbus", "A330-700 Beluga XL"))),
                                 entry: cessna337Entry),
                "The Airbus A337 Beluga XL must not fill the Cessna 337 slot")

        let sling4Entry = sportSet.entries.first { $0.id == "fsc-sling4" }!
        let slingHighWingEntry = sportSet.entries.first { $0.id == "fsc-sling-high-wing" }!
        let sling4 = mk(("SLG4", "Airplane Factory", "Sling 4"))
        let slingHighWing = mk(("SLH4", "Sling Aircraft", "4 High Wing"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: slingHighWing), entry: sling4Entry),
                "The Sling High Wing must not fill the low-wing Sling 4 slot")
        #expect(!CardSets.matches(key: CardSets.matchKey(for: sling4), entry: slingHighWingEntry),
                "The low-wing Sling 4 must not fill the Sling High Wing slot")

        // Legacy and Texan names are shared across unrelated aircraft lines.
        let lancairLegacyEntry = sportSet.entries.first { $0.id == "fsc-lancair-legacy" }!
        let embraerLegacy = mk(("E35L", "Embraer", "EMB-135BJ Legacy 600"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: embraerLegacy), entry: lancairLegacyEntry),
                "An Embraer Legacy business jet must not fill the Lancair Legacy slot")
        let texanIIEntry = CardSets.families.first { $0.id == "fam-military" }!
            .entries.first { $0.id == "fm-texan2" }!
        let originalTexan = mk(("T6", "North American", "T-6 Texan"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: originalTexan), entry: texanIIEntry),
                "The piston T-6 Texan must not fill the turboprop Texan II slot")
        let originalTexanEntry = CardSets.families.first { $0.id == "fam-vintage" }!
            .entries.first { $0.id == "fv-t6" }!
        // Both the pre-2026-10-10 stored model ("3000") and the current one:
        // the canonical "T-6 Texan 2" contains the slot's "texan" token, so
        // only the TEX2 exclusion keeps it out.
        for texanII in [mk(("TEX2", "Hawker Beechcraft", "3000")),
                        mk(("TEX2", "Beechcraft", "T-6 Texan 2"))] {
            #expect(!CardSets.matches(key: CardSets.matchKey(for: texanII), entry: originalTexanEntry),
                    "The TEX2 Texan II must not fill the vintage piston T-6 slot")
            #expect(CardSets.matches(key: CardSets.matchKey(for: texanII), entry: texanIIEntry),
                    "The TEX2 Texan II must fill its own military slot")
        }
        #expect(CardSets.matches(key: CardSets.matchKey(for: originalTexan), entry: originalTexanEntry),
                "The piston T-6 Texan must still fill the vintage slot")

        // The WWII "TBM Avenger" must not fill the Daher TBM turboprop slot
        // (shared "tbm" token); a real TBM 9xx still does.
        let daherEntry = CardSets.families.flatMap(\.entries).first { $0.id == "ftp-tbm" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("TBM", "Grumman", "TBM Avenger"))), entry: daherEntry),
                "The Grumman TBM Avenger must not fill the Daher TBM slot")
        #expect(CardSets.matches(key: CardSets.matchKey(for: mk(("TBM9", "Daher", "TBM 900"))), entry: daherEntry))
        // ...and the Avenger still counts: it has its own vintage slot.
        let avengerEntry = CardSets.families.first { $0.id == "fam-vintage" }!
            .entries.first { $0.id == "fv-tbm" }!
        #expect(CardSets.matches(key: CardSets.matchKey(for: mk(("TBM", "Grumman", "TBM-3E"))), entry: avengerEntry))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("TBM9", "Daher", "TBM 900"))), entry: avengerEntry))

        // Both Hornet designators fill the Hornet slot; a DH.87 Hornet Moth does not.
        let hornetEntry = CardSets.families.first { $0.id == "fam-military" }!
            .entries.first { $0.id == "fm-hornet" }!
        // Raw models without the slash: membership must come from the
        // typecode, not from the display name happening to contain "f/a-18".
        for hornet in [mk(("F18S", "Boeing", "FA-18E")),
                       mk(("F18H", "McDonnell Douglas", "FA-18C"))] {
            #expect(CardSets.matches(key: CardSets.matchKey(for: hornet), entry: hornetEntry))
        }
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("DH87", "De Havilland", "DH-87 Hornet Moth"))),
                                  entry: hornetEntry))

        // The piston PA-31 Navajo and PA-60 Aerostar slots must not absorb
        // the PA-31T Cheyenne turboprop or unrelated Aerostar-branded types.
        let piperSet = CardSets.families.first { $0.id == "fam-piper" }!
        let navajoEntry = piperSet.entries.first { $0.id == "fpa31" }!
        let aerostarEntry = piperSet.entries.first { $0.id == "fpa60" }!
        let cheyenne = mk(("PAY2", "Piper", "PA-31T-620 Cheyenne"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: cheyenne), entry: navajoEntry),
                "A PA-31T Cheyenne must not fill the piston PA-31 Navajo slot")
        let festival = mk(("FEST", "Aerostar", "01 Festival"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: festival), entry: aerostarEntry),
                "An unrelated Aerostar-branded type must not fill the PA-60 Aerostar slot")

        // Exact public designators and narrow name tokens keep adjacent
        // aircraft from being absorbed by the new Skycatcher and Huey slots.
        let c162Entry = cessnaSet.entries.first { $0.id == "fc162" }!
        let transall = mk(("C160", "Transall", "C-160"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: transall), entry: c162Entry),
                "A Transall C-160 must not fill the Cessna 162 slot")
        let hueyEntry = CardSets.families.first { $0.id == "fam-military" }!
            .entries.first { $0.id == "fm-uh1" }!
        let venom = mk(("UH1Y", "Bell", "UH-1Y"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: venom), entry: hueyEntry),
                "A Bell UH-1Y must not fill the legacy UH1 designator slot")

        // The CRJ-100 and Avro RJ100 are unrelated regional jets despite the
        // shared RJ-100 wording.
        let crj100Entry = CardSets.families.first { $0.id == "fam-crj" }!
            .entries.first { $0.id == "fcrj100" }!
        let avroRJ100 = mk(("RJ1H", "Avro", "Avroliner RJ-100"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: avroRJ100), entry: crj100Entry),
                "An Avro RJ100 must not fill the Canadair CRJ-100 slot")

        // "Exec" is too generic to match by itself, and "Astra" is shared by
        // the unrelated IAI business jet and Pilatus military trainer.
        let execEntry = heliSet.entries.first { $0.id == "fh-exec" }!
        let piperExecutive = mk(("PA23", "Piper", "PA-23-250 Aztec Executive"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: piperExecutive), entry: execEntry),
                "An unrelated executive aircraft must not fill the RotorWay Exec slot")
        let pc7Entry = CardSets.families.first { $0.id == "fam-military" }!
            .entries.first { $0.id == "fm-pc7" }!
        let iaiAstra = mk(("ASTR", "IAI", "1125 Astra"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: iaiAstra), entry: pc7Entry),
                "An IAI Astra must not fill the Pilatus PC-7 slot")

        // COZJ is the jet-powered CozyJet, not the piston COZY family slot.
        let cozyEntry = sportSet.entries.first { $0.id == "fsc-cozy" }!
        let cozyJet = mk(("COZJ", "Co-Z", "CozyJet"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: cozyJet), entry: cozyEntry),
                "A COZJ CozyJet must not fill the COZY AeroCanard slot")

        // ICAO assigns RV6 to AIEP's Air Beetle; it must not be absorbed by
        // the separate Van's RV family simply because of the designator.
        let airBeetle = mk(("RV6", "Aiep", "Air Beetle"))
        let vansRVEntry = sportSet.entries.first { $0.id == "fsc-rv" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: airBeetle), entry: vansRVEntry),
                "The AIEP Air Beetle must not fill the Van's RV slot")
        // …and the other way round: a Van's RV-6 carries the same RV6 code,
        // so the Air Beetle slot matches by name, never by that code alone.
        let airBeetleEntry = sportSet.entries.first { $0.id == "fsc-air-beetle" }!
        let vansRV6 = mk(("RV6", "Van's", "RV-6A"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: vansRV6), entry: airBeetleEntry),
                "A Van's RV-6 must not fill the AIEP Air Beetle slot")
        #expect(CardSets.matches(key: CardSets.matchKey(for: vansRV6), entry: vansRVEntry),
                "A Van's RV-6 still fills the Van's RV slot")

        // Exact designators and qualified tokens keep adjacent public types
        // out of the Zodiac, Dimona, and Faeta sport-aircraft slots.
        let zodiacEntry = sportSet.entries.first { $0.id == "fsc-zodiac" }!
        let blackHawk = mk(("H60", "Sikorsky", "S-70 Black Hawk"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: blackHawk), entry: zodiacEntry),
                "An H60 Black Hawk must not fill the CH60 Zodiac slot")
        let dimonaEntry = sportSet.entries.first { $0.id == "fsc-dimona" }!
        let diamondDA40 = mk(("DA40", "Diamond", "DA-40 Katana"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: diamondDA40), entry: dimonaEntry),
                "A Diamond DA40 must not fill the HK36 Dimona slot")
        let faetaEntry = sportSet.entries.first { $0.id == "fsc-faeta" }!
        let falcon50 = mk(("FA50", "Dassault", "Falcon 50"))
        #expect(!CardSets.matches(key: CardSets.matchKey(for: falcon50), entry: faetaEntry),
                "A Dassault Falcon 50 must not fill the ATEC Faeta slot")

        // Adjacent public designators and qualified tokens stay separate from
        // the new 777-9 and light-sport slots.
        let b777xEntry = CardSets.families.first { $0.id == "fam-777" }!
            .entries.first { $0.id == "f777-9" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("B789", "Boeing", "787-9 Dreamliner"))),
                                    entry: b777xEntry),
                "A 787-9 must not fill the 777-9 slot")
        let fk9Entry = sportSet.entries.first { $0.id == "fsc-fk9" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("F9F", "Grumman", "F9F Panther"))),
                                    entry: fk9Entry),
                "An F9F Panther must not fill the FK9 slot")
        let wt9Entry = sportSet.entries.first { $0.id == "fsc-wt9" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("WT10", "Aerospool", "WT-10 Advantic"))),
                                    entry: wt9Entry),
                "An Aerospool WT10 must not fill the WT9 slot")

        // Each MAX family slot remains variant-specific.
        let max10Entry = CardSets.families.first { $0.id == "fam-737" }!
            .entries.first { $0.id == "f737-max10" }!
        #expect(!CardSets.matches(key: CardSets.matchKey(for: mk(("B38M", "Boeing", "737 MAX 8"))),
                                    entry: max10Entry),
                "A 737 MAX 8 must not fill the 737 MAX 10 slot")
    }

    /// The healed FlyNYON tour helicopter (a4b0e2 / N401FN → B06) — the
    /// airframe four different users caught as "Unknown" pre-heal — must
    /// resolve into the Bell 206 slot via its typecode.
    @Test func healedBell206LandsInHeliSet() {
        let c = mk(("B06", "Bell", "406"))
        let key = CardSets.matchKey(for: c)
        let heliSet = CardSets.families.first { $0.id == "fam-heli" }!
        let b206 = heliSet.entries.first { $0.id == "fh-b206" }!
        #expect(CardSets.matches(key: key, entry: b206))
        // ...and never the Bell 407 slot next door.
        let b407 = heliSet.entries.first { $0.id == "fh-b407" }!
        #expect(!CardSets.matches(key: key, entry: b407))
        // ...nor the Cessna 206 / 207 slot, whose bare "206" token used to
        // match the canonical name "Bell 206 JetRanger / LongRanger".
        let cessnaSet = CardSets.families.first { $0.id == "fam-cessna" }!
        let fc206 = cessnaSet.entries.first { $0.id == "fc206" }!
        #expect(!CardSets.matches(key: key, entry: fc206),
                "A Bell 206 must not fill the Cessna 206 / 207 slot")
        let jetRanger = CardSets.matchKey(for: mk(("B06", "Bell", "206B JetRanger III")))
        #expect(!CardSets.matches(key: jetRanger, entry: fc206))

        // Bell's 505 Jet Ranger X is its own type and must not collapse into
        // the older 206 JetRanger slot merely because the names are similar.
        let b505 = mk(("B505", "Bell", "505 Jet Ranger X"))
        let b505Key = CardSets.matchKey(for: b505)
        let b505Entry = heliSet.entries.first { $0.id == "fh-b505" }!
        #expect(CardSets.matches(key: b505Key, entry: b505Entry))
        #expect(!CardSets.matches(key: b505Key, entry: b206))
    }
}
