import Core
import WidgetKit

extension SupabaseSyncTransport: PracticeListeningTransport {}

extension PracticeLiveSync {
  convenience init(
    timers: @escaping ([CareEvent], CaregiverFlow.LiveMembership, UUID?) -> Void
  ) {
    self.init(
      publish: { events in
        let changed = try CareWidgetFile.writePractice(events)
        let selected = try CareWidgetFile.selectForPublication(.membershipPractice)
        guard changed || selected else { return false }
        WidgetCenter.shared.reloadTimelines(ofKind: CareWidgetFile.kind)
        return true
      },
      reconcileTimers: timers,
      makeTransport: { scope, caregiverID in
        #if DEBUG && targetEnvironment(simulator)
          guard !QAHooks.enabled else { return nil }
        #endif
        guard let client = SyncClient.shared else { return nil }
        return SupabaseSyncTransport(client: client, scope: scope, caregiverID: caregiverID)
      })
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
        await stop()
        await onChange()
        await flow.refresh()
      }
    }
  }
}
