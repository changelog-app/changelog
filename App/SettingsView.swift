import Core
import SwiftUI
import UIKit

@MainActor @Observable
final class AccountHolder {
  private(set) var service: (any AccountService)?
  private(set) var caregiverFlow: CaregiverFlow?

  func load(runtime: PracticePushRuntime) {
    guard service == nil else { return }
    service = runtime.account
    caregiverFlow = runtime.flow
  }
}

struct SettingsView: View {
  private typealias Size = Pebble.Size.SettingsGroup
  private static let intervals = [120, 150, 180, 210, 240]
  private static let estimateExplanation =
    "Estimates the next feed from the last 48 hours of feed logs."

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
      .pebbleInlineTitleColor()
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .frame(minWidth: Pebble.Size.minTapTarget, minHeight: Pebble.Size.minTapTarget)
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
      VStack(alignment: .leading, spacing: Size.sectionGap) {
        accountAndSharing
        estimate
        display
        units
        data
        about
      }
      .padding([.horizontal, .bottom], Pebble.Spacing.screenMargin)
      .padding(.top, 15)
    }
    .accessibilityIdentifier("settingsScroll")
  }

  private var estimateEnabled: Binding<Bool> {
    Binding(get: { preferences.estimateEnabled }, set: { preferences.estimateEnabled = $0 })
  }

  private var fixedInterval: Binding<Int?> {
    Binding(get: { preferences.fixedInterval }, set: { preferences.fixedInterval = $0 })
  }

  private var estimate: some View {
    let title: LocalizedStringKey = "Show next feed estimate"
    let automatic = preferences.estimateEnabled && fixedInterval.wrappedValue == nil
    return VStack(alignment: .leading, spacing: Size.footnoteGap) {
      SettingsTray(title: "Next feed estimate") {
        Toggle(isOn: estimateEnabled) {
          SettingsRow(title: title, symbol: "clock") {
            PebbleSwitchTrack(isOn: estimateEnabled.wrappedValue)
          }
        }
        .toggleStyle(PebbleSwitchStyle(label: title))
        .accessibilityIdentifier("estimateEnabled")
        .accessibilityFocused($estimateFocused)
        if preferences.estimateEnabled {
          let minutes = fixedInterval.wrappedValue
          valueMenu(
            "Feed interval", symbol: "timer", id: "feedInterval",
            value: intervalText(minutes),
            spoken: minutes.map(spokenInterval)
              ?? "Automatic. \(Self.estimateExplanation)",
            selection: fixedInterval
          ) {
            Text("Automatic").tag(nil as Int?)
            ForEach(Self.intervals, id: \.self) { minutes in
              intervalText(minutes).tag(Optional(minutes))
            }
          }
        }
      }
      if automatic {
        SettingsFootnote { Text(Self.estimateExplanation) }
          .accessibilityHidden(true)
      }
    }
    .id("settingsEstimate")
  }

  private func intervalText(_ minutes: Int?) -> Text {
    guard let minutes else { return Text("Automatic") }
    let hours = minutes / 60
    let remainder = minutes % 60
    if hours == 0 { return Text("\(remainder) min") }
    if remainder == 0 { return Text("\(hours) h") }
    return Text("\(hours) h \(remainder) min")
  }

  private func spokenInterval(_ minutes: Int) -> String {
    let format = DateComponentsFormatter()
    format.allowedUnits = [.hour, .minute]
    format.unitsStyle = .full
    return format.string(from: DateComponents(hour: minutes / 60, minute: minutes % 60)) ?? ""
  }

  private var display: some View {
    let automatic = preferences.nightSetting == .automatic
    let value =
      switch preferences.nightSetting {
      case .off: "Off"
      case .on: "On"
      case .automatic: "Automatic"
      }
    return SettingsTray(title: "Display") {
      valueMenu(
        "Night palette", symbol: "moon", subtitle: automatic ? "10 PM to 6 AM" : nil,
        id: "nightPalette", value: Text(value),
        spoken: automatic ? "Automatic, 10 PM to 6 AM" : value,
        selection: preferences.$nightSetting
      ) {
        Text("Off").tag(NightSetting.off)
        Text("On").tag(NightSetting.on)
        Text("Automatic").tag(NightSetting.automatic)
      }
    }
  }

  private var units: some View {
    SettingsTray(title: "Units") {
      SettingsRow(
        title: "Bottle volume", symbol: "glyph-bottle", stackTrailing: true,
        image: Image("glyph-bottle"), titleIsDecorative: true
      ) {
        SettingsUnitToggle(
          title: "Bottle volume", selection: preferences.$volumeUnit,
          first: .init(value: .milliliters, title: "mL", spoken: "Milliliters"),
          second: .init(value: .fluidOunces, title: "fl oz", spoken: "Fluid ounces")
        )
        .accessibilityIdentifier("bottleVolumeUnit")
      }
      SettingsRow(
        title: "Growth units", symbol: "ruler", stackTrailing: true, titleIsDecorative: true
      ) {
        SettingsUnitToggle(
          title: "Growth units", selection: preferences.$growthUnits,
          first: .init(value: .metric, title: "kg, cm", spoken: "Kilograms and centimeters"),
          second: .init(value: .imperial, title: "lb, in", spoken: "Pounds and inches")
        )
        .accessibilityIdentifier("growthUnits")
      }
    }
  }

  private var data: some View {
    ErasePhoneControl { erase, busy, result in
      VStack(alignment: .leading, spacing: Size.footnoteGap) {
        SettingsTray(title: "Data") {
          backupLink(.export, symbol: "square.and.arrow.up", id: "settingsExport")
          if !store.syncEnabled {
            backupLink(.restore, symbol: "folder", id: "settingsRestore")
            HuckleberryImportButton(store: store)
          }
          if let erase {
            Button(role: .destructive, action: erase) {
              SettingsRow(title: "Erase this iPhone", symbol: "trash", destructive: true) {}
            }
            .buttonStyle(PebbleButtonStyle(drawsSurface: false))
            .disabled(busy)
            .accessibilityLabel("Erase this iPhone")
            .accessibilityHint("Asks before erasing")
            .accessibilityIdentifier("erase-phone")
          }
        }
        if busy || result != nil {
          SettingsFootnote { ErasePhoneStatus(busy: busy, result: result) }
        }
      }
    }
  }

  private var about: some View {
    VStack(alignment: .leading, spacing: Size.footnoteGap) {
      SettingsTray(title: "About") {
        infoRow("Version", symbol: "info.circle", value: "\(version) (\(build))")
          .accessibilityIdentifier("versionFooter")
        infoRow("Account", symbol: "person.crop.circle", value: accountStatus)
          .accessibilityIdentifier("diagnosticsAccount")
        infoRow("Sync", symbol: "arrow.triangle.2.circlepath", value: syncStatus)
          .accessibilityIdentifier("diagnosticsSync")
        if let date = lastBackupSharedAt {
          infoRow(
            "Last backup", symbol: "clock",
            value: date.formatted(.dateTime.day().month(.abbreviated).hour().minute()),
            spokenTitle: "Last backup shared"
          )
          .accessibilityIdentifier("lastBackupShared")
        }
        Button(action: copyDiagnostics) {
          SettingsRow(title: "Copy diagnostics", symbol: "doc.on.doc", stackTrailing: true) {
            if copied { Text("Copied").foregroundStyle(palette.textSecondary) }
          }
        }
        .buttonStyle(PebbleButtonStyle(drawsSurface: false))
        .disabled(account.service == nil)
        .opacity(account.service == nil ? Pebble.Size.disabledOpacity : 1)
        .accessibilityLabel("Copy diagnostics")
        .accessibilityIdentifier("copyDiagnostics")
      }
      if copied { SettingsFootnote { Text("Diagnostics copied.") } }
    }
  }
}

