import Core
import Foundation

@MainActor
enum LogButtonDefaults {
  nonisolated static let key = "quickLogButtons"
  static let suite = qaSuite ?? UserDefaults(suiteName: "group.com.kivarsha.changelog")

  static let qaSuite: UserDefaults? = {
    #if DEBUG && targetEnvironment(simulator) && !WIDGET_EXTENSION
      let fixture = UserDefaults.standard.string(forKey: "qaCustomizeSuite")
      if QAHooks.enabled, let id = fixture.flatMap(UUID.init(uuidString:)) {
        return UserDefaults(suiteName: "qaCustomize.\(id.uuidString)")
      }
    #endif
    return nil
  }()

  static var current: LogButtonPreferences {
    LogButtonPreferences(stored: suite?.string(forKey: key) ?? "")
  }
}
