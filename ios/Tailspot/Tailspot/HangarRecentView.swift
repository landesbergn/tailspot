//
//  HangarRecentView.swift
//  Tailspot
//
//  Catches-view body for the Hangar sheet (labelled "Recent" until
//  2026-10-30) — a chronological feed of catches, one card per
//  plane per day (HangarGrouping `.catches`), newest-first, each rendered as the shared TailCard (callsign ·
//  airline · date · location). A search field sits on top once there
//  are more than five cards (HangarGrouping.search), with a filter button
//  at its end (HangarFilterSheet). No rarity/type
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

    /// What the filter sheet has switched on (HangarGrouping.SearchFilters).
    @State private var filters: HangarGrouping.SearchFilters
    @State private var showsFilterSheet = false

    /// True while Catches is the visible Hangar page (HangarView keeps all
    /// three alive). A hidden page doesn't re-derive until it is shown.
    var isActive: Bool

    /// The first two arguments exist for the snapshot harness; the app
    /// passes only `isActive`.
    init(
        initialQuery: String = "",
        initialFilters: HangarGrouping.SearchFilters = HangarGrouping.SearchFilters(),
        isActive: Bool = true
    ) {
        _query = State(initialValue: initialQuery)
        _filters = State(initialValue: initialFilters)
        self.isActive = isActive
    }

    /// The grouped rows, the first-of-type row set, the search index and
    /// what the filter sheet offers, derived together in one pass so the
    /// sparkle set and the index can never drift from the rows they
    /// describe. Recomputed when the catches change, not checked per
    /// render; a field write that lands while the list is scrolling waits
    /// for the scroll to stop. See `HangarDerivedStore`.
    typealias Derived = ([HangarRow], Set<String>, [HangarGrouping.SearchEntry], HangarGrouping.SearchOptions)
    @State private var store = HangarDerivedStore<Derived>()
    @Environment(\.hangarScrollActivity) private var scrollActivity

    /// Internal (not private) for LargeHangarBudgetTests.
    static func derive(_ catches: [Catch]) -> Derived {
        let rows = HangarGrouping.group(catches, by: .catches).first?.rows ?? []
        let index = HangarGrouping.searchIndex(for: rows)
        return (
            rows,
            HangarGrouping.firstOfTypeRowIDs(rows: rows, allCatches: catches),
            index,
            // What the filter sheet offers rides the same derivation: it
            // scans the whole index, and the body runs on every keystroke.
            HangarGrouping.searchOptions(for: index)
        )
    }

    var body: some View {
        // Read ONCE per body, and never inside the ForEach row closure: that
        // closure runs again each time a row scrolls into view, and reading
        // the derivation there is what made every new row hash the whole
        // Hangar (the Recent-list scroll stutter, 2026-10). Locals are
        // captured by value instead.
        let (allRows, firstOfTypeIDs, searchIndex, allOptions) = store.value(
            for: catches, isActive: isActive, scroll: scrollActivity
        ) { rows, _ in Self.derive(rows) }
        // The field only exists past five cards. Gate the FILTER on the same
        // check, so deleting down to five can't leave an invisible query
        // hiding cards.
        let showsSearch = allRows.count >= HangarGrouping.searchMinRows
        let options = showsSearch ? allOptions : HangarGrouping.SearchOptions()
        // Same idea for the sheet: a filter only counts while the sheet
        // still offers it.
        let activeFilters = filters.limited(to: options)
        let rows = showsSearch
            ? HangarGrouping.search(allRows, index: searchIndex, query: query, filters: activeFilters)
            : allRows
        let trimmedQuery = query.trimmingCharacters(in: .whitespaces)
        return VStack(spacing: 0) {
            if showsSearch {
                searchField(showsFilterButton: !options.isEmpty, activeCount: activeFilters.activeCount)
                if activeFilters.isActive {
                    activeTags(activeFilters, shown: rows.count, of: allRows.count)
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
                            // `firstOfTypeIDs`: ids of the cards that get the
                            // first-of-type sparkle + bonus share.
                            NavigationLink(value: row) {
                                TailCard(
                                    row: row,
                                    showPoints: true,
                                    isFirstOfType: firstOfTypeIDs.contains(row.id)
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
                    // The tags' 44 pt tap area already leaves 7 pt under
                    // the drawn tags.
                    .padding(.top, activeFilters.isActive ? 2 : 8)
                    .padding(.bottom, 32)
                }
            }
            // Scrolling the results puts the keyboard away.
            .scrollDismissesKeyboard(.immediately)
            .reportsHangarScroll(id: "recent")
        }
        .background(Brand.Color.bgPrimary)
        // Forget a filter once the sheet stops offering it. Otherwise it
        // would come back on by itself when the value returns (delete the
        // last notable catch, then catch another).
        .onChange(of: options) { _, now in
            let kept = filters.limited(to: now)
            if kept != filters { filters = kept }
        }
        .sheet(isPresented: $showsFilterSheet) {
            HangarFilterSheet(
                options: HangarGrouping.narrowedOptions(
                    options, index: searchIndex, query: query, filters: activeFilters),
                filters: $filters, resultCount: rows.count
            )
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
    /// `filtered`: a filter is on. Filters alone can only come up empty in
    /// combination (Notable plus a tier with no notable plane in it).
    static func emptyMessage(query: String, filtered: Bool = false) -> String {
        if query.isEmpty, filtered { return "No catches match these filters" }
        if query.lowercased() == HangarGrouping.notableTerm, !filtered {
            return "No notable planes caught yet"
        }
        return filtered
            ? "No catches match \u{201C}\(query)\u{201D} with these filters"
            : "No catches match \u{201C}\(query)\u{201D}"
    }

    /// The line under the search field while a filter is on: one tag per
    /// filter (tap to take it off), then how many cards are left. It wraps
    /// instead of scrolling sideways: the Catches list is a page of the
    /// Hangar's paged TabView, and a horizontal ScrollView takes the swipe
    /// that turns the page.
    private func activeTags(
        _ active: HangarGrouping.SearchFilters, shown: Int, of total: Int
    ) -> some View {
        FlowLayout(spacing: 6, lineSpacing: -8) {
            if active.notableOnly {
                FilterTag(title: "Notable") { filters.notableOnly = false }
            }
            if let tier = active.tier {
                FilterTag(title: tier.label.capitalized) { filters.tier = nil }
            }
            if let maker = active.maker {
                FilterTag(title: maker) { filters.maker = nil }
            }
            if let airline = active.airline {
                FilterTag(title: airline) { filters.airline = nil }
            }
            Text("\(shown) of \(total)")
                .font(Brand.Font.mono(size: 12, weight: .semibold, relativeTo: .caption))
                .foregroundStyle(Brand.Color.textTertiary)
                .padding(.leading, 4)
                .frame(minHeight: 44)
                .accessibilityLabel("Showing \(shown) of \(total) catches")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        // Overlaps only the search field's own bottom padding.
        .padding(.top, -4)
    }

    /// Custom field rather than `.searchable`: that modifier attaches to the
    /// Hangar's NavigationStack, so it would show over Sets and Trophies too.
    private func searchField(showsFilterButton: Bool, activeCount: Int) -> some View {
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
            if showsFilterButton {
                Button {
                    showsFilterSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "line.3.horizontal.decrease")
                        if activeCount > 0 {
                            Text("\(activeCount)")
                        }
                    }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(activeCount > 0 ? Brand.Color.bgPrimary : Brand.Color.textSecondary)
                    .padding(.horizontal, 9)
                    .frame(minHeight: 30)
                    .background(
                        activeCount > 0 ? Brand.Color.cyan : Color.clear, in: Capsule()
                    )
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The 44 pt tap area borrows the field's own padding.
                .padding(.vertical, -10)
                .padding(.trailing, -8)
                .accessibilityLabel("Filter catches")
                .accessibilityValue(
                    activeCount == 0 ? "" : activeCount == 1 ? "1 filter on" : "\(activeCount) filters on"
                )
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

    /// Deletes only the catch the card shows (`mostRecent`). Catches of the
    /// same plane on other days are their own cards and stay (see
    /// CatchDeletion).
    private func performDelete(row: HangarRow) {
        CatchDeletion.delete(row.mostRecent, in: modelContext)
        rowToDelete = nil
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// One active filter under the search field. Tapping it takes the filter
/// off. Drawn 30 pt tall inside a 44 pt tap area.
private struct FilterTag: View {
    let title: String
    let remove: () -> Void

    var body: some View {
        Button(action: remove) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Brand.Color.textPrimary)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Brand.Color.textSecondary)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(Brand.Color.cyan.opacity(0.18), in: Capsule())
            .overlay(Capsule().strokeBorder(Brand.Color.cyan.opacity(0.6), lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) filter")
        .accessibilityHint("Removes this filter")
    }
}
