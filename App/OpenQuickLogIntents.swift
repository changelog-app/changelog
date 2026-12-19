import AppIntents
import Foundation

struct OpenBottleSheetIntent: AppIntent {
  static let title: LocalizedStringResource = "Open bottle sheet"
  static let supportedModes: IntentModes = .foreground(.immediate)
  static let isDiscoverable = false

  #if compiler(>=6.4)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @MainActor
  func perform() async throws -> some IntentResult {
    #if !WIDGET_EXTENSION
      Self.openBottle()
    #endif
    return .result()
  }
}
