//
//  WrappedViews.swift
//  Tailspot
//
//  The screens for Tailspot Wrapped (data and rules: Wrapped.swift):
//   - WrappedBanner: one row above the Hangar's segment switcher, in season.
//   - WrappedEntryRow: the door on Profile, in season.
//   - WrappedStoryHost: builds the year off the main thread, then shows
//     WrappedStory, a full-screen tap-through story. Tap the right of the
//     screen for the next page, the left for the one before; the X closes.
//   - WrappedBoardingPass / WrappedShareImage: the last page, a boarding
//     pass for the year, and the 9:16 picture that shares it.
//
//  The look borrows the catch reveal's vocabulary (RP palette, split-flap
//  tiles, rarity frames), so the year reads like the catches it is made of:
//  a departures board for the top types and airlines, flight instruments for
//  the records, and a boarding pass to end on.
//
//  Motion: each page runs one clock from the moment it appears (`t`, in
//  seconds), and every element eases in on its own slice of that clock. The
//  clock stops once the page has settled. Reduce Motion skips straight to the
//  settled frame, and the split-flap tiles fade instead of tumbling.
//

import SwiftUI
import SwiftData

// MARK: - Pages

enum WrappedPage: String, CaseIterable, Identifiable {
    case cover, count, months, tiers, rarest, types, airlines, route, records, places, pass
    var id: String { rawValue }

    /// The pages this year has something to say on, in order.
    static func pages(for w: Wrapped?) -> [WrappedPage] {
        guard let w else { return [.cover] }
        var pages: [WrappedPage] = [.cover, .count]
        if w.activeMonths >= 2 { pages.append(.months) }
        pages.append(.tiers)
        pages.append(.rarest)
        if !w.topTypes.isEmpty { pages.append(.types) }
        if !w.topOperators.isEmpty { pages.append(.airlines) }
        if w.longestRoute != nil { pages.append(.route) }
        if w.highest != nil || w.fastest != nil || w.closest != nil { pages.append(.records) }
        if !w.countries.isEmpty || w.places > 0 { pages.append(.places) }
        pages.append(.pass)
        return pages
    }

    /// Seconds after appearing when the page's last animation lands.
    var settleTime: Double {
        switch self {
        case .cover: 3.2
        case .types, .airlines: 2.8
        case .route: 3.0
        default: 2.4
        }
    }
}

// MARK: - Shared look

enum WrappedLook {
    /// The year's palette leans on the reveal's near-black so photos and
    /// tier colours carry; each page adds one accent.
    static let ground = RP.bg

    static let monthLetters: [String] = {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = .current
        let s = cal.veryShortStandaloneMonthSymbols
        return s.count == 12 ? s : ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]
    }()

    static func monthName(_ index: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = .current
        let s = cal.standaloneMonthSymbols
        return index < s.count ? s[index] : ""
    }

    /// "Aug 14" for a day key, in the device locale. The key is a local
    /// calendar day, so it is formatted in UTC to stay that day.
    static func shortDate(_ key: String) -> String {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return key }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        guard let date = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
        else { return key }
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.timeZone = .gmt
        style.locale = .current
        return date.formatted(style)
    }

    nonisolated static func countryName(_ code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? code
    }

    static var handle: String? {
        guard let h = UserDefaults.standard.string(forKey: SpotterHandle.storageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty else { return nil }
        return h
    }
}

/// A number in B612 Mono with its "," and "." pulled tight (Brand.monoTight):
/// monospace gives punctuation a full digit cell, so "7,425" read "7, 425".
private func monoNumber(_ s: String, size: CGFloat, weight: Font.Weight = .bold) -> Text {
    Text(Brand.monoTight(s, size: size)).font(Brand.Font.mono(fixedSize: size, weight: weight))
}

/// Fades and lifts an element in over its own slice of the page clock.
private struct WrappedRise: ViewModifier {
    let t: Double
    let at: Double
    var distance: CGFloat = 14

    func body(content: Content) -> some View {
        let p = ss(at, at + 0.5, t)
        content
            .opacity(p)
            .offset(y: (1 - p) * distance)
    }
}

private extension View {
    func rise(_ t: Double, at: Double, distance: CGFloat = 14) -> some View {
        modifier(WrappedRise(t: t, at: at, distance: distance))
    }
}

/// The small mono label at the top of each page: "02 · THE COUNT".
private struct WrappedEyebrow: View {
    let text: String
    var tint: Color = Brand.Color.cyan

    var body: some View {
        Text(text)
            .font(Brand.Font.mono(fixedSize: 11, weight: .bold))
            .tracking(1.8)
            .foregroundStyle(tint)
    }
}

/// A row of split-flap tiles sized to fit `width`.
private struct WrappedFlap: View {
    let text: String
    let t: Double
    var start: Double = 0.2
    var span: Double = 0.7
    var maxSize: CGFloat = 64
    var width: CGFloat = 320
    var color: Color = RP.ink
    var reduceMotion: Bool = false

    var body: some View {
        let n = CGFloat(max(text.count, 1))
        let gap = max(2, maxSize * 0.06)
        // Tile width ≈ 0.74 of the glyph size; fit the row in `width`.
        let cw = min(maxSize * 0.74, (width - gap * (n - 1)) / n)
        let fs = cw / 0.74
        FlapRow(text: text, t: t, startT: start, spanT: span, fs: fs, cw: cw, gap: gap,
                reduceMotion: reduceMotion, color: color)
    }
}

/// The year a full-screen cover was opened for. The cover is keyed to this,
/// not to the entry point's live state, so a recompute behind it (a catch
/// count change, a day rollover) can't blank it.
struct WrappedOpening: Identifiable, Equatable {
    let year: Int
    var id: Int { year }
}

// MARK: - Story host

/// Builds the year from the Hangar, then shows the story. The cover needs
/// only the year, so it is up at once and the rest of the pages join when
/// the build lands (a big Hangar takes a moment).
struct WrappedStoryHost: View {
    let year: Int
    let catches: [Catch]
    /// Where it was opened from, for telemetry ("hangar", "profile").
    let via: String
    var onFinished: () -> Void = {}

    @Environment(\.modelContext) private var modelContext
    @State private var wrapped: Wrapped?

    var body: some View {
        WrappedStory(year: year, wrapped: wrapped, via: via, onFinished: onFinished)
            .task {
                let year = year
                // The whole-Hangar walk runs on a private context off the
                // main thread (HangarBackgroundWork). It sees saved rows only,
                // so if the screen holds more (a catch not saved yet), build
                // from the screen's rows instead, still counting off main.
                let (seen, built) = await HangarBackgroundWork.withAllCatches(in: modelContext.container) { rows in
                    (rows.count, Wrapped.build(year: year, rows: WrappedRow.rows(year: year, from: rows)))
                }
                var result = built
                if seen < catches.count {
                    let rows = WrappedRow.rows(year: year, from: catches)
                    result = await Task.detached(priority: .userInitiated) {
                        Wrapped.build(year: year, rows: rows)
                    }.value
                }
                wrapped = result
                // Decode the catch-of-the-year photo now, off main, so page 5
                // doesn't decode a full camera still in its first frame.
                if let name = result?.rarest.photoFilename,
                   let url = CatchPhotoStore.fileURL(forFilename: name) {
                    await RevealPhoto.preloadDecoded(url: url)
                }
            }
    }
}

// MARK: - Story

struct WrappedStory: View {
    let year: Int
    let wrapped: Wrapped?
    var via: String = "hangar"
    var onFinished: () -> Void = {}
    /// Start somewhere other than the cover (snapshot tests).
    var startPage: WrappedPage = .cover
    /// A fixed page clock instead of the live one (snapshot tests render the
    /// settled frame).
    var fixedClock: Double? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    @State private var pageStart = Date()
    @State private var settled = false
    @State private var shareItems: ShareItems?
    @State private var rendering = false
    @State private var viewedPages = Set<WrappedPage>()
    /// Pauses the page clock once the page has settled. One per visit, and
    /// cancelled on the next, so an old visit's timer can't freeze a new one.
    @State private var settleTask: Task<Void, Never>?

