//
//  LocationNaming.swift
//  SwiftMesh
//
//  Reverse-geocodes a coordinate into a short "City, ST" label — used for
//  including the connected node's rough location in ACK message drafts
//  (see ChatDetailView.draftAcknowledgement), a convention borrowed from
//  ham radio signal reports.
//

import CoreLocation

enum LocationNaming {
    /// Returns nil for (0, 0) (the device's "no GPS fix yet" sentinel — see
    /// PersistedContact.hasLocation/SelfInfo call sites elsewhere) or if
    /// reverse geocoding fails or returns no locality.
    static func cityStateLabel(latitude: Double, longitude: Double) async -> String? {
        guard latitude != 0 || longitude != 0 else { return nil }
        let location = CLLocation(latitude: latitude, longitude: longitude)
        guard let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first,
              let city = placemark.locality
        else { return nil }
        guard let state = placemark.administrativeArea else { return city }
        return "\(city), \(abbreviation(for: state))"
    }

    private static func abbreviation(for state: String) -> String {
        if state.count == 2 { return state.uppercased() }
        return usStateAbbreviations[state] ?? state
    }

    private static let usStateAbbreviations: [String: String] = [
        "Alabama": "AL", "Alaska": "AK", "Arizona": "AZ", "Arkansas": "AR",
        "California": "CA", "Colorado": "CO", "Connecticut": "CT", "Delaware": "DE",
        "Florida": "FL", "Georgia": "GA", "Hawaii": "HI", "Idaho": "ID",
        "Illinois": "IL", "Indiana": "IN", "Iowa": "IA", "Kansas": "KS",
        "Kentucky": "KY", "Louisiana": "LA", "Maine": "ME", "Maryland": "MD",
        "Massachusetts": "MA", "Michigan": "MI", "Minnesota": "MN", "Mississippi": "MS",
        "Missouri": "MO", "Montana": "MT", "Nebraska": "NE", "Nevada": "NV",
        "New Hampshire": "NH", "New Jersey": "NJ", "New Mexico": "NM", "New York": "NY",
        "North Carolina": "NC", "North Dakota": "ND", "Ohio": "OH", "Oklahoma": "OK",
        "Oregon": "OR", "Pennsylvania": "PA", "Rhode Island": "RI", "South Carolina": "SC",
        "South Dakota": "SD", "Tennessee": "TN", "Texas": "TX", "Utah": "UT",
        "Vermont": "VT", "Virginia": "VA", "Washington": "WA", "West Virginia": "WV",
        "Wisconsin": "WI", "Wyoming": "WY",
        "District of Columbia": "DC", "Puerto Rico": "PR", "Guam": "GU",
        "American Samoa": "AS", "U.S. Virgin Islands": "VI",
        "Northern Mariana Islands": "MP",
    ]
}
