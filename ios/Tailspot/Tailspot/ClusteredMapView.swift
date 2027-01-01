//
//  ClusteredMapView.swift
//  Tailspot
//
//  `MKMapView` with MapKit's built-in annotation clustering, which the
//  SwiftUI `Map` does not offer. MapKit makes a view for every annotation in
//  view and then merges the ones that overlap, so it is given spots
//  (`MapSpot`, capped), never one annotation per catch.
//

import MapKit
import SwiftUI

struct ClusteredMapView: UIViewRepresentable {
    let spots: [MapSpot]
    /// The map fits the spots each time this changes.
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
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelect = onSelect
        coordinator.show(spots, on: map)
        if coordinator.fitRequest != fitRequest {
            coordinator.fitRequest = fitRequest
            if let region = MapPin.region(fitting: spots.flatMap(\.pins)) {
                map.setRegion(region, animated: false)
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var onSelect: (MapSelection) -> Void = { _ in }
        var fitRequest = 0
        private var shown: [CatchAnnotation] = []

        /// Add and remove only what changed, so closing a sheet leaves the
        /// map alone.
        func show(_ spots: [MapSpot], on map: MKMapView) {
            guard spots != shown.map(\.spot) else { return }
            // A catch is in one spot, so a spot's first catch identifies it.
            var old = Dictionary(uniqueKeysWithValues: shown.map { ($0.spot.pins[0].id, $0) })
            var added: [CatchAnnotation] = []
            shown = spots.map { spot in
                if let same = old[spot.pins[0].id], same.spot == spot {
                    old[spot.pins[0].id] = nil
                    return same
                }
                let annotation = CatchAnnotation(spot: spot)
                added.append(annotation)
                return annotation
            }
            map.removeAnnotations(Array(old.values))
            map.addAnnotations(added)
        }

        /// The dot or bubble the current touch started on.
        private weak var touched: MKAnnotationView?

        // MapKit's own selection waits half a second for a second tap, which
        // reads as a tap that did nothing (Noah, 2026-12-31). This one acts
        // when the finger lifts. It only takes touches that start on a dot or
        // bubble, so a double tap on the map itself still zooms.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view, !(current is MKAnnotationView) { view = current.superview }
            touched = view as? MKAnnotationView
            return touched != nil
        }

        /// MapKit's taps wait for this one, so one tap never acts twice.
        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UITapGestureRecognizer
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let map = gesture.view as? MKMapView, let annotation = touched?.annotation else { return }
            open(annotation, on: map)
        }

        /// Selection that did not come from a touch.
        func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
            mapView.deselectAnnotation(annotation, animated: false)
            open(annotation, on: mapView)
        }

        private func open(_ annotation: any MKAnnotation, on map: MKMapView) {
            if let dot = annotation as? CatchAnnotation {
                let pins = dot.spot.pins
                onSelect(pins.count == 1 ? .single(pins[0].id) : .stack(Set(pins.map(\.id))))
            } else if let cluster = annotation as? MKClusterAnnotation {
                zoom(to: cluster, on: map)
            }
        }

        private func zoom(to cluster: MKClusterAnnotation, on map: MKMapView) {
            let pins = cluster.pins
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
            let fitted = map.mapRectThatFits(
                rect, edgePadding: UIEdgeInsets(top: 100, left: 60, bottom: 140, right: 60))
            guard let biggest = cluster.spots.max(by: { $0.pins.count < $1.pins.count }) else { return }
            map.setVisibleMapRect(
                MapSpot.zoomTarget(fitted: fitted, visible: map.visibleMapRect,
                                   biggest: MKMapPoint(biggest.coordinate)),
                animated: !UIAccessibility.isReduceMotionEnabled
            )
        }
    }
}

/// One spot on the map: a single catch, or a stack of them.
nonisolated final class CatchAnnotation: NSObject, MKAnnotation {
    let spot: MapSpot
    let coordinate: CLLocationCoordinate2D

    init(spot: MapSpot) {
        self.spot = spot
        self.coordinate = spot.coordinate
        super.init()
    }
}