    private struct ShareItems: Identifiable {
        let id = UUID()
        let items: [Any]
    }

    private var pages: [WrappedPage] { WrappedPage.pages(for: wrapped) }
    private var page: WrappedPage { pages[min(index, pages.count - 1)] }

    var body: some View {
        ZStack {
            WrappedBackdrop(page: page, wrapped: wrapped, reduceMotion: reduceMotion)
                .ignoresSafeArea()

            // The page clock. Paused once the page has settled, so a reader
            // lingering on a page costs nothing.
            TimelineView(.animation(paused: settled || reduceMotion || fixedClock != nil)) { ctx in
                let t = fixedClock ?? (reduceMotion ? 100 : ctx.date.timeIntervalSince(pageStart))
                pageView(page, t: t)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 70)
                    .padding(.bottom, 28)
            }
            .id(page)
            .transition(.opacity)

            tapZones
            chrome
        }
        .background(WrappedLook.ground.ignoresSafeArea())
        // The pages are composed to the screen; past this size their copy
        // would push the numbers off it.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .statusBarHidden()
        .sensoryFeedback(.selection, trigger: index)
        .onAppear {
            if let i = pages.firstIndex(of: startPage) { index = i }
            pageDidAppear()
        }
        .onChange(of: wrapped) { _, _ in
            // The build landed: the story gains its pages behind the cover.
            if index >= pages.count { index = pages.count - 1 }
            // The cover's view waits for this, so it carries the real count.
            if page == .cover { reportView(.cover) }
        }
        .sheet(item: $shareItems) { share in
            ActivityShareSheet(items: share.items) { method in
                if let method {
                    var props = wrapped.map(WrappedTelemetry.properties) ?? [:]
                    props["method"] = .string(method)
                    props["via"] = .string(via)
                    WrappedTelemetry.fire(WrappedTelemetry.sharedEvent, year: year, props)
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: Navigation

    private var tapZones: some View {
        HStack(spacing: 0) {
            Button(action: back) { Color.clear.contentShape(.rect) }
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Previous page")
                .disabled(index == 0)
            Button(action: next) { Color.clear.contentShape(.rect) }
                .frame(maxWidth: .infinity)
                .layoutPriority(1)
                .containerRelativeFrame(.horizontal) { w, _ in w * 0.64 }
                .accessibilityLabel("Next page")
        }
        .buttonStyle(.plain)
        // The pass page's buttons sit above the zones (see `chrome`), and
        // there is nothing after it, so the zones step aside for touch and
        // for VoiceOver.
        .allowsHitTesting(page != .pass)
        .accessibilityHidden(page == .pass)
    }

    private func next() {
        guard page != .pass else { return }
        guard index + 1 < pages.count else { return }
        go(to: index + 1)
    }

    private func back() {
        guard index > 0 else { return }
        go(to: index - 1)
    }

    private func go(to i: Int) {
        withAnimation(.easeInOut(duration: 0.28)) { index = i }
        pageDidAppear()
        // VoiceOver stays on the tap zone otherwise and never reads the new page.
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    private func pageDidAppear() {
        pageStart = Date()
        settled = false
        let settle = page.settleTime
        settleTask?.cancel()
        settleTask = Task {
            try? await Task.sleep(for: .seconds(settle + 0.2))
            if !Task.isCancelled { settled = true }
        }
        // The cover reports once the year has built (see onChange).
        if page == .cover && wrapped == nil { return }
        reportView(page)
    }

    private func reportView(_ p: WrappedPage) {
        guard viewedPages.insert(p).inserted else { return }
        WrappedTelemetry.fire(WrappedTelemetry.pageViewedEvent, year: year, [
            "page": .string(p.rawValue),
            "page_index": .int(index),
            "page_count": .int(pages.count),
        ])
        if p == .pass {
            var props = wrapped.map(WrappedTelemetry.properties) ?? [:]
            props["via"] = .string(via)
            WrappedTelemetry.fire(WrappedTelemetry.completedEvent, year: year, props)
            onFinished()
        }
    }

    private func close() {
        dismiss()
    }

    // MARK: Chrome

    private var chrome: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                WrappedProgress(count: pages.count, index: index, loading: wrapped == nil)
                ChromeButton(.close, accessibilityLabel: "Close Wrapped") { close() }
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .padding(.top, 8)
            Spacer()
            if page == .pass, let wrapped {
                passActions(wrapped)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
            }
        }
    }

    private func passActions(_ w: Wrapped) -> some View {
        VStack(spacing: 10) {
            Button { share(w) } label: {
                HStack(spacing: 8) {
                    if rendering {
                        ProgressView().tint(Brand.Color.bgPrimary)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Text("Share my year")
                }
                .font(Brand.Font.button)
                .foregroundStyle(Brand.Color.bgPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Brand.Color.cyan, in: .rect(cornerRadius: Brand.Radius.row))
            }
            .buttonStyle(.plain)
            .disabled(rendering)

            Button { go(to: 0) } label: {
                Label("Watch again", systemImage: "arrow.counterclockwise")
                    .font(Brand.Font.button)
                    .foregroundStyle(Brand.Color.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Brand.Color.textPrimary.opacity(0.08),
                                in: .rect(cornerRadius: Brand.Radius.row))
            }
            .buttonStyle(.plain)
        }
    }

    private func share(_ w: Wrapped) {
        rendering = true
        Task {
            await Task.yield()
            var items: [Any] = []
            if let image = WrappedShareImage.render(w) { items.append(image) }
            items.append(WrappedShareImage.message(w))
            rendering = false
            shareItems = ShareItems(items: items)
        }
    }

    // MARK: Page bodies

    @ViewBuilder
    private func pageView(_ p: WrappedPage, t: Double) -> some View {
        let number = String(format: "%02d", (pages.firstIndex(of: p) ?? 0) + 1)
        switch p {
        case .cover:
            WrappedCoverPage(year: year, t: t, loading: wrapped == nil, reduceMotion: reduceMotion)
        case .pass:
            if let wrapped { WrappedPassPage(w: wrapped, t: t, reduceMotion: reduceMotion) }
        default:
            if let wrapped {
                WrappedPageBody(page: p, number: number, w: wrapped, t: t, reduceMotion: reduceMotion)
            }
        }
    }
}

// MARK: - Progress

/// One segment per page, like a story. Filled behind, lit on the current
/// page, dim ahead. While the year is still building, a single segment
/// breathes so the cover doesn't claim to be the whole story.
private struct WrappedProgress: View {
    let count: Int
    let index: Int
    let loading: Bool

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(Brand.Color.textPrimary.opacity(i <= index ? 0.92 : 0.22))
                    .frame(height: 3)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: index)
        .animation(.easeInOut(duration: 0.25), value: count)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loading ? "Loading your year" : "Page \(index + 1) of \(count)")
    }
}

// MARK: - Backdrop

/// The sky behind every page: near-black, a soft glow in the page's accent
/// from the top, and a faint drift of star points. The glow eases between
/// pages so the colour change reads as the light changing, not a cut.
private struct WrappedBackdrop: View {
    let page: WrappedPage
    let wrapped: Wrapped?
    let reduceMotion: Bool

    private var accent: Color {
        guard let w = wrapped else { return Brand.Color.cyan }
        switch page {
        case .tiers: return w.topTier.tint
        case .rarest: return w.rarest.rarity.tint
        case .pass: return w.topTier == .common ? Brand.Color.cyan : w.topTier.tint
        case .records: return Brand.Color.ledgerGold
        case .places: return Brand.Color.alertNormal
        default: return Brand.Color.cyan
        }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                WrappedLook.ground
                RadialGradient(colors: [accent.opacity(0.26), accent.opacity(0.06), .clear],
                               center: .top, startRadius: 0, endRadius: geo.size.height * 0.62)
                RadialGradient(colors: [accent.opacity(0.10), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: geo.size.width)
                WrappedStars(reduceMotion: reduceMotion)
                    .opacity(0.55)
            }
            .animation(.easeInOut(duration: 0.6), value: page)
        }
    }
}

