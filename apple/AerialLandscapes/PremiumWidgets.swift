//
//  PremiumWidgets.swift
//  AerialLandscapes
//
//  Clock/date and weather overlay widgets (Scott Goldman's request) plus the
//  generic per-corner positioning wrapper used by PlayerOverlayView for
//  every overlay element — caption and minimap included, so all four share
//  one positioning implementation instead of caption/minimap keeping their
//  old hardcoded corners while only the new widgets are configurable.
//

import SwiftUI

extension OverlayCorner {
    var alignment: Alignment {
        switch self {
        case .topLeading:     return .topLeading
        case .topTrailing:    return .topTrailing
        case .bottomLeading:  return .bottomLeading
        case .bottomTrailing: return .bottomTrailing
        }
    }
}

/// Pins `content` to one corner of the full available space, scaled and
/// faded per `settings`. Using alignment (not a computed `.position()`
/// point) means it never needs to know content's rendered size up front.
struct PositionedOverlayElement<Content: View>: View {
    let settings: ElementSettings
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .scaleEffect(settings.scale)
            .opacity(settings.opacity)
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: settings.corner.alignment)
            .allowsHitTesting(false)
    }
}

// MARK: - Clock / date widget

struct ClockDateWidgetView: View {
    @State private var now = Date()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(now, format: .dateTime.hour().minute())
                .font(.system(size: 34, weight: .medium))
            Text(now, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(.system(size: 16, weight: .regular))
                .opacity(0.8)
        }
        .foregroundColor(.white)
        .shadow(color: .black.opacity(0.85), radius: 2, x: 0, y: 1)
        .shadow(color: .black.opacity(0.6), radius: 8, x: 0, y: 2)
        .onReceive(timer) { now = $0 }
    }
}

// MARK: - Weather widget

struct WeatherWidgetView: View {
    @ObservedObject private var weather = WeatherService.shared

    var body: some View {
        Group {
            if let snapshot = weather.snapshot {
                HStack(spacing: 12) {
                    Image(systemName: snapshot.symbolName)
                        .font(.system(size: 30))
                        .symbolRenderingMode(.hierarchical)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Int(snapshot.temperatureF.rounded()))°F")
                            .font(.system(size: 28, weight: .medium))
                        Text(snapshot.shortDescription)
                            .font(.system(size: 14))
                            .opacity(0.8)
                    }
                }
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.85), radius: 2, x: 0, y: 1)
                .shadow(color: .black.opacity(0.6), radius: 8, x: 0, y: 2)
            }
        }
        .onAppear { weather.startIfNeeded() }
    }
}
