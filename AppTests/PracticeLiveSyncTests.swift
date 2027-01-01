import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct PracticeLiveSyncTests {
    enum Switch { case account, log }

    @Test func deferredRestoreCannotAuthorizeRealWidgetOrDeviceRemoval() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let live = PracticeLiveSync { _, _ in nil }
      let flow = makeFlow(live, directory: directory, user: UUID())
      flow.page = .home
      let (gate, release) = AsyncStream<Void>.makeStream()
      let operation = Task {
        await flow.run("Synthetic wait") { for await _ in gate {} }
      }
      defer { release.finish() }
      try await wait { flow.busy }
      try await flow.restoreForPush()
      #expect(flow.liveMembership == nil && flow.widgetSelectionUnresolved)
      release.finish()
      await operation.value
      try await flow.restoreForPush()
      #expect(!flow.widgetSelectionUnresolved)
    }
  }

  extension PracticeLiveSyncTests {
    @Test(arguments: [SyncFailure.authentication, .unavailable, .unauthorized])
    func failedPushDropsOnlyUnauthorizedEligibility(_ failure: SyncFailure) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      probe.pageFailure = failure
      let live = PracticeLiveSync(
        publishKnown: { _, _ in
          Issue.record("Failed push published a snapshot")
          return false
        }, makeTransport: { _, _ in probe })
      let user = UUID()
      let flow = makeFlow(live, directory: directory, user: user)
      let file = CaregiverMembershipFile(directory: directory, project: "test", userID: user)
      let record = CaregiverMembershipRecord(
        logID: UUID(), joinID: UUID(), completed: true, wasOwner: true)
      try file.write(record)
      try await enroll(flow, flow.binding(flow.scope(), record))
      try await flow.restoreForPush()
      let member = try #require(flow.liveMembership)
      #expect(await live.fetch(flow: flow) == .failed)
      #expect(flow.liveMembership == (failure == .unauthorized ? nil : member))
      #expect(try file.read() == record && !file.hasEnded())
      #expect(!flow.sharingEnded)
    }

    @Test(arguments: [MembershipStatus.active, .none])
    func latePushCannotClearReplacementEnrollment(_ status: MembershipStatus) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      var published = false
      let live = PracticeLiveSync(
        publishKnown: { _, _ in
          published = true
          return true
        }, makeTransport: { _, _ in probe })
      let user = UUID()
      let flow = makeFlow(live, directory: directory, user: user)
      let file = CaregiverMembershipFile(directory: directory, project: "test", userID: user)
      let record = CaregiverMembershipRecord(
        logID: UUID(), joinID: UUID(), completed: true, wasOwner: true)
      try file.write(record)
      try await enroll(flow, flow.binding(flow.scope(), record))
      try await flow.restoreForPush()
      let (gate, release) = AsyncStream<Void>.makeStream()
      probe.beforeMembership = {
        for await _ in gate {}
      }
      probe.status = .success(status)
      probe.pageFailure = .unauthorized
      let fetch = Task { await live.fetch(flow: flow) }
      defer { release.finish() }
      try await wait { probe.checkingMembership }
      let next = CaregiverMembershipRecord(logID: record.logID, joinID: UUID())
      try file.write(next)
      let replacement = CaregiverFlow.LiveMembership(user: user, log: next.logID, join: next.joinID)
      flow.eligibleMembership = replacement
      release.finish()
      #expect(await fetch.value == .noData)
      #expect(flow.liveMembership == replacement && !flow.sharingEnded && !published)
      #expect(try file.read()?.joinID == next.joinID && !file.hasEnded())
    }

    @Test func syncPassEndsPersistedSharingOnlyAfterConfirmedAbsence() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let transport = ListenerProbe()
      let live = PracticeLiveSync { _, _ in transport }
      let flow = makeFlow(live, directory: directory, user: UUID())
      flow.startCreate()
      await flow.submit(name: "Sample")
      let member = try #require(flow.liveMembership)
      let file = CaregiverMembershipFile(directory: directory, project: "test", userID: member.user)
      await live.start(flow: flow, member: member)
      try await wait { live.diagnostics?.lastSync != nil }
      let journal = flow.selectedJournal()
      let entries = try await journal.load()
      transport.status = .failure(.authentication)
      await live.retry()
      try await wait { live.diagnostics?.lastErrorCode == "authentication" }
      #expect(flow.liveMembership == member && !flow.sharingEnded)
      #expect(try file.read()?.joinID == member.join)

      transport.status = .success(.none)
      #expect(flow.sharingStatus(live: live).retry == .pass)
      await flow.retrySharing(live: live)
      try await wait { flow.sharingEnded }
      #expect(!live.ready && flow.liveMembership == nil)
      #expect(try file.hasEnded() && file.read() == nil)
      #expect(try await journal.load() == entries)
    }

    @Test(arguments: [Switch.account, .log])
    func callbacksStayWithTheirListenerAndScope(_ change: Switch) async throws {
      let directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let transport = ListenerProbe()
      let live = PracticeLiveSync { _, _ in transport }
      let original = SyncScope(accountID: UUID(), logID: UUID())
      let next = SyncScope(
        accountID: change == .account ? UUID() : original.accountID,
        logID: change == .log ? UUID() : original.logID)

      let first = try await launch(live, scope: original, directory: directory, probe: transport)
      let old = try #require(transport.callbacks)
      let journal = first.selectedJournal()
      transport.callbacks = nil
      let second = try await launch(live, scope: next, directory: directory, probe: transport)
      let active = try #require(transport.callbacks)
      let baseline = try await journal.load()
      let report = try #require(live.diagnostics)
      #expect(live.diagnostics(for: first) == nil && live.diagnostics(for: second) == report)
      transport.rows = [try row()]
      for (callbacks, scope) in [(old, original), (old, next), (active, original)] {
        await #expect(throws: CancellationError.self) { try await callbacks.subscribed(scope) }
        await #expect(throws: CancellationError.self) { try await callbacks.insert(scope) }
      }
      #expect(try await journal.load() == baseline)
      #expect(live.entries == baseline)
      #expect(live.diagnostics == report)

      try await active.subscribed(next)
      let accepted = try row()
      transport.rows = [accepted]
      try await active.insert(next)
      try await wait { live.entries.contains { $0.id == accepted.cursor.id } }
      #expect(live.diagnostics?.status == .synced)
      let beforeSignOut = try await journal.load()
      #expect(beforeSignOut.contains { $0.id == accepted.cursor.id })

      try await second.account.signOut()
      await #expect(throws: CancellationError.self) { try await active.subscribed(next) }
      await #expect(throws: CancellationError.self) { try await active.insert(next) }
      #expect(!live.ready && live.entries.isEmpty)
      #expect(live.diagnostics == nil)
      #expect(try await journal.load() == beforeSignOut)
    }

  }

  extension PracticeLiveSyncTests {
    func launch(
      _ live: PracticeLiveSync, scope: SyncScope, directory: URL, probe: ListenerProbe
    ) async throws -> CaregiverFlow {
      let flow = makeFlow(live, directory: directory, user: scope.accountID)
      let member = CaregiverFlow.LiveMembership(
        user: scope.accountID, log: scope.logID, join: UUID())
      try await enroll(flow, member)
      flow.eligibleMembership = member
      await live.start(flow: flow, member: member)
      try await wait { probe.callbacks != nil && live.diagnostics?.lastSync != nil }
      return flow
    }

    /// What Create or a history choice leaves behind.
    func enroll(_ flow: CaregiverFlow, _ member: CaregiverFlow.LiveMembership) async throws {
      let journal = flow.selectedJournal()
      try await journal.finishJoin(
        logID: member.log, joinID: member.join, choice: .add, summary: journal.joinSummary(),
        arrived: .init(), scope: member.scope)
    }

    func makeFlow(
      _ live: PracticeLiveSync, directory: URL, user: UUID?,
      wire: SharingWire? = nil, journal: Journal? = nil
    ) -> CaregiverFlow {
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {},
        cleanup: { _ in await live.stop() })
      return CaregiverFlow(
        account: account, client: (wire ?? SharingWire(account: user)).client,
        directory: directory, project: "test",
        realJournal: journal ?? Journal(url: directory.appending(path: "private/events.jsonl")),
        recoveryKey: { id, _, _ in id }, stopSync: { await live.stop() })
    }

    func row(_ kind: CareEvent.Kind = .diaper(.wet)) throws -> SyncRow {
      let event = CareEvent(kind: kind, by: UUID())
      let bytes = try JSONEncoder().encode(event)
      return try SyncRow(
        cursor: SyncCursor(createdAt: .now, id: event.id),
        line: #require(String(data: bytes, encoding: .utf8)))
    }

    /// Long enough for a busy CI Mac, short of the 60 s that a held pause or pass sleeps.
    func wait(
      sourceLocation: SourceLocation = #_sourceLocation, until ready: () -> Bool
    ) async throws {
      let end = ContinuousClock.now.advanced(by: .seconds(30))
      while !ready() && ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(5))
      }
      try #require(ready(), sourceLocation: sourceLocation)
    }
  }

  @MainActor
  final class ListenerProbe: PracticeListeningTransport {
    struct Callbacks {
      let subscribed: @Sendable (SyncScope) async throws -> Void
      let insert: @Sendable (SyncScope) async throws -> Void
    }

    var callbacks: Callbacks?
    var rows = [SyncRow]()
    var pages = 0
    var after: SyncCursor?
    var pageFailure: SyncFailure?
    var listenFailure: SyncFailure?
    /// The live connection opens, then drops.
    var dropsOnceConnected = false
    var scope: SyncScope?
    /// Cuts an open live connection.
    var drop: (() -> Void)?

    var status = Result<MembershipStatus, SyncFailure>.success(.active)
    var beforeMembership: (() async -> Void)?
    var checkingMembership = false
    func membership(scope: SyncScope) async throws -> MembershipStatus {
      checkingMembership = true
      await beforeMembership?()
      return try status.get()
    }
    func checkKey(scope: SyncScope) {}

    func listen(
      onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
      onInsert: @escaping @Sendable (SyncScope) async throws -> Void
    ) async throws {
      if let listenFailure { throw listenFailure }
      callbacks = Callbacks(subscribed: onSubscribed, insert: onInsert)
      if dropsOnceConnected {
        try await onSubscribed(try #require(scope))
        throw SyncFailure.unavailable
      }
      let (idle, end) = AsyncStream<Void>.makeStream()
      drop = { end.finish() }
      for await _ in idle {}
      throw SyncFailure.unavailable
    }

    /// The entries of every upload that arrived, also of one that was there already.
    var uploads = [UUID]()
    var stored: Set<UUID> { Set(uploads) }
    var beforeUpload: (() async throws -> Void)?
    var afterUpload: (() async throws -> Void)?
    private var own = [SyncRow]()
    private var log: [SyncRow] { (rows + own).sorted { $0.cursor < $1.cursor } }

    private static func entryID(_ line: String) -> UUID? {
      struct Entry: Decodable { let id: UUID }
      return try? JSONDecoder().decode(Entry.self, from: Data(line.utf8)).id
    }

    /// One upload for each entry, so tests can name what arrived.
    func pack(
      _ entries: [[String]], unreadable: Set<UUID>, scope: SyncScope
    ) async throws -> OutgoingUploads {
      let uploads = try entries.map { lines in
        OutgoingUpload(
          id: try #require(lines.first.flatMap(Self.entryID)),
          box: Data(lines.joined(separator: "\n").utf8), entries: [lines])
      }
      return OutgoingUploads(uploads: uploads, kept: [])
    }

    func send(
      _ upload: OutgoingUpload, seen: UUID?, widget: WidgetContent?, scope: SyncScope
    ) async throws -> UploadAnswer {
      try await beforeUpload?()
      uploads.append(upload.id)
      let wasThere = log.contains { $0.cursor.id == upload.id }
      if !wasThere {
        let last = log.last?.cursor.createdAt ?? .now
        own.append(
          SyncRow(
            cursor: .init(createdAt: last + 1, id: upload.id),
            line: String(bytes: upload.box, encoding: .utf8) ?? ""))
      }
      try await afterUpload?()
      return UploadAnswer(wasThere: wasThere, tookWidgetBox: false)
    }

    func read(scope: SyncScope, after: SyncCursor?) async throws -> ArrivedUploads {
      pages += 1
      self.after = after
      if let pageFailure { throw pageFailure }
      return ArrivedUploads(
        uploads: log.filter { row in after.map { $0 < row.cursor } ?? true }.map {
          ArrivedUpload(position: $0.cursor, lines: $0.line.components(separatedBy: "\n"))
        })
    }

    var boxFailure: SyncFailure?
    var boxes = 0
    func putWidgetBox(
      _ content: WidgetContent, through upload: UUID, scope: SyncScope
    ) async throws -> WidgetBoxAnswer {
      boxes += 1
      if let boxFailure { throw boxFailure }
      return .done
    }
  }
#endif
