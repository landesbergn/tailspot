//
//  YearWrappedView.swift
//  Tailspot
//
//  Tailspot Wrapped as a full-screen story: tap the right side to go on,
//  the left side to go back, hold to stop the clock, X (or a swipe down) to
//  leave. The sky underneath never cuts; each page moves the same lights
//  (YearWrappedSky.swift) and swaps the words.
//
//  The clock stops for anyone who shouldn't be rushed: with VoiceOver or
//  Reduce Motion on, pages only change when asked.
//

import SwiftUI

// MARK: - Words

/// What each page says. Pure text from the numbers, so the wording (and its
/// singulars) is unit-tested without a screen.
nonisolated struct WrappedCopy: Equatable, Sendable {
    let eyebrow: String
    let head: String
    let sub: String

    init(_ page: YearWrapped.Page, _ w: YearWrapped, units: DisplayUnits, planesPerLight: Int = 1,
         locale: Locale = .current) {
        let n = w.planeCount
        let planes = CountCopy.phrase(n, singular: "plane")
        func day(_ k: String) -> String { YearWrappedDates.day(k, locale: locale) }
        switch page {
        case .cover:
            eyebrow = "TAILSPOT WRAPPED"
            head = n == 1 ? "This light is a plane you caught." : "Every light here is a plane you caught."
            sub = planesPerLight > 1
                ? "You caught so many that each one stands for about \(planesPerLight)."
                : (n == 1 ? "Your year in the sky starts with it." : "This is your year in the sky.")
        case .count:
            eyebrow = w.yearIsOver ? "THE COUNT" : "THE COUNT SO FAR"
            head = "You caught \(planes)."
            sub = w.daysOut == 1
                ? "All in one day, \(day(w.firstDayKey))."
                : "Across \(w.daysOut.formatted()) days, starting \(day(w.firstDayKey))."
        case .months:
            let peak = w.monthCounts.max() ?? 0
            let m = (w.monthCounts.firstIndex(of: peak) ?? 0) + 1
            let tied = w.monthCounts.filter { $0 == peak }.count > 1
            eyebrow = "MONTH BY MONTH"
            head = tied ? "Your sky filled up month by month."
                : "\(YearWrappedDates.month(m, locale: locale)) was your month."
            sub = tied ? "Each light sits in the month you first caught it this year."
                : "\(CountCopy.phrase(peak, singular: "plane")) joined your year, more than in any other month."
        case .bestDay:
            let k = w.bestDay?.entries.count ?? 0
            eyebrow = "YOUR BEST DAY"
            head = "\(YearWrappedDates.weekday(w.bestDay?.dayKey ?? "", locale: locale)) was a good day."
            sub = "You caught \(CountCopy.phrase(k, singular: "plane"))."
        case .clock:
            let from = YearWrappedDates.hour(w.peakHour, locale: locale)
            let to = YearWrappedDates.hour(w.peakHour + 3, locale: locale)
            eyebrow = "YOUR HOURS"
            head = Self.persona(peakHour: w.peakHour)
            sub = "\(w.peakHourCount.formatted()) of your \(n.formatted()) planes came between \(from) and \(to)."
        case .routes:
            eyebrow = "WHERE THEY WERE GOING"
            head = "Your planes linked \(CountCopy.phrase(w.airportCount, singular: "airport"))."
            if let r = w.longestRoute {
                let d = Int(units.distance.value(meters: r.meters).rounded()).formatted()
                sub = "The longest route: \(r.from.city) to \(r.to.city), \(d) \(units.distance.spokenName)."
            } else {
                sub = ""
            }
        case .types:
            eyebrow = "WHAT YOU SAW"
            head = "You met \(CountCopy.phrase(w.typeCount, singular: "kind")) of aircraft."
            if let top = w.topTypes.first, top.count > 1, top.count > (w.topTypes.dropFirst().first?.count ?? 0) {
                sub = "The \(top.name) turned up most."
            } else {
                sub = "No favorites yet."
            }
        case .friend:
            let f = w.friend
            let l = f.map { w.lights[$0.light] }
            eyebrow = "A REGULAR"
            head = "You keep meeting \(l?.title ?? "this one")."
            let what = l?.typeName.map { "\(Self.article($0)) \($0)" } ?? "This plane"
            sub = "\(what), caught on \(f?.days ?? 0) different days from \(day(f?.firstDayKey ?? "")) to \(day(f?.lastDayKey ?? ""))."
        case .records:
            eyebrow = "FROM THE SIDE"
            head = "This is how far up you were looking."
            sub = "You're in the corner. Each light sits at its height and distance from you."
        case .star:
            let s = w.star
            eyebrow = s.isFirstCatch ? "FIRST CATCH OF THE YEAR" : "CATCH OF THE YEAR"
            head = s.name
            var parts = [String]()
            if let notable = s.notable { parts.append(notable) }
            parts.append("Caught on \(day(s.dayKey))")
            sub = parts.joined(separator: "\n")
        case .sky:
            let missing = w.lights.contains { $0.sky == nil }
            eyebrow = "YOUR SKY, \(w.year)"
            head = "Here's your whole sky."
            sub = !w.chartsDirections
                ? (n == 1 ? "One plane, and room for plenty more." : "Your first catch is in the middle, your latest at the edge.")
                : "Each plane is where you saw it. The middle is straight up, the ring is the horizon."
                    + (missing ? " Lights outside it have no saved direction." : "")
        }
    }

    static func persona(peakHour h: Int) -> String {
        // Named by the middle of the three-hour window.
        switch (h + 1) % 24 {
        case 4..<8:   "You're an early riser."
        case 8..<11:  "You're a morning spotter."
        case 11..<14: "You spot over lunch."
        case 14..<17: "You're an afternoon spotter."
        case 17..<20: "You spot at the end of the day."
        case 20..<23: "You're an evening spotter."
        default:      "You're a night owl."
        }
    }

    static func article(_ noun: String) -> String {
        // "An Airbus", "An ATR", "An Embraer"; "A Boeing", "A Cessna".
        guard let c = noun.lowercased().first else { return "A" }
        return "aeio".contains(c) ? "An" : "A"
    }

    /// The page as one spoken line, plus whatever only the picture shows.
    static func spoken(_ page: YearWrapped.Page, _ w: YearWrapped, units: DisplayUnits, planesPerLight: Int = 1) -> String {
        let c = WrappedCopy(page, w, units: units, planesPerLight: planesPerLight)
        var parts = [c.head, c.sub]
        switch page {
        case .months:
            parts += w.monthCounts.enumerated().filter { $0.element > 0 }
                .map { "\(YearWrappedDates.month($0.offset + 1)) \($0.element)" }
        case .bestDay:
            parts += (w.bestDay?.listed ?? []).map {
                "\(YearWrappedDates.time($0)), \($0.typeName ?? $0.title)"
            }
        case .count:
            parts += Rarity.allCases.compactMap { r in w.tierCounts[r].map { "\(r.label.capitalized) \($0)" } }
        case .types:
            parts += w.topTypes.map { "\($0.name), \($0.count)" }
        case .records:
            if let r = w.highest { parts.append("Highest, \(units.altitude.format(meters: r.value))") }
            if let r = w.farthest { parts.append("Farthest, \(units.distance.format(meters: r.value))") }
            if let r = w.fastest { parts.append("Fastest, \(units.speed.format(mps: r.value))") }
        case .star:
            parts.append(w.star.rarity.label.capitalized)
            if let r = w.star.route { parts.append(r) }
        default: break
        }
        return parts.filter { !$0.isEmpty }
            .map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
            .joined(separator: ". ")
    }
}

