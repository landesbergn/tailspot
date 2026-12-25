//
//  YearWrappedView.swift
//  Tailspot
//
//  The full-screen player for Tailspot Wrapped. Pages change only when the
//  user says so (Noah, 2026-12-23): Next, a tap on the right, or a swipe;
//  the left third goes back; X or a swipe down leaves.
//
//  The page itself is one Canvas (YearWrappedStory.swift). What can be
//  pressed is laid over it as real buttons, placed on the same artboard.
//

import SwiftUI
import SwiftData

struct YearWrappedView: View {
    let wrapped: YearWrapped
    /// Where it was opened from, for analytics.
    var via = "debug"
    let onClose: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @State private var story: WrappedStory?
    @State private var index = 0
    /// When this page began, nil while the first one waits for the cards.
    @State private var pageStart: Date?
    @State private var nextShown = false
    /// The page on its way out, stopped.
    @State private var leaving: Turn?
    /// Goes up by one with each change of page, animated: how far the new
    /// page still has to slide is what is left of the last one.
    @State private var turns = 0.0
    @State private var target = 0.0
    @State private var forward = true
    /// A page being drawn once out of sight, before the story starts.
    @State private var warming: YearWrapped.Page?
    @State private var chosen = 0
    @State private var drag: CGFloat = 0
    @State private var choosing = false
    @State private var sharing = false
    @State private var shareItems: WrappedShareItems?
    @State private var openedAt = Date()
    @State private var furthest = 0
    @State private var thump = WrappedThump()

    /// One showing of a page. Its number is its identity, so the page being
    /// left keeps the view it had instead of being drawn afresh.
    private struct Turn: Identifiable {
        let id: Double
        let page: YearWrapped.Page
        let start: Date?
    }

