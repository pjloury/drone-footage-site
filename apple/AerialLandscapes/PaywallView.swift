//
//  PaywallView.swift
//  AerialLandscapes
//
//  Presented from SettingsView when a locked row is selected. Offers BOTH
//  the subscription and the one-time purchase — either unlocks everything;
//  see PremiumStore's header comment for the App Store Connect setup this
//  depends on.
//

import SwiftUI
import StoreKit

struct PaywallView: View {
    @ObservedObject private var store = PremiumStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var purchasingProductID: String?

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 44))
                    .foregroundStyle(.yellow)
                Text("Unlock Premium")
                    .font(.system(size: 40, weight: .semibold))
                Text("Clock, date and weather overlays, full control over where\neach element sits on screen, and a curated set of our\nhighest-quality 4K aerial clips.")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if store.isUnlocked {
                Label("Premium is active on this account", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.green)
            } else if store.isLoading {
                ProgressView()
            } else if store.products.isEmpty {
                Text("Premium unlock is coming soon.")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 16) {
                    ForEach(store.products) { product in
                        Button {
                            Task {
                                purchasingProductID = product.id
                                await store.purchase(product)
                                purchasingProductID = nil
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(product.id == PremiumStore.lifetimeID ? "Unlock Forever" : "Monthly Subscription")
                                        .font(.system(size: 22, weight: .semibold))
                                    Text(product.id == PremiumStore.lifetimeID ? "One-time purchase" : "Auto-renews monthly")
                                        .font(.system(size: 15))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if purchasingProductID == product.id {
                                    ProgressView()
                                } else {
                                    Text(product.displayPrice)
                                        .font(.system(size: 22, weight: .semibold))
                                }
                            }
                            .padding(20)
                        }
                        .disabled(purchasingProductID != nil)
                    }
                }
            }

            if let error = store.lastErrorMessage {
                Text(error)
                    .font(.system(size: 16))
                    .foregroundStyle(.red)
            }

            HStack(spacing: 24) {
                Button("Restore Purchases") {
                    Task { await store.restorePurchases() }
                }
                Button("Close") { dismiss() }
            }
            .font(.system(size: 18))
        }
        .padding(60)
        .onChange(of: store.isUnlocked) { _, unlocked in
            if unlocked { dismiss() }
        }
    }
}