// MARK: - Story clock

/// How far through the current page the story is. Its own object, read only
/// by the progress bar, so a tick re-draws that bar and nothing else.
@Observable
final class WrappedClock {
    var fraction: Double = 0
}

private struct WrappedProgressBar: View {
    let count: Int
    let index: Int
    let clock: WrappedClock

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(.white.opacity(0.24))
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            Capsule().fill(.white.opacity(0.92))
                                .frame(width: geo.size.width * (i < index ? 1 : i == index ? clock.fraction : 0))
                        }
                    }
                    .clipShape(.capsule)
                    .frame(height: 3)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Story

struct YearWrappedView: View {
    let wrapped: YearWrapped
    /// Where it was opened from, for analytics ("hangar", "profile").
    var via: String = "hangar"
    let onClose: () -> Void

    /// Tests open on any page, already settled.
    private let startIndex: Int
    /// Worked out once: the rule looks at every light.
    private let pages: [YearWrapped.Page]
    private let still: Bool

    init(wrapped: YearWrapped, via: String = "hangar", startPage: YearWrapped.Page = .cover,
         still: Bool = false, onClose: @escaping () -> Void) {
        self.wrapped = wrapped
        self.via = via
        self.onClose = onClose
        self.still = still
        pages = wrapped.pages
        startIndex = pages.firstIndex(of: startPage) ?? 0
        _index = State(initialValue: startIndex)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @State private var index: Int
    @State private var clock = WrappedClock()
    /// `scenePhase`, mirrored into state: the page clock is one long task, and
    /// a task keeps the environment it started with, while state reads live.
    @State private var inFront = true
    /// A finger is down (reset by the system if the touch is cancelled).
    @GestureState private var touchActive = false
    @State private var touchStart: Date?
    /// Down long enough to mean "wait": the clock stops, the chrome hides.
    @State private var held = false
    @State private var move: WrappedMove?
    @State private var sky: WrappedSky?
    @State private var photo: UIImage?
    /// The plane whose light was tapped on the finished chart.
    @State private var picked: Int?
    @State private var shareItems: WrappedShareItems?
    @State private var rendering = false
    @State private var dragOffset: CGFloat = 0
    @State private var openedAt = Date()
    /// When the app left the screen, so time away isn't counted as watching.
    @State private var leftAt: Date?
    @State private var furthest = 0

    private var page: YearWrapped.Page { pages[min(index, pages.count - 1)] }
    private var isStill: Bool { still || reduceMotion }
    private var units: DisplayUnits { UnitPreferences.shared.units }
    private var autoAdvances: Bool { !still && !reduceMotion && !voiceOver }

    /// A story that plays itself mustn't let the phone lock halfway.
    private var keepsAwake: Bool { autoAdvances && inFront && index < pages.count - 1 }

    private struct PageRun: Equatable { let index: Int; let auto: Bool }

    var body: some View {
        // The reader stays inside the safe area, because one that ignores it
        // reports no insets; the story is then drawn out to the screen's edges.
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            let full = CGSize(width: geo.size.width + safe.leading + safe.trailing,
                              height: geo.size.height + safe.top + safe.bottom)
            let stage = WrappedStage(size: full, safeTop: safe.top, safeBottom: safe.bottom)
            ZStack(alignment: .topLeading) {
                WrappedBackdrop(page: page, stage: stage)
                if let sky, let move {
                    WrappedSkyView(sky: sky, move: move, units: units, still: isStill,
                                   paused: rendering || shareItems != nil)
                    if page == .star {
                        // Over the lights: the star arrives, then opens into
                        // its photo.
                        WrappedStarPhoto(star: wrapped.star, image: photo, stage: stage)
                            .transition(.asymmetric(
                                insertion: .opacity.combined(with: .scale(scale: 0.94))
                                    .animation(.easeOut(duration: 0.6).delay(isStill ? 0 : 1)),
                                removal: .opacity.animation(.easeIn(duration: 0.2))))
                            .allowsHitTesting(false)
                    }
                    if page == .count, wrapped.planeCount > 1, !sky.tiers.allSatisfy({ $0 == .common }) {
                        WrappedTierCounts(wrapped: wrapped)
                            .frame(width: stage.rect.width)
                            .position(x: stage.rect.midX, y: stage.rect.maxY - 34)
                            .transition(.asymmetric(
                                insertion: .opacity.animation(.easeOut(duration: 0.5).delay(isStill ? 0 : 1.4)),
                                removal: .opacity.animation(.easeIn(duration: 0.16))))
                            .allowsHitTesting(false)
                    }
                    touchLayer(stage: stage, sky: sky)
                    words(stage: stage, sky: sky)
                    if page == .sky { finale(stage: stage, sky: sky) }
                }
                chrome(stage: stage)
            }
            .frame(width: full.width, height: full.height, alignment: .topLeading)
            .offset(x: -safe.leading, y: dragOffset - safe.top)
            .onAppear { prepare(stage) }
            .onChange(of: stage) { _, new in prepare(new) }
        }
        .background(Color.black.ignoresSafeArea())
        // The story is laid out like a poster; past this size its words
        // would run into the lights. VoiceOver reads every page in full.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .statusBarHidden()
        .sensoryFeedback(.impact(weight: .light, intensity: 0.7), trigger: index)
        .task(id: PageRun(index: index, auto: autoAdvances)) { await run() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            inFront = phase == .active
            if inFront {
                if let leftAt { openedAt += Date().timeIntervalSince(leftAt) }
                leftAt = nil
            } else if leftAt == nil {
                leftAt = Date()
            }
        }
        .onChange(of: keepsAwake, initial: true) { _, on in
            if !still { UIApplication.shared.isIdleTimerDisabled = on }
        }
        .task { await loadPhoto() }
        .sheet(item: $shareItems) { share in
            ActivityShareSheet(items: share.items) { method in
                if let method { YearWrappedTelemetry.shared(wrapped, method: method) }
            }
            .presentationDetents([.medium, .large])
        }
        .onDisappear {
            guard !still else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            YearWrappedTelemetry.closed(wrapped, via: via, furthest: furthest,
                                        seconds: Date().timeIntervalSince(openedAt))
        }
        .accessibilityAction(.escape) { onClose() }
    }

