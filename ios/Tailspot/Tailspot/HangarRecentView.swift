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

    /// True while Catches is the visible Hangar page (HangarView keeps all
    /// three alive). A hidden page doesn't re-derive until it is shown.
    var isActive: Bool

    /// `initialQuery` exists for the snapshot harness; the app passes nothing.
    init(initialQuery: String = "", isActive: Bool = true) {
        _query = State(initialValue: initialQuery)
        self.isActive = isActive
    }

    /// The grouped rows, the first-of-type row set and the search index,
    /// derived together in one pass so the sparkle set and the index can
    /// never drift from the rows they describe. Recomputed when the catches
    /// change, not checked per render; a field write that lands while the
    /// list is scrolling waits for the scroll to stop. See
    /// `HangarDerivedStore`.
    typealias Derived = ([HangarRow], Set<String>, [HangarGrouping.SearchEntry])
    @State private var store = HangarDerivedStore<Derived>()
    @Environment(\.hangarScrollActivity) private var scrollActivity

    /// Internal (not private) for LargeHangarBudgetTests.
    static func derive(_ catches: [Catch]) -> Derived {
        let rows = HangarGrouping.group(catches, by: .recent).first?.rows ?? []
        return (
            rows,
            HangarGrouping.firstOfTypeRowIDs(rows: rows, allCatches: catches),
            HangarGrouping.searchIndex(for: rows)
        )
    }

    var body: some View {
        // Read ONCE per body, and never inside the ForEach row closure: that
        // closure runs again each time a row scrolls into view, and reading
        // the derivation there is what made every new row hash the whole
        // Hangar (the Recent-list scroll stutter, 2026-10). Locals are
        // captured by value instead.
        let (allRows, firstOfTypeIDs, searchIndex) = store.value(
            for: catches, isActive: isActive, scroll: scrollActivity
        ) { rows, _ in Self.derive(rows) }
        // The field only exists past five cards. Gate the FILTER on the same
        // check, so deleting down to five can't leave an invisible query
        // hiding cards.
        let showsSearch = allRows.count >= HangarGrouping.searchMinRows
        let rows = showsSearch
            ? HangarGrouping.search(allRows, index: searchIndex, query: query)
            : allRows
        let trimmedQuery = query.trimmingCharacters(in: .whitespaces)
        return VStack(spacing: 0) {
            if showsSearch {
                searchField
            }
            ScrollView {
                if allRows.isEmpty {
                    Text("No catches yet")
                        .font(Brand.Font.body)
                        .foregroundStyle(Brand.Color.textTertiary)
                        .padding(.top, 32)
                } else if rows.isEmpty {
                    Text(HangarRecentView.emptyMessage(query: trimmedQuery))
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
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            // Scrolling the results puts the keyboard away.
            .scrollDismissesKeyboard(.immediately)
            .reportsHangarScroll(id: "recent")
        }
        .background(Brand.Color.bgPrimary)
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
    static func emptyMessage(query: String) -> String {
        query.lowercased() == HangarGrouping.notableTerm
            ? "No notable planes caught yet"
            : "No catches match \u{201C}\(query)\u{201D}"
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
