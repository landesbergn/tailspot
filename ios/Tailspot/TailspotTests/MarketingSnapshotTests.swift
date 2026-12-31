//
//  MarketingSnapshotTests.swift
//  TailspotTests
//
//  Marketing-capture harness for the App Store screenshot set
//  (docs/ga/screenshot-plan.md). Renders the planned shots as
//  full-screen 393×852 @3x PNGs into /private/tmp/tailspot_snaps/marketing/
//  for the framing pass in marketing/app-store-screenshots. NOT an
//  assertion test — same visual-pass pattern as RevealSnapshotTests.
//
//  Shot 1 is NOT rendered here — it is Noah's real field capture. See the
//  note where it used to live, and marketing/README.md for the pipeline.
//
//  Shots 2, 2b and 3 render REAL catches: real ADS-B numbers, real routes,
//  real tiers, and the app's own composed catch JPEGs (staged by
//  `bin/marketing-stage-photos` from marketing/catch-photos/) as the hero
//  photos. Shots 4–6 are the real screens with fixture data, and so is
//  shot 8 (Challenges, slide 7; 8b and 9 are spares).
//
//  Shot 2 (the reveal) is a SPARE: it renders, but no slide in the current
//  deck uses it. `bin/marketing-collect` maps shots to deck filenames.
//

#if DEBUG
import Testing
import SwiftUI
import SwiftData
import UIKit
@testable import Tailspot

@MainActor
@Suite(
    "Marketing snapshots (App Store set)",
    .serialized,
    // Capture harness, not a regression net: the window-hosted shots need the
    // booted-sim watcher (tools/marketing-shot-watcher.sh) and crash/idle on
    // CI's parallel clones. Run deliberately:
    //   TEST_RUNNER_MARKETING_CAPTURE=1 xcodebuild test … \
    //     -destination 'platform=iOS Simulator,id=<booted sim>' \
    //     -parallel-testing-enabled NO -only-testing:TailspotTests/MarketingSnapshotTests
    .enabled(if: ProcessInfo.processInfo.environment["MARKETING_CAPTURE"] == "1")
)
struct MarketingSnapshotTests {

    private static let dir = URL(
        fileURLWithPath: "/private/tmp/tailspot_snaps/marketing", isDirectory: true)

    private static let screen = CGSize(width: 393, height: 852)

    /// HangarView's `.task` kicks off `CatchBackfill` against the model
    /// context; if the window/container die before it finishes, the task's
    /// model refs trap (`Catch.registration.getter` assertion — the crash
    /// that took down the whole runner). Retain them for the process
    /// lifetime instead.
    private static var retained: [Any] = []

    // MARK: - Writers (both snapshot paths used by the existing harnesses)