    // MARK: Layers

    private func words(stage: WrappedStage, sky: WrappedSky) -> some View {
        // The container is one element that outlives the page swap, with the
        // page as its value: VoiceOver reads a new value out by itself.
        ZStack(alignment: .topLeading) {
            WrappedWords(page: page, wrapped: wrapped, units: units, planesPerLight: sky.planesPerLight,
                         stage: stage, still: isStill)
                .id(page)
                .transition(.asymmetric(
                    insertion: .opacity,
                    removal: .opacity.animation(.easeIn(duration: 0.16))))
        }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tailspot Wrapped")
            .accessibilityValue("Page \(index + 1) of \(pages.count). "
                + WrappedCopy.spoken(page, wrapped, units: units, planesPerLight: sky.planesPerLight))
            .accessibilityHint("Swipe up or down to change page")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(1)
                case .decrement: step(-1)
                @unknown default: break
                }
            }
    }

    private func chrome(stage: WrappedStage) -> some View {
        VStack(spacing: 6) {
            WrappedProgressBar(count: pages.count, index: index, clock: clock)
            HStack {
                Spacer()
                ChromeButton(.close, accessibilityLabel: "Close Wrapped", action: onClose)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, max(stage.safeTop, 12) + 4)
        .opacity(held ? 0 : 1)
        .animation(.easeOut(duration: 0.2), value: held)
    }

    /// Tap sides, hold, swipe down. One zero-distance drag tells the three
    /// apart, because a separate tap and long-press each wait for the other.
    private func touchLayer(stage: WrappedStage, sky: WrappedSky) -> some View {
        Color.clear
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touchActive) { _, active, _ in active = true }
                    .onChanged { v in
                        if touchStart == nil { touchStart = v.time }
                        let t = v.translation
                        dragOffset = t.height > 12 && t.height > abs(t.width) ? t.height - 12 : 0
                    }
                    .onEnded { v in
                        let heldFor = v.time.timeIntervalSince(touchStart ?? v.time)
                        touchStart = nil
                        switch WrappedTouch.classify(translation: v.translation, start: v.startLocation, held: heldFor) {
                        case .tap(let p): tap(at: p, stage: stage, sky: sky)
                        case .swipeDown: onClose()
                        case .swipeLeft: step(1)
                        case .swipeRight: step(-1)
                        case .none: break
                        }
                    }
            )
            // Fires when a touch starts, ends, AND when the system takes it
            // away (a call, Control Center), which `onEnded` doesn't.
            .onChange(of: touchActive) { _, active in
                if active { return }
                touchStart = nil
                held = false
                withAnimation(.snappy) { dragOffset = 0 }
            }
            .task(id: touchActive) {
                guard touchActive else { return }
                try? await Task.sleep(for: .milliseconds(220))
                if !Task.isCancelled { held = true }
            }
            .accessibilityHidden(true)
    }

    private func finale(stage: WrappedStage, sky: WrappedSky) -> some View {
        let r = stage.rect
        return VStack(spacing: 12) {
            Group {
                if let picked {
                    WrappedPlaneTag(light: wrapped.lights[picked])
                        .id(picked)
                        .transition(.opacity)
                } else {
                    WrappedChartKey(wrapped: wrapped, lines: !sky.constellation.isEmpty)
                }
            }
            .frame(height: 34)
            HStack(spacing: 10) {
                Button { step(-(pages.count)) } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(Brand.Font.button)
                        .foregroundStyle(Brand.Color.textPrimary)
                        .frame(width: 52, height: 50)
                        .background(.white.opacity(0.12), in: .rect(cornerRadius: Brand.Radius.row))
                }
                .accessibilityLabel("Watch again")
                Button { share() } label: {
                    HStack(spacing: 8) {
                        if rendering {
                            ProgressView().tint(Brand.Color.bgPrimary)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Text("Share my sky")
                    }
                    .font(Brand.Font.button)
                    .foregroundStyle(Brand.Color.bgPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Brand.Color.cyan, in: .rect(cornerRadius: Brand.Radius.row))
                }
                .disabled(rendering)
            }
            .buttonStyle(.plain)
        }
        .frame(width: r.width)
        .position(x: r.midX, y: r.maxY - 30)
        .transition(.opacity.animation(.easeOut(duration: 0.4).delay(isStill ? 0 : 1.2)))
    }

    // MARK: Moving between pages

    private func prepare(_ stage: WrappedStage) {
        guard stage.size.width > 0, sky?.stage != stage else { return }
        let fresh = WrappedSky(wrapped, stage: stage)
        sky = fresh
        // Only the size changed: carry on from where the story is.
        if move != nil { return }
        // Opening: the lights come up out of the ground.
        let start = isStill ? fresh.spots(page) : fresh.shown.map { i -> WrappedSpot in
            var s = WrappedSky.dust(wrapped.lights[i], stage: stage, unit: 1)
            s.y = stage.horizon + 6
            s.a = 0
            return s
        }
        move = WrappedMove(from: start, page: page, previous: nil, start: Date())
    }

    private func step(_ delta: Int) {
        let next = min(pages.count - 1, max(0, index + delta))
        guard next != index, let sky, let current = move else {
            clock.fraction = next == 0 ? 0 : clock.fraction
            return
        }
        let now = Date()
        // Start from wherever the lights are, so a fast tapper never sees a jump.
        let from = isStill ? sky.spots(pages[next])
            : current.spots(sky, elapsed: now.timeIntervalSince(current.start))
        picked = nil
        clock.fraction = 0
        move = WrappedMove(from: from, page: pages[next], previous: current.page, start: now)
        withAnimation(.easeInOut(duration: isStill ? 0.3 : 0.9)) { index = next }
        let last = pages.count - 1
        if next == last, furthest < last, !still { YearWrappedTelemetry.finished(wrapped, via: via) }
        furthest = max(furthest, next)
    }

    /// The page clock. Restarted by `.task(id: index)`, cancelled with it.
    private func run() async {
        clock.fraction = 0
        // The last page stays until the user leaves.
        guard autoAdvances, index < pages.count - 1 else { clock.fraction = 1; return }
        let length = Self.seconds(page)
        var elapsed = 0.0
        var last = Date()
        while elapsed < length {
            try? await Task.sleep(for: .milliseconds(33))
            guard !Task.isCancelled else { return }
            let now = Date()
            if !held, dragOffset == 0, inFront, shareItems == nil, sky != nil {
                elapsed += min(0.2, now.timeIntervalSince(last))
            }
            last = now
            clock.fraction = min(1, elapsed / length)
        }
        step(1)
    }

    static func seconds(_ page: YearWrapped.Page) -> Double {
        switch page {
        case .cover, .count: 6.5
        case .bestDay, .records, .routes: 9
        default: 7.5
        }
    }

    private func tap(at p: CGPoint, stage: WrappedStage, sky: WrappedSky) {
        if page == .sky {
            let d = WrappedDome(stage)
            let inChart = hypot(p.x - d.center.x, p.y - d.center.y) < d.rim + 16
            if inChart {
                let spots = sky.spots(.sky)
                let near = spots.indices.min { a, b in
                    hypot(spots[a].x - p.x, spots[a].y - p.y) < hypot(spots[b].x - p.x, spots[b].y - p.y)
                }
                withAnimation(.easeOut(duration: 0.15)) {
                    if let near, hypot(spots[near].x - p.x, spots[near].y - p.y) < 30 {
                        picked = sky.shown[near]
                    } else {
                        picked = nil
                    }
                }
                return
            }
        }
        step(p.x < stage.size.width * 0.33 ? -1 : 1)
    }

    // MARK: Photo and share

    private func loadPhoto() async {
        guard photo == nil, let name = wrapped.star.photoFilename,
              let url = CatchPhotoStore.fileURL(forFilename: name) else { return }
        photo = await PhotoThumbnailLoader.loadAsync(url: url, maxPixel: 1600)
    }

    private func share() {
        guard !rendering else { return }
        rendering = true
        YearWrappedTelemetry.shareTapped(wrapped)
        Task {
            // Let the spinner draw before the synchronous render.
            await Task.yield()
            var items: [Any] = []
            if let image = YearWrappedPoster.render(wrapped, handle: YearWrappedPoster.claimedHandle) {
                items.append(image)
            }
            items.append(YearWrappedPoster.message(wrapped))
            rendering = false
            shareItems = WrappedShareItems(items: items)
        }
    }
}

