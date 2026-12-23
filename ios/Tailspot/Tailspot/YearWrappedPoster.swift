//
//  YearWrappedPoster.swift
//  Tailspot
//
//  The picture people share: their year's sky as a star chart, 1080 × 1920.
//  Drawn offscreen with ImageRenderer from the same code as the last page.
//
//  Privacy: the chart holds directions and heights only. No place name, map
//  or coordinate goes on it, because most planes are caught from home.
//

import SwiftUI

struct YearWrappedPoster: View {
    let wrapped: YearWrapped
    var handle: String?

    /// Points; rendered at scale 3 → 1080 × 1920 px.
    static let canvas = CGSize(width: 360, height: 640)
    static var storeURL: URL { AppStoreListing.url(campaign: YearWrappedTelemetry.campaign) }

    static var claimedHandle: String? {
        let raw = UserDefaults.standard.string(forKey: SpotterHandle.storageKey)
        return AnalyticsIdentity.isClaimedHandle(raw, placeholder: SpotterHandle.defaultPlaceholder) ? raw : nil
    }

    /// The link sits mid-sentence so Messages keeps it a plain link instead
    /// of a big preview bubble (same reason as the weekly recap's text).
    static func message(_ w: YearWrapped) -> String {
        "My \(w.year) sky on Tailspot: \(CountCopy.phrase(w.planeCount, singular: "plane")) caught — get the app at \(storeURL.absoluteString) and start spotting."
    }

    static func render(_ w: YearWrapped, handle: String?) -> UIImage? {
        let renderer = ImageRenderer(
            content: YearWrappedPoster(wrapped: w, handle: handle)
                .frame(width: canvas.width, height: canvas.height)
                .environment(\.replayMaskingDisabled, true)
                .environment(\.dynamicTypeSize, .large)
        )
        renderer.scale = 3
        return renderer.uiImage
    }

    static func caption(_ w: YearWrapped) -> String {
        let every = w.planeCount == 1 ? "This light is a plane I caught" : "Every light is a plane I caught"
        guard w.chartsDirections else { return "\(every)." }
        let lines = !WrappedDome.constellation(w, among: Set(WrappedSky.sample(w))).isEmpty
        return w.lights.contains { $0.sky == nil }
            ? "\(every). Inside the ring: where I saw it.\(lines ? " The lines: my best day." : "")"
            : "\(every), where I saw it.\(lines ? " The lines join my best day." : "")"
    }

    /// With this few planes the plane is the story, not the totals.
    static let fewPlanes = 5

    static func starLabel(_ w: YearWrapped) -> String {
        w.star.isFirstCatch ? "First catch of the year" : "Catch of the year"
    }

    struct Stat: Identifiable {
        let value: String
        let label: String
        var id: String { label }
    }

    static func stats(_ w: YearWrapped) -> [Stat] {
        func s(_ n: Int, _ one: String, _ many: String) -> Stat {
            Stat(value: n.formatted(), label: n == 1 ? one : many)
        }
        var out = [s(w.planeCount, "plane", "planes")]
        if w.typeCount > 0 { out.append(s(w.typeCount, "type", "types")) }
        out.append(s(w.daysOut, "day out", "days out"))
        return out
    }

    private let dome = WrappedDome(center: CGPoint(x: 180, y: 284), radius: 148, scale: 1)

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(stops: [
                .init(color: Color(hex: 0x060B1C), location: 0),
                .init(color: Color(hex: 0x121F44), location: 0.5),
                .init(color: Color(hex: 0x433F70), location: 0.8),
                .init(color: Color(hex: 0xC97F74), location: 1),
            ], startPoint: .top, endPoint: .bottom)

            Canvas { ctx, _ in
                let shown = WrappedSky.sample(wrapped)
                WrappedPainter.dome(&ctx, dome, directions: wrapped.chartsDirections,
                                    lines: WrappedDome.constellation(wrapped, among: Set(shown)), t: 1)
                let unit = max(0.8, min(2.1, 11 / CGFloat(shown.count).squareRoot())) * 0.95
                let spots = WrappedSky.dome(shown.map { wrapped.lights[$0] }, dome: dome, unit: unit,
                                            directions: wrapped.chartsDirections)
                WrappedPainter.lights(&ctx, spots, tiers: shown.map { wrapped.lights[$0].rarity })
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(String(wrapped.year))
                        .font(Brand.Font.mono(fixedSize: 52, weight: .bold))
                        .tracking(-2)
                        .foregroundStyle(Brand.Color.textPrimary)
                    Spacer()
                    HStack(spacing: 6) {
                        HangarGlyph(tint: Brand.Color.cyan).frame(width: 15, height: 15)
                        Text("TAILSPOT")
                            .font(Brand.Font.mono(fixedSize: 11, weight: .bold))
                            .tracking(2)
                            .foregroundStyle(Brand.Color.textPrimary)
                    }
                }
                Text(handle.map { "@\($0)’s sky" } ?? "My sky")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xC6D4E4))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 0)
                Text(Self.caption(wrapped))
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: 0xC6D4E4))
                    .padding(.bottom, 12)
                if wrapped.planeCount < Self.fewPlanes { star } else { totals }
                Text("tailspot.app")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Brand.Color.textPrimary)
                    .padding(.top, 20)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 24)
        }
        .frame(width: Self.canvas.width, height: Self.canvas.height)
    }

    private var star: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle().fill(WrappedInk.light(wrapped.star.rarity)).frame(width: 7, height: 7)
                Text(Self.starLabel(wrapped))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xD5DFEB))
            }
            Text(wrapped.star.name)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Brand.Color.textPrimary)
                .minimumScaleFactor(0.6)
            Text("\(wrapped.star.title), \(YearWrappedDates.day(wrapped.star.dayKey))")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(hex: 0xD5DFEB))
        }
        .lineLimit(1)
    }

    private var totals: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Self.stats(wrapped)) { stat in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Brand.monoTight(stat.value, size: 28))
                            .font(Brand.Font.mono(fixedSize: 28, weight: .bold))
                            .foregroundStyle(Brand.Color.textPrimary)
                        Text(stat.label)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color(hex: 0xD5DFEB))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 7) {
                Circle().fill(WrappedInk.light(wrapped.star.rarity)).frame(width: 7, height: 7)
                Text("\(Self.starLabel(wrapped)): \(wrapped.star.name)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Brand.Color.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
        }
    }
}
