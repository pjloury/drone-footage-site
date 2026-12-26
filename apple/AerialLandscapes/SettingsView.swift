//
//  SettingsView.swift
//  AerialLandscapes
//
//  Reached from the sidebar's new "Settings" row (see SidebarViewController
//  + PlayerViewController.presentSettings). Scott Goldman's requests:
//  optional caption/minimap, optional clock/date/weather, and independent
//  position/size/opacity per element.
//
//  Gating policy (see DisplaySettings.swift header for the reasoning):
//    - Showing/hiding caption or minimap: free — unchanged from today.
//    - Showing/hiding the clock/date or weather widgets: premium (new).
//    - Customizing ANY element's position, size or opacity: premium,
//      including for the two free elements.
//

import SwiftUI

struct SettingsView: View {
    @ObservedObject private var display = DisplaySettings.shared
    @ObservedObject private var store = PremiumStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showPaywall = false
    @State private var unlockCodeInput = ""
    @State private var redeemFailed = false

    var body: some View {
        NavigationStack {
            List {
                Section("Premium") {
                    if store.isUnlocked {
                        Label("Premium is active", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button {
                            showPaywall = true
                        } label: {
                            Label("Unlock Premium…", systemImage: "sparkles")
                        }

                        // Friends-and-family unlock code — see
                        // PremiumStore.redeemUnlockCode for what this is
                        // and isn't (not a substitute for real access control).
                        HStack {
                            TextField("Have a code? Enter it here", text: $unlockCodeInput)
                                .autocorrectionDisabled()
                            Button("Redeem") {
                                redeemFailed = !PremiumStore.shared.redeemUnlockCode(unlockCodeInput)
                                if !redeemFailed { unlockCodeInput = "" }
                            }
                            .disabled(unlockCodeInput.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        if redeemFailed {
                            Text("That code didn't work.")
                                .foregroundStyle(.red)
                                .font(.footnote)
                        }
                    }
                }

                elementSection(title: "Location Caption", icon: "text.below.photo",
                               settings: $display.caption, toggleIsFree: true)
                elementSection(title: "Minimap", icon: "map",
                               settings: $display.minimap, toggleIsFree: true)
                elementSection(title: "Clock & Date", icon: "clock",
                               settings: $display.clockDate, toggleIsFree: false)
                elementSection(title: "Weather", icon: "cloud.sun",
                               settings: $display.weather, toggleIsFree: false)

                Section {
                    Button("Reset to Defaults", role: .destructive) {
                        display.resetToDefaults()
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showPaywall) { PaywallView() }
    }

    @ViewBuilder
    private func elementSection(title: String, icon: String,
                                 settings: Binding<ElementSettings>, toggleIsFree: Bool) -> some View {
        Section(title) {
            if !toggleIsFree && !store.isUnlocked {
                Button {
                    showPaywall = true
                } label: {
                    Label("Premium feature — tap to unlock", systemImage: "lock.fill")
                }
            } else {
                Toggle(isOn: settings.isVisible) {
                    Label("Show \(title)", systemImage: icon)
                }

                if settings.wrappedValue.isVisible {
                    if store.isUnlocked {
                        Picker("Position", selection: settings.corner) {
                            ForEach(OverlayCorner.allCases) { corner in
                                Text(corner.label).tag(corner)
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Size: \(Int(settings.wrappedValue.scale * 100))%")
                                .foregroundStyle(.secondary)
                            Slider(value: settings.scale, in: ElementSettings.scaleRange)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Opacity: \(Int(settings.wrappedValue.opacity * 100))%")
                                .foregroundStyle(.secondary)
                            Slider(value: settings.opacity, in: ElementSettings.opacityRange)
                        }
                    } else {
                        Button {
                            showPaywall = true
                        } label: {
                            Label("Customize position & size — Premium", systemImage: "lock.fill")
                        }
                    }
                }
            }
        }
    }
}
