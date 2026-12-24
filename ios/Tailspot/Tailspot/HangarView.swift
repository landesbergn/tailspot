//
//  HangarView.swift
//  Tailspot
//
//  The collection view ("Hangar") — every catch the user has logged.
//  Presented as a sheet from ContentView. Hosts the 3-segment shell
//  (Sets / Catches / Trophies); each segment owns its own body and,
//  where applicable, its own delete state. See `SetsBrowser`
//  (SetsScreen.swift), `HangarRecentView`, `HangarTrophiesView`.
//

import SwiftUI
import SwiftData

struct HangarView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    /// Pulled from the model container injected by TailspotApp. The
    /// @Query auto-updates when new Catches are inserted — so if you
    /// catch a plane, dismiss to the AR view, catch another, then
    /// come back, the grid reflects both without manual refresh.
    @Query(sort: \Catch.caughtAt, order: .reverse) private var catches: [Catch]
    /// Segment selection for the 3-view Hangar shell (Spec § 4.1).
    /// Persisted across launches via @AppStorage so the user lands
    /// on whichever view they were last using.
    @AppStorage("tailspot.hangar.view") private var rawSegment: String = HangarSegment.sets.rawValue

    /// Two-way binding into the @AppStorage-backed raw string —
    /// lets the segmented switcher work in `HangarSegment` units
    /// while we persist the raw value.
    private var segment: Binding<HangarSegment> {
        Binding(
            get: { HangarSegment(rawValue: rawSegment) ?? .sets },
            set: { rawSegment = $0.rawValue }
        )
    }

    /// Shared namespace for zoom transitions inside this stack. Since the
    /// type-set detail views were deleted, nothing calls `matchedZoomSource`,
    /// so the catch-detail destination falls back to a standard push. Kept
    /// so a future source cell can opt back in. See `HangarZoomNamespace.swift`.
    @Namespace private var zoomNamespace

    /// Weekly recap (WeeklyRecap.swift): the week the user closed, and the
    /// week whose banner already sent `weekly_recap_shown`.
    @AppStorage(WeeklyRecapPresentation.dismissedWeekKey) private var dismissedRecapWeek = ""
    @AppStorage(WeeklyRecapPresentation.shownWeekKey) private var shownRecapWeek = ""
    @State private var showingRecap = false
    /// Last week's recap, recomputed off the body path: when the Hangar
    /// opens, when the catch count changes, and when the day rolls over.
    /// (Hashing every catch per body pass is what made the Recent list
    /// stutter on big Hangars.)
    @State private var weeklyRecap: WeeklyRecap?

    /// Tailspot Wrapped (YearWrappedEntry.swift), in season only. Built on a
    /// background context, on the same key as the recap.
    @State private var yearWrapped: YearWrapped?
    @State private var showingWrapped = false
    @AppStorage(YearWrappedSeason.openedKey) private var wrappedOpened = ""
    @AppStorage(YearWrappedSeason.hiddenKey) private var wrappedHidden = ""
    @AppStorage(YearWrappedSeason.shownKey) private var wrappedShown = ""

    /// The number in the top bar's pill: distinct planes (icao24), which
    /// is what the Catches list and its filter sheet count, since a plane
    /// caught twice is one card. It used to be every catch record, so the
    /// pill and the sheet disagreed by the number of repeat catches.
    /// Computed with the recap, off the body path, for the same reason.
    @State private var planeCount: Int?

    /// Whether any of the three lists is scrolling. The pages report into
    /// it; the backfill and the pages' re-derivations wait on it, so their
    /// main-thread work lands between scrolls (HangarDerivedCache.swift).
    @State private var scrollActivity = HangarScrollActivity()

    private var recapTaskID: String {
        "\(catches.count)|\(Streaks.dayKey(for: Date()))"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                customTopBar
                content
            }
                .toolbar(.hidden, for: .navigationBar)
                .background(Brand.Color.bgPrimary)
                .environment(\.hangarZoomNamespace, zoomNamespace)
                .environment(\.hangarScrollActivity, scrollActivity)
                .task {
                    // Collection-wide airframe-fact backfill: resolves
                    // typecode (and other static fields) for catches
                    // written before these fields existed. One metadata
                    // fetch per distinct icao24; idempotent.
                    // Press sizes first (sync, no network): rows a restore
                    // just brought in have none until this runs.
                    CatchBackfill.backfillPressSizes(catches, in: modelContext)
                    #if DEBUG
                    // A bracket repair pushed from the Mac (see the file).
                    DebugFocusHeal.applyIfPresent(catches, in: modelContext)
                    #endif
                    // The lookups run in the background and write NOTHING
                    // as they go. Everything they found lands in one write
                    // once no list is scrolling (or as the Hangar closes):
                    // every write to a catch makes the pages re-derive, and
                    // a write per lookup used to do that mid-scroll, once
                    // per resolved plane.
                    let scroll = scrollActivity
                    await CatchBackfill.backfillAll(catches, in: modelContext) {
                        await scroll.waitForIdle()
                    }
                    // One-time photo-focus recovery: derive the crop focus
                    // from the baked bracket for catches that predate the
                    // focus field (it never replaces a stored focus), so the
                    // Hangar centers the plane instead of center-cropping.
                    // Version-gated, so it scans once (bytes + pixels off
                    // the main actor).
                    await CatchBackfill.backfillPhotoFocus(catches, in: modelContext)
                }
                .navigationDestination(for: HangarRow.self) { row in
                    CatchDetailView(row: row)
                        // Zoom the catch card open from whichever cell
                        // was tapped (Recent grid, a set's tail row, …),
                        // matched by the row's stable icao24 id.
                        .zoomTransition(id: row, in: zoomNamespace)
                }
                // Tapping a set in the Sets segment pushes its detail. This
                // destination MUST live here on the NavigationStack — NOT inside
                // SetsBrowser — because SetsBrowser renders inside the paged
                // TabView below, and SwiftUI does not register a
                // navigationDestination declared inside a TabView page with the
                // enclosing stack, so the set tap silently did nothing. The
                // standalone Profile path keeps its own copy in SetsBrowser.
                .navigationDestination(for: CardSet.self) { set in
                    SetDetailScreen(set: set)
                }
        }
    }

    // MARK: - Custom top bar
    //
    // The system nav bar's toolbar items kept clipping the Lockup and
    // truncating the trailing "N catches" pill (iOS's inline-mode auto
    // layout squeezes both leading + trailing items when they fight
    // for space). The canvas design renders a custom top bar inline,
    // not a system nav bar — so we do the same.

    private var customTopBar: some View {
        HStack(spacing: 8) {
            HangarGlyph(lineWidth: 2, tint: Brand.Color.cyan)
                .frame(width: 22, height: 22)
            Text("TAILSPOT")
                .font(Brand.Font.mono(size: 13, weight: .bold))
                .tracking(2)
                .foregroundStyle(Brand.Color.textPrimary)
            Spacer(minLength: 8)
            if let planeCount, planeCount > 0 {
                Text(CountCopy.phrase(planeCount, singular: "catch", plural: "catches"))
                    .font(Brand.Font.mono(size: 11, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(Brand.Color.cyan)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Brand.Color.cyan.opacity(0.16), in: .capsule)
                    .fixedSize()
            }
            // Visible dismiss for the sheet (HIG: sheets need an explicit
            // way out — swipe-down alone is undiscoverable). The shared
            // 44 pt close, top right like every sheet (ChromeButton.swift);
            // it used to be a 30 pt grey X a tester couldn't see outdoors.
            ChromeButton(.close, accessibilityLabel: "Close hangar") { dismiss() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(Brand.Color.bgPrimary)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Brand.Color.textPrimary.opacity(0.04))
                .frame(height: 1)
        }
    }

    @ViewBuilder
    private var content: some View {
        if catches.isEmpty {
            // Empty state replaces the whole switcher — easier than
            // threading "empty" into each of the three views.
            emptyState
        } else {
            VStack(spacing: 0) {
                topBanner
                HangarSegmentedSwitcher(selection: segment)
                // A paged TabView keeps every segment alive (no @Query re-run
                // or List rebuild on switch — that was the original lag) AND
                // hands the cross-segment transition to UIKit's page view,
                // which stays smooth even with the List-backed Trophies page.
                // The earlier keep-alive ZStack cross-faded two stacked
                // UICollectionView Lists, which is what still felt janky.
                // The segment buttons drive `selection`; horizontal swipe
                // between pages comes free. Page dots hidden.
                TabView(selection: segment) {
                    SetsBrowser(isActive: segment.wrappedValue == .sets)
                        .tag(HangarSegment.sets)
                    HangarRecentView(isActive: segment.wrappedValue == .recent)
                        .tag(HangarSegment.recent)
                    HangarTrophiesView(isActive: segment.wrappedValue == .trophies)
                        .tag(HangarSegment.trophies)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                // The page view stops at the bottom safe area by default,
                // which cut each segment's list off flat above the home
                // indicator. Run the pages to the screen edge; each page's
                // scroll view still insets its content for the indicator.
                .ignoresSafeArea(.container, edges: .bottom)
                // With the safe area ignored, give every page's scroll
                // content room to clear the home indicator at the end.
                .contentMargins(.bottom, 24, for: .scrollContent)
            }
            .background(Brand.Color.bgPrimary)
            .task(id: recapTaskID) {
                planeCount = Set(catches.map(\.icao24)).count
                // Before the recap, or its banner would show (and count as
                // shown) for the moment Wrapped takes to load.
                await loadWrapped()
                guard !Task.isCancelled else { return }
                weeklyRecap = WeeklyRecap.lastWeek(catches: catches)
            }
            // On the stable container, not the banner: the banner can vanish
            // (week rolls over) while the recap or its share sheet is up.
            .sheet(isPresented: $showingRecap) {
                if let weeklyRecap { WeeklyRecapScreen(recap: weeklyRecap) }
            }
            .fullScreenCover(isPresented: $showingWrapped) {
                if let yearWrapped {
                    YearWrappedView(wrapped: yearWrapped, via: "hangar") { showingWrapped = false }
                }
            }
        }
    }

    // MARK: - Tailspot Wrapped

    /// Skipped once the tile is hidden, and never while the story is open:
    /// replacing its numbers mid-page would restart it.
    private func loadWrapped() async {
        guard !showingWrapped else { return }
        guard let year = YearWrappedSeason.year(), wrappedHidden != String(year) else {
            yearWrapped = nil
            return
        }
        let built = await YearWrapped.load(year: year, in: modelContext.container)
        guard !Task.isCancelled, !showingWrapped else { return }
        withAnimation(.snappy) { yearWrapped = built }
    }

    /// Wrapped's tile is large, and alone, until it has been opened. After
    /// that a smaller one stays all season and the weekly recap's banner
    /// takes its turn below it.
    @ViewBuilder
    private var topBanner: some View {
        if let yearWrapped, wrappedHidden != String(yearWrapped.year) {
            let year = String(yearWrapped.year), seen = wrappedOpened == year
            YearWrappedTile(
                year: yearWrapped.year,
                large: !seen,
                onOpen: {
                    YearWrappedTelemetry.opened(yearWrapped, via: "hangar")
                    showingWrapped = true
                },
                onHide: {
                    YearWrappedTelemetry.dismissed(yearWrapped)
                    withAnimation(.snappy) { wrappedHidden = year }
                }
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .transition(.opacity.combined(with: .move(edge: .top)))
            .onAppear {
                guard wrappedShown != year else { return }
                wrappedShown = year
                YearWrappedTelemetry.shown(yearWrapped)
            }
            if seen { recapBanner }
        } else {
            recapBanner
        }
    }

    // MARK: - Weekly recap

    /// Last week's recap, above the switcher so it shows on every segment.
    /// Present all week until closed; a new week brings the next one back.
    @ViewBuilder
    private var recapBanner: some View {
        if let recap = weeklyRecap,
           WeeklyRecapPresentation.shouldShow(weekStartKey: recap.weekStartKey,
                                              dismissedWeek: dismissedRecapWeek) {
            WeeklyRecapBanner(
                recap: recap,
                onOpen: {
                    WeeklyRecapTelemetry.fire(WeeklyRecapTelemetry.openedEvent, recap)
                    showingRecap = true
                },
                onDismiss: {
                    WeeklyRecapTelemetry.fire(WeeklyRecapTelemetry.dismissedEvent, recap)
                    withAnimation(.snappy) { dismissedRecapWeek = recap.weekStartKey }
                }
            )
            .transition(.opacity.combined(with: .move(edge: .top)))
            .onAppear {
                guard shownRecapWeek != recap.weekStartKey else { return }
                shownRecapWeek = recap.weekStartKey
                WeeklyRecapTelemetry.fire(WeeklyRecapTelemetry.shownEvent, recap)
            }
        }
    }

    // MARK: - Empty state

    /// The first-launch empty state — explains the catch loop and
    /// previews the sets the user has to fill. Matches the design
    /// canvas's "Go outside." treatment.
    ///
    /// Most people who never catch a plane only ever see THIS collection
    /// screen, so the preview must be the same families the Sets tab
    /// shows after the first catch (`CardSets.families`), counted the
    /// same way ("0 of N variants").
    private var emptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                heroBlock
                setsPreview
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
        }
        .background(Brand.Color.bgPrimary)
    }

    private var heroBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                Circle().fill(Brand.Color.cyan.opacity(0.12))
                Image(systemName: "binoculars")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(Brand.Color.cyan)
            }
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)
            Text("Go outside.")
                .brandDisplayFont()
                .foregroundStyle(Brand.Color.textPrimary)
            Text("Tailspot needs a clear view of the sky. Point your phone up, aim at a plane, then tap to catch it.")
                .font(Brand.Font.body)
                .foregroundStyle(Brand.Color.textSecondary)
            Button {
                // Hangar is sheet-presented from ContentView, so
                // dismissing it lands the user back in the AR view.
                dismiss()
            } label: {
                Text("Open AR view")
                    // .subheadline == 15 pt at the default setting, but
                    // scales with Dynamic Type (a bare size: 15 doesn't).
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Brand.Color.bgPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Brand.Color.cyan, in: .rect(cornerRadius: Brand.Radius.row))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    private var setsPreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SETS TO COLLECT")
                .font(Brand.Font.mono(size: 10, weight: .semibold, relativeTo: .caption2))
                .tracking(1.2)
                .foregroundStyle(Brand.Color.textTertiary)
            VStack(spacing: 8) {
                ForEach(Self.previewFamilies) { set in
                    // The same card the Sets tab shows, at 0 caught, so a
                    // first-timer's preview matches what they get after one
                    // catch. No chevron: these rows aren't tappable.
                    SetCompletionCard(
                        set: set,
                        progress: (caught: 0, total: set.entries.count),
                        showsChevron: false
                    )
                    // Re-group as one element with the shorter preview
                    // label; the card's own "0 percent complete" adds
                    // nothing before the first catch.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(set.title), 0 of \(set.entries.count) variants")
                }
            }
        }
    }

    /// Ids of the families the empty state previews: three airliner
    /// families a first-timer is most likely to see overhead, plus
    /// helicopters for the low-and-slow crowd.
    nonisolated static let previewFamilyIDs = ["fam-737", "fam-a320", "fam-787", "fam-heli"]

    /// The previewed families, resolved from the live `CardSets.families`
    /// catalog in `previewFamilyIDs` order. `compactMap` silently skips an
    /// id that no longer exists, so FamilySetsTests pins all four.
    /// `nonisolated` because it only reads the Sendable catalog — it
    /// doesn't need the MainActor that the rest of this View runs on.
    nonisolated static var previewFamilies: [CardSet] {
        previewFamilyIDs.compactMap { id in CardSets.families.first { $0.id == id } }
    }
}

// All three Hangar segment views live in their own files:
//   - SetsBrowser        → SetsScreen.swift
//   - HangarRecentView   → HangarRecentView.swift
//   - HangarTrophiesView → HangarTrophiesView.swift

#Preview {
    HangarView()
        .modelContainer(for: Catch.self, inMemory: true)
}
