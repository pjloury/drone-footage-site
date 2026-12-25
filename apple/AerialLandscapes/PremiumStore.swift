//
//  PremiumStore.swift
//  AerialLandscapes
//
//  StoreKit 2 entitlement manager for the premium tier (requested by Scott
//  Goldman's email, 2026-12-23 — see CLAUDE.md "Premium tier" section).
//  Gates: widget customization (clock/date/weather + position/size/opacity
//  controls) in SettingsView, and the premium video subset in
//  StreamingPlayerModel.premiumFilteredPool().
//
//  Offers BOTH a subscription and a one-time "lifetime" purchase — either
//  unlocks everything. Deliberately not opinionated about which one a user
//  should prefer; PaywallView presents both and lets them choose.
//
//  ⚠️ SETUP REQUIRED BEFORE THIS CAN SELL ANYTHING ⚠️
//  These product identifiers do not exist yet. In App Store Connect →
//  AerialLandscapes (tvOS) → Monetization → In-App Purchases, create:
//    - Auto-renewable subscription: "com.pjloury.aerial-landscapes.premium.monthly"
//      (or yearly — add a second identifier below if you want both terms)
//    - Non-consumable: "com.pjloury.aerial-landscapes.premium.lifetime"
//  Until those exist, `loadProducts()` returns an empty list and
//  PaywallView shows "Premium unlock is coming soon" instead of buy buttons
//  — the app never crashes or shows broken pricing for missing products.
//  For local testing before App Store Connect is set up, add a
//  StoreKit Configuration file in Xcode with matching product IDs and
//  select it in the scheme's Options tab.
//

import Foundation
import StoreKit

@MainActor
final class PremiumStore: ObservableObject {
    static let shared = PremiumStore()

    static let monthlyID  = "com.pjloury.aerial-landscapes.premium.monthly"
    static let lifetimeID = "com.pjloury.aerial-landscapes.premium.lifetime"
    private static let allProductIDs: Set<String> = [monthlyID, lifetimeID]

    @Published private(set) var isUnlocked = false
    @Published private(set) var products: [Product] = []
    @Published private(set) var isLoading = false
    @Published var lastErrorMessage: String?

    private var transactionListener: Task<Void, Never>?

    private init() {
        transactionListener = listenForTransactions()
        Task {
            await loadProducts()
            await refreshEntitlement()
        }
    }

    deinit {
        transactionListener?.cancel()
    }

    // MARK: Products

    func loadProducts() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await Product.products(for: Self.allProductIDs)
            // Stable order: subscription first, then lifetime, regardless of
            // what the App Store Connect / StoreKit config returns them in.
            products = fetched.sorted { lhs, rhs in
                (lhs.id == Self.monthlyID) && (rhs.id != Self.monthlyID)
            }
        } catch {
            // Expected until the products exist in App Store Connect / a
            // local StoreKit configuration — not a user-facing error.
            products = []
        }
    }

    // MARK: Purchase

    func purchase(_ product: Product) async {
        lastErrorMessage = nil
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                if case .verified(let transaction) = verification {
                    await transaction.finish()
                    await refreshEntitlement()
                } else {
                    lastErrorMessage = "Purchase could not be verified."
                }
            case .userCancelled:
                break
            case .pending:
                lastErrorMessage = "Purchase is pending approval (e.g. Ask to Buy)."
            @unknown default:
                break
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func restorePurchases() async {
        lastErrorMessage = nil
        do {
            try await AppStore.sync()
            await refreshEntitlement()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: Entitlement

    /// Posted whenever `isUnlocked` changes — e.g. StreamingPlayerModel
    /// listens so a just-purchased premium clip can join rotation
    /// immediately instead of waiting for the next section change or relaunch.
    static let entitlementChangedNotification = Notification.Name("PremiumStoreEntitlementChanged")

    /// Recomputes `isUnlocked` from every currently-valid transaction —
    /// true if EITHER the subscription or the lifetime purchase is active.
    func refreshEntitlement() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  Self.allProductIDs.contains(transaction.productID),
                  transaction.revocationDate == nil else { continue }
            unlocked = true
        }
        let changed = unlocked != isUnlocked
        isUnlocked = unlocked
        if changed {
            NotificationCenter.default.post(name: Self.entitlementChangedNotification, object: nil)
        }
    }

    /// Long-running task: StoreKit delivers renewals, refunds, and
    /// Ask-to-Buy approvals here, not through `purchase(_:)`'s return value.
    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result else { continue }
                await transaction.finish()
                await self?.refreshEntitlement()
            }
        }
    }
}
