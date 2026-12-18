import Core

extension SupabaseSyncTransport: PracticeListeningTransport {}

extension PracticeLiveSync {
  convenience init() {
    self.init { scope, caregiverID in
      #if DEBUG && targetEnvironment(simulator)
        guard !QAHooks.enabled else { return nil }
      #endif
      guard let client = SyncClient.shared else { return nil }
      return SupabaseSyncTransport(client: client, scope: scope, caregiverID: caregiverID)
    }
  }

  func observeAccounts(flow: CaregiverFlow) async {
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
        await flow.refresh()
      }
    }
  }
}
