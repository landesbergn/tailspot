//
//  ReverseGeocodeTests.swift
//  TailspotTests
//
//  The formatting half is pure and pinned here for every placemark
//  shape; the network half (Apple geocoder) is a thin untested
//  wrapper by design.
//

import Testing
@testable import Tailspot

@Suite("Reverse geocode formatting")
struct ReverseGeocodeTests {

    @Test func cityCountry() {
        #expect(ReverseGeocode.format(locality: "Reykjavík", country: "Iceland") == "Reykjavík, Iceland")
    }

    @Test func countryAloneAsLastResort() {
        #expect(ReverseGeocode.format(locality: nil, country: "Japan") == "Japan")
    }

    @Test func cityAloneWhenThatIsAllThereIs() {
        #expect(ReverseGeocode.format(locality: "Singapore", country: nil) == "Singapore")
    }

    @Test func nothingGivesNil() {
        #expect(ReverseGeocode.format(locality: nil, country: nil) == nil)
        #expect(ReverseGeocode.format(locality: "", country: "  ") == nil)
    }

    // MARK: - Country key (ISO-preferred fallback)

    @Test func countryPrefersISOCode() {
        #expect(ReverseGeocode.countryKey(isoCountryCode: "US", country: "United States") == "US")
    }

    @Test func countryFallsBackToDisplayNameWhenNoISO() {
        #expect(ReverseGeocode.countryKey(isoCountryCode: nil, country: "France") == "France")
        // Empty/whitespace ISO collapses to nil → fall back to the name.
        #expect(ReverseGeocode.countryKey(isoCountryCode: "  ", country: "Germany") == "Germany")
    }

    @Test func countryNilWhenNeitherPresent() {
        #expect(ReverseGeocode.countryKey(isoCountryCode: nil, country: nil) == nil)
        #expect(ReverseGeocode.countryKey(isoCountryCode: "", country: "") == nil)
    }
}
