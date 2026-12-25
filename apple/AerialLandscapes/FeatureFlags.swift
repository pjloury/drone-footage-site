//
//  FeatureFlags.swift
//  AerialLandscapes
//
//  Created by PJ Loury on 7/6/25.
//

import Foundation

struct FeatureFlags {
    /// When true, include 4 short test videos in the catalog
    static let enableTestVideos = false

    /// When true, retrieve remote videos from S3 (legacy — R2 catalog is now the default)
    static let enableRemoteVideos = false

    /// When true, generate thumbnails from local video files
    static let generateThumbnails = false

    /// Master switch for the premium tier (see CLAUDE.md "Premium tier"):
    /// the Settings sidebar row, the clock/date/weather widgets, and premium
    /// video filtering all stay dark while this is false. Off by default —
    /// the StoreKit product IDs don't exist in App Store Connect yet, so
    /// flipping this on before they're created would silently remove the
    /// 8 premium-marked videos from every free user's rotation with no way
    /// for anyone to unlock them back. Flip to true only after the products
    /// are live and a real purchase/restore has been tested end to end.
    static let enablePremiumTier = false
}
