//
//  BadgeViews.swift
//  Tailspot
//
//  RarityBadge: bordered mono-font pill in the rarity tint
//  (e.g., "RARE" in cyan). Legendary gets a leading ★ glyph so
//  it pops more than just a color change.
//
//  It has sm/md/lg variants so it scales gracefully when used
//  inside a tight row (md) or as a section label (lg).
//

import SwiftUI

// MARK: - RarityBadge

struct RarityBadge: View {
    let rarity: Rarity
    var size: BadgeSize = .md

    var body: some View {
        let m = size.metrics
        HStack(spacing: 4) {
            if rarity == .legendary {
                Text("★")
                    .font(.system(size: m.fontSize - 1, weight: .bold))
            }
            Text(rarity.label)
                .font(Brand.Font.mono(size: m.fontSize, weight: .bold))
                .tracking(0.8)
        }
        .padding(.horizontal, m.padX)
        .padding(.vertical, m.padY)
        .foregroundStyle(rarity.tint)
        .background(rarity.tint.opacity(0.16))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(rarity.tint, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 4))
        // The legendary "★" would read as "star" — the tier name is the
        // whole meaning, so speak exactly that.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(rarity.label.capitalized))
    }
}

// MARK: - Sizing

enum BadgeSize {
    case sm, md, lg

    struct Metrics {
        let padX: CGFloat
        let padY: CGFloat
        let fontSize: CGFloat
        let glyphSize: CGFloat
    }

    var metrics: Metrics {
        switch self {
        case .sm: return .init(padX: 5,  padY: 1,   fontSize: 8,  glyphSize: 12)
        case .md: return .init(padX: 7,  padY: 1.5, fontSize: 9,  glyphSize: 14)
        case .lg: return .init(padX: 9,  padY: 3,   fontSize: 11, glyphSize: 16)
        }
    }
}
