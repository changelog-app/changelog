import Foundation
import WidgetKit

enum NursingRunningFlag {
  static let kind = "com.kivarsha.changelog.nursing"
  private static let key = "nursingRunning"
  private static var defaults: UserDefaults? {
    UserDefaults(suiteName: "group.com.kivarsha.changelog")
  }

  static var isRunning: Bool { defaults?.bool(forKey: key) ?? false }

  #if !CONTROL_EXTENSION
    static func erase() throws {
      guard let defaults else { throw CocoaError(.fileWriteNoPermission) }
      defaults.removeObject(forKey: key)
      guard defaults.object(forKey: key) == nil else { throw CocoaError(.fileWriteUnknown) }
      ControlCenter.shared.reloadControls(ofKind: kind)
    }

    static func publish(_ isRunning: Bool) {
      guard let defaults else { return }
      defaults.set(isRunning, forKey: key)
      ControlCenter.shared.reloadControls(ofKind: kind)
    }
  #endif
}
