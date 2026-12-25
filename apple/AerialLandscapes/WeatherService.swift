//
//  WeatherService.swift
//  AerialLandscapes
//
//  Free, keyless weather for the premium weather widget (Scott Goldman's
//  request). Deliberately avoids WeatherKit: it needs the WeatherKit
//  capability added to the app ID in the Apple Developer portal, which only
//  PJ can do from his account — this ships working with zero account-side
//  setup instead.
//
//  Apple TV has no GPS, so location comes from IP geolocation (ipapi.co,
//  free, HTTPS, no key, ~1000 req/month — plenty for a once-per-launch +
//  hourly refresh) rather than CoreLocation. Both calls fail silently
//  (snapshot stays nil, WeatherWidgetView just doesn't render) since a
//  weather widget that errors visibly on a screensaver is worse than one
//  that's simply absent.
//

import Foundation

struct WeatherSnapshot {
    let temperatureF: Double
    let symbolName: String
    let shortDescription: String
    let locationName: String
}

private struct IPLocation: Decodable {
    let latitude: Double
    let longitude: Double
    let city: String?
    let region: String?
}

private struct OpenMeteoResponse: Decodable {
    struct Current: Decodable {
        let temperature_2m: Double
        let weather_code: Int
    }
    let current: Current
}

@MainActor
final class WeatherService: ObservableObject {
    static let shared = WeatherService()

    @Published private(set) var snapshot: WeatherSnapshot?

    private var refreshTask: Task<Void, Never>?

    private init() {}

    /// Call when the weather widget becomes visible; cheap to call
    /// repeatedly — coalesces into the one in-flight refresh.
    func startIfNeeded() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(3600))  // hourly
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func refresh() async {
        do {
            let location = try await fetchIPLocation()
            let weather = try await fetchWeather(lat: location.latitude, lng: location.longitude)
            let (symbol, description) = Self.map(weatherCode: weather.current.weather_code)
            snapshot = WeatherSnapshot(
                temperatureF: weather.current.temperature_2m,
                symbolName: symbol,
                shortDescription: description,
                locationName: [location.city, location.region].compactMap { $0 }.first ?? ""
            )
        } catch {
            // Silent — see header comment.
        }
    }

    private func fetchIPLocation() async throws -> IPLocation {
        let url = URL(string: "https://ipapi.co/json/")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(IPLocation.self, from: data)
    }

    private func fetchWeather(lat: Double, lng: Double) async throws -> OpenMeteoResponse {
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            .init(name: "latitude", value: String(lat)),
            .init(name: "longitude", value: String(lng)),
            .init(name: "current", value: "temperature_2m,weather_code"),
            .init(name: "temperature_unit", value: "fahrenheit"),
        ]
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 6
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
    }

    /// WMO weather codes (https://open-meteo.com/en/docs — "WMO Weather
    /// interpretation codes") collapsed to the handful of SF Symbols/labels
    /// worth distinguishing on a small overlay widget.
    private static func map(weatherCode code: Int) -> (symbol: String, description: String) {
        switch code {
        case 0:            return ("sun.max.fill", "Clear")
        case 1, 2:         return ("cloud.sun.fill", "Partly Cloudy")
        case 3:            return ("cloud.fill", "Cloudy")
        case 45, 48:       return ("cloud.fog.fill", "Foggy")
        case 51, 53, 55, 56, 57: return ("cloud.drizzle.fill", "Drizzle")
        case 61, 63, 65, 66, 67: return ("cloud.rain.fill", "Rain")
        case 71, 73, 75, 77:     return ("cloud.snow.fill", "Snow")
        case 80, 81, 82:   return ("cloud.heavyrain.fill", "Showers")
        case 85, 86:       return ("cloud.snow.fill", "Snow Showers")
        case 95, 96, 99:   return ("cloud.bolt.rain.fill", "Thunderstorms")
        default:           return ("questionmark.circle", "—")
        }
    }
}