private struct WrappedShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

// MARK: - Touch

/// What a finished touch meant.
nonisolated enum WrappedTouch: Equatable {
    case tap(CGPoint), swipeDown, swipeLeft, swipeRight, none

    static func classify(translation t: CGSize, start: CGPoint, held: TimeInterval) -> WrappedTouch {
        if t.height > 110, t.height > abs(t.width) { return .swipeDown }
        if abs(t.width) > 50, abs(t.width) > abs(t.height) { return t.width < 0 ? .swipeLeft : .swipeRight }
        if abs(t.width) < 12, abs(t.height) < 12, held < 0.3 { return .tap(start) }
        return .none
    }
}

// MARK: - Sky colours and ground

struct WrappedBackdrop: View {
    let page: YearWrapped.Page
    let stage: WrappedStage

    var body: some View {
        let c = WrappedInk.sky(page)
        ZStack(alignment: .topLeading) {
            LinearGradient(stops: [
                .init(color: c[0], location: 0),
                .init(color: c[1], location: 0.42),
                .init(color: c[2], location: 0.7),
                .init(color: c[3], location: page == .cover ? 0.875 : 1),
            ], startPoint: .top, endPoint: .bottom)
            // The cover stands on the ground, looking up.
            WrappedGround(horizon: stage.horizon)
                .fill(Color(hex: 0x04060E))
                .frame(width: stage.size.width, height: stage.size.height)
                .offset(y: page == .cover ? 0 : stage.size.height - stage.horizon + 90)
            WrappedSpotter()
                .frame(width: 30, height: 50)
                .position(x: stage.size.width * 0.3, y: WrappedGround.height(at: 0.3, horizon: stage.horizon) - 23)
                .offset(y: page == .cover ? 0 : stage.size.height - stage.horizon + 90)
        }
        .accessibilityHidden(true)
    }
}