extension SettingsView {
  private var accountStatus: String { account.service?.state.statusText ?? "Checking" }

  private var accountAndSharing: some View {
    SettingsTray(title: "Account and sharing") {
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
        subtitle: store.syncEnabled ? "Shared with Partner (practice)" : "Only you",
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
    }
  }

  private func settingsLink<Destination: View>(
    _ title: LocalizedStringKey, subtitle: String? = nil, symbol: String,
    @ViewBuilder destination: @escaping () -> Destination
  ) -> some View {
    NavigationLink {
      destination()
    } label: {
      SettingsRow(title: title, symbol: symbol, subtitle: subtitle) {
        SettingsChevron()
      }
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityLabel(Text(title))
    .accessibilityValue(subtitle ?? "")
  }

  private var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
  }

  private var build: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
  }

  private var syncStatus: String {
    guard store.syncEnabled else { return "Off" }
    return switch store.aggregateSyncStatus {
    case .synced: "Synced"
    case .waiting: "Waiting to sync"
    case .failed: "Couldn’t sync"
    case nil: "Status unavailable"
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
    settingsLink(start == .export ? "Export backup" : "Restore backup", symbol: symbol) {
      BackupContent(store: store, start: start)
    }
    .accessibilityIdentifier(id)
  }

  private func infoRow(
    _ title: LocalizedStringKey, symbol: String, value: String,
    spokenTitle: LocalizedStringKey? = nil
  ) -> some View {
    SettingsRow(title: title, symbol: symbol, stackTrailing: true) {
      Text(value).font(.body).foregroundStyle(palette.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(spokenTitle ?? title))
    .accessibilityValue(value)
  }

  private func valueMenu<Value: Hashable, Content: View>(
    _ title: LocalizedStringKey, symbol: String, subtitle: String? = nil, id: String,
    value: Text, spoken: String, selection: Binding<Value>,
    @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    Menu {
      Picker(title, selection: selection, content: content)
        .pickerStyle(.inline)
    } label: {
      SettingsRow(title: title, symbol: symbol, subtitle: subtitle, stackTrailing: true) {
        HStack(spacing: 5) {
          value.font(.body).foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
          SettingsChevron(menu: true)
        }
      }
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityLabel(Text(title))
    .accessibilityValue(spoken)
    .accessibilityIdentifier(id)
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
