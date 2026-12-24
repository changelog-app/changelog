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
    logButtons.removeObject(forKey: key)
    let keys = [shortcutKey, ringKey, bottleMillilitersKey, bottleOuncesKey]
    for key in keys { shortcuts.removeObject(forKey: key) }
    guard logButtons.object(forKey: key) == nil,
      keys.allSatisfy({ shortcuts.object(forKey: $0) == nil })
    else { throw CocoaError(.fileWriteUnknown) }
  }
}
