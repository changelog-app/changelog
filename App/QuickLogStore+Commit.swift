import Core

extension QuickLogStore {
  func commit(
    _ event: CareEvent, expecting entry: Entry?, journal: Journal, publisher: SnapshotPublisher
  ) async -> CommitResult {
    #if DEBUG && targetEnvironment(simulator)
      if qaFailNextStop, case .nursingStop = event.kind {
        qaFailNextStop = false
        return .notConfirmed
      }
    #endif
    return await CareLog.commit(event, expecting: entry, journal: journal, publisher: publisher)
  }
}