/// The user on the hill, holding a phone up to the sky. 30 × 50 points,
/// drawn rather than taken from SF Symbols, whose standing figures are signs.
private struct WrappedSpotter: View {
    var body: some View {
        Canvas { ctx, _ in
            let ink = GraphicsContext.Shading.color(Color(hex: 0x04060E))
            func limb(_ pts: [CGPoint], _ width: CGFloat) {
                var p = Path()
                p.addLines(pts)
                ctx.stroke(p, with: ink, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            // Head, tipped back a little.
            ctx.fill(Path(ellipseIn: CGRect(x: 7.6, y: 7.4, width: 7.6, height: 8.4)), with: ink)
            limb([at(11, 14), at(11, 18)], 3)
            // Jacket.
            var coat = Path()
            coat.move(to: at(6.4, 20.5))
            coat.addQuadCurve(to: at(15.8, 20.2), control: at(11, 16.2))
            coat.addLine(to: at(15.2, 33.5))
            coat.addLine(to: at(6.8, 33.5))
            coat.closeSubpath()
            ctx.fill(coat, with: ink)
            limb([at(9, 33), at(8.6, 41), at(7.8, 49)], 3.7)
            limb([at(13, 33), at(13.8, 41), at(14.2, 49)], 3.7)
            // Both arms up to the phone.
            limb([at(14.6, 20.8), at(19, 21.6), at(23.4, 14.4)], 2.9)
            limb([at(7.4, 21), at(12.6, 25), at(18.6, 20.4), at(22.6, 15)], 2.7)
            var phone = ctx
            phone.translateBy(x: 24.4, y: 10)
            phone.rotate(by: .degrees(24))
            phone.fill(Path(roundedRect: CGRect(x: -1.5, y: -5, width: 3, height: 10), cornerRadius: 1), with: ink)
            // The screen faces the user.
            phone.fill(Path(roundedRect: CGRect(x: -2.1, y: -4.2, width: 1, height: 8.4), cornerRadius: 0.5),
                       with: .color(Brand.Color.cyan))
        }
    }
}

/// A low hill line.
nonisolated struct WrappedGround: Shape {
    let horizon: CGFloat

    static func height(at u: CGFloat, horizon: CGFloat) -> CGFloat {
        horizon - 14 * sin(u * .pi) - 5 * sin(u * 7.3 + 0.8) - 2.5 * sin(u * 17 + 2)
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: rect.height + 200))
        for i in 0...60 {
            let u = CGFloat(i) / 60
            p.addLine(to: CGPoint(x: u * rect.width, y: Self.height(at: u, horizon: horizon)))
        }
        p.addLine(to: CGPoint(x: rect.width, y: rect.height + 200))
        p.closeSubpath()
        return p
    }
}