    private var pages: [YearWrapped.Page] { wrapped.pages }
    private var page: YearWrapped.Page { pages[min(index, pages.count - 1)] }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color(hex: 0x3B3E43)
                if let story {
                    let stage = WrappedStage(size: geo.size)
                    canvas(story, width: geo.size.width)
                    touch(story, stage: stage)
                    controls(story, stage: stage)
                }
            }
        }
        .ignoresSafeArea()
        .statusBarHidden()
        .sensoryFeedback(trigger: thump) { _, new in new.feedback }
        .task { await prepare() }
        .task(id: pageStart) { await run() }
        .onDisappear {
            YearWrappedTelemetry.closed(wrapped, via: via, furthest: furthest, seconds: Date().timeIntervalSince(openedAt))
            WrappedPhotoCrop.cleanUp()
        }
        .sheet(isPresented: $choosing) {
            WrappedChooser(planes: wrapped.planes) { plane in
                choosing = false
                choose(plane)
            }
        }
        .sheet(item: $shareItems) { share in
            ActivityShareSheet(items: share.items) { method in
                if let method { YearWrappedTelemetry.shared(wrapped, page: share.page, method: method) }
                shareItems = nil
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: - Page

    private func canvas(_ story: WrappedStory, width: CGFloat) -> some View {
        ZStack {
            // Under the first page, which covers it.
            if let warming { WrappedPageView(story: story, page: warming, time: story.length(warming) * 0.75, still: true) }
            ForEach([leaving, Turn(id: target, page: page, start: pageStart)].compactMap(\.self)) { turn in
                let arriving = turn.id == target
                WrappedPagePlayer(story: story, page: turn.page, start: turn.start, drag: turn.page == .pick ? drag : 0,
                                  paused: !arriving || scenePhase != .active || shareItems != nil || choosing, still: reduceMotion,
                                  chosen: chosen, version: story.media.version)
                    .modifier(WrappedPush(turns: turns, target: target, travel: (arriving ? 1 : -0.3) * (forward ? 1 : -1),
                                          arriving: arriving, width: width))
            }
        }
        .catchPhotoReplayMask()
        .accessibilityElement(children: .ignore)
        // One label with everything in it: a value on this element never
        // reaches VoiceOver.
        .accessibilityLabel("\(story.spoken(page)) Page \(index + 1) of \(pages.count).")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
        .accessibilityActions {
            if page == .pick {
                Button("Next card") { slide(1) }
                Button("Previous card") { slide(-1) }
            }
        }
        .accessibilityAction(.escape, onClose)
    }

    private func touch(_ story: WrappedStory, stage: WrappedStage) -> some View {
        Color.clear
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if page == .pick { drag = v.translation.width / stage.scale }
                    }
                    .onEnded { v in
                        story.settle(drag: drag)
                        drag = 0
                        switch WrappedTouch.classify(translation: v.translation, start: v.startLocation) {
                        case .swipeDown: onClose()
                        case .swipeLeft: page == .pick ? slide(1) : step(1)
                        case .swipeRight: page == .pick ? slide(-1) : step(-1)
                        case .tap(let at): tap(stage.artboard(at))
                        case .none: break
                        }
                    }
            )
            .accessibilityHidden(true)
    }

    private func tap(_ at: CGPoint) {
        guard page == .pick else { return step(at.x < 120 ? -1 : 1) }
        // The cards at the sides come to the middle; the middle one is a yes.
        if at.x > 300, chosen < (story?.picks.count ?? 0) - 1 { return slide(1) }
        if at.x < 93 { return chosen > 0 ? slide(-1) : step(-1) }
        if at.x <= 300, at.y > 200, at.y < 700 { confirm() }
    }

    // MARK: - Controls

    private var ink: Color { WrappedStory.isLight(page) ? WrappedInk.black.color() : .white }

    @ViewBuilder
    private func controls(_ story: WrappedStory, stage: WrappedStage) -> some View {
        WrappedProgress(count: pages.count, index: index, ink: ink, animated: !reduceMotion)
            .frame(width: 361 * stage.scale, height: 3 * stage.scale)
            .position(stage.point(196.5, 63.5))
            .accessibilityHidden(true)

        // The standard exit, in the page's own ink: white is lost on yellow.
        ChromeButton(systemName: "xmark", tint: ink, accessibilityLabel: "Close", action: onClose)
            .position(stage.point(349, 100))

        switch page {
        case .pick:
            main("This is my catch of the year", stage: stage, y: 765, fill: .black, text: .white) { confirm() }
            minor("Choose from all \(wrapped.planeCount.formatted())", stage: stage) { choosing = true }
        case .result:
            main("Share this catch", stage: stage, y: 755, fill: .black, text: .white) { share(story) }
            if wrapped.planeCount > 1 {
                minor("Pick a different one", stage: stage) {
                    pages.contains(.pick) ? step(-1) : (choosing = true)
                }
            }
        case .end:
            main("Share my year", stage: stage, y: 791, fill: WrappedInk(0x07090E), text: .white) { share(story) }
        default:
            EmptyView()
        }

        if nextShown || voiceOver, page != .pick, index < pages.count - 1 {
            // White on the farthest page too: its lower half is dark.
            let dark = WrappedStory.isLight(page) && page != .farthest
            Button { step(1) } label: {
                Image(systemName: "arrow.right")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(dark ? .white : WrappedInk.black.color())
                    .frame(width: 52, height: 52)
                    .background(dark ? WrappedInk.black.color() : .white, in: .circle)
                    .padding(6)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Next")
            .position(stage.point(345, page == .result ? 814 : 806))
            .transition(reduceMotion ? .opacity : .scale(scale: 0.01).combined(with: .opacity))
        }
    }

    private func main(_ title: String, stage: WrappedStage, y: Double, fill: WrappedInk, text: Color,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(sharing ? 0 : 1)
                if sharing { ProgressView().tint(text) }
            }
            .font(WrappedFont.label(17 * stage.scale).font)
            .foregroundStyle(text)
            .frame(width: 345 * stage.scale, height: 54 * stage.scale)
            .background(fill.color(), in: .rect(cornerRadius: Brand.Radius.row))
        }
        .buttonStyle(.plain)
        .disabled(sharing)
        .position(stage.point(196.5, y))
    }

    private func minor(_ title: String, stage: WrappedStage, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(WrappedFont.label(15 * stage.scale).font)
                .foregroundStyle(WrappedInk.black.color())
                .frame(width: 200 * stage.scale, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .position(stage.point(196.5, 815))
    }

    // MARK: - Moving

    private func step(_ by: Int) {
        let to = index + by
        guard pages.indices.contains(to) else { return }
        // Going on from the cards by any route settles the choice.
        if page == .pick, by > 0 { remember() }
        nextShown = false
        drag = 0
        forward = by > 0
        if reduceMotion {
            index = to
            pageStart = Date()
        } else {
            leaving = Turn(id: target, page: page, start: pageStart)
            index = to
            // The page starts its piece as it settles, not while it slides.
            pageStart = Date().addingTimeInterval(0.3)
            target += 1
            let mine = target
            withAnimation(.smooth(duration: 0.42)) { turns = mine } completion: {
                if target == mine { leaving = nil }
            }
        }
        if to > furthest {
            furthest = to
            YearWrappedSeason.markOpened(wrapped.year)
            if to == pages.count - 1 { YearWrappedTelemetry.finished(wrapped, via: via) }
        }
        if voiceOver, let story { AccessibilityNotification.Announcement(story.spoken(page)).post() }
    }

    private func slide(_ by: Int) {
        guard let story else { return }
        let to = min(max(0, chosen + by), story.picks.count - 1)
        guard to != chosen else { return }
        chosen = to
        story.chosen = to
        if voiceOver { AccessibilityNotification.Announcement("\(story.pick.ref.name), \(story.pick.reason)").post() }
    }

    private func confirm() {
        guard let story else { return }
        YearWrappedTelemetry.chose(wrapped, reason: story.pick.seal)
        step(1)
    }

    private func remember() {
        if let story { YearWrappedSeason.saveChoice(story.pick.ref.plane, year: wrapped.year) }
    }

    /// A plane from the full list goes in front of the suggestions.
    private func choose(_ plane: YearWrapped.Plane) {
        guard let story else { return }
        put(plane, in: story)
        YearWrappedTelemetry.chose(wrapped, reason: "all")
        remember()
        Task { await story.media.load([story.pick.ref], from: modelContext) }
        if page == .pick { step(1) } else { pageStart = Date() }
    }

    private func put(_ plane: YearWrapped.Plane, in story: WrappedStory) {
        if let known = story.picks.firstIndex(where: { $0.ref.plane == plane.ref.plane }) {
            chosen = known
        } else {
            story.picks.insert(.init(ref: plane.ref, reason: "Your pick", seal: "My pick"), at: 0)
            chosen = 0
        }
        story.chosen = chosen
    }

    // MARK: - Time

    /// Makes the cards. The first page holds on its still frame until they
    /// are ready, two seconds at most, because drawing a card takes the main
    /// thread for a moment and would make the runway stutter.
    private func prepare() async {
        guard story == nil else { return }
        openedAt = Date()
        let story = WrappedStory(wrapped, units: UnitPreferences.shared.units, handle: YearWrappedShare.claimedHandle,
                                 media: WrappedMedia())
        self.story = story
        if let saved = YearWrappedSeason.choice(year: wrapped.year),
           let plane = wrapped.planes.first(where: { $0.ref.plane == saved }) {
            put(plane, in: story)
        }
        // Not while the screen itself is still coming up.
        try? await Task.sleep(for: .seconds(0.5))
        await story.media.warm()
        // The first time a page is drawn it lays out its text and readies the
        // graphics chip, which would show as a skip just as the page arrives.
        for page in pages where !reduceMotion {
            guard !Task.isCancelled else { return }
            warming = page
            try? await Task.sleep(for: .milliseconds(40))
        }
        warming = nil
        let start = Task {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled, pageStart == nil { pageStart = Date() }
        }
        let records = [wrapped.highest, wrapped.fastest, wrapped.farthest].compactMap { $0?.ref }
        await story.media.load(records + story.picks.map(\.ref), from: modelContext) { await quiet() }
        start.cancel()
        // A photo where the plane can be seen goes before one where it can't,
        // unless the user has got there already.
        if furthest < (pages.firstIndex(of: .pick) ?? pages.count - 2), YearWrappedSeason.choice(year: wrapped.year) == nil {
            let seen = story.picks.filter { story.media.foundPlane($0.ref) }
            if !seen.isEmpty { story.picks = seen + story.picks.filter { !story.media.foundPlane($0.ref) } }
        }
        if pageStart == nil { pageStart = Date() }
    }

    /// Waits until making a card can't be felt: before the first page moves,
    /// or once a page has said its piece. From the pages that show cards on,
    /// it doesn't wait.
    private func quiet() async {
        let needed = pages.firstIndex { [.highest, .fastest, .farthest, .pick, .result, .end].contains($0) } ?? 0
        while !Task.isCancelled, pageStart != nil, index < needed {
            if nextShown {
                // Next is bouncing in, and may be pressed meanwhile.
                let page = index
                try? await Task.sleep(for: .milliseconds(500))
                if index == page { return }
            } else {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// The page's timed extras: the thumps, and Next once it has said its piece.
    private func run() async {
        guard let story, let pageStart else { return }
        let length = story.length(page)
        if !reduceMotion {
            // The page may start a moment from now.
            var clock = -max(0, pageStart.timeIntervalSinceNow)
            for beat in story.beats(page) {
                try? await Task.sleep(for: .seconds(max(0, beat.at - clock)))
                guard !Task.isCancelled else { return }
                clock = beat.at
                thump = WrappedThump(count: thump.count + 1, weight: beat.weight)
            }
            try? await Task.sleep(for: .seconds(max(0, length - clock)))
            guard !Task.isCancelled else { return }
        }
        withAnimation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.4)) { nextShown = true }
    }

    // MARK: - Sharing

    private func share(_ story: WrappedStory) {
        guard !sharing else { return }
        let page = page
        sharing = true
        YearWrappedTelemetry.shareTapped(wrapped, page: page)
        Task {
            // The card may still be on its way; the spinner shows meanwhile.
            await story.media.load([story.pick.ref], from: modelContext)
            await Task.yield()
            var items: [Any] = []
            if let image = YearWrappedShare.image(page, story) {
                items.append(WrappedPicture(image, title: story.headline(page).joined(separator: " ")))
            }
            items.append(YearWrappedShare.message(page, story))
            sharing = false
            shareItems = WrappedShareItems(page: page, items: items)
        }
    }
}

/// Runs one page's clock, and stops it when the page has come to rest.
private struct WrappedPagePlayer: View {
    let story: WrappedStory
    let page: YearWrapped.Page
    /// nil while the first page waits on its still frame.
    let start: Date?
    let drag: Double
    let paused: Bool
    /// Reduce Motion: only the finished page.
    let still: Bool
    let chosen: Int
    let version: Int

    @State private var rested: Date?

    private var done: Bool { still || (rested != nil && rested == start) }

    var body: some View {
        TimelineView(.animation(paused: paused || done)) { line in
            WrappedPageView(story: story, page: page,
                            time: done ? 60 : start.map { max(0, line.date.timeIntervalSince($0)) } ?? 0,
                            drag: drag, still: still, chosen: chosen, version: version)
        }
        .task(id: start) {
            guard !still, let start, let rest = story.rest(page) else { return }
            try? await Task.sleep(for: .seconds(max(0, start.timeIntervalSinceNow) + rest))
            if !Task.isCancelled { rested = start }
        }
    }
}

/// Slides a page in over the one before it, which drifts the same way and
/// darkens.
private struct WrappedPush: ViewModifier, Animatable {
    var turns: Double
    let target: Double
    /// Where it comes from or goes to, in screen widths.
    let travel: Double
    let arriving: Bool
    let width: CGFloat

    var animatableData: Double {
        get { turns }
        set { turns = newValue }
    }

    func body(content: Content) -> some View {
        let left = min(1, max(0, target - turns))
        content
            .overlay { if !arriving { Color.black.opacity(0.35 * (1 - left)) } }
            .offset(x: travel * width * (arriving ? left : 1 - left))
    }
}

private struct WrappedShareItems: Identifiable {
    let id = UUID()
    let page: YearWrapped.Page
    let items: [Any]
}

// MARK: - Haptics

struct WrappedThump: Equatable {
    enum Weight { case light, medium, heavy }
    var count = 0
    var weight = Weight.light

    var feedback: SensoryFeedback {
        switch weight {
        case .light: .impact(weight: .light)
        case .medium: .impact(weight: .medium)
        case .heavy: .impact(weight: .heavy)
        }
    }
}

// MARK: - Layout

/// The artboard's place on this phone.
nonisolated struct WrappedStage: Equatable {
    let size: CGSize
    let scale: CGFloat

    init(size: CGSize) {
        self.size = size
        scale = max(0.01, min(size.width / 393, size.height / 852))
    }

    private var origin: CGPoint {
        CGPoint(x: (size.width - 393 * scale) / 2, y: (size.height - 852 * scale) / 2)
    }
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * scale, y: origin.y + y * scale) }
    func artboard(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale) }
}