    /// ImageRenderer path — for views ImageRenderer can handle.
    private func write(_ view: some View, name: String) {
        try? FileManager.default.createDirectory(
            at: Self.dir, withIntermediateDirectories: true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        // Pure side-effect harness — never fail CI over a render/write hiccup.
        guard let img = renderer.uiImage, let data = img.pngData() else { return }
        try? data.write(to: Self.dir.appendingPathComponent("\(name).png"))
    }

    /// Offscreen-window path — REQUIRED for any shot showing a catch photo.
    /// `RevealPhoto` wraps the hero in `.postHogMask`, a UIKit tag view, and
    /// ImageRenderer draws platform views as the yellow "no entry"
    /// placeholder. drawHierarchy in an offscreen window renders them fine.
    /// Only safe for views with no `.glassEffect` (offscreen capture
    /// relocates glass backdrop layers — see `snapshotWindow`).
    private func writeOffscreen(_ view: some View, name: String) {
        try? FileManager.default.createDirectory(
            at: Self.dir, withIntermediateDirectories: true)
        let bounds = CGRect(origin: .zero, size: Self.screen)
        let host = UIHostingController(rootView: view.ignoresSafeArea())
        let window = UIWindow(frame: bounds)
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.isHidden = false
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 3
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: fmt)
        let png = renderer.pngData { _ in
            host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        try? png.write(to: Self.dir.appendingPathComponent("\(name).png"))
        window.isHidden = true
        Self.retained.append(window)
    }

    /// On-screen capture path — for List/NavigationStack screens.
    /// Offscreen capture (drawHierarchy AND layer.render) relocates Liquid
    /// Glass (.glassEffect) backdrop layers to the window origin, garbling
    /// the segmented switchers. So instead: show the window on the REAL
    /// simulator screen (real scene → real safe areas, correct glass) and
    /// hand off to an outside `simctl io screenshot` watcher via flag files
    /// (`ready_<name>` → watcher screenshots + touches `done_<name>`).
    /// Run with -parallel-testing-enabled NO so the host app is on the
    /// booted, watchable simulator, with the watcher loop running.
    private func snapshotWindow(_ view: some View, name: String, settle: TimeInterval = 0.5) {
        try? FileManager.default.createDirectory(
            at: Self.dir, withIntermediateDirectories: true)
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: view)
        window.frame = scene.screen.bounds
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.windowLevel = .statusBar - 1   // below system chrome, above app
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))

        let ready = Self.dir.appendingPathComponent("ready_\(name)")
        let done = Self.dir.appendingPathComponent("done_\(name)")
        try? FileManager.default.removeItem(at: done)
        try? Data().write(to: ready)
        // Wait up to 20 s for the outside watcher to screenshot; keep the
        // run loop alive so the window stays rendered.
        let deadline = Date().addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: done.path), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        window.isHidden = true
        Self.retained.append(window)
    }

    // MARK: - Real catch photos (Noah's own field catches)

    /// Real catch photos live in `marketing/catch-photos/` and are staged
    /// into the snapshot dir by `bin/marketing-stage-photos` before a
    /// capture run (the simulator can read /private/tmp, not the repo).
    /// Each is the app's OWN composed catch JPEG — `CatchPhotoComposer`
    /// bakes the cyan lock-on brackets into the file at capture time, so
    /// these already carry the real framing and need no overlay.
    private static let photoDir = dir.appendingPathComponent(
        "photos", isDirectory: true)

    /// A staged real catch photo. Missing photos are recorded LOUDLY: /private/tmp
    /// gets swept, and a silent nil here degrades the shot to the illustrated
    /// placeholder — which once nearly shipped into the store deck looking
    /// plausible. Fail visibly instead of producing a wrong-but-pretty asset.
    private func realPhoto(_ name: String) -> URL? {
        let url = Self.photoDir.appendingPathComponent("\(name).jpg")
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("""
                Missing staged catch photo "\(name).jpg" — this shot would render \
                the illustrated PLACEHOLDER, not a real catch. Run \
                `bin/marketing-stage-photos` and re-capture. (/private/tmp is \
                swept periodically, so re-stage before every run.)
                """)
            return nil
        }
        return url
    }

    /// The rare BD-700 over Berkeley — 43,225 ft, a contrail, RARE tier and
    /// a FIRST OF TYPE bonus. The best real catch in the set and the one
    /// the reveal shot is built on. Every field below is what the app
    /// actually recorded; the shot advertises a catch that happened.
    private func bd700() -> CardPlane {
        CardPlane(
            callsign: "WWI21", model: "BD-700 Global Express",
            carrier: "Worldwide Jet Charter",
            rarity: .rare, type: .biz,
            altText: "43,225 ft", speedText: "546 kt", distText: "27.1 km",
            photoURL: realPhoto("bd700_rare"),
            photoFocus: CGPoint(x: 0.499, y: 0.499),
            isFirstOfType: true
        )
    }

    /// Air Canada A220 on the YVR → SFO leg — uncommon, real route.
    private func a220() -> CardPlane {
        CardPlane(
            callsign: "ACA568", model: "A220-300", carrier: "Air Canada",
            rarity: .uncommon, type: .narrow,
            altText: "4,050 ft", speedText: "212 kt",
            photoURL: realPhoto("a220_with_route_uncommon"),
            photoFocus: CGPoint(x: 0.500, y: 0.500),
            originIcao: "YVR", destIcao: "SFO",
            originName: "Vancouver", destName: "San Francisco"
        )
    }

    /// JetBlue A321neo inbound from Guayaquil — the guess-round shot's
    /// plane. An exotic origin makes "where's it headed?" worth asking.
    private func a321() -> CardPlane {
        CardPlane(
            callsign: "JBU1770", model: "A321neo", carrier: "JetBlue Airways",
            rarity: .common, type: .narrow,
            altText: "2,000 ft", speedText: "179 kt",
            photoURL: realPhoto("a321_with_route_first"),
            photoFocus: CGPoint(x: 0.511, y: 0.546),
            originIcao: "GYE", destIcao: "JFK",
            originName: "Guayaquil", destName: "New York",
            isFirstOfType: true
        )
    }

    // MARK: - Shot 1 · The catch moment
    //
    // No longer rendered. Shot 1 was a stylized stand-in (real HUD components
    // over the onboarding dusk gradient) because the simulator has no camera.
    // It was superseded on 2026-08-19 by Noah's actual field capture, which
    // lives in the deck as slide1-ar-catch.png with the unretouched original
    // at docs/ga/screenshots-raw/01-hud-bracket-as-shot.png. The stand-in is
    // deleted rather than left dead: a synthetic sky must never quietly come
    // back into a listing whose whole claim is that the catch is real.

    // MARK: - Shot 2 · The reveal

    @Test func renderReveal() {
        // A real catch: the BD-700 at 43,225 ft, its own photo as the hero.
        let plane = bd700()
        let view = CatchRevealView(plane: plane, entryNumber: 18,
                                   onDismiss: {}, onViewInHangar: {})
            ._snapshotScreen(width: min(Self.screen.width - 28, 420), size: Self.screen)
        writeOffscreen(view, name: "mkt_02_reveal")
    }

    // MARK: - Shot 2b · The collection card (real catch, real photo)

    /// SPARE since 2026-10-12: slide 2 now comes from
    /// `renderFleetWeekCollectionCard` (mkt_07_fleet_week_e6); kept like
    /// mkt_02_reveal in case the deck wants the BD-700 card back.
    ///
    /// "Add each catch to your collection" — the real BD-700 catch's settled
    /// card, its hero photo the actual JPEG the app composed at capture time,
    /// floating on the dusk gradient the app's own onboarding uses.
    ///
    /// There is deliberately NO second card stacked behind it. Every offset
    /// tried (below-right, corner-peek, with and without a photo) showed only
    /// a FRAGMENT of the back card, and a fragment of a card reads as a
    /// rendering bug rather than a collection — Noah called it busted, and he
    /// was right. Slide 4's Hangar grid already sells the collection; this
    /// slide's job is one catch, legible.
    @Test func renderCollectionCard() {
        let front = bd700()
        let view = ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.04, green: 0.07, blue: 0.15), location: 0),
                    .init(color: Color(red: 0.09, green: 0.13, blue: 0.24), location: 0.62),
                    .init(color: Color(red: 0.23, green: 0.19, blue: 0.25), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            SettledCatchCard(plane: front, isFirstOfType: front.isFirstOfType, width: 372)
                .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
        }
        .frame(width: Self.screen.width, height: Self.screen.height)
        writeOffscreen(view, name: "mkt_07_collection")
    }

    // MARK: - Fleet Week 2026 (SF, Oct 10–11) — real catches, real values
    //
    // Every value below is what Noah's phone recorded (altitude, speed and
    // slant from the Catch row, converted to ft / kt / km like the rest of
    // the deck), and every photo is the app's own composed catch JPEG with
    // the lock-on brackets it baked in at capture. Points follow the
    // tiers of scoring version 8: base + first-of-type where the
    // catch was the first of its type.

    private func fwC27J() -> CardPlane {
        CardPlane(callsign: "C2703", model: "C-27J Spartan", carrier: nil,
                  rarity: .epic, type: .mil,
                  altText: "427 ft", speedText: "132 kt", distText: "1.9 km",
                  photoURL: realPhoto("fw_c27j_golden_gate"),
                  photoFocus: CGPoint(x: 0.3370, y: 0.5343),
                  isFirstOfType: true)
    }

    /// No callsign was broadcast, so the card shows its tier in that slot,
    /// exactly as the phone did. Not first of type (AF9E20 was, the day before).
    private func fwE6() -> CardPlane {
        CardPlane(callsign: nil, model: "E-6 Mercury", carrier: nil,
                  rarity: .legendary, type: .mil,
                  altText: "1,801 ft", speedText: "135 kt", distText: "1.3 km",
                  photoURL: realPhoto("fw_e6_crowd"),
                  photoFocus: CGPoint(x: 0.4119, y: 0.5022))
    }

    private func fwT6() -> CardPlane {
        CardPlane(callsign: "T6", model: "T-6 Texan 2", carrier: nil,
                  rarity: .epic, type: .mil,
                  altText: "476 ft", speedText: "316 kt", distText: "1.2 km",
                  photoURL: realPhoto("fw_t6_texan2"),
                  photoFocus: CGPoint(x: 0.4081, y: 0.5460),
                  isFirstOfType: true)
    }

    /// The Patriots' six-ship pass with red / white / blue smoke. A repeat
    /// L-39 for Noah (the first was the day before), so no first-of-type.
    private func fwL39() -> CardPlane {
        CardPlane(callsign: "PTJ1", model: "L-39 Albatros", carrier: nil,
                  rarity: .rare, type: .ga,
                  altText: "200 ft", speedText: "252 kt", distText: "0.8 km",
                  photoURL: realPhoto("fw_l39_patriots"),
                  photoFocus: CGPoint(x: 0.4073, y: 0.7100))
    }

    private func fwT33() -> CardPlane {
        CardPlane(callsign: "ACEMKR3", model: "T-33 Shooting Star", carrier: "Private",
                  rarity: .epic, type: .mil,
                  altText: "2,126 ft", speedText: "183 kt", distText: "1.7 km",
                  photoURL: realPhoto("fw_t33_acemaker"),
                  photoFocus: CGPoint(x: 0.3779, y: 0.3959),
                  isFirstOfType: true)
    }

    /// Transparent, custom-size offscreen writer for parts that get composed
    /// into the landscape store assets (header / search / universal). Same
    /// drawHierarchy path as `writeOffscreen` (photo-bearing cards need it),
    /// but with a clear background so the PNG keeps its alpha.
    private func writeOffscreenPart(_ view: some View, size: CGSize, scale: CGFloat, name: String) {
        try? FileManager.default.createDirectory(
            at: Self.dir, withIntermediateDirectories: true)
        let bounds = CGRect(origin: .zero, size: size)
        let host = UIHostingController(rootView: view.ignoresSafeArea())
        host.view.backgroundColor = .clear
        let window = UIWindow(frame: bounds)
        window.backgroundColor = .clear
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.isHidden = false
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = scale
        fmt.opaque = false
        let png = UIGraphicsImageRenderer(bounds: bounds, format: fmt).pngData { _ in
            host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        try? png.write(to: Self.dir.appendingPathComponent("\(name).png"))
        window.isHidden = true
        Self.retained.append(window)
    }

    /// Slide 1 — "Point at the sky and capture planes overhead." The real
    /// C-27J frame over the Golden Gate fills the screen; the brackets in
    /// it are the ones the app drew. On top, the HUD's own pinned-label
    /// styling and capture button (copied from PlaneLabel / captureButton,
    /// which are private to ContentView). Nothing about the sky is synthetic.
    @Test func renderFleetWeekHUD() {
        let rarity = resolveAROverlayRarity(typecode: "C27J", manufacturer: nil,
                                            model: nil, operatorName: nil)
        let photo = realPhoto("fw_c27j_golden_gate").flatMap { UIImage(contentsOfFile: $0.path) }
        // The photo is 9:16; the screen is taller. Fill by height and slide
        // left so both the brackets and the bridge tower stay in frame.
        let fillHeight = Self.screen.height
        let aspect = photo.map { $0.size.width / $0.size.height } ?? (1728.0 / 3072.0)
        let fillWidth = fillHeight * aspect
        let xShift: CGFloat = -40
        let bracketCenter = CGPoint(x: 0.3370 * fillWidth + xShift, y: 0.5343 * fillHeight)
        let bracketHalf: CGFloat = 0.2963 * fillWidth / 2  // measured: box = 29.63 % of frame width
        let view = ZStack(alignment: .topLeading) {
            // Overlay (not a ZStack child) so the wider photo can't resize
            // the stack and get re-centred: xShift is the only horizontal move.
            Color.black.overlay(alignment: .topLeading) {
                if let photo {
                    Image(uiImage: photo).resizable()
                        .frame(width: fillWidth, height: fillHeight)
                        .offset(x: xShift)
                }
            }
            HStack(spacing: 4) {
                Text("C2703")
                    .font(Brand.Font.mono(size: 11, weight: .bold))
                    .foregroundStyle(Brand.Color.cyan)
                Text("· \(rarity.label) +\(rarity.basePoints)")
                    .font(Brand.Font.mono(size: 9, weight: .semibold))
                    .foregroundStyle(rarity.tint)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Brand.Color.bgPrimary.opacity(0.55), in: .rect(cornerRadius: 4))
            .fixedSize()
            .position(x: bracketCenter.x, y: bracketCenter.y + bracketHalf + 14)
            ZStack {
                Circle().fill(Brand.Color.bgPrimary.opacity(0.7)).frame(width: 72, height: 72)
                Circle().strokeBorder(Brand.Color.cyan, lineWidth: 2.5).frame(width: 72, height: 72)
                Circle().fill(Brand.Color.cyan.opacity(0.15)).frame(width: 60, height: 60)
                Text("CATCH")
                    .font(Brand.Font.mono(size: 10, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Brand.Color.cyan)
            }
            .position(x: Self.screen.width / 2, y: Self.screen.height - 82)
            // Dynamic Island (hardware) — the deck's slide 1 keeps it and
            // drops the rest of the status bar.
            Capsule().fill(.black).frame(width: 126, height: 37)
                .position(x: Self.screen.width / 2, y: 11 + 18.5)
        }
        .frame(width: Self.screen.width, height: Self.screen.height)
        .clipped()
        writeOffscreen(view, name: "mkt_01_fleet_week")
    }

    /// Slide 2 — "Add each catch to your collection." Same composition as
    /// `renderCollectionCard`, with the Legendary E-6 Mercury.
    @Test func renderFleetWeekCollectionCard() {
        let front = fwE6()
        let view = ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.04, green: 0.07, blue: 0.15), location: 0),
                    .init(color: Color(red: 0.09, green: 0.13, blue: 0.24), location: 0.62),
                    .init(color: Color(red: 0.23, green: 0.19, blue: 0.25), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            SettledCatchCard(plane: front, isFirstOfType: front.isFirstOfType, width: 372)
                .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
        }
        .frame(width: Self.screen.width, height: Self.screen.height)
        writeOffscreen(view, name: "mkt_07_fleet_week_e6")
    }

    /// Individual cards (transparent PNGs at 4x) for the landscape store
    /// assets, which are composed outside the simulator.
    @Test func renderFleetWeekCardParts() {
        let cards: [(String, CardPlane)] = [
            ("part_card_e6", fwE6()), ("part_card_c27j", fwC27J()),
            ("part_card_t6", fwT6()), ("part_card_l39", fwL39()),
            ("part_card_t33", fwT33()),
        ]
        for (name, plane) in cards {
            let view = SettledCatchCard(plane: plane, isFirstOfType: plane.isFirstOfType, width: 372)
                .frame(width: 372)
                .padding(40)
                .frame(width: 452, height: 900)
            writeOffscreenPart(view, size: CGSize(width: 452, height: 900), scale: 4, name: name)
        }
    }

    // MARK: - Shot 3 · The guess round (chips popped, route masked)

    @Test func renderGuessRound() {
        var rng = SeededRNG(seed: 7)
        guard let route = GuessOptions.routeQuestion(
            originIcao: "SEGU", destIcao: "KJFK",
            observerLat: 37.87, observerLon: -122.27,
            using: &rng
        ) else {
            Issue.record("route question fixture failed to build")
            return
        }
        let question = GuessRoundQuestion(route: route)
        // A real catch with a real answer — the JetBlue A321neo up from
        // Guayaquil. Its own photo is the hero behind the chips.
        let plane = a321()
        let popped = CatchRevealView.GuessSnapshotState(
            render: .init(question: question, resolution: nil,
                          chipsInLayout: true, popClock: 1),
            bt: 0
        )
        let view = CatchRevealView(plane: plane, entryNumber: 18,
                                   onDismiss: {}, onViewInHangar: {}, guess: question)
            ._snapshotScreen(width: min(Self.screen.width - 28, 420),
                             size: Self.screen, guessState: popped)
        writeOffscreen(view, name: "mkt_03_guess_round")
    }

    // MARK: - Shots 4 + 5 · The Hangar (sets grid, trophy case)

    /// A believable Berkeley-area collection across all seven sets.
    private func seededContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Catch.self, configurations: config)
        let context = ModelContext(container)

        // (callsign, model, manufacturer, operator, typecode, registration,
        //  origin, dest, daysAgo, slantKm)
        let fleet: [(String?, String, String, String?, String, String,
                     String?, String?, Double, Double)] = [
            ("UAL1512", "737 MAX 9", "Boeing", "United Airlines", "B39M", "N37522",
             "KSFO", "KSEA", 0.2, 8.4),
            ("SWA1234", "737-800", "Boeing", "Southwest Airlines", "B738", "N8325D",
             "KOAK", "KSAN", 0.4, 4.2),
            ("ASA331", "A321neo", "Airbus", "Alaska Airlines", "A21N", "N928VA",
             "KSFO", "KPDX", 1.1, 9.6),
            ("DAL972", "A220-300", "Airbus", "Delta Air Lines", "BCS3", "N305DU",
             "KSLC", "KSFO", 2.0, 12.1),
            ("UAL857", "777-300ER", "Boeing", "United Airlines", "B77W", "N2749U",
             "KSFO", "ZSPD", 2.3, 11.2),
            ("ANA858", "787-9", "Boeing", "All Nippon Airways", "B789", "JA936A",
             "RJTT", "KSFO", 3.1, 13.5),
            ("KAL024", "A350-900", "Airbus", "Korean Air", "A359", "HL8598",
             "RKSI", "KSFO", 4.4, 15.0),
            ("CPA879", "747-8F", "Boeing", "Cathay Pacific Cargo", "B748", "B-LJC",
             "VHHH", "KSFO", 5.2, 17.7),
            ("SKW3412", "ERJ-175", "Embraer", "SkyWest Airlines", "E75L", "N161SY",
             "KSFO", "KBOI", 5.9, 7.3),
            ("QXE2201", "ERJ-175", "Embraer", "Horizon Air", "E75L", "N651QX",
             "KPDX", "KSJC", 7.0, 9.9),
            ("N123GS", "G650ER", "Gulfstream Aerospace", nil, "GLF6", "N123GS",
             "KSJC", "PHNL", 8.5, 6.1),
            ("N77XJ", "Citation X", "Cessna", nil, "C750", "N77XJ",
             "KOAK", "KLAS", 9.8, 5.5),
            ("RCH872", "C-17 Globemaster III", "Boeing", "U.S. Air Force", "C17", "07-7189",
             "KSUU", "PHIK", 11.0, 9.2),
            ("GOLD61", "KC-135R Stratotanker", "Boeing", "U.S. Air Force", "K35R", "62-3534",
             "KSUU", nil, 12.4, 21.0),
            ("N4521C", "172", "Cessna", nil, "C172", "N4521C",
             nil, nil, 13.1, 3.8),
            ("N8127T", "SR22", "Cirrus", nil, "S22T", "N8127T",
             nil, nil, 14.6, 4.4),
            ("N877MG", "DC-3", "Douglas", nil, "DC3", "N877MG",
             nil, nil, 16.2, 5.9),
        ]

        let now = Date()
        for (i, f) in fleet.enumerated() {
            let c = Catch(
                icao24: String(format: "a%05x", 0x1000 + i * 613),
                callsign: f.0, model: f.1, manufacturer: f.2,
                operatorName: f.3,
                caughtAt: now.addingTimeInterval(-f.8 * 86_400),
                observerLat: 37.87, observerLon: -122.27,
                slantDistanceMeters: f.9 * 1_000,
                registration: f.5,
                typecode: f.4,
                originIcao: f.6, destIcao: f.7,
                placeName: "Berkeley, CA"
            )
            context.insert(c)
        }
        try context.save()
        return container
    }

    @Test func renderHangarSetsAndTrophies() throws {
        let container = try seededContainer()
        Self.retained.append(container)

        // HangarView reads its segment from @AppStorage — pin it per shot
        // and restore afterward.
        let defaults = UserDefaults.standard
        let savedSegment = defaults.object(forKey: "tailspot.hangar.view")
        defer { defaults.set(savedSegment, forKey: "tailspot.hangar.view") }

        defaults.set(HangarSegment.sets.rawValue, forKey: "tailspot.hangar.view")
        snapshotWindow(HangarView().modelContainer(container),
                       name: "mkt_04_hangar_sets", settle: 0.8)

        defaults.set(HangarSegment.trophies.rawValue, forKey: "tailspot.hangar.view")
        snapshotWindow(HangarView().modelContainer(container),
                       name: "mkt_05_trophies", settle: 0.8)
    }

    // MARK: - Shot 6 · The leaderboard

    @Test func renderLeaderboard() throws {
        let defaults = UserDefaults.standard
        let savedHandle = defaults.object(forKey: SpotterHandle.storageKey)
        defaults.set("noah", forKey: SpotterHandle.storageKey)
        defer { defaults.set(savedHandle, forKey: SpotterHandle.storageKey) }

        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Catch.self, configurations: config)
        TestContainerRetention.retain(container)

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let resetsAt = iso.string(
            from: Date().addingTimeInterval(2 * 86_400 + 14 * 3_600 + 600))

        let entries: [LeaderboardEntry] = [
            .init(rank: 1, handle: "skykid", points: 1_240, catches: 21),
            .init(rank: 2, handle: "noah", points: 985, catches: 17),
            .init(rank: 3, handle: "contrail", points: 720, catches: 14),
            .init(rank: 4, handle: "heavywatcher", points: 615, catches: 9),
            .init(rank: 5, handle: "finalapproach", points: 450, catches: 11),
            .init(rank: 6, handle: "spotterella", points: 380, catches: 8),
            .init(rank: 7, handle: "dotbali", points: 240, catches: 6),
            .init(rank: 8, handle: "gearup", points: 110, catches: 3),
        ]
        let response = LeaderboardResponse(
            entries: entries,
            me: MyStanding(rank: 2, points: 985, weeklyWins: 1, everToppedAllTime: false),
            window: "week",
            resetsAt: resetsAt,
            champions: [LeaderboardChampion(handle: "contrail", points: 860,
                                            weekStart: "2026-07-13")]
        )
        let view = NavigationStack {
            LeaderboardScreen(_debugWindows: [.week: response], selected: .week)
        }
        .modelContainer(container)
        snapshotWindow(view, name: "mkt_06_leaderboard", settle: 0.8)
    }

    // MARK: - Shots 8 + 9 · Challenges (head-to-head with friends; store slide 7)

    /// A small private challenge mid-race: seven spotters, two hours left,
    /// me narrowly in front. Seven rows (not five) so the standings run to
    /// the bottom of the screen and the red Leave button stays below the
    /// fold — the shot should end on the race, not on an exit. Built here rather than from
    /// `ChallengeFixtures.demoState()` so the store shot uses its own
    /// invented handles (the same cast as the leaderboard shot) and so the
    /// hub's DEMO DATA badge never appears — that badge keys off the
    /// `-challengesFixture` launch argument, which this harness doesn't use;
    /// the fixture service is injected straight into the model instead.
    private func challengesMarketingState(now: Date) -> FixtureChallengesService.State {
        let h: TimeInterval = 3_600
        let d: TimeInterval = 86_400
        let me = "noah"
        typealias F = ChallengeFixtures

        let live = F.summary(
            id: "m-live", name: "Weekend Flyoff", creator: "skykid", code: "WKND7X",
            startsAt: now.addingTimeInterval(-22 * h), endsAt: now.addingTimeInterval(2 * h),
            preset: "24h", status: .live, participantCount: 7)
        let standings = [
            F.standing(1, me, 545, 13, rarity: ["common": 7, "uncommon": 4, "rare": 1, "epic": 1], me: true),
            F.standing(2, "skykid", 510, 15, rarity: ["common": 10, "uncommon": 3, "rare": 2]),
            F.standing(3, "contrail", 320, 9, rarity: ["common": 5, "uncommon": 3, "rare": 1]),
            F.standing(4, "finalapproach", 185, 7, rarity: ["common": 6, "uncommon": 1]),
            F.standing(5, "heavywatcher", 140, 4, rarity: ["common": 2, "uncommon": 2]),
            F.standing(6, "spotterella", 95, 5, rarity: ["common": 5]),
            F.standing(7, "gearup", 60, 3, rarity: ["common": 3]),
        ]
        let liveDetail = ChallengeDetail(
            challenge: live, standings: standings,
            me: ChallengeMyResult(placement: 1, points: 545, catches: 13),
            winners: [], alreadyIn: nil, newDevice: nil)

        let upcoming = F.summary(
            id: "m-upcoming", name: "Sunday Circuit", creator: me, code: "K7M4QD2X",
            startsAt: now.addingTimeInterval(20 * h), endsAt: now.addingTimeInterval(20 * h + 3 * d),
            preset: "3d", status: .upcoming, participantCount: 3, isCreator: true)
        let upcomingDetail = ChallengeDetail(
            challenge: upcoming,
            standings: [F.standing(1, me, 0, 0, me: true), F.standing(1, "contrail", 0, 0),
                        F.standing(1, "heavywatcher", 0, 0)],
            me: ChallengeMyResult(placement: 1, points: 0, catches: 0),
            winners: [], alreadyIn: nil, newDevice: nil)

        let won = F.summary(
            id: "m-won", name: "Golden Hour", creator: "contrail", code: nil,
            startsAt: now.addingTimeInterval(-9 * d), endsAt: now.addingTimeInterval(-9 * d + h),
            preset: "1h", status: .finished, participantCount: 4, outcome: "decided",
            myResult: ChallengeMyResult(placement: 1, points: 260, catches: 6))
        let wonDetail = ChallengeDetail(
            challenge: won,
            standings: [F.standing(1, me, 260, 6, me: true), F.standing(2, "contrail", 230, 7),
                        F.standing(3, "skykid", 140, 4), F.standing(4, "gearup", 30, 1)],
            me: ChallengeMyResult(placement: 1, points: 260, catches: 6),
            winners: [me], alreadyIn: nil, newDevice: nil)

        let myLog = ChallengeCatchLog(handle: me, catches: [
            .init(aircraft: "Boeing 737-800", rarity: "common", points: 10, caughtAt: now.addingTimeInterval(-20 * h)),
            .init(aircraft: "Airbus A321neo", rarity: "common", points: 10, caughtAt: now.addingTimeInterval(-17 * h)),
            .init(aircraft: "Boeing 777-300ER", rarity: "uncommon", points: 20, caughtAt: now.addingTimeInterval(-11 * h)),
            .init(aircraft: "Boeing 747-8F", rarity: "rare", points: 50, caughtAt: now.addingTimeInterval(-6 * h)),
            .init(aircraft: "Gulfstream G650", rarity: "epic", points: 150, caughtAt: now.addingTimeInterval(-3 * h)),
            .init(aircraft: "Cessna 172", rarity: "uncommon", points: 20, caughtAt: now.addingTimeInterval(-40 * 60)),
        ])

        var s = ChallengeFixtures.emptyState()
        s.config = ChallengesConfig(enabled: true, availability: "public", minBuild: 1, appStoreURL: nil)
        s.open = [live, upcoming]
        s.history = [won]
        s.details = [live.id: liveDetail, upcoming.id: upcomingDetail, won.id: wonDetail]
        s.logs = ["\(live.id)/\(me)": myLog]
        return s
    }

    private func challengesModel(now: Date) async -> ChallengesModel {
        let service = FixtureChallengesService(state: challengesMarketingState(now: now))
        let defaults = UserDefaults(suiteName: "MarketingSnapshotTests-challenges-\(UUID().uuidString)")!
        defaults.set(["m-won"], forKey: ChallengesModel.seenResultsKey)
        let model = ChallengesModel(service: service, currentBuild: 999, now: { now }, defaults: defaults)
        await model.refreshConfig()
        await model.refreshList()
        return model
    }

    /// Glass cards → on-screen capture via the watcher. Renders the live
    /// detail (plain + my catch log expanded) and the hub; the deck uses
    /// whichever reads best at store size (see bin/marketing-collect).
    @Test func renderChallenges() async {
        let now = Date()
        let model = await challengesModel(now: now)
        await model.loadDetail(id: "m-live")
        try? await model.loadLog(id: "m-live", handle: "noah")
        Self.retained.append(model)

        snapshotWindow(
            NavigationStack { ChallengeDetailScreen(id: "m-live", _debugReduceMotion: true) }
                .environment(model),
            name: "mkt_08_challenge_live", settle: 1.0)
        snapshotWindow(
            NavigationStack {
                ChallengeDetailScreen(id: "m-live", _debugReduceMotion: true, _debugExpanded: ["noah"])
            }
            .environment(model),
            name: "mkt_08b_challenge_live_expanded", settle: 1.0)
        snapshotWindow(
            NavigationStack { ChallengesHub(source: "marketing") }.environment(model),
            name: "mkt_09_challenges_hub", settle: 1.0)
    }
}
#endif
