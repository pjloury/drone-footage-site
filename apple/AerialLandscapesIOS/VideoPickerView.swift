//  VideoPickerView.swift
//
//  Full-screen catalog browser revealed by the hidden 5-tap gesture in
//  ContentView. Lists every catalog video grouped by category; tapping a
//  row jumps straight to that clip and dismisses.

import SwiftUI

struct VideoPickerView: View {
    // Closure instead of @ObservedObject — avoids re-rendering on every
    // model tick (playbackProgress updates every 0.5s and would reset scroll).
    let onSelect: (Int) -> Void
    var filterCategory: String? = nil
    @Environment(\.dismiss) private var dismiss

    private func icon(for category: String) -> String {
        switch category {
        case "cities":    return "building.2"
        case "coastal":   return "water.waves"
        case "mountains": return "mountain.2"
        case "desert":    return "sun.haze"
        default:          return "film"
        }
    }

    private func label(for category: String) -> String {
        category.prefix(1).uppercased() + category.dropFirst()
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.95).ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Text(filterCategory.map { label(for: $0) } ?? "Videos")
                        .font(.title2.weight(.semibold))
                        .foregroundColor(.white)
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(10)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        let categories = filterCategory.map { [$0] } ?? Catalog.shared.categories
                        ForEach(categories, id: \.self) { category in
                            if filterCategory == nil {
                                Text(label(for: category))
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(.gray)
                                    .padding(.horizontal, 20)
                                    .padding(.top, 18)
                                    .padding(.bottom, 6)
                            }

                            ForEach(videos(in: category), id: \.id) { video in
                                Button {
                                    onSelect(video.id)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: icon(for: video.category))
                                            .font(.system(size: 16))
                                            .foregroundColor(.white.opacity(0.7))
                                            .frame(width: 24)
                                        Text(video.caption)
                                            .font(.body)
                                            .foregroundColor(.white)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                            }
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private func videos(in category: String) -> [CatalogVideo] {
        Catalog.shared.videos.filter { $0.category == category }
    }
}
