//
//  MapScreen.swift
//  Tailspot
//
//  Geographic map of every catch's observer location, with one
//  rarity-tinted pin per Catch. Uses the MapKit / SwiftUI iOS 17+
//  `Map` API. Pins are colored by the catch's rarity; tapping a
//  pin opens its CatchDetailView.
//
//  The map auto-fits to the bounding box of all catches on first
//  render. Subsequent layout pans/zooms by the user are preserved
//  via `@State var position: MapCameraPosition`.
//

import SwiftUI
import SwiftData
import MapKit
import CoreLocation

struct MapScreen: View {
    @Query(sort: \Catch.caughtAt, order: .reverse) private var catches: [Catch]
    @State private var position: MapCameraPosition = .automatic
    @State private var selectedCatch: Catch?

    /// Filter pinned to a rarity range (`nil` = all). Lets the user
    /// flip to "show only rare+" — useful at high catch volumes.
    @State private var minRarityFilter: Rarity? = nil

    private var visibleCatches: [Catch] {
        guard let min = minRarityFilter else { return catches }
        return catches.filter { $0.resolvedRarity.ordinal >= min.ordinal }
    }

    var body: some View {
        // Evaluate the rarity filter once per body eval, not the 4–5 times the
        // Map builder + summary panel each re-read it (each is an O(n)
        // resolvedRarity scan over every catch). Threaded into the panel/date
        // helpers below so they share this one pass.
        let visible = visibleCatches
        return ZStack {
            Map(position: $position, selection: $selectedCatch) {
                ForEach(visible) { c in
                    Annotation(c.callsign ?? c.icao24, coordinate: c.coordinate) {
                        pin(for: c)
                            .onTapGesture { selectedCatch = c }
                    }
                    .tag(c)
                }
            }
            .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
            .mapControlVisibility(.hidden)
            .ignoresSafeArea(edges: .horizontal)
            // Every pin sits where the USER stood for that catch, so the map
            // is effectively a home/work heat map. PostHog redacts by painting
            // the masked view's rect over the flat screenshot, and this Map
            // fills the screen, so the filter strip and summary panel drawn on
            // top record black too: this screen replays as one black rect.
            // Accepted trade-off. Masking only the pins would still show a
            // black square at each spot. Only this screen is affected, unlike
            // a full-window mask (the camera-view all-black-replay bug).
            .locationReplayMask()

            VStack {
                filterStrip
                Spacer()
                summaryPanel(visible)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 24)
        }
        .navigationTitle("Map")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    fitToCatches()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel("Fit map to catches")
            }
        }
        .onAppear { fitToCatches() }
        .sheet(item: $selectedCatch) { c in
            NavigationStack {
                // presentedModally: this is a sheet, so the detail's chrome
                // shows a close (X) affordance instead of the push-style
                // back chevron.
                CatchDetailView(row: HangarRow(
                    icao24: c.icao24,
                    mostRecent: c,
                    count: 1,
                    allCatches: [c]
                ), presentedModally: true)
            }
        }
    }

    // MARK: - Pins

    private func pin(for c: Catch) -> some View {
        // resolvedRarity re-derives on every read; compute it once and reuse
        // for the tint, the legendary halo test, and the VoiceOver label.
        let rarity = c.resolvedRarity
        let tint = rarity.tint
        return ZStack {
            Circle()
                .fill(tint)
                .frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2))
                .shadow(color: tint.opacity(0.6), radius: 6)
            // Legendary gets a halo so it pops at low zoom.
            if rarity == .legendary {
                Circle()
                    .strokeBorder(tint.opacity(0.6), lineWidth: 1)
                    .frame(width: 30, height: 30)
            }
        }
        // The dot stays 16 pt (30 with halo) and centered on the
        // coordinate; the transparent 44 pt frame is the HIG tap target.
        // Rarity is color-only on screen, so the label carries it for
        // VoiceOver.
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .accessibilityLabel("\(c.callsign ?? c.icao24.uppercased()), \(rarity.label)")
        .accessibilityAddTraits(.isButton)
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

    /// One card at the bottom: "9 catches" over "12 sightings over 412
    /// days" (2026-12 UI audit; it used to read "12 sightings", a bare
    /// "412 days" and a separate "9 UNIQUE" readout). A catch is a distinct
    /// plane everywhere a count shows (PR #529), so the headline counts
    /// planes; the pins are one per catch record, and those are the
    /// "sightings". A filter that matches nothing gets one plain line, not
    /// a row of zeroes.
    private func summaryPanel(_ visible: [Catch]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if visible.isEmpty {
                Text(catches.isEmpty ? "No catches yet" : "No catches match this filter")
                    .font(Brand.Font.body)
                    .foregroundStyle(Brand.Color.textSecondary)
            } else {
                let planes = Set(visible.map(\.icao24)).count
                Text(CountCopy.phrase(planes, singular: "catch", plural: "catches"))
                    .font(Brand.Font.cardTitle)
                    .foregroundStyle(Brand.Color.textPrimary)
                Text(Self.summaryDetail(sightings: visible.count, planes: planes,
                                        span: dateSpanText(for: visible)))
                    .font(Brand.Font.caption)
                    .foregroundStyle(Brand.Color.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.thinMaterial, in: .rect(cornerRadius: Brand.Radius.card))
        .accessibilityElement(children: .combine)
    }

    /// "12 sightings over 412 days" / "12 sightings today"; when every plane
    /// was seen once the sighting count would repeat the headline, so the
    /// line is just the span ("Over 412 days" / "Today").
    static func summaryDetail(sightings: Int, planes: Int, span: String) -> String {
        guard sightings != planes else { return span.prefix(1).uppercased() + span.dropFirst() }
        return CountCopy.phrase(sightings, singular: "sighting") + " " + span
    }

    /// "over 412 days", or "today" when every catch shown is from one day.
    private func dateSpanText(for visible: [Catch]) -> String {
        guard let oldest = visible.map(\.caughtAt).min(),
              let newest = visible.map(\.caughtAt).max()
        else { return "today" }
        let days = Calendar.current.dateComponents([.day], from: oldest, to: newest).day ?? 0
        if days <= 0 { return "today" }
        return "over \(CountCopy.phrase(days + 1, singular: "day"))"
    }

    // MARK: - Camera fit

    private func fitToCatches() {
        let coords = visibleCatches.map(\.coordinate)
        guard let first = coords.first else { return }
        if coords.count == 1 {
            position = .region(MKCoordinateRegion(
                center: first,
                latitudinalMeters: 5_000,
                longitudinalMeters: 5_000
            ))
            return
        }
        let lats = coords.map(\.latitude)
        let lons = coords.map(\.longitude)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max() else { return }
        let center = CLLocationCoordinate2D(
            latitude:  (minLat + maxLat) / 2,
            longitude: (minLon + maxLon) / 2
        )
        let span = MKCoordinateSpan(
            latitudeDelta: max((maxLat - minLat) * 1.4, 0.04),
            longitudeDelta: max((maxLon - minLon) * 1.4, 0.04)
        )
        position = .region(MKCoordinateRegion(center: center, span: span))
    }
}

private extension Catch {
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: observerLat, longitude: observerLon)
    }
}

#Preview {
    NavigationStack { MapScreen() }
        .modelContainer(for: Catch.self, inMemory: true)
}
