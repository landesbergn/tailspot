//
//  LocationManager.swift
//  Tailspot
//
//  Wraps Apple's CLLocationManager and exposes GPS + true-north heading
//  as @Published properties so SwiftUI views auto-refresh when they change.
//

import Foundation
import Combine
import CoreLocation
import os

final class LocationManager: NSObject, ObservableObject {
    private let manager = CLLocationManager()

    // GPS
    @Published var latitude: Double?     // degrees
    @Published var longitude: Double?    // degrees
    @Published var altitude: Double?     // meters above sea level
    @Published var horizontalAccuracy: Double?  // meters; lower is better

    // Compass
    @Published var heading: Double?              // 0-360, degrees from true north
    @Published var headingAccuracy: Double?      // degrees; -1 means invalid

    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined

    /// Called with every compass reading (degrees, same value as
    /// `heading`), on the main thread. ContentView points it at
    /// `MotionManager.noteCompass` so the gyro can carry the heading
    /// between readings.
    var onHeading: ((Double) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        // Pin heading reference to portrait. Without this, iOS uses the
        // current UI orientation, so a brief device rotation gives back
        // heading values relative to a different axis — rare but baffling.
        manager.headingOrientation = .portrait
        // Every reading, not only whole-degree changes: `onHeading` feeds
        // the gyro fusion, which needs the compass while the phone is
        // still (to correct gyro drift) as much as while it turns. What
        // the rest of the app sees through `heading` keeps the old
        // whole-degree cadence (see `didUpdateHeading`).
        manager.headingFilter = kCLHeadingFilterNone
        authorizationStatus = manager.authorizationStatus
    }

    /// Trigger the iOS permission prompt (no-op if already granted).
    /// Updates begin automatically once the user grants permission.
    func requestPermissionAndStart() {
        manager.requestWhenInUseAuthorization()
    }
}

extension LocationManager {
    /// Snapshot the current GPS state as a CLLocation, or nil if we
    /// don't have a fix yet. Used by ADSBManager to know the bbox to
    /// query OpenSky with.
    var cllocation: CLLocation? {
        guard let lat = latitude, let lon = longitude else { return nil }
        return CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
            altitude: altitude ?? 0,
            horizontalAccuracy: horizontalAccuracy ?? -1,
            verticalAccuracy: -1,
            timestamp: Date()
        )
    }
}

extension LocationManager: CLLocationManagerDelegate {

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
            manager.startUpdatingHeading()
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        latitude = last.coordinate.latitude
        longitude = last.coordinate.longitude
        altitude = last.altitude
        horizontalAccuracy = last.horizontalAccuracy
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // trueHeading is -1 until we get a GPS fix; fall back to magnetic until then.
        let value = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        onHeading?(value)
        // Publish as before the filter was lifted: heading and accuracy
        // together, when the heading has moved a degree or more. Every
        // publish re-evaluates the views observing this object (the whole
        // camera screen), so the finer readings stay out. Accuracy alone
        // publishes only when it moves a degree or changes validity: it
        // jitters by fractions of a degree on every reading.
        if Self.shouldPublish(heading: value, published: heading) {
            heading = value
            headingAccuracy = newHeading.headingAccuracy
        } else if Self.shouldPublish(
            accuracy: newHeading.headingAccuracy, published: headingAccuracy) {
            headingAccuracy = newHeading.headingAccuracy
        }
    }

    /// Whether a compass reading differs enough from the published one to
    /// publish: the first reading, or a degree or more (the cadence iOS's
    /// default heading filter gave).
    nonisolated static func shouldPublish(heading: Double, published: Double?) -> Bool {
        guard let published else { return true }
        var d = abs(heading - published).truncatingRemainder(dividingBy: 360)
        if d > 180 { d = 360 - d }
        return d >= 1
    }

    /// Whether a compass accuracy differs enough from the published one to
    /// publish on its own: the first, a change of validity (negative means
    /// invalid), or a degree or more.
    nonisolated static func shouldPublish(accuracy: Double, published: Double?) -> Bool {
        guard let published else { return true }
        if (accuracy < 0) != (published < 0) { return true }
        return abs(accuracy - published) >= 1
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // kCLErrorDenied (code 1) fires during the permission-prompt flow
        // BEFORE the user has answered. We already handle the answer via
        // locationManagerDidChangeAuthorization, so logging this would
        // just be noise.
        let ns = error as NSError
        if ns.domain == kCLErrorDomain && ns.code == CLError.denied.rawValue {
            return
        }
        Log.location.error("LocationManager error: \(error.localizedDescription, privacy: .public)")
    }
}