/// Fixed star points (seeded, so every open is the same sky) that drift a
/// few points over a minute.
private struct WrappedStars: View {
    let reduceMotion: Bool

    private static let points: [(x: Double, y: Double, r: Double, a: Double)] = {
        var rng = SplitMix(seed: 2026)
        return (0..<70).map { _ in
            (rng.unit(), rng.unit(), 0.5 + rng.unit() * 1.1, 0.15 + rng.unit() * 0.55)
        }
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: reduceMotion)) { ctx in
            let drift = reduceMotion ? 0 : ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) / 60
            Canvas { g, size in
                for p in Self.points {
                    let x = (p.x + drift * 0.04).truncatingRemainder(dividingBy: 1) * size.width
                    let y = p.y * size.height
                    g.fill(Path(ellipseIn: CGRect(x: x, y: y, width: p.r, height: p.r)),
                           with: .color(.white.opacity(p.a)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Tiny deterministic generator for the backdrop and the barcode.
nonisolated struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

// MARK: - Cover

private struct WrappedCoverPage: View {
    let year: Int
    let t: Double
    let loading: Bool
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack {
                WrappedContrail(progress: ss(0.1, 1.9, t))
                    .frame(width: geo.size.width + 48, height: geo.size.height * 0.62)
                    .offset(x: -24, y: geo.size.height * 0.05)
                    .opacity(0.9)

                VStack(spacing: 0) {
                    Spacer()
                    HStack(spacing: 8) {
                        HangarGlyph(tint: Brand.Color.cyan)
                            .frame(width: 18, height: 18)
                        Text("TAILSPOT")
                            .font(Brand.Font.mono(fixedSize: 13, weight: .bold))
                            .tracking(3)
                            .foregroundStyle(RP.ink)
                    }
                    .rise(t, at: 0.0)

                    WrappedFlap(text: String(year), t: t, start: 0.35, span: 0.9, maxSize: 86,
                                width: geo.size.width * 0.82, reduceMotion: reduceMotion)
                        .padding(.top, 22)

                    Text("WRAPPED")
                        .font(Brand.Font.mono(fixedSize: 15, weight: .bold))
                        .tracking(9)
                        .foregroundStyle(Brand.Color.cyan)
                        .padding(.top, 18)
                        .rise(t, at: 1.35)

                    Text("Your year in the sky")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(RP.muted)
                        .padding(.top, 14)
                        .rise(t, at: 1.6)

                    Spacer()
                    Spacer()

                    Group {
                        if loading {
                            HStack(spacing: 8) {
                                ProgressView().tint(RP.muted)
                                Text("Reading your Hangar")
                            }
                        } else {
                            HStack(spacing: 6) {
                                Text("Tap to begin")
                                // Its own repeating nudge: the page clock stops
                                // once the cover settles. Symbol effects honour
                                // Reduce Motion on their own.
                                Image(systemName: "chevron.right")
                                    .symbolEffect(.wiggle.right, options: .repeat(.periodic(delay: 1.6)))
                            }
                        }
                    }
                    .font(Brand.Font.body.weight(.semibold))
                    .foregroundStyle(RP.muted)
                    .rise(t, at: 2.2)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tailspot Wrapped \(year). Your year in the sky.")
    }
}

/// A contrail drawn across the cover: a long shallow curve from the lower
/// left, with a small plane at its head.
private struct WrappedContrail: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let path = Path { p in
                p.move(to: CGPoint(x: 0, y: h * 0.95))
                p.addCurve(to: CGPoint(x: w, y: h * 0.06),
                           control1: CGPoint(x: w * 0.42, y: h * 0.92),
                           control2: CGPoint(x: w * 0.58, y: h * 0.22))
            }
            let head = path.trimmedPath(from: 0, to: max(progress, 0.001)).currentPoint ?? .zero
            let behind = path.trimmedPath(from: 0, to: max(progress - 0.01, 0.0005)).currentPoint ?? .zero
            let angle = atan2(head.y - behind.y, head.x - behind.x)
            ZStack {
                path.trimmedPath(from: max(0, progress - 0.55), to: progress)
                    .stroke(
                        LinearGradient(colors: [.clear, Brand.Color.cyan.opacity(0.08), Brand.Color.cyan.opacity(0.55)],
                                       startPoint: .bottomLeading, endPoint: .topTrailing),
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .blur(radius: 0.6)
                if progress > 0.002 && progress < 0.999 {
                    Image(systemName: "airplane")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(RP.ink)
                        .rotationEffect(.radians(angle))
                        .position(head)
                        .shadow(color: Brand.Color.cyan.opacity(0.7), radius: 6)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Story pages

private struct WrappedPageBody: View {
    let page: WrappedPage
    let number: String
    let w: Wrapped
    let t: Double
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 0) {
                content(width: geo.size.width)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        switch page {
        case .count: countPage(width)
        case .months: monthsPage(width)
        case .tiers: tiersPage(width)
        case .rarest: rarestPage(width)
        case .types: typesPage(width)
        case .airlines: airlinesPage(width)
        case .route: routePage(width)
        case .records: recordsPage(width)
        case .places: placesPage(width)
        case .cover, .pass: EmptyView()
        }
    }

    // MARK: Pieces

    private func eyebrow(_ title: String, tint: Color = Brand.Color.cyan) -> some View {
        WrappedEyebrow(text: "\(number) · \(title)", tint: tint)
            .rise(t, at: 0, distance: 6)
    }

    private func headline(_ s: String, at: Double = 0.12) -> some View {
        Text(s)
            .brandDisplayFont()
            .foregroundStyle(RP.ink)
            .lineLimit(3)
            .minimumScaleFactor(0.75)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 14)
            .rise(t, at: at)
    }

    private func note(_ s: String, at: Double) -> some View {
        Text(s)
            .font(.body)
            .foregroundStyle(RP.muted)
            .fixedSize(horizontal: false, vertical: true)
            .rise(t, at: at)
    }

    private func stat(_ value: String, _ label: String, at: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            monoNumber(value, size: 26)
                .foregroundStyle(RP.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(Brand.Font.mono(fixedSize: 10, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(RP.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .rise(t, at: at)
    }

    /// A number counted up over the page clock.
    private func counted(_ n: Int, from: Double, over: Double = 1.0) -> String {
        Int((Double(n) * ss(from, from + over, t)).rounded()).formatted()
    }

    // MARK: 02 · The count

    private func countPage(_ width: CGFloat) -> some View {
        // Plain digits: a comma would take a whole tile.
        let flapText = String(w.catchCount)
        return VStack(alignment: .leading, spacing: 0) {
            eyebrow("THE COUNT")
            Spacer(minLength: 0)
            Text("This year you caught")
                .font(.title3.weight(.semibold))
                .foregroundStyle(RP.muted)
                .rise(t, at: 0.1)
            WrappedFlap(text: flapText, t: t, start: 0.3, span: 0.8, maxSize: 92,
                        width: width, reduceMotion: reduceMotion)
                .padding(.top, 18)
            Text(w.catchCount == 1 ? "PLANE" : "PLANES")
                .font(Brand.Font.mono(fixedSize: 16, weight: .bold))
                .tracking(6)
                .foregroundStyle(Brand.Color.cyan)
                .padding(.top, 14)
                .rise(t, at: 1.1)
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 14) {
                stat(counted(w.airframes, from: 1.3), w.airframes == 1 ? "AIRFRAME" : "AIRFRAMES", at: 1.3)
                stat(counted(w.types, from: 1.45), w.types == 1 ? "TYPE" : "TYPES", at: 1.45)
                stat(counted(w.activeDays, from: 1.6), w.activeDays == 1 ? "DAY OUT" : "DAYS OUT", at: 1.6)
            }
            Rectangle().fill(RP.rule).frame(height: 1).padding(.vertical, 18)
                .rise(t, at: 1.7)
            note(newCopy, at: 1.85)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This year you caught \(CountCopy.phrase(w.catchCount, singular: "plane")). "
            + "\(CountCopy.phrase(w.airframes, singular: "airframe")), \(CountCopy.phrase(w.types, singular: "type")), "
            + "\(CountCopy.phrase(w.activeDays, singular: "day")) out spotting. \(newCopy)")
    }

    private var newCopy: String {
        switch w.newAirframes {
        case 0: "Every one was an old friend."
        case w.airframes: w.airframes == 1 ? "It was new to your Hangar." : "Every one was new to your Hangar."
        case 1: "One of them was new to your Hangar."
        default: "\(w.newAirframes.formatted()) of them were new to your Hangar."
        }
    }

    // MARK: 03 · Months

    private func monthsPage(_ width: CGFloat) -> some View {
        let peak = max(w.monthCounts.max() ?? 1, 1)
        let best = w.busiestMonth ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            eyebrow("THE CALENDAR")
            headline("Your busiest month was \(WrappedLook.monthName(best))")
            note("\(CountCopy.phrase(w.monthCounts[best], singular: "plane")) in one month.", at: 0.3)
                .padding(.top, 8)
            Spacer(minLength: 20)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(0..<12, id: \.self) { m in
                    let n = w.monthCounts[m]
                    let grow = ss(0.45 + Double(m) * 0.06, 1.05 + Double(m) * 0.06, t)
                    VStack(spacing: 8) {
                        Text(n > 0 ? "\(n)" : "")
                            .font(Brand.Font.mono(fixedSize: 10, weight: .bold))
                            .foregroundStyle(m == best ? RP.ink : RP.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .opacity(grow)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(n == 0 ? AnyShapeStyle(RP.rule)
                                  : m == best ? AnyShapeStyle(LinearGradient(
                                        colors: [Brand.Color.cyan, Brand.Color.cyan.opacity(0.55)],
                                        startPoint: .top, endPoint: .bottom))
                                  : AnyShapeStyle(Brand.Color.cyan.opacity(0.32)))
                            .frame(height: n == 0 ? 3 : max(6, 230 * CGFloat(n) / CGFloat(peak) * grow))
                            .shadow(color: m == best ? Brand.Color.cyan.opacity(0.5 * grow) : .clear, radius: 10)
                        Text(WrappedLook.monthLetters[m])
                            .font(Brand.Font.mono(fixedSize: 11, weight: .bold))
                            .foregroundStyle(m == best ? Brand.Color.cyan : RP.muted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 280, alignment: .bottom)
            Spacer(minLength: 20)
            HStack(alignment: .top, spacing: 14) {
                if let day = w.busiestDayKey {
                    stat(WrappedLook.shortDate(day).uppercased(), "BUSIEST DAY · \(w.busiestDayCount)", at: 1.6)
                }
                stat(w.longestRun.formatted(), w.longestRun == 1 ? "DAY IN A ROW" : "DAYS IN A ROW", at: 1.75)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your busiest month was \(WrappedLook.monthName(best)), "
            + "with \(CountCopy.phrase(w.monthCounts[best], singular: "plane")). "
            + "Longest run: \(CountCopy.phrase(w.longestRun, singular: "day")) in a row.")
    }

    // MARK: 04 · Tiers

    private func tiersPage(_ width: CGFloat) -> some View {
        let peak = max(w.tierCounts.max() ?? 1, 1)
        let tiers = Array(Rarity.allCases.reversed())
        return VStack(alignment: .leading, spacing: 0) {
            eyebrow("THE SPECTRUM", tint: w.topTier.textTint)
            headline(tiersHeadline)
            note(tiersNote, at: 0.3)
                .padding(.top, 8)
            Spacer(minLength: 24)
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(tiers.enumerated()), id: \.element) { i, tier in
                    let n = w.count(tier)
                    let start = 0.5 + Double(i) * 0.12
                    let grow = ss(start, start + 0.7, t)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(tier.label)
                                .font(Brand.Font.mono(fixedSize: 12, weight: .bold))
                                .tracking(1.6)
                                .foregroundStyle(n > 0 ? tier.textTint : RP.muted)
                            Spacer()
                            monoNumber(Int((Double(n) * grow).rounded()).formatted(), size: 15)
                                .foregroundStyle(n > 0 ? RP.ink : RP.muted)
                                .monospacedDigit()
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(RP.rule)
                                if n > 0 {
                                    Capsule()
                                        .fill(tier.tint)
                                        // Square-root scale: on a linear one a year's few
                                        // Epics vanish beside hundreds of Commons.
                                        .frame(width: max(8, geo.size.width * CGFloat((Double(n) / Double(peak)).squareRoot()) * grow))
                                        .shadow(color: tier.tint.opacity(tier.basePoints >= Rarity.epic.basePoints ? 0.7 : 0.25),
                                                radius: tier.basePoints >= Rarity.epic.basePoints ? 8 : 3)
                                }
                            }
                        }
                        .frame(height: 8)
                    }
                    .rise(t, at: start - 0.1, distance: 8)
                }
            }
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tiersHeadline + ". " + Rarity.allCases.reversed()
            .map { "\($0.label.capitalized) \(w.count($0))" }.joined(separator: ", "))
    }

    private var tiersHeadline: String {
        switch w.aboveCommon {
        case 0: "A year of trusty workhorses"
        case 1: "One catch rarer than Common"
        default: "\(w.aboveCommon.formatted()) catches rarer than Common"
        }
    }

    private var tiersNote: String {
        let top = w.topTier
        let n = w.count(top)
        switch top {
        case .common: return "Every catch counts. The rare ones are out there."
        case .legendary: return n == 1 ? "Including one Legendary. Not many can say that."
                                       : "Including \(n) Legendaries. Not many can say that."
        default: return "Your rarest tier this year: \(top.label.capitalized)."
        }
    }

    // MARK: 05 · Rarest

    private func rarestPage(_ width: CGFloat) -> some View {
        let m = w.rarest
        let url = m.photoFilename.flatMap { CatchPhotoStore.fileURL(forFilename: $0) }
        return VStack(alignment: .leading, spacing: 0) {
            eyebrow("CATCH OF THE YEAR", tint: m.rarity.textTint)
            Spacer(minLength: 12)
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    RevealPhoto(url: url, focus: m.focus)
                        .frame(maxWidth: .infinity)
                        .frame(height: min(width * 1.0, 360))
                        .clipped()
                        .scaleEffect(1.06 - 0.06 * ss(0.1, 2.4, t))
                    Text(m.rarity.label)
                        .font(Brand.Font.mono(fixedSize: 11, weight: .bold))
                        .tracking(1.6)
                        .foregroundStyle(Brand.Color.bgPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(m.rarity.tint, in: .rect(cornerRadius: Brand.Radius.chip))
                        .padding(14)
                        .rise(t, at: 0.9, distance: 6)
                }
                .clipped()
                VStack(alignment: .leading, spacing: 8) {
                    WrappedFlap(text: m.title, t: t, start: 0.5, span: 0.7, maxSize: 30,
                                width: width - 36, reduceMotion: reduceMotion)
                    if let type = m.typeName {
                        Text(type)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(RP.ink)
                            .lineLimit(2)
                            .rise(t, at: 1.1)
                    }
                    HStack(spacing: 10) {
                        if let route = m.route {
                            Text(route)
                        }
                        Text("CAUGHT \(WrappedLook.shortDate(m.dayKey).uppercased())")
                    }
                    .font(Brand.Font.mono(fixedSize: 12, weight: .bold))
                    .foregroundStyle(RP.muted)
                    .rise(t, at: 1.25)
                }
                .padding(18)
            }
            .background(RP.bg)
            .clipShape(.rect(cornerRadius: Brand.Radius.hero))
            .overlay(CatchRarityBorder(rarity: m.rarity, cornerRadius: Brand.Radius.hero, emphasis: 0.8))
            .shadow(color: m.rarity.tint.opacity(0.28), radius: 24)
            .rise(t, at: 0.15, distance: 24)
            Spacer(minLength: 12)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Catch of the year: "
            + [m.title, m.typeName, m.rarity.label.capitalized, m.route].compactMap { $0 }.joined(separator: ", ")
            + ". Caught \(WrappedLook.shortDate(m.dayKey)).")
    }

    // MARK: 06 · Types / 07 · Airlines

    private func typesPage(_ width: CGFloat) -> some View {
        let top = w.topTypes[0]
        // A plane of the year needs a repeat; with every type caught once
        // the board is a list of firsts, and says so.
        let repeated = top.count > 1
        return VStack(alignment: .leading, spacing: 0) {
            eyebrow(repeated ? "PLANE OF THE YEAR" : "THE FLEET")
            headline(repeated ? top.name : "A different plane every time")
            note(repeated ? leaderNote(w.topTypes, unit: "time", flourish: "The one you just kept seeing.")
                          : "\(CountCopy.phrase(w.types, singular: "type")), each caught once.", at: 0.3)
                .padding(.top, 8)
            Spacer(minLength: 20)
            WrappedBoard(title: "TYPE", rows: w.topTypes, t: t, width: width, reduceMotion: reduceMotion)
            Spacer(minLength: 20)
            note(typesNote, at: 2.0)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((repeated ? "Plane of the year: \(top.name), caught \(CountCopy.phrase(top.count, singular: "time")). "
                                      : "A different plane every time. ")
            + "Top types: " + w.topTypes.map { "\($0.name) \($0.count)" }.joined(separator: ", "))
    }

    /// The line under a board's winner. The flourish is for a clear habit
    /// (five or more); a narrow lead or a tie gets the plain fact.
    private func leaderNote(_ rows: [Wrapped.Ranked], unit: String, flourish: String) -> String {
        guard let top = rows.first else { return "" }
        let n = unit == "flight" ? "\(CountCopy.phrase(top.count, singular: "flight")) caught"
                                 : "Caught \(CountCopy.phrase(top.count, singular: unit))"
        if rows.count > 1, rows[1].count == top.count { return "\(n), tied for the most." }
        return top.count >= 5 ? "\(n). \(flourish)" : "\(n), more than any other."
    }

    private var typesNote: String {
        let types = CountCopy.phrase(w.types, singular: "different type", plural: "different types")
        if w.newTypes == 0 { return "\(types) this year." }
        if w.newTypes == w.types {
            return w.types == 1 ? "\(types) this year, and it was new to your Hangar."
                                : "\(types) this year, every one new to your Hangar."
        }
        return w.newTypes == 1 ? "\(types) this year, one of them new to your Hangar."
                               : "\(types) this year, \(w.newTypes.formatted()) of them new to your Hangar."
    }

    private func airlinesPage(_ width: CGFloat) -> some View {
        let top = w.topOperators[0]
        let repeated = top.count > 1
        return VStack(alignment: .leading, spacing: 0) {
            eyebrow(repeated ? "TOP AIRLINE" : "THE AIRLINES")
            headline(repeated ? top.name : "A different airline every time")
            note(repeated ? leaderNote(w.topOperators, unit: "flight", flourish: "Loyal to the end.")
                          : "\(CountCopy.phrase(w.operators, singular: "airline")), one flight each.", at: 0.3)
                .padding(.top, 8)
            Spacer(minLength: 20)
            WrappedBoard(title: "AIRLINE", rows: w.topOperators, t: t, width: width, reduceMotion: reduceMotion)
            Spacer(minLength: 20)
            note(airlinesNote, at: 2.0)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((repeated ? "Top airline: \(top.name), \(CountCopy.phrase(top.count, singular: "flight")). "
                                      : "A different airline every time. ")
            + "Top airlines: " + w.topOperators.map { "\($0.name) \($0.count)" }.joined(separator: ", "))
    }

    private var airlinesNote: String {
        let airlines = CountCopy.phrase(w.operators, singular: "airline")
        return w.privateCount > 0
            ? "\(airlines) in all, plus \(CountCopy.phrase(w.privateCount, singular: "private or other flight"))."
            : "\(airlines) in all."
    }

    // MARK: 08 · Route

    private func routePage(_ width: CGFloat) -> some View {
        let r = w.longestRoute!
        let units = UnitPreferences.shared.distance
        let distance = units.value(meters: r.meters)
        let shown = Int((distance * ss(1.0, 2.2, t)).rounded())
        return VStack(alignment: .leading, spacing: 0) {
            eyebrow("THE LONG HAUL")
            headline("The farthest flight you caught")
            note("\(r.title), from \(r.fromCity) to \(r.toCity).", at: 0.3)
                .padding(.top, 8)
            Spacer(minLength: 16)
            WrappedRouteArc(from: r.from, to: r.to, t: t, width: width, reduceMotion: reduceMotion)
                .frame(height: 200)
            Spacer(minLength: 16)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                monoNumber(shown.formatted(), size: 54)
                    .foregroundStyle(RP.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(units.symbol.uppercased())
                    .font(Brand.Font.mono(fixedSize: 18, weight: .bold))
                    .foregroundStyle(Brand.Color.cyan)
            }
            .rise(t, at: 0.9)
            Text("AIRPORT TO AIRPORT")
                .font(Brand.Font.mono(fixedSize: 10, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(RP.muted)
                .padding(.top, 4)
                .rise(t, at: 1.0)
            Rectangle().fill(RP.rule).frame(height: 1).padding(.vertical, 18)
                .rise(t, at: 1.9)
            note("Your catches flew to and from \(CountCopy.phrase(w.airports, singular: "airport")) this year.",
                 at: 2.1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The farthest flight you caught: \(r.title), from \(r.fromCity) to \(r.toCity), "
            + "\(Int(distance.rounded()).formatted()) \(units.symbol).")
    }

    // MARK: 09 · Records

    private func recordsPage(_ width: CGFloat) -> some View {
        let units = UnitPreferences.shared
        return VStack(alignment: .leading, spacing: 0) {
            eyebrow("THE RECORDS", tint: Brand.Color.ledgerGold)
            headline("Your personal bests")
            Spacer(minLength: 20)
            VStack(spacing: 12) {
                if let h = w.highest, let v = h.value {
                    WrappedInstrument(label: "HIGHEST", glyph: "arrow.up.to.line",
                                      value: units.altitude.value(meters: v), unit: units.altitude.symbol,
                                      moment: h, t: t, at: 0.4, reduceMotion: reduceMotion)
                }
                if let f = w.fastest, let v = f.value {
                    WrappedInstrument(label: "FASTEST", glyph: "gauge.with.dots.needle.67percent",
                                      value: units.speed.value(mps: v), unit: units.speed.symbol,
                                      moment: f, t: t, at: 0.65, reduceMotion: reduceMotion)
                }
                if let c = w.closest, let v = c.value {
                    WrappedInstrument(label: "CLOSEST", glyph: "scope",
                                      value: units.distance.value(meters: v), unit: units.distance.symbol,
                                      decimals: 1, moment: c, t: t, at: 0.9, reduceMotion: reduceMotion)
                }
            }
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
    }

    // MARK: 10 · Places

    private func placesPage(_ width: CGFloat) -> some View {
        let names = w.countries.map(WrappedLook.countryName)
        return VStack(alignment: .leading, spacing: 0) {
            eyebrow("THE MAP", tint: Brand.Color.alertNormal)
            headline(placesHeadline(names))
            if let place = w.topPlace {
                note("Most catches from \(place.name): \(CountCopy.phrase(place.count, singular: "catch", plural: "catches")).",
                     at: 0.3)
                    .padding(.top, 8)
            }
            Spacer(minLength: 24)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(names.prefix(6).enumerated()), id: \.offset) { i, name in
                    HStack(spacing: 14) {
                        Text(String(format: "%02d", i + 1))
                            .font(Brand.Font.mono(fixedSize: 12, weight: .bold))
                            .foregroundStyle(RP.muted)
                        Text(name)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(RP.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Spacer()
                        // `Catch.country` is an ISO code when the geocoder had
                        // one, else a display name; only a code gets the tag.
                        if w.countries[i].count <= 3 {
                            Text(w.countries[i].uppercased())
                                .font(Brand.Font.mono(fixedSize: 12, weight: .bold))
                                .foregroundStyle(Brand.Color.alertNormal)
                        }
                    }
                    .padding(.vertical, 13)
                    .overlay(alignment: .bottom) { Rectangle().fill(RP.rule).frame(height: 1) }
                    .rise(t, at: 0.5 + Double(i) * 0.14, distance: 8)
                }
            }
            if names.count > 6 {
                note("and \(names.count - 6) more.", at: 1.4).padding(.top, 10)
            }
            Spacer(minLength: 20)
            HStack(alignment: .top, spacing: 14) {
                stat(counted(w.places, from: 1.4, over: 0.6), w.places == 1 ? "PLACE" : "PLACES", at: 1.4)
                if w.places > 1 {
                    stat(counted(w.awayFromTopPlace, from: 1.55, over: 0.6), "CATCHES ELSEWHERE", at: 1.55)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(placesHeadline(names) + ". " + names.joined(separator: ", "))
    }

    private func placesHeadline(_ names: [String]) -> String {
        // No country name in the sentence itself: "from United States"
        // needs an article the region name doesn't carry. The list below
        // names them.
        switch names.count {
        case 0: "You spotted from \(CountCopy.phrase(w.places, singular: "place"))"
        case 1: "You spotted from one country"
        default: "You spotted from \(names.count) countries"
        }
    }
}

// MARK: - Departures board

/// The top five as a departures board: a split-flap code, the name, and
/// the count. Rows settle one after another from the top, like a board
/// refreshing.
private struct WrappedBoard: View {
    let title: String
    let rows: [Wrapped.Ranked]
    let t: Double
    let width: CGFloat
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).frame(width: 62, alignment: .leading)
                Text("NAME")
                Spacer()
                Text("CAUGHT")
            }
            .font(Brand.Font.mono(fixedSize: 9, weight: .bold))
            .tracking(1.4)
            .foregroundStyle(RP.muted)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.35))

            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                let start = 0.5 + Double(i) * 0.22
                HStack(spacing: 10) {
                    WrappedFlap(text: boardCode(row), t: t, start: start, span: 0.45, maxSize: 15,
                                width: 62, color: i == 0 ? Brand.Color.cyan : RP.ink,
                                reduceMotion: reduceMotion)
                        .frame(width: 62, alignment: .leading)
                    Text(row.name)
                        .font(.subheadline.weight(i == 0 ? .bold : .semibold))
                        .foregroundStyle(i == 0 ? RP.ink : RP.ink.opacity(0.86))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .opacity(ss(start + 0.2, start + 0.5, t))
                    Spacer(minLength: 6)
                    monoNumber(row.count.formatted(), size: 15)
                        .foregroundStyle(i == 0 ? Brand.Color.cyan : RP.muted)
                        .monospacedDigit()
                        .opacity(ss(start + 0.3, start + 0.6, t))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(i == 0 ? Brand.Color.cyan.opacity(0.07) : .clear)
                .overlay(alignment: .top) { Rectangle().fill(RP.rule).frame(height: 1) }
            }
        }
        .background(RP.flapFace.opacity(0.55))
        .clipShape(.rect(cornerRadius: Brand.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Brand.Radius.card).strokeBorder(RP.rule, lineWidth: 1))
        .rise(t, at: 0.3, distance: 10)
    }

    /// Four characters at most, so every row's tiles line up.
    private func boardCode(_ row: Wrapped.Ranked) -> String {
        let raw = (row.code ?? String(row.name.filter(\.isLetter).prefix(3))).uppercased()
        let padded = String(raw.prefix(4))
        return padded.count < 4 ? padded + String(repeating: " ", count: 4 - padded.count) : padded
    }
}

// MARK: - Route arc

private struct WrappedRouteArc: View {
    let from: String
    let to: String
    let t: Double
    let width: CGFloat
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let a = CGPoint(x: 26, y: h - 40)
            let b = CGPoint(x: w - 26, y: h - 40)
            let control = CGPoint(x: w / 2, y: -h * 0.35)
            let arc = Path { p in p.move(to: a); p.addQuadCurve(to: b, control: control) }
            let progress = ss(0.5, 1.9, t)
            let head = arc.trimmedPath(from: 0, to: max(progress, 0.001)).currentPoint ?? a
            let behind = arc.trimmedPath(from: 0, to: max(progress - 0.01, 0.0005)).currentPoint ?? a
            ZStack {
                arc.stroke(RP.rule, style: StrokeStyle(lineWidth: 1.5, dash: [3, 5]))
                arc.trimmedPath(from: 0, to: progress)
                    .stroke(Brand.Color.cyan, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .shadow(color: Brand.Color.cyan.opacity(0.6), radius: 6)
                // Landed: the plane gives way to the destination's dot.
                if progress > 0.002 && progress < 0.985 {
                    Image(systemName: "airplane")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(RP.ink)
                        .rotationEffect(.radians(atan2(head.y - behind.y, head.x - behind.x)))
                        .position(head)
                }
                endpoint(at: a, code: from, start: 0.2)
                endpoint(at: b, code: to, start: 1.6)
            }
        }
        .accessibilityHidden(true)
    }

    private func endpoint(at p: CGPoint, code: String, start: Double) -> some View {
        VStack(spacing: 10) {
            Circle()
                .fill(Brand.Color.cyan)
                .frame(width: 10, height: 10)
                .background(Circle().fill(Brand.Color.cyan.opacity(0.25)).frame(width: 22, height: 22))
            WrappedFlap(text: code, t: t, start: start, span: 0.4, maxSize: 20, width: 80,
                        reduceMotion: reduceMotion)
        }
        .fixedSize()
        .position(x: p.x, y: p.y + 18)
        .opacity(ss(start - 0.2, start, t))
    }
}

// MARK: - Instrument tile

private struct WrappedInstrument: View {
    let label: String
    let glyph: String
    let value: Double
    let unit: String
    var decimals: Int = 0
    let moment: Wrapped.Moment
    let t: Double
    let at: Double
    let reduceMotion: Bool

    var body: some View {
        let shown = value * ss(at + 0.1, at + 1.1, t)
        HStack(spacing: 14) {
            ZStack {
                Circle().strokeBorder(Brand.Color.ledgerGold.opacity(0.35), lineWidth: 1)
                Circle()
                    .trim(from: 0, to: 0.75 * ss(at, at + 1.1, t))
                    .stroke(Brand.Color.ledgerGold, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(135))
                    .padding(4)
                Image(systemName: glyph)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Brand.Color.ledgerGold)
            }
            .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(Brand.Font.mono(fixedSize: 10, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(Brand.Color.ledgerGold)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    monoNumber(shown.formatted(.number.precision(.fractionLength(decimals))), size: 28)
                        .foregroundStyle(RP.ink)
                        .monospacedDigit()
                    Text(unit)
                        .font(Brand.Font.mono(fixedSize: 13, weight: .bold))
                        .foregroundStyle(RP.muted)
                }
                Text([moment.title, moment.typeName].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(RP.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(RP.flapFace.opacity(0.6), in: .rect(cornerRadius: Brand.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Brand.Radius.card).strokeBorder(RP.rule, lineWidth: 1))
        .rise(t, at: at, distance: 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label.capitalized): \(value.formatted(.number.precision(.fractionLength(decimals)))) \(unit), "
            + [moment.title, moment.typeName].compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: - 11 · The pass

private struct WrappedPassPage: View {
    let w: Wrapped
    let t: Double
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Text("That's a wrap on \(String(w.year))")
                .brandDisplayFont()
                .foregroundStyle(RP.ink)
                .multilineTextAlignment(.center)
                .rise(t, at: 0.05)
            Text("Here's your boarding pass for the year.")
                .font(.subheadline)
                .foregroundStyle(RP.muted)
                .padding(.top, 6)
                .rise(t, at: 0.15)
            WrappedBoardingPass(w: w, t: t, reduceMotion: reduceMotion)
                .padding(.top, 22)
                .rotation3DEffect(.degrees(12 * (1 - ss(0.2, 1.1, t))), axis: (x: 1, y: 0, z: 0),
                                  perspective: 0.6)
                .rise(t, at: 0.2, distance: 40)
            Spacer(minLength: 0)
            Color.clear.frame(height: 130) // room for the share buttons
        }
    }
}

/// The year as a boarding pass: JAN → DEC, the spotter as passenger, the
/// top tier as the class, and the catch of the year on the stub.
struct WrappedBoardingPass: View {
    let w: Wrapped
    var t: Double = 100
    var reduceMotion: Bool = false
    /// The share image draws it at a fixed size; the story lets it fill.
    var compact: Bool = false

    private var accent: Color { w.topTier == .common ? Brand.Color.cyan : w.topTier.tint }

    var body: some View {
        VStack(spacing: 0) {
            header
            route
                .padding(.horizontal, 20)
                .padding(.top, 16)
            fields
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 18)
            WrappedPerforation(accent: accent)
                .frame(height: Self.perforationHeight)
            stub
                .padding(.horizontal, 20)
                .frame(height: Self.stubHeight)
        }
        .background(
            LinearGradient(colors: [Color(hex: 0x141A26), Color(hex: 0x0D121C)],
                           startPoint: .top, endPoint: .bottom)
        )
        .clipShape(WrappedTicketShape(notchFromBottom: Self.notchFromBottom, radius: Brand.Radius.hero))
        .overlay(
            WrappedTicketShape(notchFromBottom: Self.notchFromBottom, radius: Brand.Radius.hero)
                .stroke(accent.opacity(0.55), lineWidth: 1)
        )
        .shadow(color: accent.opacity(0.22), radius: 26, y: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// The stub below the perforation has a fixed height, so the notches can
    /// be placed from the bottom edge and always meet the perforation,
    /// whatever the fields above it measure.
    static let stubHeight: CGFloat = 82
    static let perforationHeight: CGFloat = 22
    static var notchFromBottom: CGFloat { stubHeight + perforationHeight / 2 }

    private var header: some View {
        HStack(spacing: 7) {
            HangarGlyph(tint: RP.ink).frame(width: 14, height: 14)
            Text("TAILSPOT")
                .font(Brand.Font.mono(fixedSize: 11, weight: .bold))
                .tracking(2.4)
            Spacer()
            Text("BOARDING PASS · \(String(w.year))")
                .font(Brand.Font.mono(fixedSize: 10, weight: .bold))
                .tracking(1.4)
        }
        .foregroundStyle(RP.ink)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(accent.opacity(0.18))
    }

    private var route: some View {
        HStack(alignment: .center) {
            endpoint(code: shortMonth(0), caption: "1 \(shortMonth(0).capitalized)", align: .leading, start: 0.4)
            Spacer()
            VStack(spacing: 4) {
                Image(systemName: "airplane")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accent)
                Text(CountCopy.phrase(w.activeDays, singular: "day").uppercased())
                    .font(Brand.Font.mono(fixedSize: 9, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(RP.muted)
            }
            .overlay {
                Rectangle()
                    .fill(LinearGradient(colors: [.clear, RP.rule, .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 170, height: 1)
                    .offset(y: -10)
                    .allowsHitTesting(false)
                    .zIndex(-1)
            }
            Spacer()
            endpoint(code: shortMonth(11), caption: "31 \(shortMonth(11).capitalized)", align: .trailing, start: 0.6)
        }
    }

    private func endpoint(code: String, caption: String, align: HorizontalAlignment, start: Double) -> some View {
        VStack(alignment: align, spacing: 6) {
            WrappedFlap(text: code, t: t, start: start, span: 0.5, maxSize: 30, width: 92,
                        reduceMotion: reduceMotion)
            Text(caption.uppercased())
                .font(Brand.Font.mono(fixedSize: 9, weight: .bold))
                .tracking(1)
                .foregroundStyle(RP.muted)
        }
    }

    /// "JAN" / "DEC" in the device language, three letters for the tiles.
    private func shortMonth(_ i: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = .current
        let s = cal.shortStandaloneMonthSymbols
        let raw = i < s.count ? s[i] : (i == 0 ? "Jan" : "Dec")
        return String(raw.replacingOccurrences(of: ".", with: "").prefix(3)).uppercased()
    }

    private var fields: some View {
        let cols = [GridItem(.flexible(), spacing: 12, alignment: .leading),
                    GridItem(.flexible(), spacing: 12, alignment: .leading),
                    GridItem(.flexible(), alignment: .leading)]
        return LazyVGrid(columns: cols, alignment: .leading, spacing: 14) {
            field("SPOTTER", WrappedLook.handle.map { "@\($0)" } ?? "YOU")
            field("CLASS", w.topTier.label, tint: w.topTier.textTint)
            field("POINTS", w.points.formatted())
            field("PLANES", w.catchCount.formatted())
            field("TYPES", w.types.formatted())
            field("AIRLINES", w.operators.formatted())
        }
    }

    private func field(_ label: String, _ value: String, tint: Color = RP.ink) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(Brand.Font.mono(fixedSize: 8, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(RP.muted)
            monoNumber(value, size: 15)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
        }
    }

    private var stub: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("CATCH OF THE YEAR")
                    .font(Brand.Font.mono(fixedSize: 8, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(w.rarest.rarity.textTint)
                Text(w.rarest.title)
                    .font(Brand.Font.mono(fixedSize: 17, weight: .bold))
                    .foregroundStyle(Brand.Color.cyan)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let type = w.rarest.typeName {
                    Text(type)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(RP.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            Spacer(minLength: 0)
            WrappedBarcode(seed: barcodeSeed, tint: RP.ink.opacity(0.85))
                .frame(width: 104, height: 40)
        }
    }

    /// The barcode is drawn from the year's numbers, so every year (and
    /// every spotter) gets its own, and the same year always draws the same.
    private var barcodeSeed: UInt64 {
        var h: UInt64 = 1469598103934665603
        for n in [w.year, w.catchCount, w.types, w.airframes, w.points, w.activeDays] {
            h = (h ^ UInt64(truncatingIfNeeded: n)) &* 1099511628211
        }
        return h
    }

    private var spoken: String {
        "Boarding pass for \(w.year). \(CountCopy.phrase(w.catchCount, singular: "plane")), "
            + "\(CountCopy.phrase(w.types, singular: "type")), \(CountCopy.phrase(w.operators, singular: "airline")), "
            + "\(CountCopy.phrase(w.points, singular: "point")). "
            + "Class: \(w.topTier.label.capitalized). Catch of the year: \(w.rarest.title)."
    }
}

/// A ticket outline: rounded corners with a half-circle notch either side
/// at the perforation.
private struct WrappedTicketShape: Shape {
    /// The notches' centre, measured up from the bottom edge.
    let notchFromBottom: CGFloat
    let radius: CGFloat
    var notch: CGFloat = 11

    func path(in r: CGRect) -> Path {
        var p = Path()
        let y = min(max(r.maxY - notchFromBottom, r.minY + radius + notch), r.maxY - radius - notch)
        p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
        p.addArc(center: CGPoint(x: r.maxX - radius, y: r.minY + radius), radius: radius,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: r.maxX, y: y - notch))
        p.addArc(center: CGPoint(x: r.maxX, y: y), radius: notch,
                 startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addArc(center: CGPoint(x: r.maxX - radius, y: r.maxY - radius), radius: radius,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
        p.addArc(center: CGPoint(x: r.minX + radius, y: r.maxY - radius), radius: radius,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: r.minX, y: y + notch))
        p.addArc(center: CGPoint(x: r.minX, y: y), radius: notch,
                 startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: true)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addArc(center: CGPoint(x: r.minX + radius, y: r.minY + radius), radius: radius,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

private struct WrappedPerforation: View {
    let accent: Color
    var body: some View {
        GeometryReader { geo in
            Path { p in
                p.move(to: CGPoint(x: 16, y: geo.size.height / 2))
                p.addLine(to: CGPoint(x: geo.size.width - 16, y: geo.size.height / 2))
            }
            .stroke(accent.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [5, 5]))
        }
        .accessibilityHidden(true)
    }
}

private struct WrappedBarcode: View {
    let seed: UInt64
    let tint: Color

    var body: some View {
        Canvas { g, size in
            var rng = SplitMix(seed: seed)
            var x: CGFloat = 0
            while x < size.width {
                let bar = CGFloat(1 + rng.next() % 3)
                let gap = CGFloat(1 + rng.next() % 2)
                g.fill(Path(CGRect(x: x, y: 0, width: min(bar, size.width - x), height: size.height)),
                       with: .color(tint))
                x += bar + gap
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Share image (9:16)

struct WrappedShareImage: View {
    let w: Wrapped
    /// Points; rendered at scale 3 → 1080 × 1920 px.
    static let canvas = CGSize(width: 360, height: 640)

    static var storeURL: URL { AppStoreListing.url(campaign: WrappedTelemetry.campaign) }

    static func message(_ w: Wrapped) -> String {
        "My \(String(w.year)) on Tailspot: \(CountCopy.phrase(w.catchCount, singular: "plane")) caught, "
            + "\(CountCopy.phrase(w.types, singular: "type")) — get the app at \(storeURL.absoluteString) and start spotting."
    }

    @MainActor
    static func render(_ w: Wrapped) -> UIImage? {
        let renderer = ImageRenderer(
            content: WrappedShareImage(w: w)
                .frame(width: canvas.width, height: canvas.height)
                .environment(\.replayMaskingDisabled, true)
                .environment(\.dynamicTypeSize, .large)
        )
        renderer.scale = 3
        return renderer.uiImage
    }

    var body: some View {
        let accent = w.topTier == .common ? Brand.Color.cyan : w.topTier.tint
        VStack(alignment: .leading, spacing: 0) {
            Text("TAILSPOT WRAPPED")
                .font(Brand.Font.mono(fixedSize: 11, weight: .bold))
                .tracking(2.4)
                .foregroundStyle(Brand.Color.cyan)
            Text("My \(String(w.year)) in the sky")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(RP.ink)
                .padding(.top, 8)
            Text("\(CountCopy.phrase(w.catchCount, singular: "plane")) caught, \(CountCopy.phrase(w.types, singular: "type")), \(CountCopy.phrase(w.activeDays, singular: "day")) out spotting.")
                .font(.system(size: 14))
                .foregroundStyle(RP.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            WrappedBoardingPass(w: w, compact: true)
                .padding(.top, 22)

            Spacer(minLength: 10)

            WrappedMonthStrip(counts: w.monthCounts, accent: accent)
                .frame(height: 74)

            Spacer(minLength: 10)

            Text(CatchShare.footerLead + CatchShare.footerURL)
                .font(Brand.Font.mono(fixedSize: 10, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(Brand.Color.cyan)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.top, 30)
        .padding(.bottom, 22)
        .frame(width: Self.canvas.width, height: Self.canvas.height)
        .background {
            ZStack {
                WrappedLook.ground
                RadialGradient(colors: [accent.opacity(0.30), .clear], center: .top,
                               startRadius: 0, endRadius: 420)
            }
        }
    }
}

/// The year's shape for the share image: twelve small bars, the busiest lit.
private struct WrappedMonthStrip: View {
    let counts: [Int]
    let accent: Color

    var body: some View {
        let peak = max(counts.max() ?? 1, 1)
        let best = counts.firstIndex(of: peak)
        VStack(alignment: .leading, spacing: 8) {
            Text("MONTH BY MONTH")
                .font(Brand.Font.mono(fixedSize: 8, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(RP.muted)
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<min(counts.count, 12), id: \.self) { m in
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(counts[m] == 0 ? RP.rule
                                  : m == best ? accent : accent.opacity(0.35))
                            .frame(height: counts[m] == 0 ? 2 : max(4, 40 * CGFloat(counts[m]) / CGFloat(peak)))
                        Text(WrappedLook.monthLetters[m])
                            .font(Brand.Font.mono(fixedSize: 8, weight: .bold))
                            .foregroundStyle(m == best ? accent : RP.muted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 54, alignment: .bottom)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Entry points

/// The flap tiles of the year's last two digits, as the entry points' icon.
private struct WrappedYearTiles: View {
    let year: Int
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(String(format: "%02d", year % 100)), id: \.self) { ch in
                Text(String(ch))
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundStyle(Brand.Color.cyan)
                    .frame(width: 15, height: 24)
                    .background(RP.flapFace, in: .rect(cornerRadius: 3))
                    .overlay(Rectangle().fill(.black.opacity(0.45)).frame(height: 1))
            }
        }
        .accessibilityHidden(true)
    }
}

/// In season, above the Hangar's switcher: "TAILSPOT WRAPPED · Your 2026 in
/// the sky". Tap opens the story; X hides it for the year (Profile keeps
/// its door).
struct WrappedBanner: View {
    let year: Int
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    WrappedYearTiles(year: year)
                        .frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TAILSPOT WRAPPED")
                            .font(Brand.Font.mono(size: 10, weight: .bold, relativeTo: .caption2))
                            .tracking(1)
                            .foregroundStyle(Brand.Color.cyan)
                        Text("Your \(String(year)) in the sky")
                            .font(Brand.Font.cardTitle)
                            .foregroundStyle(Brand.Color.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Brand.Color.textTertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tailspot Wrapped, your \(String(year)) in the sky")
            .accessibilityHint("Opens your year in review")
            .accessibilityAddTraits(.isButton)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Brand.Color.textTertiary)
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide Wrapped")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 10)
        .background {
            ZStack {
                Brand.Color.bgElevated
                LinearGradient(colors: [Brand.Color.cyan.opacity(0.16), .clear],
                               startPoint: .leading, endPoint: .trailing)
            }
            .clipShape(.rect(cornerRadius: Brand.Radius.card))
        }
        .overlay(
            RoundedRectangle(cornerRadius: Brand.Radius.card)
                .strokeBorder(Brand.Color.cyan.opacity(0.28), lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

/// The Profile door, under LAST WEEK.
struct WrappedEntryRow: View {
    let year: Int

    var body: some View {
        HStack(spacing: 12) {
            WrappedYearTiles(year: year)
                .frame(width: 44, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("TAILSPOT WRAPPED")
                    .font(Brand.Font.eyebrow)
                    .tracking(Brand.Font.eyebrowTracking)
                    .foregroundStyle(Brand.Color.cyan)
                Text("Your \(String(year)) in the sky")
                    .font(Brand.Font.cardTitle)
                    .foregroundStyle(Brand.Color.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Brand.Color.textTertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens your year in review")
    }
}
