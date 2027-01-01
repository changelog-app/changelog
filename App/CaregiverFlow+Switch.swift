import Core
import Foundation

/// Logs from older versions weren't encrypted, and nobody can use them anymore. This phone leaves
/// them once and says so. It keeps every entry.
extension CaregiverFlow {
  static let switchMessage =
    "Shared logs are now encrypted, so only your iPhones can read them. "
    + "Share yours again: one of you starts it, the other scans the code. "
    + "All your entries are on this iPhone. "
    + "The old copy on the server isn’t encrypted. It’s deleted after 30 days."

  /// Changes nothing before the server has answered as one that knows encrypted logs.
  func leaveReadableLogs(_ scope: Scope) async throws {
    let note = try scope.file.readSwitch()
    guard scope.file.hasOldFiles || note == .cleaning else {
      sharingSwitch = note
      return
    }
    if note != .cleaning {
      // An older version left these behind, long after the change.
      guard try scope.file.read() == nil, try scope.file.readReturn() == nil else {
        return try scope.file.removeOldFiles()
      }
      try await scope.client.checkServer()
      try check(scope)
      try scope.file.writeSwitch(.cleaning)
    }
    await stopSync()
    try check(scope)
    try await selectedJournal().leaveReadableLogs()
    try check(scope)
    try scope.file.removeOldFiles()
    try scope.file.writeSwitch(.cleaned)
    sharingSwitch = .cleaned
    await refreshJournal()
    try check(scope)
  }

  func acknowledgeSwitch() {
    guard sharingSwitch == .cleaned else { return }
    sharingSwitch = .told
    try? scope().file.writeSwitch(.told)
  }
}
