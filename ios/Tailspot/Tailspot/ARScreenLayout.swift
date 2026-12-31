//
//  ARScreenLayout.swift
//  Tailspot
//
//  The camera screen's floating layout, as containers. ContentView supplies
//  the banners, buttons and pill; these decide where they go. They are
//  separate from ContentView so the layout tests (ARScreenLayoutTests) measure
//  the real stacks with real contents: the bugs here were always about two
//  surfaces placed without knowing about each other.
//

import SwiftUI

/// Top-centre surfaces in ONE stack, so a tall compass warning pushes the
/// toast down instead of covering it. The toast used to be a separate root
/// overlay with a fixed 60 pt top offset.
struct TopCenterStack<Affordances: View, Toast: View>: View {
    /// Compass warning, zoom pill and the other banners that share the
    /// account button's row.
    @ViewBuilder var affordances: Affordances
    @ViewBuilder var toast: Toast

    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 8) { affordances }
                // Keep the loud compass banner off the screen edges without
                // narrowing the toast region below it. Asymmetric since the
                // account button took the top right corner (2026-09-15): the
                // badge was ~307 pt wide at default type with its old mono
                // subtitle, so a symmetric 60 would wrap it on every phone,
                // and a symmetric 16 slides it 13 pt under the button.
                // 16 + 60 leaves 317 pt: fits on a 393 pt screen, clears the
                // button, and the 22 pt off-centre is invisible in practice.
                .padding(.leading, TopStripLayout.bannerLeading)
                .padding(.trailing, TopStripLayout.bannerTrailing)
                // Preserve the toast's 60 pt resting offset when no
                // affordance is showing: 8 outer padding (shared with the
                // account button, so the banner's top lines up with it) + 44
                // reserved here + 8 stack spacing = 60. When an affordance is
                // taller, its measured height wins.
                .frame(minHeight: 44, alignment: .top)

            toast
            Spacer()
        }
        .padding(.top, TopStripLayout.bannerTopPadding)
    }
}

/// Top-trailing controls in a COLUMN: the account button, and in DEBUG the
/// wrench BELOW it rather than beside it.
///
/// Why the column: the compass banner's region is 16 leading / 60 trailing,
/// sized for the account button alone. A wrench beside the button put a
/// 44 pt hit region at roughly x 295-327, on top of the banner's right end,
/// where it silently ate "tap to calibrate" taps in every Debug build, which
/// is every build Noah field-tests.
struct TopTrailingControls<Account: View, Wrench: View>: View {
    @ViewBuilder var account: Account
    @ViewBuilder var wrench: Wrench

    var body: some View {
        VStack {
            HStack {
                Spacer()
                VStack(alignment: .trailing, spacing: TopStripLayout.controlSpacing) {
                    account
                    wrench
                }
            }
            .padding(.top, TopStripLayout.controlsTopPadding)
            .padding(.trailing, TopStripLayout.controlsTrailingPadding)
            Spacer()
        }
    }
}

/// Places a status pill low and centred over the AR view.
struct LowStatusPill<Pill: View>: View {
    @ViewBuilder var pill: Pill

    var body: some View {
        GeometryReader { geo in
            // `maxWidth: .infinity` is load-bearing: it makes this VStack
            // fill the GeometryReader's width so the pill centers
            // horizontally. (GeometryReader pins content to .topLeading, so
            // without it the pill jams against the left edge.) The pill used
            // to rely on a sibling `emptyReticle.position(...)` to stretch
            // its container; removing that reticle (#62) silently un-centered
            // the pill. Declaring our own width stops that recurring.
            VStack {
                Spacer()
                pill
                    // 16 pt gutter so a wrapped pill (accessibility type
                    // sizes) never runs edge to edge.
                    .padding(.horizontal, 16)
                    .padding(.bottom, geo.size.height * 0.18)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// The wrench panel's card: ONE scrolling card that ends above the capture
/// button, nearly opaque so it reads over a bright camera frame. It scrolls
/// because the panel had grown past the screen (2026-11-13), with its
/// switches under the capture button and its buttons on the bottom bar.
struct WrenchPanelCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) { content }
                .padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Brand.Color.bgPrimary.opacity(0.93), in: .rect(cornerRadius: Brand.Radius.card))
        .overlay(
            RoundedRectangle(cornerRadius: Brand.Radius.card)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
        .clipShape(.rect(cornerRadius: Brand.Radius.card))
        .padding(.horizontal, 8)
        .padding(.top, 4)
        // Ends above the capture button and the bottom bar, which stay
        // usable while the panel is open.
        .padding(.bottom, WrenchPanelLayout.bottomInset)
    }
}

nonisolated enum WrenchPanelLayout {
    /// Space the panel leaves at the bottom of the safe area: the 72 pt
    /// capture button, its inset, and a gap.
    static let bottomInset: CGFloat = 100
}

/// What VoiceOver reads on the CATCH button for one plane.
nonisolated enum CatchButtonLabel {
    /// Spoken by callsign, then registration: the ICAO hex means nothing
    /// read aloud.
    static func single(icao24: String, observed: [ObservedAircraft]) -> String {
        let plane = observed.first { $0.aircraft.icao24 == icao24 }?.aircraft
        let name = [plane?.callsign, plane?.registration]
            .compactMap { $0 }.first { !$0.isEmpty }
        return "Catch \(name ?? "plane")"
    }
}
