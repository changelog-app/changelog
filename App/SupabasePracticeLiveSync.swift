import Core
import Foundation

extension SupabaseSyncTransport: PracticeListeningTransport {}

extension PracticeLiveSync {
  convenience init(
    timers: @escaping ([CareEvent], CaregiverFlow.LiveMembership, UUID?) -> Void
  ) {
    self.init(
      publish: { events, member, pending in
        guard !PhoneErase.blocked, member.practice else { return false }
        let scope = CareWidgetFile.Member(user: member.user, log: member.log, join: member.join)
        let changed = try CareWidgetFile.writePractice(
          events, for: scope, hasPendingUploads: pending)
        let selected = try CareWidgetFile.selectMember(scope)
        guard changed || selected else { return false }
        SnapshotPublisher.reloadNow()
        return true
      },
      publishKnown: { times, member in
        guard !PhoneErase.blocked else { return false }
        var automatic = false
        if case .automatic = SnapshotPublisher.preferences(in: .standard).estimate {
          automatic = true
        }
        return try CareWidgetFile.writeKnown(
          .init(
            member: .init(user: member.user, log: member.log, join: member.join), times: times,
            automaticEstimate: automatic))
      },
      reconcileTimers: timers,
      makeTransport: { scope, caregiverID in
        #if DEBUG && targetEnvironment(simulator)
          if QAHooks.enabled {
            return scope.practice ? nil : QARealTransport(scope: scope)
          }
        #endif
        guard let client = SyncClient.shared else { return nil }
        return SupabaseSyncTransport(client: client, scope: scope, caregiverID: caregiverID) {
          PushDevices.registeredDevice(account: scope.accountID, log: scope.logID)
        }
      })
    uploadTime = UploadTime.system
  }

  #if DEBUG && targetEnvironment(simulator)
    // The QA membership client handles exits. No app credentials or network here.
    private actor QARealTransport: PracticeListeningTransport {
      let scope: SyncScope
      private var rows = [SyncRow]()
      private var inserts: AsyncStream<Void>.Continuation?

      init(scope: SyncScope) { self.scope = scope }

      func upload(_ lines: [String], scope: SyncScope) async throws -> SyncUploadReceipt {
        guard self.scope == scope else { throw SyncFailure.unauthorized }
        if let failure = await CaregiverQA.syncFailure { throw failure }
        let stored = try lines.map { line in
          let id = try SyncEventRecord.lineID(line)
          if let existing = rows.first(where: { $0.cursor.id == id }) { return existing.line }
          let time = Date(timeIntervalSince1970: Double(rows.count))
          let row = SyncRow(cursor: SyncCursor(createdAt: time, id: id), line: line)
          rows.append(row)
          inserts?.yield(())
          return line
        }
        return SyncUploadReceipt(scope: scope, storedLines: stored, serverTime: .now)
      }

      func read(scope: SyncScope, after: SyncCursor?) async throws -> SyncPage {
        guard self.scope == scope else { throw SyncFailure.unauthorized }
        if let failure = await CaregiverQA.syncFailure { throw failure }
        return SyncPage(
          scope: scope, rows: rows.filter { row in after.map { row.cursor > $0 } ?? true })
      }

      func listen(
        onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
        onInsert: @escaping @Sendable (SyncScope) async throws -> Void
      ) async throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        inserts?.finish()
        inserts = continuation
        try await onSubscribed(scope)
        for await _ in stream { try await onInsert(scope) }
      }

      func putSummary(_ summary: SyncSummary, scope: SyncScope) throws {
        guard self.scope == scope else { throw SyncFailure.unauthorized }
      }

      func membership(logID: UUID) -> MembershipStatus { logID == scope.logID ? .active : .none }
      func leave(logID: UUID, joinID: UUID) throws { throw SyncFailure.unauthorized }
      func removeMember(logID: UUID, userID: UUID, joinID: UUID) throws {
        throw SyncFailure.unauthorized
      }
      func deleteLog(logID: UUID) throws { throw SyncFailure.unauthorized }
    }
  #endif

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