private struct WrappedProgress: View {
    let count: Int
    let index: Int
    let ink: Color
    let animated: Bool

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(ink.opacity(0.3))
                    .overlay {
                        Capsule().fill(ink).scaleEffect(x: i <= index ? 1 : 0, anchor: .leading)
                    }
            }
        }
        .animation(animated ? .easeOut(duration: 0.35) : nil, value: index)
    }
}

// MARK: - Touch

/// What a finished touch meant.
nonisolated enum WrappedTouch: Equatable {
    case tap(CGPoint), swipeDown, swipeLeft, swipeRight, none

    static func classify(translation t: CGSize, start: CGPoint) -> WrappedTouch {
        if t.height > 110, t.height > abs(t.width) { return .swipeDown }
        if abs(t.width) > 30, abs(t.width) > abs(t.height) { return t.width < 0 ? .swipeLeft : .swipeRight }
        if abs(t.width) < 12, abs(t.height) < 12 { return .tap(start) }
        return .none
    }
}

// MARK: - Choose from all

/// Every plane of the year, rarest first, to pick any of them.
struct WrappedChooser: View {
    let planes: [YearWrapped.Plane]
    let onChoose: (YearWrapped.Plane) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var sorted: [YearWrapped.Plane] = []
    @State private var search = ""

