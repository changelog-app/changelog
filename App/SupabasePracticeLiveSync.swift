import Core
import Foundation

extension PracticeLiveSync {
  convenience init() {
    self.init(
      publishKnown: { known, member in
        try PracticeWidgetPublication.publishKnown(known, member: member)
      },
      makeTransport: { flow, scope in
        guard let sharing = try? flow.scope(), let record = try? sharing.file.read(),
          record.logID == scope.logID
        else { return nil }
        return try? sharing.client.makeTransport(scope, record.keyCheck)
      })
    uploadTime = UploadTime.system
  }

  func observeAccounts(flow: CaregiverFlow, onChange: () async -> Void) async {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled { return }
    #endif
    guard let client = SyncClient.shared else { return }
    var previous = flow.currentUser
    for await _ in client.auth.authStateChanges {
      guard !Task.isCancelled else { return }
      if previous != flow.currentUser {
        previous = flow.currentUser
        flow.invalidateUndo()
        await stop()
        await onChange()
        await flow.refresh()
      }
    }
  }
}
