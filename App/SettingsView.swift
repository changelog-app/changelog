import Core
import SwiftUI
import UIKit

@MainActor @Observable
final class AccountHolder {
  private(set) var service: (any AccountService)?
  private(set) var caregiverFlow: CaregiverFlow?

  func load(store: QuickLogStore, live: PracticeLiveSync) {
    guard service == nil else { return }
    let account = AccountServices.make(
      storeURLs: store.accountFiles?.storeURLs ?? [],
      stopSync: { await live.stop() },
      drainWrites: { [weak self] in await self?.caregiverFlow?.drainForErase() },
      cleanup: { try await store.cleanUpAccount(eraseThisIPhone: $0) })
    service = account
    if let directory = store.accountFiles?.directory {
      caregiverFlow = CaregiversScreen.makeFlow(
        store: store, account: account, directory: directory, stopSync: { await live.stop() })
    }
  }
}

struct SettingsView: View {
  let store: QuickLogStore
  let account: AccountHolder
  let focusEstimate: Bool

  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase
  @AccessibilityFocusState private var estimateFocused: Bool
  private var preferences = SettingsPreferences()
  @State private var lastBackupSharedAt: Date?
  @State private var copied = false
  @State private var didFocusEstimate = false
  @State private var accountBusy = false

  init(store: QuickLogStore, account: AccountHolder, focusEstimate: Bool) {
    self.store = store
    self.account = account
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
            .disabled(accountBusy)
            .accessibilityIdentifier("settingsDone")
        }
      }
      .onAppear { lastBackupSharedAt = SettingsPreferences.lastBackupSharedAt() }
    }
    .presentationBackground(palette.background)
    .onReceive(openToday) { _ in
      if !accountBusy && account.service?.isErasing != true { dismiss() }
    }
    .disabled(account.service?.isErasing == true)
    .interactiveDismissDisabled(accountBusy || account.service?.isErasing == true)
    .accessibilityHidden(scenePhase != .active)
    .overlay {
      if scenePhase != .active { palette.background.ignoresSafeArea() }
    }
  }

  private var settingsScroll: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Spacing.cardPaddingHorizontal) {
        accountAndSharing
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
          Text("Account: \(accountStatus)")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Account")
            .accessibilityValue(accountStatus)
            .accessibilityIdentifier("diagnosticsAccount")
          if let syncStatus { Text(syncStatus) }
          if let date = lastBackupSharedAt {
            Text("Last backup shared: \(date.formatted(date: .abbreviated, time: .shortened))")
          }
          SettingsAction("Copy diagnostics", symbol: "doc.on.doc", action: copyDiagnostics)
            .disabled(account.service == nil)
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

}

extension SettingsView {
  private var accountStatus: String { account.service?.state.statusText ?? "Checking" }

  private var accountAndSharing: some View {
    VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
      Text("Account and sharing").font(.headline).accessibilityAddTraits(.isHeader)
      settingsLink("Account", subtitle: accountStatus, symbol: "person.crop.circle") {
        if let service = account.service {
          AccountScreen(account: service, busy: $accountBusy)
        }
      }
      .disabled(account.service == nil)
      .accessibilityHint("Opens account settings")
      .accessibilityIdentifier("settingsAccount")

      settingsLink(
        "Caregivers",
        subtitle: store.syncEnabled ? "Shared with Partner (practice)" : "Only you, on this iPhone",
        symbol: "person.2"
      ) {
        if let flow = account.caregiverFlow {
          CaregiversScreen(flow: flow)
        } else {
          SettingsPage(title: "Caregivers") {
            if store.syncEnabled {
              Text("You and Partner share this practice journal. Your own journal stays separate.")
            } else {
              Text("Sharing isn't available for this journal.")
            }
          }
        }
      }
      .accessibilityIdentifier("settingsCaregivers")
      ErasePhoneButton()
    }
  }

  private func settingsLink<Destination: View>(
    _ title: String, subtitle: String, symbol: String,
    @ViewBuilder destination: @escaping () -> Destination
  ) -> some View {
    NavigationLink {
      destination()
    } label: {
      HStack {
        AccountChipLabel(symbol: symbol, size: Pebble.Size.SettingsRow.chip) {
          VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            Text(subtitle).font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
          }
        }
        Image(systemName: "chevron.right").foregroundStyle(palette.textSecondary)
      }
      .padding(.horizontal, Pebble.Size.SettingsRow.paddingHorizontal)
      .padding(.vertical, Pebble.Spacing.cardFooterTopGap)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.SettingsRow.minHeight, alignment: .leading)
    }
    .buttonStyle(PebbleButtonStyle(radius: Pebble.Size.SettingsRow.radius))
    .accessibilityLabel(title)
    .accessibilityValue(subtitle)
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
    guard let state = account.service?.state else { return }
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
      syncState: sync, backupShared: lastBackupSharedAt != nil, account: state)
    UIPasteboard.general.setItems(
      [["public.utf8-plain-text": report.text]],
      options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(600)])
    copied = true
    AccessibilityNotification.Announcement("Diagnostics copied.").post()
  }

}

extension SettingsView {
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
