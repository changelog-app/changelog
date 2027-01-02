import Core

extension PracticeLiveSync {
  /// One pass and what the screens show of it, timed.
  func pass(_ session: SyncSession) async throws -> SyncStateSnapshot {
    Report.note(.syncStarted)
    return try await Report.whole(.sync) {
      do {
        let result = try await session.synchronize(only: store?.verifiedLiveIDs)
        if !result.sharingEnded { await reload(session, passCompleted: true) }
        says(result.sharingEnded ? .ended : nil)
        return result
      } catch {
        says(.failed)
        throw error
      }
    }
  }

  func says(_ result: ReportWord?) {
    let word = result ?? ReportWord(pass: diagnostics?.lastErrorCode)
    Report.word(.result, word)
    Report.note(.syncEnded, [.result: word])
  }

  func showInWidgets(_ session: SyncSession) async {
    do { try await publishWidget(session) } catch { Report.problem(.updateWidgets, error) }
  }
}
