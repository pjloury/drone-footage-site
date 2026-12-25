//
//  DisplaySettings.swift
//  AerialLandscapes
//
//  Per-element overlay customization (Scott Goldman's "independently
//  configurable positioning, sizing and transparency of each display
//  element" request). Visibility toggles for caption/minimap are free —
//  those elements already exist for every user today, and turning an
//  existing free feature into a paywalled one would be a bait-and-switch.
//  Everything NEW (the clock/date/weather widgets, and the position/size/
//  opacity customization itself) is premium — gated by PremiumStore at the
//  call site in SettingsView, not in this model.
//
//  Persisted as a single JSON blob in UserDefaults rather than one key per
//  field — simpler to extend (new ElementSettings fields just round-trip
//  through Codable) and there's no need to query individual fields outside
//  the app's own process.
//

import Foundation

enum OverlayCorner: String, CaseIterable, Codable, Identifiable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing
    var id: String { rawValue }

    var label: String {
        switch self {
        case .topLeading:     return "Top Left"
        case .topTrailing:    return "Top Right"
        case .bottomLeading:  return "Bottom Left"
        case .bottomTrailing: return "Bottom Right"
        }
    }
}

struct ElementSettings: Codable, Equatable {
    var isVisible: Bool
    var corner: OverlayCorner
    /// Display scale multiplier. 1.0 = today's default size.
    var scale: Double
    /// 0.3...1.0 — never fully transparent (invisible-but-still-on
    /// is confusing; use isVisible for that).
    var opacity: Double

    static let scaleRange: ClosedRange<Double> = 0.6...1.4
    static let opacityRange: ClosedRange<Double> = 0.3...1.0
}

@MainActor
final class DisplaySettings: ObservableObject {
    static let shared = DisplaySettings()

    private static let key = "aerialDisplaySettings"

    // Defaults match the layout every user already sees today.
    @Published var caption = ElementSettings(isVisible: true,  corner: .bottomLeading,  scale: 1.0, opacity: 1.0) {
        didSet { persist() }
    }
    @Published var minimap = ElementSettings(isVisible: true,  corner: .bottomTrailing, scale: 1.0, opacity: 1.0) {
        didSet { persist() }
    }
    // New premium widgets — off by default even once unlocked, so turning
    // on premium doesn't suddenly change the screen's look unasked.
    @Published var clockDate = ElementSettings(isVisible: false, corner: .topLeading,    scale: 1.0, opacity: 0.9) {
        didSet { persist() }
    }
    @Published var weather = ElementSettings(isVisible: false, corner: .topTrailing,   scale: 1.0, opacity: 0.9) {
        didSet { persist() }
    }

    private struct Snapshot: Codable {
        var caption: ElementSettings
        var minimap: ElementSettings
        var clockDate: ElementSettings
        var weather: ElementSettings
    }

    private var isLoading = false

    private init() {
        load()
    }

    private func persist() {
        guard !isLoading else { return }   // don't re-save while load() is setting properties
        let snapshot = Snapshot(caption: caption, minimap: minimap, clockDate: clockDate, weather: weather)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        isLoading = true
        caption = snapshot.caption
        minimap = snapshot.minimap
        clockDate = snapshot.clockDate
        weather = snapshot.weather
        isLoading = false
    }

    /// Settings screen "Reset to Defaults" — a fresh instance's property
    /// initializers are the single source of truth for defaults.
    func resetToDefaults() {
        isLoading = true  // batch the four writes into one persist() below
        caption   = ElementSettings(isVisible: true,  corner: .bottomLeading,  scale: 1.0, opacity: 1.0)
        minimap   = ElementSettings(isVisible: true,  corner: .bottomTrailing, scale: 1.0, opacity: 1.0)
        clockDate = ElementSettings(isVisible: false, corner: .topLeading,     scale: 1.0, opacity: 0.9)
        weather   = ElementSettings(isVisible: false, corner: .topTrailing,    scale: 1.0, opacity: 0.9)
        isLoading = false
        persist()
    }
}
