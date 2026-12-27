//
//  HostedScreen.swift
//  TailspotTests
//
//  Hosts a live SwiftUI screen in a window the size of a given phone and
//  reads back what VoiceOver would: every element's label, value, traits and
//  frame. That tree is the only public view of what a SwiftUI screen shows
//  and where (its Texts and Buttons are not UIViews), so it turns "render a
//  PNG and look" into "this label is on screen, this button is 44 pt".
//
//  SwiftUI builds the tree only while an assistive client is running.
//  `AccessibilityAutomation` flips the same switch XCUITest does, while at
//  least one screen is hosted. It is a private symbol, so it lives in the
//  test target only, and `HostedScreen` throws if the tree does not appear:
//  a check that silently saw nothing would pass.
//
//  Not to be relied on: navigation-bar items. Their labels are UIKit's and
//  differ between iOS 26 releases.
//

#if DEBUG
import SwiftUI
import SwiftData
import Testing
import UIKit
@testable import Tailspot

@MainActor
enum AccessibilityAutomation {
    private static var users = 0

    private static let set: (@convention(c) (Int32) -> Void)? = {
        guard let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)
    }()

    static func begin() {
        users += 1
        if users == 1 { set?(1) }
    }

    static func end() {
        users -= 1
        if users == 0 { set?(0) }
    }
}

/// A phone the layout tests run on: its screen and its safe-area insets.
struct TestPhone: CustomTestStringConvertible {
    let name: String
    let size: CGSize
    let top: CGFloat
    let bottom: CGFloat
    var testDescription: String { name }

    /// The smallest screen iOS 26 runs on.
    static let se = TestPhone(name: "SE", size: CGSize(width: 375, height: 667), top: 20, bottom: 0)
    static let iPhone16 = TestPhone(name: "iPhone 16", size: CGSize(width: 393, height: 852), top: 59, bottom: 34)
}

@MainActor
final class HostedScreen {
    struct Element {
        let object: NSObject
        let label: String
        let value: String
        let frame: CGRect
        let traits: UIAccessibilityTraits
        /// True for elements SwiftUI drew, false for UIKit's own (scroll
        /// indicators, navigation-bar buttons, MapKit).
        let isSwiftUI: Bool
        var isButton: Bool { traits.contains(.button) }
    }

    struct EmptyTree: Error {}

    let host: UIHostingController<AnyView>
    let window: UIWindow
    var view: UIView { host.view }

    /// `style` is what the PHONE is set to; screens keep any lock of their own.
    init(_ content: some View, phone: TestPhone = .se, type: DynamicTypeSize = .large,
         style: UIUserInterfaceStyle = .dark) throws {
        AccessibilityAutomation.begin()
        host = UIHostingController(rootView: AnyView(content.dynamicTypeSize(type)))
        // In the app's scene, or a navigation push never finishes.
        let scene = try #require(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: phone.size)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.isHidden = false
        // The window takes the SIMULATOR's insets; swap in the phone's.
        let device = window.safeAreaInsets
        host.additionalSafeAreaInsets = UIEdgeInsets(
            top: phone.top - device.top, left: 0, bottom: phone.bottom - device.bottom, right: 0)
        layout()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        AccessibilityAutomation.end()
    }

    func layout() {
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
    }

    /// Everything VoiceOver can reach, in reading order.
    var elements: [Element] {
        var found: [Element] = []
        func walk(_ object: NSObject, depth: Int) {
            guard depth < 80 else { return }
            let label = object.accessibilityLabel ?? ""
            if object.isAccessibilityElement || !label.isEmpty {
                found.append(Element(object: object, label: label,
                                     value: object.accessibilityValue ?? "",
                                     frame: object.accessibilityFrame,
                                     traits: object.accessibilityTraits,
                                     isSwiftUI: !(object is UIView)))
            }
            if let children = object.accessibilityElements as? [NSObject], !children.isEmpty {
                for child in children { walk(child, depth: depth + 1) }
            } else if let view = object as? UIView, !view.isHidden {
                for child in view.subviews { walk(child, depth: depth + 1) }
            }
        }
        walk(host.view, depth: 0)
        return found
    }

    /// The first element `matching`, waiting for async content and for the
    /// tree itself. Throws when it never shows up. The long timeout is only
    /// ever spent on a failure: the parallel full suite starves the main
    /// thread for seconds at a time.
    @discardableResult
    func element(_ what: String, timeout: Double = 30,
                 where matching: (Element) -> Bool) async throws -> Element {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            layout()
            if let hit = elements.first(where: matching) { return hit }
            try await Task.sleep(for: .seconds(0.05))
        } while Date() < deadline
        let seen = elements.map(\.label)
        return try #require(nil as Element?, "no \(what) on screen; found \(seen)")
    }

    /// Waits until the tree has something in it and has stopped changing.
    func settledElements() async throws -> [Element] {
        var last: [String] = []
        for _ in 0..<60 {
            layout()
            let now = elements
            let shape = now.map { "\($0.label)\($0.frame)" }
            if !now.isEmpty, shape == last { return now }
            last = shape
            try await Task.sleep(for: .seconds(0.1))
        }
        if last.isEmpty { throw EmptyTree() }
        return elements
    }

    /// Every UIView under `root`, `root` included.
    static func descendants(of root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { descendants(of: $0) }
    }
}

/// Collects frames of the views a test puts INTO one of the app's layout
/// containers.
@MainActor
final class FrameLog {
    var frames: [String: CGRect] = [:]

    func frame(_ name: String) throws -> CGRect {
        try #require(frames[name], "\(name) was never laid out")
    }
}

extension View {
    func logsFrame(_ name: String, in log: FrameLog) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { log.frames[name] = $0 }
    }
}

/// The size a view takes when nothing constrains it past `width`.
@MainActor
func naturalSize(_ view: some View, width: CGFloat = 10_000,
                 type: DynamicTypeSize = .large) -> CGSize {
    UIHostingController(rootView: view.dynamicTypeSize(type))
        .sizeThatFits(in: CGSize(width: width, height: 10_000))
}
#endif
