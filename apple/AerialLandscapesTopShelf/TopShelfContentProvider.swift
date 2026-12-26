//
//  TopShelfContentProvider.swift
//  AerialLandscapesTopShelf
//
//  Surfaces a rotating sample of aerial clips in the tvOS Home Screen's Top
//  Shelf. This is the one sanctioned "show up passively while the user is
//  idle/browsing at the Home Screen" mechanism tvOS actually gives
//  third-party apps — there is no public API to register as the system
//  idle screensaver itself (Apple's own Aerial screensaver is the private
//  `com.apple.idleassetsd` service; see CLAUDE.md "Top Shelf extension").
//
//  Deliberately does NOT deep-link to a specific clip: TVTopShelfItem's
//  displayAction/playAction are left unset, so selecting an item just
//  launches the app normally (Apple's documented fallback behavior).
//  Wiring a specific clip to open directly would need a custom URL scheme
//  in the MAIN app's Info.plist — the main app currently uses tvOS's
//  "generate Info.plist from build settings" mechanism, which has no flat
//  INFOPLIST_KEY_* equivalent for CFBundleURLTypes (it's an array of
//  dicts, not a simple value); adding one means converting the main app to
//  a literal checked-in Info.plist, a riskier change to the live
//  App-Store-shipping target than this feature justified on its own. Left
//  as a clearly-scoped future enhancement rather than attempted blind.
//
//  Runs in its own process under a tight memory/time budget — deliberately
//  minimal: one network fetch of catalog.json, no image downloading of our
//  own (the poster URLs are handed to tvOS directly; the system fetches
//  and caches them outside this extension's budget).
//

import TVServices

final class TopShelfContentProvider: TVTopShelfContentProvider {

    private static let catalogURL = URL(string: "https://videos.pjloury.com/catalog.json")!
    private static let posterBase = "https://videos.pjloury.com"
    private static let itemCount = 10

    private struct CatalogVideo: Decodable {
        let id: Int
        let caption: String
        let premium: Bool?
    }
    private struct CatalogFile: Decodable { let videos: [CatalogVideo] }

    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        Task {
            let videos = await Self.fetchCatalog()
            guard !videos.isEmpty else {
                completionHandler(nil)
                return
            }

            let items = videos.shuffled().prefix(Self.itemCount).map { video -> TVTopShelfSectionedItem in
                let item = TVTopShelfSectionedItem(identifier: "video-\(video.id)")
                item.title = video.caption
                item.imageShape = .hdtv
                let idString = String(format: "%02d", video.id)
                let posterURL = URL(string: "\(Self.posterBase)/video-\(idString)-poster.jpg")
                item.setImageURL(posterURL, for: .screenScale1x)
                item.setImageURL(posterURL, for: .screenScale2x)
                return item
            }

            let section = TVTopShelfItemCollection(items: items)
            section.title = "Aerial Landscapes"
            completionHandler(TVTopShelfSectionedContent(sections: [section]))
        }
    }

    /// Premium-marked clips excluded defensively (FeatureFlags.enablePremiumTier
    /// is off today, but this runs in a separate process/binary with its own
    /// copy of this logic, so it can't check that flag — simplest to just
    /// never feature a premium clip here regardless). Tolerant of any
    /// failure: an empty/missing Top Shelf section is invisible and
    /// harmless; a hung or crashing extension is not.
    private static func fetchCatalog() async -> [CatalogVideo] {
        var request = URLRequest(url: catalogURL)
        request.timeoutInterval = 5
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let file = try? JSONDecoder().decode(CatalogFile.self, from: data) else {
            return []
        }
        return file.videos.filter { !($0.premium ?? false) }
    }
}
