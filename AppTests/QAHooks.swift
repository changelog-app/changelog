import Foundation

/// The app's own reads launch options and fixtures. Unit tests have neither.
enum QAHooks {
  static let enabled = false
  static let directory: URL? = nil

  static func date(_ live: Date) -> Date { live }
}