// MARK: - A page's words

private struct WrappedWords: View {
    let page: YearWrapped.Page
    let wrapped: YearWrapped
    let units: DisplayUnits
    let planesPerLight: Int
    let stage: WrappedStage
    let still: Bool

    @State private var arrived = false

    var body: some View {
        let copy = WrappedCopy(page, wrapped, units: units, planesPerLight: planesPerLight)
        Group {
            switch page {
            case .cover: cover(copy)
            case .star: star(copy)
            default: standard(copy)
            }
        }
        .onAppear {
            guard !still else { arrived = true; return }
            withAnimation { arrived = true }
        }
    }

    /// Each line rises into place a beat after the one above it.
    private func line<V: View>(_ order: Double, _ v: V) -> some View {
        v.opacity(arrived || still ? 1 : 0)
            .offset(y: arrived || still ? 0 : 10)
            .animation(still ? nil : .easeOut(duration: 0.55).delay(0.22 + order * 0.13), value: arrived)
    }

    private func eyebrow(_ s: String) -> some View {
        Text(s)
            .font(Brand.Font.mono(size: 11, weight: .bold, relativeTo: .caption2))
            .tracking(1.6)
            .foregroundStyle(WrappedInk.label)
    }

    private func sub(_ s: String) -> some View {
        Text(s)
            .font(.body)
            .foregroundStyle(Color(hex: 0xBFD0E2))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func standard(_ c: WrappedCopy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            line(0, eyebrow(c.eyebrow))
            line(1, Text(c.head)
                .brandDisplayFont()
                .foregroundStyle(Brand.Color.textPrimary)
                .lineLimit(3)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: true))
            line(2, sub(c.sub))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        // Clears the X, which shares this band on the right.
        .padding(.top, stage.copyTop)
    }

