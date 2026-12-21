import Core
import SwiftUI

struct SettingsPreferences: DynamicProperty {
  @AppStorage private var intervalMinutes: Int?
  @AppStorage private var estimateMode: String?
  @AppStorage private var lastFixedMinutes: Int?
  @AppStorage var nightSetting: NightSetting
  @AppStorage var volumeUnit: VolumeUnit
  @AppStorage var growthUnits: GrowthUnits

  init(defaults: UserDefaults? = nil) {
    _intervalMinutes = AppStorage("nextFeedIntervalMinutes", store: defaults)
    _estimateMode = AppStorage("nextFeedEstimateMode", store: defaults)
    _lastFixedMinutes = AppStorage("nextFeedLastFixedMinutes", store: defaults)
    _nightSetting = AppStorage(wrappedValue: .automatic, "nightPalette", store: defaults)
    _volumeUnit = AppStorage(wrappedValue: .milliliters, "bottleVolumeUnit", store: defaults)
    _growthUnits = AppStorage(wrappedValue: .metric, "growthUnits", store: defaults)
  }

  var estimatePreference: EstimatePreference {
    .decode(interval: intervalMinutes, mode: estimateMode, lastFixed: lastFixedMinutes)
  }

  var estimateFallbackSource: EstimateDetailsCopy.FallbackSource {
    if intervalMinutes == nil { return .defaultInterval }
    if let lastFixedMinutes, lastFixedMinutes > 0 { return .lastFixed }
    return .unknown
  }

  var estimateEnabled: Bool {
    get { estimatePreference != .off }
    nonmutating set {
      guard newValue != estimateEnabled else { return }
      if newValue {
        estimateMode = "automatic"
        let previous = lastFixedMinutes.flatMap { $0 != 0 && $0 != Int.min ? abs($0) : nil }
        intervalMinutes = previous ?? 180
      } else {
        switch estimatePreference {
        case .fixed(let minutes):
          lastFixedMinutes = minutes
          intervalMinutes = 0
        case .automatic(let fallback):
          // A negative value remembers the fallback, not a fixed choice.
          if (lastFixedMinutes ?? 0) <= 0 { lastFixedMinutes = -fallback }
          intervalMinutes = 0
        case .off:
          break
        }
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
        lastFixedMinutes = minutes
        estimateMode = "fixed"
      } else {
        estimateMode = "automatic"
      }
    }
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
  @AppStorage(LogButtonDefaults.shortcutKey, store: LogButtonDefaults.qaSuite)
  private var stored = ""
  @AppStorage(LogButtonDefaults.ringKey, store: LogButtonDefaults.qaSuite) var ringEnabled = true

  var value: TimeShortcutPreferences {
    TimeShortcutPreferences(stored: stored, ringEnabled: ringEnabled)
  }

  func replace(at index: Int, with minutes: Int) {
    var next = value
    next.replace(at: index, with: minutes)
    stored = next.stored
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