    private var shown: [YearWrapped.Plane] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.ref.name.localizedStandardContains(q) || $0.title.localizedStandardContains(q)
                || ($0.ref.place?.localizedStandardContains(q) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            List(shown) { plane in
                Button { onChoose(plane) } label: {
                    HStack(spacing: 12) {
                        FocusThumbnail(url: plane.photoFilename.flatMap { CatchPhotoStore.fileURL(forFilename: $0) },
                                       focus: plane.focus, side: 56)
                            .clipShape(.rect(cornerRadius: Brand.Radius.row))
                            .catchPhotoReplayMask()
                        VStack(alignment: .leading, spacing: 3) {
                            Text(plane.ref.name)
                                .font(.headline)
                                .foregroundStyle(Brand.Color.textPrimary)
                            Text("\(plane.title), \(YearWrappedDates.shortDay(plane.ref.dayKey))")
                                .font(.subheadline)
                                .foregroundStyle(Brand.Color.textSecondary)
                        }
                        Spacer(minLength: 0)
                        Text(plane.rarity.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(plane.rarity.tint)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowBackground(Brand.Color.bgPrimary)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Brand.Color.bgPrimary)
            .overlay {
                if !search.isEmpty, shown.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Type, tail number or place")
            .navigationTitle("Catch of the year")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } }
            }
        }
        .onAppear {
            if sorted.isEmpty { sorted = planes.sorted { $0.rarity.ordinal > $1.rarity.ordinal } }
        }
    }
}
