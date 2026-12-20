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

  struct ShortcutSettings: DynamicProperty {
    @AppStorage("quickLogShortcutMinutes") private var stored = ""
    @AppStorage("timeRingEnabled") var ringEnabled = true

    var value: TimeShortcutPreferences {
      TimeShortcutPreferences(stored: stored, ringEnabled: ringEnabled)
    }

    func replace(at index: Int, with minutes: Int) {
      var next = value
      next.replace(at: index, with: minutes)
      stored = next.stored
    }
  }

  var estimatePreference: EstimatePreference {
    .decode(interval: intervalMinutes, mode: estimateMode, lastFixed: lastFixedMinutes)
  }

  var estimateEnabled: Bool {
    get { estimatePreference != .off }
    nonmutating set {
      guard newValue != estimateEnabled else { return }
      if newValue {
        estimateMode = "automatic"
        intervalMinutes = lastFixedMinutes.flatMap { $0 > 0 ? $0 : nil } ?? 180
      } else {
        if let intervalMinutes, intervalMinutes > 0 { lastFixedMinutes = intervalMinutes }
        intervalMinutes = 0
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
