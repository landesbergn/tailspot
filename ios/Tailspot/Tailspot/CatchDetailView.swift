//
//  CatchDetailView.swift
//  Tailspot
//
//  Tail detail — Direction B, "the settled reveal" (Noah's pick,
//  2026-07-05): the reveal card AT REST is the whole story. One
//  `SettledCatchCard` (photo hero, settled split-flap name, tier line,
//  ALT/SPD + ROUTE, score ledger) + one quiet fine-print block
//  (REG/ICAO/TYPE + caught date · place) + optional Planespotters
//  attribution. The old EARNED / ROUTE / FIRST CAUGHT / AIRFRAME box
//  stack is gone — each fact appears exactly once.
//
//  Photo slot: the user's catch JPEG when present; otherwise we fetch a
//  Planespotters thumbnail by icao24 on appear and rebuild the CardPlane
//  with that URL; if that also misses, the card paints its placeholder.
//
//  The card turns over (2026-10-25): `FlipCard` holds the settled card on
//  the front and `CatchCardBack` (closeup photo + type info) on the back.
//  Planespotters is fetched on appear for EVERY catch now, because the
//  back's closeup wants the exact airframe even when the front shows the
//  user's own photo. The Wikipedia summary waits for the first turn-over.
//
//  The card shows `row.mostRecent`, the same catch the tapped Hangar cell
//  shows (2026-11-05). It used to show `row.firstCatch`, so tapping a
//  re-caught airframe (Southwest flies one 737 under many flight numbers)
//  opened a different catch: another callsign, date, route and photo.
//

import SwiftUI
import SwiftData
import os

