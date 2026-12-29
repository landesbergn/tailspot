//
//  MapPins.swift
//  Tailspot
//
//  The Map screen's data: one plain value per catch, read off the main
//  thread, and the pure rules that work on them.
//

import CoreLocation
import Foundation
import MapKit
import SwiftData

nonisolated struct MapPin: Identifiable, Equatable, Sendable {
    let id: PersistentIdentifier
    let latitude: Double
    let longitude: Double
    let rarity: Rarity
    /// `Streaks.catchKey`: what a catch count counts.
    let catchKey: String
    let title: String
    let caughtAt: Date

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    static func pins(from rows: [Catch]) -> [MapPin] {
        rows.compactMap { row in
            let position = CLLocationCoordinate2D(latitude: row.observerLat, longitude: row.observerLon)
            guard CLLocationCoordinate2DIsValid(position) else { return nil }
            return MapPin(
                id: row.persistentModelID,
                latitude: position.latitude,
                longitude: position.longitude,
                rarity: row.resolvedRarity,
                catchKey: Streaks.catchKey(for: row),
                title: row.callsign ?? row.icao24.uppercased(),
                caughtAt: row.caughtAt
            )
        }
    }

    /// Every catch, newest first, so the stack list needs no sort of its own.
    static func load(in container: ModelContainer) async -> [MapPin] {
        await HangarBackgroundWork.withAllCatches(in: container) { rows in
            pins(from: rows).sorted { $0.caughtAt > $1.caughtAt }
        }
    }

    /// `pins` at `minimum` rarity or above; all of them when nil.
    static func filtered(_ pins: [MapPin], minimum: Rarity?) -> [MapPin] {
        guard let minimum else { return pins }
        return pins.filter { $0.rarity.ordinal >= minimum.ordinal }
    }

    /// The region that shows every pin, or nil when there are none.
    static func region(fitting pins: [MapPin]) -> MKCoordinateRegion? {
        guard let first = pins.first else { return nil }
        if pins.count == 1 {
            return MKCoordinateRegion(center: first.coordinate,
                                      latitudinalMeters: 5_000, longitudinalMeters: 5_000)
        }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for pin in pins {
            minLat = min(minLat, pin.latitude)
            maxLat = max(maxLat, pin.latitude)
            minLon = min(minLon, pin.longitude)
            maxLon = max(maxLon, pin.longitude)
        }
        // MKMapView raises on a span wider than the world, so both are capped.
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2,
                                           longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: min(max((maxLat - minLat) * 1.4, 0.04), 170),
                longitudeDelta: min(max((maxLon - minLon) * 1.4, 0.04), 350)
            )
        )
    }

    /// The diagonal of the box around `pins`, in meters.
    static func spreadMeters(_ pins: [MapPin]) -> Double {
        guard let first = pins.first else { return 0 }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for pin in pins {
            minLat = min(minLat, pin.latitude)
            maxLat = max(maxLat, pin.latitude)
            minLon = min(minLon, pin.longitude)
            maxLon = max(maxLon, pin.longitude)
        }
        return CLLocation(latitude: minLat, longitude: minLon)
            .distance(from: CLLocation(latitude: maxLat, longitude: maxLon))
    }

    /// Whether tapping a cluster lists its catches instead of zooming: they
    /// are all within 100 m, about how far GPS scatters catches made at one
    /// place, or the map is already as close as is useful.
    /// Without this a stack at one spot could never be opened.
    static func clusterOpensList(spreadMeters: Double, visibleWidthMeters: Double) -> Bool {
        spreadMeters < 100 || visibleWidthMeters < 150
    }
}

/// Catches made at about the same place, drawn as one annotation. MapKit makes
/// a view for every annotation in view *before* it clusters them (measured:
/// 15,000 catches made 15,000 views), so the stacking has to happen first.
nonisolated struct MapSpot: Equatable, Sendable {
    /// Never empty.
    let pins: [MapPin]

    var coordinate: CLLocationCoordinate2D { pins[0].coordinate }

    /// The most annotations the map is ever given.
    static let limit = 1_000

    /// Pins grouped on a grid of about 20 m, coarser only when that would
    /// leave more than `limit` spots.
    static func spots(from pins: [MapPin], limit: Int = limit) -> [MapSpot] {
        var cell = 0.0002 // degrees of latitude, about 22 m
        while true {
            let spots = grouped(pins, cell: cell)
            if spots.count <= max(limit, 1) || cell > 360 { return spots }
            cell *= 2
        }
    }

    /// Where a tapped cluster zooms to: `fitted`, the view that shows all of
    /// it, when that is at least twice as close as now. Otherwise four times
    /// closer around its biggest spot, because MapKit can keep a cluster whole
    /// at the zoom that fits it, and the tap would then do nothing.
    static func zoomTarget(fitted: MKMapRect, visible: MKMapRect, biggest: MKMapPoint) -> MKMapRect {
        if fitted.width <= visible.width / 2 { return fitted }
        let size = MKMapSize(width: visible.width / 4, height: visible.height / 4)
        return MKMapRect(
            origin: MKMapPoint(x: biggest.x - size.width / 2, y: biggest.y - size.height / 2),
            size: size)
    }

    private struct Cell: Hashable {
        let x: Int
        let y: Int
    }

    private static func grouped(_ pins: [MapPin], cell: Double) -> [MapSpot] {
        var order: [Cell] = []
        var members: [Cell: [MapPin]] = [:]
        for pin in pins {
            let key = Cell(x: Int((pin.longitude / cell).rounded(.down)),
                           y: Int((pin.latitude / cell).rounded(.down)))
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(pin)
        }
        return order.compactMap { members[$0].map(MapSpot.init(pins:)) }
    }
}

/// What the Map's bottom panel says about the pins on screen.
nonisolated struct MapSummary: Equatable, Sendable {
    let sightings: Int
    let catches: Int
    let oldest: Date?
    let newest: Date?
}

nonisolated extension MapSummary {
    init(_ pins: [MapPin]) {
        self.init(
            sightings: pins.count,
            catches: Set(pins.map(\.catchKey)).count,
            oldest: pins.map(\.caughtAt).min(),
            newest: pins.map(\.caughtAt).max()
        )
    }
}

/// What a tap on the map opens.
nonisolated enum MapSelection: Identifiable, Hashable {
    case single(PersistentIdentifier)
    case stack(Set<PersistentIdentifier>)

    var id: Self { self }
}