    private func cover(_ c: WrappedCopy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            line(0, eyebrow(c.eyebrow))
            line(1, Text(String(wrapped.year))
                .font(Brand.Font.mono(fixedSize: stage.yearHeight * 1.05, weight: .bold))
                .tracking(-4)
                .foregroundStyle(Brand.Color.textPrimary)
                .padding(.leading, -4)
                .frame(height: stage.yearHeight))
            line(3, Text(c.head)
                .brandDisplayFont()
                .foregroundStyle(Brand.Color.textPrimary)
                .fixedSize(horizontal: false, vertical: true))
            line(4, sub(c.sub))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, stage.copyTop)
    }

    private func star(_ c: WrappedCopy) -> some View {
        let s = wrapped.star
        return VStack(alignment: .leading, spacing: 8) {
            line(0, HStack(spacing: 8) {
                eyebrow(c.eyebrow)
                if s.rarity != .common {
                    Text(s.rarity.label)
                        .font(Brand.Font.mono(size: 11, weight: .bold, relativeTo: .caption2))
                        .tracking(1.6)
                        .foregroundStyle(WrappedInk.light(s.rarity))
                }
            })
            line(1, Text(c.head)
                .brandDisplayFont()
                .foregroundStyle(Brand.Color.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.7))
            line(2, sub(c.sub))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, stage.copyTop)
    }
}

// MARK: - Catch of the year

/// The photo as a print, with the plane centred.
struct WrappedStarPhoto: View {
    let star: YearWrapped.Star
    let image: UIImage?
    let stage: WrappedStage

