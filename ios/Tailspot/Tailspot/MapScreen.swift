//
//  MapScreen.swift
//  Tailspot
//
//  Geographic map of every catch's observer location, with one
//  rarity-tinted dot per Catch. Catches at one spot are one numbered
//  bubble (MapSpot), and nearby spots merge into one too (MapKit's own
//  clustering, see ClusteredMapView); tapping a bubble zooms in, or
//  lists its catches when zooming can't separate them. Tapping a dot
//  opens its CatchDetailView.
//
//  Pins are plain values read off the main thread (MapPin): a Hangar
//  of thousands was watchdog-killed here when the map drew one SwiftUI
//  view per catch.
//
//  The map auto-fits to the bounding box of all catches on first
//  load. Subsequent pans and zooms by the user are preserved.
//

import SwiftUI
import SwiftData

struct MapScreen: View {
    @Environment(\.modelContext) private var modelContext
    /// Every catch as a plain value; nil until the first load finishes.
    @State private var pins: [MapPin]?
    /// The pins the filter lets through, and their summary. Recomputed
    /// only when the pins or the filter change, never per body pass.
    @State private var visible: [MapPin] = []
    @State private var spots: [MapSpot] = []
    @State private var summary = MapSummary(sightings: 0, catches: 0, oldest: nil, newest: nil)
    /// Bumped to ask the map to fit the visible pins.
    @State private var fitRequest = 0
    @State private var selection: MapSelection?

    /// Filter pinned to a rarity range (`nil` = all). Lets the user
    /// flip to "show only rare+" — useful at high catch volumes.
    @State private var minRarityFilter: Rarity? = nil

