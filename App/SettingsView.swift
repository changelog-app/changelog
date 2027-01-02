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
    "Estimates the next feed from the last \(FeedEstimate.windowHours) hours of feed logs."

  let store: QuickLogStore
  let account: AccountHolder
  let routing: MainScreenRouting
  private let focusEstimate: Bool

  @Environment(PracticeLiveSync.self) var live
  @Environment(\.pebblePalette) private var palette
  @AccessibilityFocusState private var estimateFocused: Bool
  private var preferences = SettingsPreferences()
  @State private var lastBackupSharedAt: Date?
  @State private var copied = false
  @State private var didFocusEstimate = false
  @State private var backupBusy = false
  @State var accountBusy = false
  @State private var introduction: FirstRunProgress?
  @State var syncSetup: SettingsSyncSetup

  init(store: QuickLogStore, account: AccountHolder, routing: MainScreenRouting) {
    self.store = store
    self.account = account
    self.routing = routing
    let link = routing.settings.link
    focusEstimate = link == .estimate
    var destination: SettingsSyncSetup.Destination?
    if case .settings(let page) = link { destination = page }
    _syncSetup = State(initialValue: SettingsSyncSetup(destination: destination))
  }

  var body: some View {
    NavigationStack {
      ScrollViewReader { proxy in
        settingsScroll
          .disabled(accountBusy)
          .navigationDestination(item: $syncSetup.destination) {
            syncDestination($0).clearOfFooter()
          }
          .task {
            guard focusEstimate, !didFocusEstimate else { return }
            proxy.scrollTo("settingsEstimate", anchor: .top)
            await Task.yield()
            guard !Task.isCancelled else { return }
            estimateFocused = true
            didFocusEstimate = true
          }
      }
      .clearOfFooter()
      .foregroundStyle(palette.textPrimary)
      .background { PebbleBackground() }
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbarVisibility(.hidden, for: .navigationBar)
      .onAppear { readLastBackup() }
      .onDisappear { copied = false }
    }
    .onChange(of: accountBusy || backupBusy) { routing.settingsBusy = $1 }
  }

  private func readLastBackup() {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled, let fixture = UserDefaults.standard.string(forKey: "qaAboutBackup") {
        lastBackupSharedAt = fixture == "present" ? QAHooks.date(.now) : nil
        return
      }
    #endif
    lastBackupSharedAt = SettingsPreferences.lastBackupSharedAt()
  }

  private var settingsScroll: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Size.sectionGap) {
        accountAndSharing
        BirthDetailsSettings(store: store)
        estimate
        QuickLogCustomize()
        units
        data
        about
      }
      .padding(Pebble.Spacing.screenMargin)
    }
    .accessibilityIdentifier("settingsScroll")
    .fadesUnderStatusBar()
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
          SettingsRow(title: title, symbol: "clock", stackTrailing: true) {
            PebbleSwitchTrack(isOn: estimateEnabled.wrappedValue)
          }
        }
        .toggleStyle(PebbleSwitchStyle(label: title))
        .accessibilityIdentifier("estimateEnabled")
        .accessibilityFocused($estimateFocused)
        if preferences.estimateEnabled {
          let minutes = fixedInterval.wrappedValue
          SettingsValueMenu(
            title: "Feed interval", symbol: "timer",
            value: (
              intervalText(minutes),
              minutes.map(DurationText.spoken(minutes:))
                ?? "Automatic. \(Self.estimateExplanation)"
            ),
            selection: fixedInterval
          ) {
            Text("Automatic").tag(nil as Int?)
            ForEach(Self.intervals, id: \.self) { minutes in
              intervalText(minutes)
                .accessibilityLabel(DurationText.spoken(minutes: minutes))
                .tag(Optional(minutes))
            }
          }
          .accessibilityIdentifier("feedInterval")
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
    return Text(DurationText.compact(minutes: minutes))
  }

  private var units: some View {
    SettingsTray(title: "Units") {
      SettingsRow(
        title: "Bottle volume", symbol: "", stackTrailing: true, titleIsDecorative: true
      ) {
        SettingsUnitToggle(
          title: "Bottle volume", selection: preferences.$volumeUnit,
          first: .init(value: .milliliters, title: "mL", spoken: "Milliliters"),
          second: .init(value: .fluidOunces, title: "fl oz", spoken: "Fluid ounces")
        )
        .accessibilityIdentifier("bottleVolumeUnit")
      }
      SettingsRow(
        title: "Growth units", symbol: "", stackTrailing: true, titleIsDecorative: true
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
    ErasePhoneControl(flow: account.caregiverFlow) { erase, busy, result in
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
}

extension SettingsView {
  /// App Store Connect has this address too, and installed versions keep it: the file stays where it is.
  static let privacyPolicy = URL(
    string: "https://github.com/changelog-app/changelog/blob/main/docs/PRIVACY.md")!

  private var about: some View {
    VStack(alignment: .leading, spacing: Size.footnoteGap) {
      SettingsTray(title: "About") {
        infoRow("Version", symbol: "info.circle", value: "\(version) (\(build))")
          .accessibilityIdentifier("versionFooter")
        infoRow("Account", symbol: "person.crop.circle", value: accountStatus)
          .accessibilityIdentifier("diagnosticsAccount")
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
        Button {
          introduction = .replay()
        } label: {
          SettingsRow(title: "Show introduction again", symbol: "hand.wave") { SettingsChevron() }
        }
        .buttonStyle(PebbleButtonStyle(drawsSurface: false))
        .accessibilityLabel("Show introduction again")
        .accessibilityIdentifier("showIntroduction")
        .fullScreenCover(item: $introduction) { FirstRunView(progress: $0, store: store) }
        if AppReports.shared.isAvailable { ReportsToggle(reports: .shared) }
        Link(destination: Self.privacyPolicy) {
          SettingsRow(title: "Privacy policy", symbol: "hand.raised") {
            SettingsChevron(leavesApp: true)
          }
        }
        .buttonStyle(PebbleButtonStyle(drawsSurface: false))
        .accessibilityLabel("Privacy policy")
        .accessibilityHint("Opens in your browser")
        .accessibilityIdentifier("privacyPolicy")
      }
      if copied { SettingsFootnote { Text("Diagnostics copied.") } }
      GrowthStandardsCredit()
    }
  }

  private var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
  }

  private var build: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
  }

  private func copyDiagnostics() {
    guard let state = account.service?.state else { return }
    let report = DiagnosticsReport(
      version: version, build: build, iOSVersion: UIDevice.current.systemVersion,
      syncState: sharingStatus.reportState, backupShared: lastBackupSharedAt != nil, account: state)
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
      BackupContent(store: store, start: start, isWorking: $backupBusy)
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

}
