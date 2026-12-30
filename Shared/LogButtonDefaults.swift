import Core
import Foundation

enum LogButtonDefaults {
  static let key = "quickLogButtons"
  static let shortcutKey = "quickLogShortcutMinutes"
  static let ringKey = "timeRingEnabled"
  static let bottleMillilitersKey = "quickLogBottleMilliliters"
  static let bottleOuncesKey = "quickLogBottleOunces"
  static var suite: UserDefaults? {
    qaSuite ?? UserDefaults(suiteName: "group.com.kivarsha.changelog")
  }

  static var qaSuite: UserDefaults? {
    #if DEBUG && targetEnvironment(simulator) && !WIDGET_EXTENSION
      let fixture = UserDefaults.standard.string(forKey: "qaCustomizeSuite")
      let journal = UserDefaults.standard.string(forKey: "qaJournal")
      let validJournal = journal.flatMap(UUID.init(uuidString:)) != nil
      if validJournal, let id = fixture.flatMap(UUID.init(uuidString:)) {
        return UserDefaults(suiteName: "qaCustomize.\(id.uuidString)")
      }
    #endif
    return nil
  }

  static var current: LogButtonPreferences {
    LogButtonPreferences(stored: suite?.data(forKey: key) ?? Data())
  }

  static func erase() throws {
    try erase(logButtons: suite, shortcuts: qaSuite ?? .standard)
  }

  static func erase(logButtons: UserDefaults?, shortcuts: UserDefaults) throws {
    guard let logButtons else { throw CocoaError(.fileWriteNoPermission) }
    try remove([key], from: logButtons)
    try remove([shortcutKey, ringKey, bottleMillilitersKey, bottleOuncesKey], from: shortcuts)
  }

  /// A launch argument also answers for its key, but nothing stored it.
  static func remove(_ keys: [String], from defaults: UserDefaults) throws {
    for key in keys { defaults.removeObject(forKey: key) }
    let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    guard keys.allSatisfy({ defaults.object(forKey: $0) == nil || arguments[$0] != nil })
    else { throw CocoaError(.fileWriteUnknown) }
  }
}