    var body: some View {
        ZStack {
            ClusteredMapView(
                spots: spots,
                fitRequest: fitRequest,
                onSelect: { selection = $0 }
            )
            // Runs behind the navigation bar and home indicator.
            .ignoresSafeArea()
            // Every pin sits where the USER stood for that catch, so the map
            // is effectively a home/work heat map. PostHog redacts by painting
            // the masked view's rect over the flat screenshot, and this map
            // fills the screen, so the filter strip and summary panel drawn on
            // top record black too: this screen replays as one black rect.
            // Accepted trade-off. Masking only the pins would still show a
            // black square at each spot. Only this screen is affected, unlike
            // a full-window mask (the camera-view all-black-replay bug).
            .locationReplayMask()

            VStack {
                filterStrip
                Spacer()
                summaryPanel
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 24)
        }
        .navigationTitle("Map")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    fitRequest += 1
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel("Fit map to catches")
            }
        }
        .task { await reload() }
        .onChange(of: minRarityFilter) { applyFilter() }
        .sheet(item: $selection, onDismiss: { Task { await reload() } }) { selected in
            NavigationStack {
                switch selected {
                case .single(let id):
                    // presentedModally: this is a sheet, so the detail's chrome
                    // shows a close (X) affordance instead of the push-style
                    // back chevron.
                    MapCatchDetail(id: id, presentedModally: true)
                case .stack(let ids):
                    MapStackList(
                        pins: (pins ?? []).filter { ids.contains($0.id) },
                        onDetailClosed: { Task { await reload() } }
                    )
                }
            }
        }
    }

    // MARK: - Pins

    private func reload() async {
        let loaded = await MapPin.load(in: modelContext.container)
        let isFirstLoad = pins == nil
        pins = loaded
        applyFilter()
        if isFirstLoad { fitRequest += 1 }
    }

    private func applyFilter() {
        visible = MapPin.filtered(pins ?? [], minimum: minRarityFilter)
        spots = MapSpot.spots(from: visible)
        summary = MapSummary(visible)
    }

    // MARK: - Filter strip

    // Keep every direct-access chip visible when the row fits. Compact widths
    // and large Dynamic Type fall back to one menu instead of silently hiding
    // filters past the clipped edge of an indicator-less horizontal scroller.
    private var filterStrip: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                filterChip(
                    label: "ALL",
                    accessibilityLabel: "All aircraft",
                    tint: Brand.Color.textPrimary,
                    active: minRarityFilter == nil
                ) {
                    minRarityFilter = nil
                }
                ForEach(Rarity.allCases, id: \.self) { rarity in
                    filterChip(
                        label: rarity == .legendary ? "LEGEND" : rarity.label,
                        accessibilityLabel: rarity.label,
                        tint: rarity.tint,
                        active: minRarityFilter == rarity
                    ) {
                        minRarityFilter = minRarityFilter == rarity ? nil : rarity
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .fixedSize(horizontal: true, vertical: false)
            .background(.thinMaterial, in: .capsule)

            filterMenu
        }
    }

    private func filterChip(
        label: String,
        accessibilityLabel: String,
        tint: Color,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                // 11 pt is the HIG text floor; these are interactive labels,
                // not decorative eyebrows.
                .font(Brand.Font.mono(size: 11, weight: .bold, relativeTo: .caption2))
                .tracking(0.8)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(active ? .black.opacity(0.85) : tint)
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .background(active ? tint : .clear, in: .capsule)
                // The visible capsule stays slim; the frame is the hit area.
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var filterMenu: some View {
        Menu {
            Button {
                minRarityFilter = nil
            } label: {
                filterMenuLabel("All aircraft", selected: minRarityFilter == nil)
            }
            ForEach(Rarity.allCases, id: \.self) { rarity in
                Button {
                    minRarityFilter = rarity
                } label: {
                    filterMenuLabel(rarity.label, selected: minRarityFilter == rarity)
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text("RARITY")
                    .foregroundStyle(Brand.Color.textSecondary)
                Spacer(minLength: 8)
                Text(minRarityFilter?.label ?? "ALL")
                    .foregroundStyle(minRarityFilter?.tint ?? Brand.Color.textPrimary)
                Image(systemName: "chevron.up.chevron.down")
                    .foregroundStyle(Brand.Color.textSecondary)
                    .accessibilityHidden(true)
            }
            .font(Brand.Font.mono(size: 11, weight: .bold, relativeTo: .caption2))
            .tracking(0.8)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(.thinMaterial, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Rarity filter")
        .accessibilityValue(minRarityFilter?.label ?? "All aircraft")
    }

    @ViewBuilder
    private func filterMenuLabel(_ label: String, selected: Bool) -> some View {
        if selected {
            Label(label, systemImage: "checkmark")
        } else {
            Text(label)
        }
    }

    // MARK: - Summary panel

    /// "9 catches" over "12 sightings over 412 days". A catch is one plane
    /// on one day (`Streaks.catchCount`); the pins are one per catch record,
    /// the "sightings".
    /// A filter that matches nothing gets one plain line.
    private var summaryPanel: some View {
        VStack(alignment: .leading, spacing: 2) {
            if visible.isEmpty {
                Text(emptyLine)
                    .font(Brand.Font.body)
                    .foregroundStyle(Brand.Color.textSecondary)
            } else {
                Text(CountCopy.phrase(summary.catches, singular: "catch", plural: "catches"))
                    .font(Brand.Font.cardTitle)
                    .foregroundStyle(Brand.Color.textPrimary)
                Text(Self.summaryDetail(sightings: summary.sightings, catches: summary.catches,
                                        span: dateSpanText))
                    .font(Brand.Font.caption)
                    .foregroundStyle(Brand.Color.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.thinMaterial, in: .rect(cornerRadius: Brand.Radius.card))
        .accessibilityElement(children: .combine)
    }

    private var emptyLine: String {
        guard let pins else { return "Loading catches" }
        return pins.isEmpty ? "No catches yet" : "No catches match this filter"
    }

    /// "12 sightings over 412 days" / "12 sightings today"; when no plane
    /// was seen twice in a day the sighting count would repeat the headline, so the
    /// line is just the span ("Over 412 days" / "Today").
    static func summaryDetail(sightings: Int, catches: Int, span: String) -> String {
        guard sightings != catches else { return span.prefix(1).uppercased() + span.dropFirst() }
        return CountCopy.phrase(sightings, singular: "sighting") + " " + span
    }

    /// "over 412 days", or "today" when every catch shown is from one day.
    private var dateSpanText: String {
        guard let oldest = summary.oldest, let newest = summary.newest else { return "today" }
        let days = Calendar.current.dateComponents([.day], from: oldest, to: newest).day ?? 0
        if days <= 0 { return "today" }
        return "over \(CountCopy.phrase(days + 1, singular: "day"))"
    }
}

// MARK: - Sheets

/// The full detail for one catch, fetched by id when the sheet or row opens.
private struct MapCatchDetail: View {
    let id: PersistentIdentifier
    var presentedModally = false

    @Environment(\.modelContext) private var modelContext
    @State private var item: Catch?

    var body: some View {
        Group {
            if let c = item {
                CatchDetailView(row: HangarRow(
                    icao24: c.icao24,
                    mostRecent: c,
                    count: 1,
                    allCatches: [c]
                ), presentedModally: presentedModally)
            } else {
                Color.clear
            }
        }
        .onAppear {
            let wanted = id
            let descriptor = FetchDescriptor<Catch>(predicate: #Predicate { $0.persistentModelID == wanted })
            item = try? modelContext.fetch(descriptor).first
        }
    }
}

/// The catches behind a cluster that zooming can't pull apart, newest first.
private struct MapStackList: View {
    let pins: [MapPin]
    let onDetailClosed: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(pins) { pin in
            NavigationLink {
                MapCatchDetail(id: pin.id)
                    .onDisappear(perform: onDetailClosed)
            } label: {
                HStack(spacing: 12) {
                    Circle()
                        .fill(pin.rarity.tint)
                        .frame(width: 12, height: 12)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pin.title)
                            .font(Brand.Font.body)
                            .foregroundStyle(Brand.Color.textPrimary)
                        Text(pin.caughtAt.formatted(date: .abbreviated, time: .shortened))
                            .font(Brand.Font.caption)
                            .foregroundStyle(Brand.Color.textSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(pin.rarity.label)
            }
        }
        .navigationTitle("Catches here")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .close) { dismiss() }
            }
        }
    }
}

#Preview {
    NavigationStack { MapScreen() }
        .modelContainer(for: Catch.self, inMemory: true)
}