struct CatchDetailView: View {
    let row: HangarRow
    /// True when this detail is the root of a sheet (MapScreen's pin
    /// detail) rather than a push. A back chevron inside a modal reads
    /// as push navigation, so the chrome pill renders an X instead —
    /// same dismiss, honest affordance.
    var presentedModally: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.modelContext) private var modelContext

    @State private var showDeleteConfirm = false
    @State private var showShareSheet = false
    /// Photos-style zoom transition for the user's own catch photo: the
    /// card hero feeds it (HeroZoomSource inside SettledCatchCard), the
    /// overlay at this screen's root renders the morph + open viewer.
    @State private var heroZoom = HeroZoomModel()

    /// Planespotters lookup, only consulted when the catch has no
    /// user-captured photo of its own. nil = not loaded yet OR none
    /// available; we don't need to distinguish for the card (it falls
    /// through to its placeholder either way), but we DO need the
    /// distinction for the attribution chip — hence `didFetchPhoto`.
    @State private var planespottersPhoto: PlanePhoto? = nil
    @State private var didFetchPhoto = false
    /// True once the Planespotters lookup has ANSWERED (hit or miss) — the
    /// back's closeup shows `.loading` until then.
    @State private var planespottersResolved = false

    // MARK: Card back (2026-10-25)

    /// Which face of the card is up. FlipCard also toggles it on a swipe,
    /// so side effects hang off `onChange(of: isFlipped)`, not the buttons.
    @State private var isFlipped = false
    /// A turn to the back made before the Planespotters lookup answered;
    /// reported once the closeup resolves (`CardTurnAnalytics.sendsImmediately`).
    @State private var pendingTurnReport = false
    /// Bundled type facts + "you and this type", computed once on appear
    /// (after the backfill, which can fill a missing typecode) rather than
    /// in `body` — TypeHistory walks the whole Hangar.
    @State private var typeInfo: TypeInfo? = nil
    @State private var typeHistory: TypeHistory? = nil
    /// The live Wikipedia summary, fetched on the first turn-over.
    @State private var summary: WikipediaSummary? = nil
    @State private var summaryLoading = false
    @State private var didRequestSummary = false

    /// Whole-Hangar query, only consulted by `wasFirstOfType` (the ledger's
    /// FIRST OF TYPE line needs to know whether any catch of this typecode
    /// predates this one).
    @Query private var allCatches: [Catch]

    /// The catch the card renders. Internal for CatchDetailViewTests.
    var shown: Catch { row.mostRecent }
    private var rarity: Rarity { row.rarity }
    private var type: AircraftType { row.aircraftType }
    private var hasCatchPhoto: Bool { shown.photoFilename != nil }

    /// The scroll column's insets. The top one clears the floating chrome
    /// bar (see the comment at its use). Internal for `CardFillLayoutTests`.
    static let columnTopInset: CGFloat = 8 + ChromeMetrics.disc + 16
    static let columnBottomInset: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
        ZStack(alignment: .top) {
            Brand.Color.bgPrimary.ignoresSafeArea()

            ScrollView {
                // The card fills the screen (2026-11-22): the column is
                // offered the height between its top and bottom insets, and
                // the card's photo is the one part that takes spare height
                // (`SettledCatchCard.fillsHeight`). A card too tall for that
                // takes height back from the photo, down to a floor, so the
                // turn-over row stays on screen; one still too tall at the
                // floor (an SE) scrolls, as it always did. The attribution line, when shown, comes out of
                // the photo's share because the offer covers the column.
                ProposedHeightLayout(height: max(0, geo.size.height
                                                    - Self.columnTopInset - Self.columnBottomInset)) {
                VStack(spacing: 14) {
                    // Direction B (2026-07-05): the reveal card at rest IS
                    // the detail screen — one card design across the app.
                    let cardWidth = min(geo.size.width - 36, 420)
                    FlipCard(isFlipped: $isFlipped) {
                        SettledCatchCard(
                            plane: detailPlane,
                            isFirstOfType: wasFirstOfType,
                            width: cardWidth,
                            // User catch photo → the full-res zoom viewer.
                            // Planespotters hero → its photo page (TOS: the
                            // thumbnail itself must link there; licensing review
                            // 2026-07-11 — the tappable caption below stays as
                            // the visible credit). Placeholder → inert.
                            onPhotoTap: heroTapAction,
                            photoTapAccessibilityLabel: hasCatchPhoto
                                ? "View photo full screen"
                                : "View photo on Planespotters.net",
                            heroZoom: hasCatchPhoto ? heroZoom : nil,
                            caughtAt: shown.caughtAt,
                            fillsHeight: true
                        )
                    } back: {
                        CatchCardBack(model: backModel, width: cardWidth,
                                      onOpenURL: { openURL($0) })
                    }
                    .frame(maxWidth: .infinity)
                    if let photo = planespottersPhoto, !hasCatchPhoto {
                        attribution(photo)
                    }
                }
                }
                .padding(.horizontal, 18)
                // Clears the floating chrome bar (8 pt top inset + 44 pt
                // ChromeButton) with a 16 pt breath. The discs grew from 36 pt in
                // the 2026-10-30 back-controls pass; left at 56 the card's
                // outline nearly touched them (Noah's device pass).
                .padding(.top, Self.columnTopInset)
                .padding(.bottom, Self.columnBottomInset)
            }

            chromeBar
                .padding(.top, 8)

            // Morph layer: empty while idle; renders the photo growing out
            // of (and back into) the card, then the open viewer. Sits above
            // the chrome so the open photo owns the whole screen.
            HeroZoomOverlay(model: heroZoom)
        }
        }
        .toolbar(.hidden, for: .navigationBar)
        .swipeBackEnabled()
        .onAppear {
            heroZoom.onCommit = { method in
                Analytics.capture("catch_photo_viewer_opened",
                                  ["source": .string("detail"), "method": .string(method)])
            }
        }
        .sheet(isPresented: $showShareSheet) {
            CatchShareSheet(plane: detailPlane,
                            shareText: shareText,
                            shareMessage: shareMessage,
                            hasCatchPhoto: hasCatchPhoto,
                            source: .detail)
        }
        .alert(deleteTitle, isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) { performDelete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
        // Preserves swipe-from-left-edge to pop. The floating chevron
        // pill is the explicit back affordance; the swipe is the
        // implicit one. `.navigationBarBackButtonHidden(true)` would
        // disable the interactive pop gesture in addition to hiding
        // the (already hidden) back button.
        .task {
            // Type facts before AND after the backfill: the first pass
            // fills the back straight away, the second catches a typecode
            // the backfill just recovered.
            computeTypeFacts()
            // Only when the backfill filled a field the type facts read.
            let factsKey = { [shown.typecode, shown.manufacturer, shown.model, shown.operatorName] }
            let before = factsKey()
            await backfillIfNeeded()
            if factsKey() != before { computeTypeFacts() }
            if isFlipped { fetchSummaryIfNeeded() }
            // Fetched for every catch: the front hero only uses it when
            // there's no catch photo (`detailPlane`), but the back's
            // closeup always wants the exact airframe.
            guard !didFetchPhoto else { return }
            didFetchPhoto = true
            let fetched = await PlanespottersClient.shared.photo(for: shown.icao24)
            withAnimation(.easeInOut(duration: 0.25)) {
                planespottersPhoto = fetched
                planespottersResolved = true
            }
        }
        .onChange(of: isFlipped) { _, flipped in
            if pendingTurnReport { sendTurnReport(flipped: true) }
            if CardTurnAnalytics.sendsImmediately(flipped: flipped, closeup: backModel.closeup) {
                sendTurnReport(flipped: flipped)
            } else {
                pendingTurnReport = true
            }
            if flipped { fetchSummaryIfNeeded() }
        }
        .onChange(of: backModel.closeup) { _, closeup in
            if pendingTurnReport, closeup != .loading { sendTurnReport(flipped: true) }
        }
    }

    // MARK: - Card back

    /// What the back renders. Cheap: everything heavy is cached in @State.
    private var backModel: CardBackModel {
        CardBackModel(
            modelName: detailPlane.model ?? "Unknown aircraft",
            registration: shown.registration,
            rarity: rarity,
            closeup: .resolve(planespotters: planespottersPhoto,
                              lookupDone: planespottersResolved,
                              typePhoto: typeInfo?.photo),
            typeInfo: typeInfo,
            history: typeHistory,
            summary: summary,
            summaryLoading: summaryLoading,
            notable: shown.notableInfo
        )
    }

    private func sendTurnReport(flipped: Bool) {
        pendingTurnReport = false
        CardTurnAnalytics.capture(source: .detail, flipped: flipped,
                                  closeup: backModel.closeup,
                                  hasTypeInfo: typeInfo != nil,
                                  // The card stands for every catch of this
                                  // airframe in the group; its own one first.
                                  rows: [shown] + row.allCatches.filter { $0 !== shown },
                                  icao24: shown.icao24)
    }

    private func computeTypeFacts() {
        typeInfo = TypeInfoStore.info(for: shown)
        typeHistory = TypeHistory.compute(for: shown, in: allCatches)
    }

    /// One Wikipedia request per screen visit, on the first turn-over.
    private func fetchSummaryIfNeeded() {
        guard !didRequestSummary, let title = typeInfo?.wikipediaTitle else { return }
        didRequestSummary = true
        summaryLoading = true
        Task {
            let fetched = await WikipediaSummaryClient.shared.summary(forTitle: title)
            withAnimation(.easeInOut(duration: 0.25)) {
                summary = fetched
                summaryLoading = false
            }
        }
    }

    // MARK: - Card model

    /// `CardPlane` for the settled card. Route display codes prefer IATA
    /// (`Catch.displayOrigin`/`displayDest`). Photo slot: catch JPEG →
    /// Planespotters thumbnail (once loaded) → the card's placeholder.
    private var detailPlane: CardPlane {
        let canonical = AircraftNaming.canonical(
            typecode: shown.typecode,
            manufacturer: shown.manufacturer,
            model: shown.model
        )
        let photoURL = hasCatchPhoto
            ? shown.photoFilename.flatMap { CatchPhotoStore.url(forFilename: $0) }
            : planespottersPhoto?.thumbnailLargeURL
        return CardPlane(
            callsign: Callsign.cardIdentifier(callsign: shown.callsign,
                                              registration: shown.registration),
            model: canonical.displayName ?? shown.model,
            carrier: Airlines.operatorLabel(operatorName: shown.operatorName,
                                            callsign: shown.callsign),
            rarity: rarity,
            type: type,
            altText: CardPlane.altText(fromMeters: shown.altitudeMeters),
            speedText: CardPlane.speedText(fromMps: shown.velocityMps),
            distText: CardPlane.distText(fromMeters: shown.slantDistanceMeters),
            photoURL: photoURL,
            photoFocus: hasCatchPhoto ? shown.photoFocus : nil,
            originIcao: shown.displayOrigin,
            destIcao: shown.displayDest,
            originName: shown.originName,
            destName: shown.destName,
            isFirstOfType: wasFirstOfType,
            // The points come from the server once it has answered
            // (ServerScore.swift): its guess verdict, press size and total.
            guessKind: shown.creditedGuessKind,
            guessBonusPoints: shown.creditedGuessBonus,
            pressSize: shown.scoredPressSize,
            notable: shown.notableInfo,
            icao24: shown.icao24,
            serverPoints: shown.syncedServerPoints,
            caughtAt: shown.caughtAt,
            multiCatchConfirmed: shown.multiCatchConfirmed,
            registration: shown.registration,
            placeName: shown.placeName
        )
    }

    /// The Planespotters photo-page URL when — and only when — the card
    /// hero is a Planespotters image (no user catch photo). nil keeps the
    /// hero inert (user photo or placeholder).
    private var heroPhotoLink: URL? {
        hasCatchPhoto ? nil : planespottersPhoto?.link
    }

    /// Full-res file URL of the user's own catch photo, when there is one —
    /// the tap-to-zoom subject.
    private var catchPhotoURL: URL? {
        hasCatchPhoto ? shown.photoFilename.flatMap { CatchPhotoStore.url(forFilename: $0) } : nil
    }

    /// What tapping the hero does: user catch photo → play the zoom morph
    /// (same transition the pinch drives); Planespotters hero → its photo
    /// page; placeholder → nothing (nil).
    private var heroTapAction: (() -> Void)? {
        if let url = catchPhotoURL {
            let focus = shown.photoFocus
            return { heroZoom.openByTap(url: url, focus: focus) }
        }
        return heroPhotoLink.map { url in { openURL(url) } }
    }

    /// Historical first-of-type: no catch of this typecode predates the
    /// shown catch. Mirrors the +50% the backend awarded at catch time
    /// (re-derived, like `resolvedRarity` — no stored flag needed).
    /// The server's flag wins once it has answered (ServerScore.swift).
    private var wasFirstOfType: Bool {
        if shown.hasServerScore, let server = shown.serverFirstOfType { return server }
        guard let tc = shown.typecode else { return false }
        return !allCatches.contains { $0.typecode == tc && $0.caughtAt < shown.caughtAt }
    }

    // MARK: - Floating chrome pills

    /// Back (left, when pushed from the Hangar) or close (far right, when
    /// presented as a sheet from the Map) + trash + share — 44 pt glass
    /// `ChromeButton`s, the shared exit rule (ChromeButton.swift). System nav
    /// bar is hidden so they own the top of the view.
    private var chromeBar: some View {
        HStack(spacing: 8) {
            if !presentedModally {
                ChromeButton(.back) { dismiss() }
            }
            Spacer()
            ChromeButton(systemName: "trash", tint: Brand.Color.alertWarning,
                         accessibilityLabel: "Delete catch") {
                showDeleteConfirm = true
            }
            // Share opens CatchShareSheet (swipeable shapes + destinations).
            // This tap is the top of the share funnel; the sheet reports the
            // rest (CatchShareAnalytics).
            ChromeButton(systemName: "square.and.arrow.up", accessibilityLabel: "Share catch") {
                CatchShareAnalytics(plane: detailPlane, hasCatchPhoto: hasCatchPhoto, source: .detail)
                    .sheetOpened()
                showShareSheet = true
            }
            if presentedModally {
                ChromeButton(.close) { dismiss() }
            }
        }
        .padding(.horizontal, 16)
    }

    /// Share copy, built by `CatchShare` so the reveal's Share says the same.
    /// The model is the card's (canonical) name, as on the reveal, so the
    /// words match the card in the image.
    private var shareText: String {
        CatchShare.shareText(for: detailPlane)
    }

    private var shareMessage: String { CatchShare.shareMessage(shareText: shareText) }

    // MARK: - Attribution

    /// Planespotters TOS: any UI that displays one of their photos must
    /// credit the photographer and link the photo page — and the photo
    /// THUMBNAIL itself must carry that link (licensing review 2026-07-11;
    /// wired via `SettledCatchCard.onPhotoTap` above). This caption stays
    /// as the visible "© photographer" credit, also tappable. Hidden when
    /// we're not actually showing a Planespotters image (catch photo or
    /// nothing-found).
    private func attribution(_ photo: PlanePhoto) -> some View {
        // 11 pt secondary (not 10 pt tertiary): this is an interactive
        // credit link the TOS requires people to be able to find and tap —
        // it has to clear the HIG text floor and read as tappable. The
        // inset grows the one-line label to a ≥44 pt hit target.
        Button {
            openURL(photo.link)
        } label: {
            Text("© \(photo.photographer) · planespotters.net")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(Brand.Color.textSecondary)
                .contentShape(Rectangle().inset(by: -15))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 4)
    }

    // MARK: - Delete

    private var deleteTitle: String {
        let cs = Callsign.cardIdentifier(callsign: shown.callsign, registration: shown.registration)
            ?? shown.icao24.uppercased()
        return "Delete catch of \(cs)?"
    }

    /// Deletes only the catch on screen. Earlier catches of the same
    /// airframe stay in the Hangar (see CatchDeletion).
    private func performDelete() {
        // CatchDeletion also fires `catch_deleted`, for both delete buttons.
        CatchDeletion.delete(shown, in: modelContext)
        dismiss()
    }

    // MARK: - Backfill

    /// One-time recovery of airframe-static facts for rows written
    /// before these fields existed. AMENDS the "read-only snapshot"
    /// rule deliberately (spec 2026-06-06 § E): fill-only-if-nil, so
    /// recorded values are never overwritten, and moment-data
    /// (alt/speed) is never touched. operatorName is the documented
    /// exception — what we recover is the CURRENT operator, not
    /// as-flown; better than a permanent blank for pre-field rows.
    /// Persisted on success, so each row backfills at most once;
    /// offline/failed fetches leave nil and retry on the next open.
    private func backfillIfNeeded() async {
        var dirty = false

        if CatchBackfill.needsMetadata(shown) {
            if let meta = (try? await CatchBackfill.client.aircraftMetadata(icao24: shown.icao24)) ?? nil {
                if CatchBackfill.applyMetadata(meta, to: row.allCatches) { dirty = true }
            }
            // FAA fallback: if OpenSky gave nothing (typecode + model still
            // nil), try the bundled FAA snapshot for US-registered aircraft.
            if shown.typecode == nil && shown.model == nil {
                if CatchBackfill.applyFAAFallback(to: row.allCatches, icao24: shown.icao24) { dirty = true }
            }
        }

        // Place + country are both properties of the observer location, so
        // one geocode fills whichever is still nil (fill-if-nil; never
        // overwrites a recorded value).
        if (shown.placeName == nil || shown.country == nil),
           shown.observerLat != 0 || shown.observerLon != 0 {
            let (place, country) = await ReverseGeocode.placeAndCountry(
                lat: shown.observerLat, lon: shown.observerLon
            )
            if shown.placeName == nil, let place { shown.placeName = place; dirty = true }
            if shown.country == nil, let country { shown.country = country; dirty = true }
        }

        if dirty { try? modelContext.save() }
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
