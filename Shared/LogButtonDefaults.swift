import Core
import Foundation

@MainActor
enum LogButtonDefaults {
  nonisolated static let key = "quickLogButtons"
  static let suite: UserDefaults? = {
    #if DEBUG && targetEnvironment(simulator) && !WIDGET_EXTENSION
      let fixture = UserDefaults.standard.string(forKey: "qaLogButtonSuite")
      if QAHooks.enabled, let id = fixture.flatMap(UUID.init(uuidString:)) {
        return UserDefaults(suiteName: "qaLogButtons.\(id.uuidString)")
      }
    #endif
    return UserDefaults(suiteName: "group.com.kivarsha.changelog")
  }()

  static var current: LogButtonPreferences {
    LogButtonPreferences(stored: suite?.string(forKey: key) ?? "")
  }
}
