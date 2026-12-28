//
//  ClusteredMapView.swift
//  Tailspot
//
//  `MKMapView` with MapKit's built-in annotation clustering, which the
//  SwiftUI `Map` does not offer. MapKit makes a view only for what is on
//  screen and merges dots that would overlap, so the number of views stays
//  small however many catches there are.
//

import MapKit
import SwiftUI
import SwiftData

struct ClusteredMapView: UIViewRepresentable {
    let pins: [MapPin]
    /// The map fits the pins each time this changes.
    let fitRequest: Int
    let onSelect: (MapSelection) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        let style = MKStandardMapConfiguration(elevationStyle: .realistic)
        style.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = style
        map.showsCompass = false
        map.delegate = context.coordinator
        map.register(CatchDotView.self,
                     forAnnotationViewWithReuseIdentifier: MKMapViewDefaultAnnotationViewReuseIdentifier)
        map.register(CatchClusterView.self,
                     forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelect = onSelect
        coordinator.show(pins, on: map)
        if coordinator.fitRequest != fitRequest, let region = MapPin.region(fitting: pins) {
            coordinator.fitRequest = fitRequest
            map.setRegion(region, animated: false)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var onSelect: (MapSelection) -> Void = { _ in }
        var fitRequest = 0
        private var shown: [PersistentIdentifier: CatchAnnotation] = [:]
        private var lastPins: [MapPin] = []

        /// Add and remove only what changed, so closing a sheet or changing
        /// the filter doesn't rebuild thousands of annotations.
        func show(_ pins: [MapPin], on map: MKMapView) {
            guard pins != lastPins else { return }
            lastPins = pins
            var next: [PersistentIdentifier: CatchAnnotation] = [:]
            next.reserveCapacity(pins.count)
            var added: [CatchAnnotation] = []
            for pin in pins {
                if let existing = shown[pin.id], existing.pin == pin {
                    next[pin.id] = existing
                } else {
                    let annotation = CatchAnnotation(pin: pin)
                    next[pin.id] = annotation
                    added.append(annotation)
                }
            }
            let removed = shown.filter { next[$0.key] !== $0.value }.map(\.value)
            shown = next
            map.removeAnnotations(removed)
            map.addAnnotations(added)
        }

        func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
            if let dot = annotation as? CatchAnnotation {
                mapView.deselectAnnotation(annotation, animated: false)
                onSelect(.single(dot.pin.id))
            } else if let cluster = annotation as? MKClusterAnnotation {
                mapView.deselectAnnotation(annotation, animated: false)
                open(cluster, on: mapView)
            }
        }

        private func open(_ cluster: MKClusterAnnotation, on map: MKMapView) {
            let pins = cluster.memberAnnotations.compactMap { ($0 as? CatchAnnotation)?.pin }
            let metersPerPoint = MKMetersPerMapPointAtLatitude(map.centerCoordinate.latitude)
            if MapPin.clusterOpensList(
                spreadMeters: MapPin.spreadMeters(pins),
                visibleWidthMeters: map.visibleMapRect.width * metersPerPoint
            ) {
                onSelect(.stack(Set(pins.map(\.id))))
                return
            }
            let rect = pins.reduce(MKMapRect.null) { rect, pin in
                rect.union(MKMapRect(origin: MKMapPoint(pin.coordinate),
                                     size: MKMapSize(width: 1, height: 1)))
            }
            map.setVisibleMapRect(
                rect,
                edgePadding: UIEdgeInsets(top: 100, left: 60, bottom: 140, right: 60),
                animated: !UIAccessibility.isReduceMotionEnabled
            )
        }
    }
}

/// One catch on the map.
nonisolated final class CatchAnnotation: NSObject, MKAnnotation {
    let pin: MapPin
    let coordinate: CLLocationCoordinate2D

    init(pin: MapPin) {
        self.pin = pin
        self.coordinate = pin.coordinate
        super.init()
    }
}

/// A rarity-tinted dot, with a halo for legendary.
final class CatchDotView: MKAnnotationView {
    private static var images: [Rarity: UIImage] = [:]

    override var annotation: (any MKAnnotation)? {
        didSet { configure() }
    }

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        collisionMode = .circle
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configure() {
        // Set on every reuse: without it MapKit stops clustering the view.
        clusteringIdentifier = "catch"
        displayPriority = .defaultHigh
        guard let pin = (annotation as? CatchAnnotation)?.pin else { return }
        image = Self.image(for: pin.rarity)
        isAccessibilityElement = true
        accessibilityLabel = "\(pin.title), \(pin.rarity.label)"
        accessibilityTraits = .button
    }

    /// Drawn once per tier. The 44 pt canvas is the HIG tap target.
    private static func image(for rarity: Rarity) -> UIImage {
        if let cached = images[rarity] { return cached }
        let tint = UIColor(rarity.tint)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 44, height: 44)).image { context in
            let cg = context.cgContext
            let dot = CGRect(x: 14, y: 14, width: 16, height: 16)
            cg.saveGState()
            cg.setShadow(offset: .zero, blur: 6, color: tint.withAlphaComponent(0.6).cgColor)
            tint.setFill()
            cg.fillEllipse(in: dot)
            cg.restoreGState()
            UIColor.white.withAlphaComponent(0.9).setStroke()
            cg.setLineWidth(2)
            cg.strokeEllipse(in: dot.insetBy(dx: 1, dy: 1))
            if rarity == .legendary {
                tint.withAlphaComponent(0.6).setStroke()
                cg.setLineWidth(1)
                cg.strokeEllipse(in: CGRect(x: 7, y: 7, width: 30, height: 30))
            }
        }
        images[rarity] = image
        return image
    }
}

/// A numbered bubble for dots that would overlap, tinted by the rarest.
final class CatchClusterView: MKAnnotationView {
    override var annotation: (any MKAnnotation)? {
        didSet { configure() }
    }

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        collisionMode = .circle
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configure() {
        displayPriority = .required
        guard let cluster = annotation as? MKClusterAnnotation else { return }
        let pins = cluster.memberAnnotations.compactMap { ($0 as? CatchAnnotation)?.pin }
        let count = MapSummary(pins).catches
        let rarest = pins.map(\.rarity).max { $0.ordinal < $1.ordinal } ?? .common
        image = Self.image(count: count, tint: UIColor(rarest.tint))
        isAccessibilityElement = true
        accessibilityLabel = "\(CountCopy.phrase(count, singular: "catch", plural: "catches")), rarest \(rarest.label)"
        accessibilityTraits = .button
    }

    private static func image(count: Int, tint: UIColor) -> UIImage {
        let text = "\(count)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont(name: "B612Mono-Bold", size: 12)
                ?? UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
            .foregroundColor: UIColor.black.withAlphaComponent(0.85),
        ]
        let textSize = text.size(withAttributes: attributes)
        let diameter = max(30, ceil(textSize.width) + 14)
        let side = max(44, diameter + 4)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            let cg = context.cgContext
            let circle = CGRect(x: (side - diameter) / 2, y: (side - diameter) / 2,
                                width: diameter, height: diameter)
            tint.setFill()
            cg.fillEllipse(in: circle)
            UIColor.white.withAlphaComponent(0.9).setStroke()
            cg.setLineWidth(2)
            cg.strokeEllipse(in: circle.insetBy(dx: 1, dy: 1))
            text.draw(at: CGPoint(x: (side - textSize.width) / 2, y: (side - textSize.height) / 2),
                      withAttributes: attributes)
        }
    }
}
