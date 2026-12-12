//
//  HangarFilterSheet.swift
//  Tailspot
//
//  The Catches list's filter sheet, opened from the button at the end of
//  the search field (HangarRecentView). Four groups of chips: Notable,
//  Tier, Maker, Airline. One value per group; filters apply as they are
//  tapped, and the button at the bottom says how many catches are left.
//  Picking a value updates the counts in the other groups and drops the
//  values that would leave nothing.
//
//  Maker and Airline show the most-caught values, with "All N" opening
//  the full list.
//

import SwiftUI

struct HangarFilterSheet: View {
    /// Already narrowed (HangarGrouping.narrowedOptions): each count is
    /// what picking that value would leave.
    let options: HangarGrouping.SearchOptions
    @Binding var filters: HangarGrouping.SearchFilters
    /// How many catches the list shows with the current filters and typed
    /// text.
    let resultCount: Int

    @Environment(\.dismiss) private var dismiss

    /// How many makers / airlines get a chip before "All N".
    static let topValues = 6

    private enum ValueGroup: String, Hashable {
        case maker = "Maker"
        case airline = "Airline"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // Stays while it is on, even with nothing left, so it
                        // can be tapped off.
                        if options.notableCount > 0 || filters.notableOnly {
                            group("Notable") {
                                FilterSheetChip(
                                    title: "Notable planes", count: options.notableCount,
                                    mark: .star(Brand.Color.ledgerGold), isOn: filters.notableOnly
                                ) { filters.notableOnly.toggle() }
                            }
                        }
                        if !options.tiers.isEmpty {
                            group("Tier") {
                                ForEach(options.tiers, id: \.value) { option in
                                    FilterSheetChip(
                                        title: option.value.label.capitalized, count: option.count,
                                        mark: .dot(option.value.textTint),
                                        isOn: filters.tier == option.value
                                    ) {
                                        filters.tier = filters.tier == option.value ? nil : option.value
                                    }
                                }
                            }
                        }
                        valueGroup(.maker, options.makers, selection: $filters.maker)
                        valueGroup(.airline, options.airlines, selection: $filters.airline)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                showButton
            }
            .background(Brand.Color.bgPrimary)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ValueGroup.self) { group in
                switch group {
                case .maker:
                    FilterValueList(title: "Maker", options: options.makers, selection: $filters.maker)
                case .airline:
                    FilterValueList(title: "Airline", options: options.airlines, selection: $filters.airline)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Brand.Color.bgPrimary)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Filter catches")
                .brandDisplayFont()
                .foregroundStyle(Brand.Color.textPrimary)
            Spacer(minLength: 8)
            if filters.isActive {
                Button {
                    filters = HangarGrouping.SearchFilters()
                } label: {
                    // Frame inside the label: a plain button is only
                    // tappable on its label.
                    Text("Reset")
                        .font(Brand.Font.body.weight(.semibold))
                        .foregroundStyle(Brand.Color.cyan)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset filters")
            }
            ChromeButton(.close) { dismiss() }
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }

    private var showButton: some View {
        Button {
            dismiss()
        } label: {
            Text(HangarFilterSheet.showTitle(count: resultCount))
                .font(.headline)
                .foregroundStyle(Brand.Color.bgPrimary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Brand.Color.cyan, in: RoundedRectangle(cornerRadius: Brand.Radius.row))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    static func showTitle(count: Int) -> String {
        switch count {
        case 0: return "No catches match"
        case 1: return "Show 1 catch"
        default: return "Show \(count) catches"
        }
    }

    private func group(_ title: String, @ViewBuilder chips: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(Brand.Font.mono(size: 12, weight: .semibold, relativeTo: .caption))
                .foregroundStyle(Brand.Color.textTertiary)
                .accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: 8, lineSpacing: 0) { chips() }
        }
    }

    /// A maker or airline group: the most-caught values, the picked value
    /// if it isn't one of them, then "All N" when there are more.
    @ViewBuilder
    private func valueGroup(
        _ kind: ValueGroup, _ all: [HangarGrouping.FilterOption<String>],
        selection: Binding<String?>
    ) -> some View {
        if !all.isEmpty {
            let shown = HangarFilterSheet.shownValues(all, selected: selection.wrappedValue)
            group(kind.rawValue) {
                ForEach(shown, id: \.value) { option in
                    FilterSheetChip(
                        title: option.value, count: option.count, mark: nil,
                        isOn: selection.wrappedValue == option.value
                    ) {
                        selection.wrappedValue =
                            selection.wrappedValue == option.value ? nil : option.value
                    }
                }
                if all.count > shown.count {
                    NavigationLink(value: kind) {
                        HStack(spacing: 4) {
                            Text("All \(all.count)")
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Brand.Color.cyan)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("All \(all.count) \(kind.rawValue.lowercased())s")
                }
            }
        }
    }

    static func shownValues(
        _ all: [HangarGrouping.FilterOption<String>], selected: String?
    ) -> [HangarGrouping.FilterOption<String>] {
        var shown = Array(all.prefix(topValues))
        if let selected, !shown.contains(where: { $0.value == selected }),
           let picked = all.first(where: { $0.value == selected }) {
            shown.append(picked)
        }
        return shown
    }
}

/// Every maker or airline in the Hangar, most-caught first. Picking one
/// goes back to the sheet.
private struct FilterValueList: View {
    let title: String
    let options: [HangarGrouping.FilterOption<String>]
    @Binding var selection: String?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ChromeButton(.back) { dismiss() }
                Text(title)
                    .brandDisplayFont()
                    .foregroundStyle(Brand.Color.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 8)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(options, id: \.value) { option in
                        let isOn = selection == option.value
                        Button {
                            selection = isOn ? nil : option.value
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Text(option.value)
                                    .font(Brand.Font.body)
                                    .foregroundStyle(Brand.Color.textPrimary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Text("\(option.count)")
                                    .font(Brand.Font.mono(size: 14, weight: .semibold, relativeTo: .subheadline))
                                    .foregroundStyle(Brand.Color.textTertiary)
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Brand.Color.cyan)
                                    .opacity(isOn ? 1 : 0)
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(option.value), \(option.count)")
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        Divider().overlay(Brand.Color.bgElevated).padding(.leading, 16)
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .background(Brand.Color.bgPrimary)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// One chip in the sheet: an optional mark in the filter's color, the
/// value, and how many catches have it. Drawn 36 pt tall inside a 44 pt
/// tap area.
struct FilterSheetChip: View {
    enum Mark {
        case star(Color)
        case dot(Color)

        var color: Color {
            switch self {
            case .star(let c), .dot(let c): return c
            }
        }
    }

    let title: String
    let count: Int
    let mark: Mark?
    let isOn: Bool
    let action: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var markSize: CGFloat = 10

    var body: some View {
        let tint = mark?.color ?? Brand.Color.cyan
        Button(action: action) {
            HStack(spacing: 6) {
                switch mark {
                case .star(let color):
                    Image(systemName: "star.fill")
                        .font(.system(size: markSize, weight: .bold))
                        .foregroundStyle(color)
                case .dot(let color):
                    Circle().fill(color).frame(width: markSize - 2, height: markSize - 2)
                case nil:
                    EmptyView()
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isOn ? Brand.Color.textPrimary : Brand.Color.textSecondary)
                    .lineLimit(1)
                Text("\(count)")
                    .font(Brand.Font.mono(size: 12, weight: .semibold, relativeTo: .caption))
                    .foregroundStyle(isOn ? Brand.Color.textSecondary : Brand.Color.textTertiary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(
                isOn ? AnyShapeStyle(tint.opacity(0.22)) : AnyShapeStyle(Brand.Color.bgElevated),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(tint.opacity(isOn ? 1 : 0), lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Lays its children out left to right and wraps to a new line when the
/// next one doesn't fit. A child wider than the line gets the whole line.
nonisolated struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = place(subviews, in: width)
        let height = frames.map(\.maxY).max() ?? 0
        let used = frames.map(\.maxX).max() ?? 0
        return CGSize(width: width.isFinite ? width : used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, place(subviews, in: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func place(_ subviews: Subviews, in width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width {
                size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return frames
    }
}