private extension MKClusterAnnotation {
    var spots: [MapSpot] { memberAnnotations.compactMap { ($0 as? CatchAnnotation)?.spot } }
    var pins: [MapPin] { spots.flatMap(\.pins) }
}

/// A rarity-tinted dot over its callsign for one catch, with a halo for
/// legendary; the numbered bubble for a stack.
final class CatchDotView: MKAnnotationView {
    private static var images: [Rarity: UIImage] = [:]
    /// Hangs below the dot, outside the view's bounds, so it takes no taps
    /// and does not count when MapKit decides what overlaps.
    private let callsign = UILabel()

    override var annotation: (any MKAnnotation)? {
        didSet { configure() }
    }

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        collisionMode = .circle
        callsign.font = .systemFont(ofSize: 11, weight: .semibold)
        callsign.textColor = .white
        callsign.layer.shadowColor = UIColor.black.cgColor
        callsign.layer.shadowOpacity = 0.9
        callsign.layer.shadowRadius = 1.5
        callsign.layer.shadowOffset = .zero
        callsign.isAccessibilityElement = false
        addSubview(callsign)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configure() {
        // Set on every reuse: without it MapKit stops clustering the view.
        clusteringIdentifier = "catch"
        displayPriority = .defaultHigh
        guard let pins = (annotation as? CatchAnnotation)?.spot.pins, let pin = pins.first else { return }
        callsign.isHidden = pins.count > 1
        guard pins.count == 1 else {
            CatchBubble.dress(self, for: pins)
            return
        }
        image = Self.image(for: pin.rarity)
        callsign.text = pin.title
        callsign.sizeToFit()
        callsign.center = CGPoint(x: 22, y: 40)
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

/// The bubble for spots that would overlap.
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
        CatchBubble.dress(self, for: cluster.pins)
    }
}

/// The numbered bubble: a dark disc with a ring split by rarity (`RarityMix`),
/// so one legendary does not make a whole city look legendary.
private enum CatchBubble {
    static func dress(_ view: MKAnnotationView, for pins: [MapPin]) {
        let mix = RarityMix(pins)
        view.image = image(of: mix)
        view.isAccessibilityElement = true
        view.accessibilityLabel = mix.spoken
        view.accessibilityTraits = .button
    }

    private static func image(of mix: RarityMix) -> UIImage {
        let text = "\(mix.total)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont(name: "B612Mono-Bold", size: 12)
                ?? UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
            .foregroundColor: UIColor(Brand.Color.textPrimary),
        ]
        let textSize = text.size(withAttributes: attributes)
        let ring: CGFloat = 4
        let diameter = max(34, ceil(textSize.width) + 20)
        let side = max(44, diameter + 4)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            let cg = context.cgContext
            let center = CGPoint(x: side / 2, y: side / 2)
            let disc = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                              width: diameter, height: diameter)
            // A dark edge outside the ring keeps it clear of pale map tiles.
            UIColor(Brand.Color.bgSurface).setFill()
            cg.fillEllipse(in: disc.insetBy(dx: -1, dy: -1))
            UIColor(Brand.Color.bgElevated).setFill()
            cg.fillEllipse(in: disc)
            cg.setLineWidth(ring)
            for slice in mix.slices {
                // Clockwise from the top.
                cg.addArc(center: center, radius: (diameter - ring) / 2,
                          startAngle: (slice.start * 2 - 0.5) * .pi,
                          endAngle: (slice.end * 2 - 0.5) * .pi,
                          clockwise: false)
                UIColor(slice.rarity.tint).setStroke()
                cg.strokePath()
            }
            text.draw(at: CGPoint(x: (side - textSize.width) / 2, y: (side - textSize.height) / 2),
                      withAttributes: attributes)
        }
    }
}
