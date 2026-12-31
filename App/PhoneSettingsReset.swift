import Core
import Foundation

/// Part of erasing the phone: everything a person set here is as on a new iPhone.
enum PhoneSettingsReset {
  static let keys = [
    "nextFeedIntervalMinutes", "nextFeedEstimateMode", "nextFeedLastFixedMinutes",
    "nextFeedPickedFixedInterval", "nextFeedPausedAutomaticMinutes", "bottleVolumeUnit",
    "growthUnits", "liveActivityEnabled", "lastBackupSharedAt", PercentileHint.hiddenKey,
  ]

  static func run(defaults: UserDefaults = .standard, firstRun: FirstRunFile) throws {
    try LogButtonDefaults.erase()
    try LogButtonDefaults.remove(keys, from: defaults)
    try firstRun.erase()
  }

  /// Written once, when a new iPhone starts. Without them the app counts in mL, kg and cm.
  static func presetUnits(inUS: Bool, defaults: UserDefaults = .standard) {
    let volume: VolumeUnit = inUS ? .fluidOunces : .milliliters
    let growth: GrowthUnits = inUS ? .imperial : .metric
    defaults.set(volume.rawValue, forKey: "bottleVolumeUnit")
    defaults.set(growth.rawValue, forKey: "growthUnits")
  }
}