    var body: some View {
        let r = stage.rect
        let tint = WrappedInk.light(star.rarity)
        let h = min(r.height - 58, r.width * 1.18)
        Group {
            if let image {
                VStack(alignment: .leading, spacing: 14) {
                    FocusedImage(image: image, focus: star.focus)
                        .frame(width: r.width, height: h)
                        .clipped()
                        .catchPhotoReplayMask()
                        .clipShape(.rect(cornerRadius: Brand.Radius.card))
                        .overlay {
                            RoundedRectangle(cornerRadius: Brand.Radius.card)
                                .strokeBorder(tint.opacity(0.7), lineWidth: 1.5)
                        }
                        .shadow(color: tint.opacity(0.45), radius: 34)
                    HStack {
                        Text(star.title)
                        Spacer()
                        if let route = star.route { Text(route) }
                    }
                }
                .frame(width: r.width, alignment: .leading)
                .offset(x: r.minX, y: r.minY)
            } else {
                // No photo: the light itself, with its name under it.
                VStack(spacing: 6) {
                    Text(star.title)
                    if let route = star.route { Text(route).foregroundStyle(WrappedInk.label) }
                }
                .frame(width: r.width)
                .offset(x: r.minX, y: r.minY + r.height * 0.36 + 84)
            }
        }
        .font(Brand.Font.mono(size: 15, weight: .bold, relativeTo: .subheadline))
        .foregroundStyle(Brand.Color.textPrimary)
        .accessibilityHidden(true)
    }
}

// MARK: - Finished chart details

/// Which colour is which tier, for the tiers this year has.
struct WrappedTierKey: View {
    let wrapped: YearWrapped
    var size: CGFloat = 10

    var body: some View {
        let present = Rarity.allCases.filter { wrapped.tierCounts[$0] != nil }
        HStack(spacing: size) {
            ForEach(present, id: \.self) { r in
                HStack(spacing: size * 0.45) {
                    Circle().fill(WrappedInk.light(r)).frame(width: size * 0.65, height: size * 0.65)
                    Text(r.label.capitalized)
                        .font(.system(size: size * 1.12, weight: .medium))
                        .foregroundStyle(Color(hex: 0xC6D4E4))
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// The key under the finished chart, and what its lines join.
private struct WrappedChartKey: View {
    let wrapped: YearWrapped
    let lines: Bool

    var body: some View {
        VStack(spacing: 7) {
            WrappedTierKey(wrapped: wrapped)
            if lines, let day = wrapped.bestDay {
                HStack(spacing: 7) {
                    Capsule().fill(WrappedPainter.constellationInk).frame(width: 16, height: 1.5)
                    Text("Your best day, \(YearWrappedDates.day(day.dayKey))")
                        .font(.system(size: 11.2, weight: .medium))
                        .foregroundStyle(Color(hex: 0xC6D4E4))
                }
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// How many planes of each tier, in the colours of their lights.
private struct WrappedTierCounts: View {
    let wrapped: YearWrapped

    var body: some View {
        let counts = wrapped.tierCounts
        HStack(alignment: .top, spacing: 0) {
            ForEach(Rarity.allCases.filter { counts[$0] != nil }, id: \.self) { r in
                VStack(spacing: 5) {
                    Circle().fill(WrappedInk.light(r)).frame(width: 8, height: 8)
                    Text(Brand.monoTight(counts[r] ?? 0, size: 17))
                        .font(Brand.Font.mono(fixedSize: 17, weight: .bold))
                        .foregroundStyle(Brand.Color.textPrimary)
                    Text(r.label.capitalized)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(hex: 0xC6D4E4))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The plane behind a tapped light.
private struct WrappedPlaneTag: View {
    let light: YearWrapped.Light

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(WrappedInk.light(light.rarity)).frame(width: 8, height: 8)
            Text(light.title)
                .font(Brand.Font.mono(size: 13, weight: .bold, relativeTo: .footnote))
                .foregroundStyle(Brand.Color.textPrimary)
            Text([light.typeName, YearWrappedDates.shortDay(light.dayKey)].compactMap { $0 }.joined(separator: ", "))
                .font(.footnote)
                .foregroundStyle(Color(hex: 0xC6D4E4))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Color(hex: 0x081226).opacity(0.85), in: .capsule)
    }
}
