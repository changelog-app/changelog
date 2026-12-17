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
  private var preferences = SettingsPreferences()
  @State private var lastBackupSharedAt: Date?
  @State private var copied = false
  @State private var didFocusEstimate = false

  init(store: QuickLogStore, focusEstimate: Bool) {
    self.store = store
    self.focusEstimate = focusEstimate
  }

  var body: some View {
    let openToday = NotificationCenter.default.publisher(for: OpenTodayForTimerIntent.notification)
    NavigationStack {
      ScrollViewReader { proxy in
        settingsScroll
          .task {
            guard focusEstimate, !didFocusEstimate else { return }
            proxy.scrollTo("settingsEstimate", anchor: .top)
            await Task.yield()
            guard !Task.isCancelled else { return }
            estimateFocused = true
            didFocusEstimate = true
          }
      }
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
      .onAppear { lastBackupSharedAt = SettingsPreferences.lastBackupSharedAt() }
    }
    .presentationBackground(palette.background)
    .onReceive(openToday) { _ in dismiss() }
    .accessibilityHidden(scenePhase != .active)
    .overlay {
      if scenePhase != .active { palette.background.ignoresSafeArea() }
    }
  }

  private var settingsScroll: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Spacing.cardPaddingHorizontal) {
        section("Next feed estimate") {
          Toggle("Show next feed estimate", isOn: estimateEnabled)
            .frame(minHeight: Pebble.Size.minTapTarget)
            .accessibilityIdentifier("estimateEnabled")
            .accessibilityFocused($estimateFocused)
          if preferences.intervalMinutes != 0 {
            picker("Feed interval", id: "feedInterval", selection: preferences.$intervalMinutes) {
              Text("2 h").tag(120)
              Text("2 h 30 min").tag(150)
              Text("3 h").tag(180)
              Text("3 h 30 min").tag(210)
              Text("4 h").tag(240)
            }
          }
        }
        .id("settingsEstimate")
        section("Display") {
          picker("Night palette", id: "nightPalette", selection: preferences.$nightSetting) {
            Text("Off").tag(NightSetting.off)
            Text("On").tag(NightSetting.on)
            Text("Automatic").tag(NightSetting.automatic)
          }
        }
        section("Units") {
          picker("Bottle volume", id: "bottleVolumeUnit", selection: preferences.$volumeUnit) {
            Text("Milliliters").tag(VolumeUnit.milliliters)
            Text("Fluid ounces").tag(VolumeUnit.fluidOunces)
          }
          picker("Growth units", id: "growthUnits", selection: preferences.$growthUnits) {
            Text("kg, cm").accessibilityLabel("Kilograms and centimeters").tag(GrowthUnits.metric)
            Text("lb, in").accessibilityLabel("Pounds and inches").tag(GrowthUnits.imperial)
          }
        }
        section("Data") {
          backupLink(.export, symbol: "square.and.arrow.up", id: "settingsExport")
          if !store.syncEnabled {
            backupLink(.restore, symbol: "folder", id: "settingsRestore")
            HuckleberryImportButton(store: store)
          }
        }
        section("About") {
          Text("Version \(version) (\(build))").accessibilityIdentifier("versionFooter")
          if let syncStatus { Text(syncStatus) }
          if let date = lastBackupSharedAt {
            Text("Last backup shared: \(date.formatted(date: .abbreviated, time: .shortened))")
          }
          SettingsAction("Copy diagnostics", symbol: "doc.on.doc", action: copyDiagnostics)
            .accessibilityIdentifier("copyDiagnostics")
          if copied { Text("Diagnostics copied.") }
        }
      }
      .padding(Pebble.Spacing.screenMargin)
    }
    .accessibilityIdentifier("settingsScroll")
  }

  private var estimateEnabled: Binding<Bool> {
    Binding {
      preferences.intervalMinutes != 0
    } set: { enabled in
      preferences.intervalMinutes = SettingsPreferences.estimateInterval(
        enabled: enabled, current: preferences.intervalMinutes)
    }
  }

  private var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
  }

  private var build: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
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
    let sync: DiagnosticsReport.SyncState =
      if store.syncEnabled {
        switch store.aggregateSyncStatus {
        case .synced: .synced
        case .failed: .failed
        case .waiting, nil: .waiting
        }
      } else {
        .off
      }
    let report = DiagnosticsReport(
      version: version, build: build, iOSVersion: UIDevice.current.systemVersion,
      syncState: sync, backupShared: lastBackupSharedAt != nil)
    UIPasteboard.general.setItems(
      [["public.utf8-plain-text": report.text]],
      options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(600)])
    copied = true
    AccessibilityNotification.Announcement("Diagnostics copied.").post()
  }

  private func backupLink(_ start: BackupContent.Start, symbol: String, id: String) -> some View {
    NavigationLink {
      BackupContent(store: store, start: start)
    } label: {
      SettingsActionLabel(start == .export ? "Export backup" : "Restore backup", symbol: symbol)
    }
    .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.estimateBox))
    .accessibilityIdentifier(id)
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
      SettingsActionLabel(title, symbol: symbol)
    }
    .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.estimateBox))
  }
}

private struct SettingsActionLabel: View {
  let title: LocalizedStringKey
  let symbol: String

  init(_ title: LocalizedStringKey, symbol: String) {
    self.title = title
    self.symbol = symbol
  }

  var body: some View {
    Label(title, systemImage: symbol)
      .font(.headline)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget, alignment: .leading)
      .padding(.horizontal)
      .contentShape(Rectangle())
  }
}
