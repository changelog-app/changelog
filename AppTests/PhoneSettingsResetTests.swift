import Foundation
import Testing

struct PhoneSettingsResetTests {
  @Test func everySettingGoesBackToItsStart() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let directory = FileManager.default.temporaryDirectory.appending(path: suite)
    let file = FirstRunFile(directory: directory)
    try file.write(FirstRunState(page: .units))
    for key in PhoneSettingsReset.keys { defaults.set("changed", forKey: key) }
    defaults.set(true, forKey: PercentileHint.hiddenKey)
    defaults.set("kept", forKey: "somethingElse")

    try PhoneSettingsReset.run(defaults: defaults, firstRun: file)
    let left = defaults.persistentDomain(forName: suite) ?? [:]
    #expect(left.keys.sorted() == ["somethingElse"])
    #expect(!defaults.bool(forKey: PercentileHint.hiddenKey))
    #expect(try file.read() == nil)
    // A crash before the erase record goes repeats all of it.
    try PhoneSettingsReset.run(defaults: defaults, firstRun: file)
  }

  @Test(arguments: [("en_US", true), ("en_GB", false), ("de_DE", false), ("en_CA", false)])
  func onlyTheUnitedStatesStartWithOunces(region: String, inUS: Bool) throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect((Locale(identifier: region).measurementSystem == .us) == inUS)
    PhoneSettingsReset.presetUnits(inUS: inUS, defaults: defaults)
    #expect(
      defaults.string(forKey: "bottleVolumeUnit") == (inUS ? "fluidOunces" : "milliliters"))
    #expect(defaults.string(forKey: "growthUnits") == (inUS ? "imperial" : "metric"))
  }
}
