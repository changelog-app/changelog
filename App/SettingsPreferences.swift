import Core
import SwiftUI

struct SettingsPreferences: DynamicProperty {
  @AppStorage var intervalMinutes: Int
  @AppStorage var nightSetting: NightSetting
  @AppStorage var volumeUnit: VolumeUnit
  @AppStorage var growthUnits: GrowthUnits

  init(defaults: UserDefaults? = nil) {
    _intervalMinutes = AppStorage(wrappedValue: 0, "nextFeedIntervalMinutes", store: defaults)
    _nightSetting = AppStorage(wrappedValue: .automatic, "nightPalette", store: defaults)
    _volumeUnit = AppStorage(wrappedValue: .milliliters, "bottleVolumeUnit", store: defaults)
    _growthUnits = AppStorage(wrappedValue: .metric, "growthUnits", store: defaults)
  }

  static func estimateInterval(enabled: Bool, current: Int) -> Int {
    enabled ? (current == 0 ? 180 : current) : 0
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
