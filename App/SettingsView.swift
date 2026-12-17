import Core
import SwiftUI
import UIKit

struct SettingsView: View {
  let store: QuickLogStore
  let focusEstimate: Bool

  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase
  @AccessibilityFocusState private var estimateFocused: Bool
  @AppStorage("nextFeedIntervalMinutes") private var intervalMinutes = 0
  @AppStorage("lastNextFeedIntervalMinutes") private var lastInterval = 180
  @AppStorage("nightPalette") private var nightSetting = NightSetting.automatic
  @AppStorage("bottleVolumeUnit") private var volumeUnit = VolumeUnit.milliliters
  @AppStorage("growthUnits") private var growthUnits = GrowthUnits.metric
  @AppStorage("lastBackupTime") private var lastBackupTime = 0.0
  @State private var copied = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Pebble.Spacing.cardPaddingHorizontal) {
          section("Next feed estimate") {
            Toggle("Show next feed estimate", isOn: estimateEnabled)
              .frame(minHeight: Pebble.Size.minTapTarget)
              .accessibilityIdentifier("estimateEnabled")
              .accessibilityFocused($estimateFocused)
            if intervalMinutes > 0 {
              picker("Feed interval", id: "feedInterval", selection: $intervalMinutes) {
                Text("2 h").tag(120)
                Text("2 h 30 min").tag(150)
                Text("3 h").tag(180)
                Text("3 h 30 min").tag(210)
                Text("4 h").tag(240)
              }
            }
          }
          section("Display") {
            picker("Night palette", id: "nightPalette", selection: $nightSetting) {
              Text("Off").tag(NightSetting.off)
              Text("On").tag(NightSetting.on)
              Text("Automatic").tag(NightSetting.automatic)
            }
          }
          section("Units") {
            picker("Bottle volume", id: "bottleVolumeUnit", selection: $volumeUnit) {
              Text("Milliliters").tag(VolumeUnit.milliliters)
              Text("Fluid ounces").tag(VolumeUnit.fluidOunces)
            }
            picker("Growth units", id: "growthUnits", selection: $growthUnits) {
              Text("kg, cm").accessibilityLabel("Kilograms and centimeters").tag(GrowthUnits.metric)
              Text("lb, in").accessibilityLabel("Pounds and inches").tag(GrowthUnits.imperial)
            }
          }
          section("Data") {
            BackupView(store: store)
            if !store.syncEnabled { HuckleberryImportButton(store: store) }
          }
          section("About") {
            Text(version).accessibilityIdentifier("appVersion")
            if let syncStatus { Text(syncStatus) }
            if lastBackupTime > 0 {
              let date = Date(timeIntervalSince1970: lastBackupTime)
              Text("Last backup: \(date.formatted(date: .abbreviated, time: .shortened))")
            }
            SettingsAction("Copy diagnostics", symbol: "doc.on.doc", action: copyDiagnostics)
              .accessibilityIdentifier("copyDiagnostics")
            if copied { Text("Diagnostics copied.") }
          }
        }
        .padding(Pebble.Spacing.screenMargin)
      }
      .accessibilityIdentifier("settingsScroll")
      .foregroundStyle(palette.textPrimary)
      .background { PebbleBackground() }
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("settingsDone")
        }
      }
      .onAppear {
        if focusEstimate { estimateFocused = true }
      }
    }
    .presentationBackground(palette.background)
    .accessibilityHidden(scenePhase != .active)
    .overlay {
      if scenePhase != .active { palette.background.ignoresSafeArea() }
    }
  }

  private var estimateEnabled: Binding<Bool> {
    Binding {
      intervalMinutes > 0
    } set: { enabled in
      if enabled {
        intervalMinutes = lastInterval
      } else {
        lastInterval = intervalMinutes
        intervalMinutes = 0
      }
    }
  }

  private var version: String {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    return "Version \(version ?? "unknown") (\(build ?? "unknown"))"
  }

  private var syncStatus: String? {
    guard store.syncEnabled else { return nil }
    return switch store.aggregateSyncStatus {
    case .synced: "Sync: Synced"
    case .waiting: "Sync: Waiting to sync"
    case .failed: "Sync: Couldn’t sync"
    case nil: "Sync: Status unavailable"
    }
  }

  private func copyDiagnostics() {
    let diagnostics = ["Changelog", version] + (syncStatus.map { [$0] } ?? [])
    UIPasteboard.general.setItems(
      [["public.utf8-plain-text": diagnostics.joined(separator: "\n")]],
      options: [.localOnly: true])
    copied = true
    AccessibilityNotification.Announcement("Diagnostics copied.").post()
  }

  private func section<Content: View>(
    _ title: LocalizedStringKey, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
      Text(title).font(.headline).accessibilityAddTraits(.isHeader)
      VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday, content: content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Pebble.Spacing.cardPaddingHorizontal)
        .pebbleRaised(radius: Pebble.Radius.estimateBox)
    }
  }

  private func picker<Value: Hashable, Content: View>(
    _ title: LocalizedStringKey, id: String, selection: Binding<Value>,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).accessibilityHidden(true)
      Picker(title, selection: selection, content: content)
        .labelsHidden()
        .pickerStyle(.menu)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
        .frame(minHeight: Pebble.Size.minTapTarget)
    }
  }
}

struct SettingsAction: View {
  let title: LocalizedStringKey
  let symbol: String
  let action: () -> Void

  init(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) {
    self.title = title
    self.symbol = symbol
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Label(title, systemImage: symbol)
        .font(.headline)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget, alignment: .leading)
        .padding(.horizontal)
        .contentShape(Rectangle())
    }
    .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.estimateBox))
  }
}
