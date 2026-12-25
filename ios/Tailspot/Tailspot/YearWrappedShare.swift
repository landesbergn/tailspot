//
//  YearWrappedShare.swift
//  Tailspot
//
//  The two pictures people share from Tailspot Wrapped, 1080 × 1920: their
//  catch of the year, and their year as a Tailspot card. Each is the page
//  itself, drawn offscreen with the app's name where the buttons were.
//
//  Privacy: the cards show the place name the catch was saved with, the same
//  as the app's existing share card. No map or coordinate goes on either.
//

import LinkPresentation
import SwiftUI

struct WrappedPageView: View {
    let story: WrappedStory
    let page: YearWrapped.Page
    var time = 60.0
    var drag = 0.0
    var clean = false
    var still = false
    /// Not used in drawing: the story is a class, so without these two a
    /// page that is standing still would not redraw for a new choice or a
    /// card that has just been made.
    var chosen = 0
    var version = 0

    var body: some View {
        // Every page paints its whole ground, so nothing shows through.
        Canvas(opaque: true) { context, size in
            story.draw(page, time, on: WrappedPen(context, size: size), drag: drag, clean: clean, still: still)
        }
    }
}

enum YearWrappedShare {
    /// Points; rendered at scale 3 → 1080 × 1920 px.
    static let canvas = CGSize(width: 360, height: 640)
    static var storeURL: URL { AppStoreListing.url(campaign: YearWrappedTelemetry.campaign) }

    static var claimedHandle: String? {
        let raw = UserDefaults.standard.string(forKey: SpotterHandle.storageKey)
        return AnalyticsIdentity.isClaimedHandle(raw, placeholder: SpotterHandle.defaultPlaceholder) ? raw : nil
    }

    /// The link sits mid-sentence so Messages keeps it a plain link instead
    /// of a big preview bubble (same reason as the weekly recap's text).
    static func message(_ page: YearWrapped.Page, _ story: WrappedStory) -> String {
        let get = "Get Tailspot at \(storeURL.absoluteString) and catch your own."
        if page == .result { return "My catch of the year: \(story.pick.ref.name). \(get)" }
        return "I caught \(CountCopy.phrase(story.wrapped.planeCount, singular: "plane")) with my iPhone in \(String(story.wrapped.year)). \(get)"
    }

    static func image(_ page: YearWrapped.Page, _ story: WrappedStory) -> UIImage? {
        let renderer = ImageRenderer(
            content: WrappedPageView(story: story, page: page, clean: true, still: true)
                .frame(width: canvas.width, height: canvas.height))
        renderer.scale = 3
        renderer.isOpaque = true
        return renderer.uiImage
    }
}

/// The picture with a title and itself as the preview. Shared next to a
/// message, a bare image leaves the sheet's header showing a text icon.
final class WrappedPicture: NSObject, UIActivityItemSource {
    let image: UIImage
    let title: String

    init(_ image: UIImage, title: String) {
        self.image = image
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { image }

    func activityViewController(_ controller: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { image }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let about = LPLinkMetadata()
        about.title = title
        about.imageProvider = NSItemProvider(object: image)
        about.iconProvider = NSItemProvider(object: image)
        return about
    }
}
