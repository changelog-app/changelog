import Core
import Foundation

enum AppDemoMode {
  static let store = DemoModeStore(
    applicationSupport: .applicationSupportDirectory,
    realJournal: CareJournal.shared,
    appGroupSupport: CareWidgetFile.container?.appending(path: "Library/Application Support"))

  static func realAccess() async throws -> DemoModeStore.Access {
    let access = try await store.access()
    guard access.demoID == nil else { throw DemoModeStore.Failure.staleSession }
    return access
  }
}
