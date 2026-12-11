//
//  HangarRecentView.swift
//  Tailspot
//
//  Catches-view body for the Hangar sheet (labelled "Recent" until
//  2026-10-30) — a chronological feed of the dedup'd catches,
//  newest-first, each rendered as the shared TailCard (callsign ·
//  airline · date · location). A search field sits on top once there
//  are more than five cards (HangarGrouping.search). No rarity/type
//  chrome; that's pre-redesign noise. Spec § 6.
//

import SwiftUI
import SwiftData
import os

struct HangarRecentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Catch.caughtAt, order: .reverse) private var catches: [Catch]
    @State private var rowToDelete: HangarRow?
    @State private var query: String

    /// The chips under the search field (HangarGrouping.SearchFilters).
    @State private var filters: HangarGrouping.SearchFilters

    /// The arguments exist for the snapshot harness; the app passes nothing.
    init(
        initialQuery: String = "",
        initialFilters: HangarGrouping.SearchFilters = HangarGrouping.SearchFilters()
    ) {
        _query = State(initialValue: initialQuery)
        _filters = State(initialValue: initialFilters)
    }
    /// Memoizes the grouped rows AND the first-of-type row set across body
    /// evals — this body used to run the full HangarGrouping pass TWICE per
    /// eval (isEmpty + ForEach), on every segment switch. See
    /// HangarDerivedCache. The pair is derived in one pass so the sparkle
    /// set can never drift from the rows it describes.
    /// The search index rides the same memo, so typing a query filters
    /// precomputed entries instead of rebuilding every row's text.
    @State private var cache = DerivedCacheBox<([HangarRow], Set<String>, [HangarGrouping.SearchEntry], HangarGrouping.SearchChips)>()

    private var derived: ([HangarRow], Set<String>, [HangarGrouping.SearchEntry], HangarGrouping.SearchChips) {
        cache.value(for: CatchFingerprint.of(catches)) {
            let rows = HangarGrouping.group(catches, by: .recent).first?.rows ?? []
            let index = HangarGrouping.searchIndex(for: rows)
            return (
                rows,
                HangarGrouping.firstOfTypeRowIDs(rows: rows, allCatches: catches),
                index,
                // Which chips to offer rides the memo too: it scans the
                // whole index, and the body runs on every keystroke.
                HangarGrouping.searchChips(for: index)
            )
        }
    }

    var body: some View {
        // Read ONCE per body. Even a cache hit re-hashes every catch
        // (CatchFingerprint), and the ForEach row closure below runs again
        // each time a row scrolls into view. These used to be computed
        // properties read inside that closure, so every row coming on screen
        // hashed the whole Hangar: the Recent-list scroll stutter (2026-10),
        // worst on the biggest Hangars. Locals are captured by value instead.
        let (allRows, firstOfTypeIDs, searchIndex, allChips) = derived
        // The field only exists past five cards. Gate the FILTER on the same
        // check, so deleting down to five can't leave an invisible query
        // hiding cards.
        let showsSearch = allRows.count >= HangarGrouping.searchMinRows
        let chips = showsSearch ? allChips : HangarGrouping.SearchChips()
        // Same idea for the chips: a filter only counts while its chip shows.
        let activeFilters = filters.limited(to: chips)
        let rows = showsSearch
            ? HangarGrouping.search(allRows, index: searchIndex, query: query, filters: activeFilters)
            : allRows
        let trimmedQuery = query.trimmingCharacters(in: .whitespaces)
        return VStack(spacing: 0) {
            if showsSearch {
                searchField
                if !chips.isEmpty {
                    chipRow(chips, active: activeFilters)
                }
            }
            ScrollView {
                if allRows.isEmpty {
                    Text("No catches yet")
                        .font(Brand.Font.body)
                        .foregroundStyle(Brand.Color.textTertiary)
                        .padding(.top, 32)
                } else if rows.isEmpty {
                    Text(HangarRecentView.emptyMessage(query: trimmedQuery, filtered: activeFilters.isActive))
                        .font(Brand.Font.body)
                        .foregroundStyle(Brand.Color.textTertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, 32)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(rows) { row in
                            // `firstOfTypeIDs`: icao24s whose card gets the
                            // first-of-type sparkle + bonus share.
                            NavigationLink(value: row) {
                                TailCard(
                                    row: row,
                                    showPoints: true,
                                    isFirstOfType: firstOfTypeIDs.contains(row.icao24)
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    rowToDelete = row
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    // The chip row's 44 pt tap area already leaves 6 pt
                    // under the drawn chips.
                    .padding(.top, chips.isEmpty ? 8 : 4)
                    .padding(.bottom, 32)
                }
            }
            // Scrolling the results puts the keyboard away.
            .scrollDismissesKeyboard(.immediately)
        }
        .background(Brand.Color.bgPrimary)
        // Forget a filter once its chip is gone. Otherwise it would come
        // back on by itself when the chip returns (delete the last notable
        // catch, then catch another).
        .onChange(of: chips) { _, now in
            let kept = filters.limited(to: now)
            if kept != filters { filters = kept }
        }
        .alert(
            deleteAlertTitle,
            isPresented: Binding(
                get: { rowToDelete != nil },
                set: { if !$0 { rowToDelete = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                if let row = rowToDelete { performDelete(row: row) }
            }
            Button("Cancel", role: .cancel) {
                rowToDelete = nil
            }
        } message: {
            Text("This can't be undone.")
        }
    }

    /// What the list says when the search leaves nothing to show. The
    /// word "notable" alone is a filter, not text to match, so it gets its
    /// own line.
    /// `filtered`: a chip is on. Chips alone can only come up empty as a
    /// pair (Notable plus a tier with no notable plane in it).
    static func emptyMessage(query: String, filtered: Bool = false) -> String {
        if query.isEmpty, filtered { return "No catches match these filters" }
        if query.lowercased() == HangarGrouping.notableTerm, !filtered {
            return "No notable planes caught yet"
        }
        return filtered
            ? "No catches match \u{201C}\(query)\u{201D} with these filters"
            : "No catches match \u{201C}\(query)\u{201D}"
    }

    /// One row of filter chips under the search field. The drawn chip is
    /// 32 pt; the row is 44 pt so each chip's tap area meets the 44 pt
    /// minimum.
    ///
    /// The row only becomes a sideways ScrollView when the chips don't
    /// fit. The Catches list is a page of the Hangar's paged TabView, and
    /// a horizontal ScrollView takes the swipe that turns the page even
    /// when it has nothing to scroll.
    private func chipRow(
        _ chips: HangarGrouping.SearchChips, active: HangarGrouping.SearchFilters
    ) -> some View {
        let row = HStack(spacing: 6) {
            if chips.notable {
                FilterChip(
                    title: "Notable", spokenTitle: "Notable planes",
                    tint: Brand.Color.ledgerGold, isStar: true,
                    isOn: active.notableOnly
                ) {
                    filters = HangarGrouping.SearchFilters(
                        notableOnly: !active.notableOnly, tier: active.tier
                    )
                }
            }
            ForEach(chips.tiers, id: \.self) { tier in
                FilterChip(
                    title: tier.label.capitalized, spokenTitle: tier.label.capitalized,
                    tint: tier.textTint, isStar: false,
                    isOn: active.tier == tier
                ) {
                    filters = HangarGrouping.SearchFilters(
                        notableOnly: active.notableOnly,
                        tier: active.tier == tier ? nil : tier
                    )
                }
                .id(tier)
            }
        }
        .padding(.horizontal, 16)
        return ViewThatFits(in: .horizontal) {
            row.frame(maxWidth: .infinity, alignment: .leading)
            // A chip that is on stays in view, so a filter is never
            // hiding cards from off the edge of the row.
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) { row }
                    .onAppear {
                        if let tier = active.tier { proxy.scrollTo(tier, anchor: .center) }
                    }
                    .onChange(of: active.tier) { _, tier in
                        guard let tier else { return }
                        withAnimation { proxy.scrollTo(tier, anchor: .center) }
                    }
            }
        }
        // Overlaps only the search field's own bottom padding.
        .padding(.top, -2)
    }

    /// Custom field rather than `.searchable`: that modifier attaches to the
    /// Hangar's NavigationStack, so it would show over Sets and Trophies too.
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Brand.Color.textTertiary)
            TextField(
                "",
                text: $query,
                prompt: Text("Search callsign, airline, aircraft, tier")
                    .foregroundStyle(Brand.Color.textTertiary)
            )
            .font(Brand.Font.body)
            .foregroundStyle(Brand.Color.textPrimary)
            .tint(Brand.Color.cyan)
            .accessibilityLabel("Search catches")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Brand.Color.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            Brand.Color.bgElevated,
            in: RoundedRectangle(cornerRadius: Brand.Radius.row)
        )
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    private var deleteAlertTitle: String {
        guard let row = rowToDelete else { return "" }
        let cs = row.mostRecent.callsign?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? row.icao24
        return "Delete catch of \(cs)?"
    }

    /// Deletes only the catch the cell shows (`mostRecent`); earlier
    /// catches of the same airframe stay (see CatchDeletion).
    private func performDelete(row: HangarRow) {
        CatchDeletion.delete(row.mostRecent, in: modelContext)
        rowToDelete = nil
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// One filter chip: a small mark in the filter's color (a star for Notable,
/// a dot for a tier) and a plain label. The word carries the meaning; the
/// color only echoes the cards.
private struct FilterChip: View {
    let title: String
    let spokenTitle: String
    let tint: Color
    let isStar: Bool
    let isOn: Bool
    let action: () -> Void

    @ScaledMetric(relativeTo: .footnote) private var markSize: CGFloat = 9

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if isStar {
                    Image(systemName: "star.fill")
                        .font(.system(size: markSize, weight: .bold))
                        .foregroundStyle(tint)
                } else {
                    Circle()
                        .fill(tint)
                        .frame(width: markSize - 2, height: markSize - 2)
                }
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isOn ? Brand.Color.textPrimary : Brand.Color.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .frame(minHeight: 32)
            .background(
                isOn ? AnyShapeStyle(tint.opacity(0.22)) : AnyShapeStyle(Brand.Color.bgElevated),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(tint.opacity(isOn ? 1 : 0), lineWidth: 1))
            // Taller than the drawn chip: the 44 pt minimum tap area.
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenTitle)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
