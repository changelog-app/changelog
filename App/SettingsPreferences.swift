import Core
import SwiftUI

struct SettingsPreferences: DynamicProperty {
  @AppStorage private var intervalMinutes: Int?
  @AppStorage private var estimateMode: String?
  @AppStorage private var lastFixedMinutes: Int?
  @AppStorage private var pickedFixedInterval: Bool
  @AppStorage private var pausedAutomaticMinutes: Int?
  @AppStorage var volumeUnit: VolumeUnit
  @AppStorage var growthUnits: GrowthUnits

  init(defaults: UserDefaults? = nil) {
    _intervalMinutes = AppStorage("nextFeedIntervalMinutes", store: defaults)
    _estimateMode = AppStorage("nextFeedEstimateMode", store: defaults)
    _lastFixedMinutes = AppStorage("nextFeedLastFixedMinutes", store: defaults)
    _pickedFixedInterval = AppStorage(
      wrappedValue: false, "nextFeedPickedFixedInterval", store: defaults)
    _pausedAutomaticMinutes = AppStorage("nextFeedPausedAutomaticMinutes", store: defaults)
    _volumeUnit = AppStorage(wrappedValue: .milliliters, "bottleVolumeUnit", store: defaults)
    _growthUnits = AppStorage(wrappedValue: .metric, "growthUnits", store: defaults)
  }

  var estimatePreference: EstimatePreference {
    .decode(interval: intervalMinutes, mode: estimateMode, lastFixed: lastFixedMinutes)
  }

  var estimateFallbackSource: EstimateDetailsCopy.FallbackSource {
    guard let intervalMinutes else { return .defaultInterval }
    return pickedFixedInterval && intervalMinutes > 0 && lastFixedMinutes == intervalMinutes
      ? .lastFixed : .unknown
  }

  var estimateEnabled: Bool {
    get { estimatePreference != .off }
    nonmutating set {
      switch (newValue, estimatePreference) {
      case (true, .off):
        estimateMode = "automatic"
        intervalMinutes =
          pausedAutomaticMinutes
          ?? lastFixedMinutes.flatMap { $0 > 0 ? $0 : nil } ?? 180
        pausedAutomaticMinutes = nil
      case (false, .automatic(let minutes)):
        pausedAutomaticMinutes = minutes
        intervalMinutes = 0
      case (false, .fixed(let minutes)):
        recordFixedPick(minutes)
        intervalMinutes = 0
      default:
        break
      }
    }
  }

  var fixedInterval: Int? {
    get {
      if case .fixed(let minutes) = estimatePreference { return minutes }
      return nil
    }
    nonmutating set {
      if let minutes = newValue {
        intervalMinutes = minutes
        recordFixedPick(minutes)
        estimateMode = "fixed"
      } else {
        if let fixedInterval { recordFixedPick(fixedInterval) }
        estimateMode = "automatic"
      }
    }
  }

  private func recordFixedPick(_ minutes: Int) {
    lastFixedMinutes = minutes
    pickedFixedInterval = true
  }

  static func lastBackupSharedAt(defaults: UserDefaults = .standard) -> Date? {
    defaults.object(forKey: "lastBackupSharedAt") as? Date
  }

  static func recordBackupShare(
    completed: Bool, failed: Bool, defaults: UserDefaults = .standard, now: Date = .now
  ) {
    guard completed, !failed else { return }
    defaults.set(now, forKey: "lastBackupSharedAt")
  }
}

@MainActor
struct ShortcutSettings: DynamicProperty {
  @AppStorage private var stored: String
  @AppStorage var ringEnabled: Bool
  @AppStorage private var milliliters: String
  @AppStorage private var ounces: String

  init(defaults: UserDefaults? = LogButtonDefaults.qaSuite) {
    _stored = AppStorage(wrappedValue: "", LogButtonDefaults.shortcutKey, store: defaults)
    _ringEnabled = AppStorage(wrappedValue: true, LogButtonDefaults.ringKey, store: defaults)
    _milliliters = AppStorage(
      wrappedValue: "", LogButtonDefaults.bottleMillilitersKey, store: defaults)
    _ounces = AppStorage(wrappedValue: "", LogButtonDefaults.bottleOuncesKey, store: defaults)
  }

  var value: TimeShortcutPreferences {
    TimeShortcutPreferences(stored: stored, ringEnabled: ringEnabled)
  }

  func replace(at index: Int, with minutes: Int) {
    var next = value
    next.replace(at: index, with: minutes)
    stored = next.stored
  }

  func bottleAmounts(in unit: VolumeUnit) -> String {
    unit == .milliliters ? milliliters : ounces
  }

  func setBottleAmounts(_ amounts: [Double], in unit: VolumeUnit) {
    let stored = amounts.sorted().map { String($0) }.joined(separator: ",")
    if unit == .milliliters {
      milliliters = stored
    } else {
      ounces = stored
    }
  }
}

@MainActor
struct LogDrawerSettings: DynamicProperty {
  @AppStorage(LogButtonDefaults.key, store: LogButtonDefaults.suite) private var stored = Data()
  @State private var lock = LogDrawerPreferenceLock()

  var value: LogButtonPreferences { lock.resolve(LogButtonPreferences(stored: stored)) }

  func track(_ running: Set<LogButtonKind>) {
    lock.track(running, stored: LogButtonPreferences(stored: stored))
  }

  static func running(in summary: Summary?) -> Set<LogButtonKind> {
    var kinds: Set<LogButtonKind> = []
    if summary?.openNursing != nil { kinds.insert(.nursing) }
    if summary?.openPump != nil { kinds.insert(.pump) }
    return kinds
  }
}

struct CustomizePage<Content: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder let content: () -> Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.sectionGap, content: content)
        .padding(Pebble.Spacing.screenMargin)
    }
    .background { PebbleBackground() }
    .scrollDismissesKeyboard(.interactively)
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .pebbleInlineTitleColor()
  }
}
