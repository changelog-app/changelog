import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct SharingDataBoundaryTests {
    @Test(arguments: [false, true])
    func bulkWritesRespectEnrolledScope(real: Bool) async throws {
      try await SyncPolicy.$realDataOverride.withValue(real) {
        let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(VolumeUnit.milliliters.rawValue, forKey: "bottleVolumeUnit")
        defaults.set(GrowthUnits.metric.rawValue, forKey: "growthUnits")

        let (store, flow) = phone(in: directory)
        let existing = CareEvent(kind: .note("Before enrollment"))
        try await store.journal.append(existing)
        await store.refresh()
        let incoming = CareEvent(kind: .note("From backup"))
        let backup = Backup(
          events: [incoming], volumeUnit: .fluidOunces, growthUnits: .imperial)
        let csv = """
          Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By
          Diaper,2026-01-05 15:20,,,,,Pee:large,,
          """
        let file = try HuckleberryCSV.parse(Data(csv.utf8), timeZone: .gmt)
        let preview = try await store.previewImport(file)
        try #require(preview.count == 1)

        flow.startCreate()
        await flow.submit(name: "Sample")
        let member = try #require(flow.liveMembership)
        #expect(member.practice == !real)
        try #require(store.phase == .ready)

        if real {
          await #expect(throws: BackupStoreError.self) {
            try await store.restore(backup, defaults: defaults)
          }
          await #expect(throws: BackupStoreError.self) {
            try await store.confirmImport(preview)
          }
          #expect(try await store.journal.load().map(\.id) == [existing.id])
          #expect(store.entries.map(\.id) == [existing.id])
          #expect(defaults.string(forKey: "bottleVolumeUnit") == VolumeUnit.milliliters.rawValue)
          #expect(defaults.string(forKey: "growthUnits") == GrowthUnits.metric.rawValue)
        } else {
          #expect(try await store.restore(backup, defaults: defaults) == 1)
          #expect(try await store.confirmImport(preview) == 1)
          let events = try await store.journal.load()
          #expect(events.count == 3)
          #expect(events.contains { $0.id == incoming.id })
          #expect(store.summary?.lastDiaper != nil)
        }
        #expect(store.phase == .ready)
        #expect(flow.liveMembership == member)
      }
    }

    enum Exit: CaseIterable {
      case signOut, deleteKeepingPhone, deleteErasingPhone, erasePhone

      var erasesPhone: Bool { self == .deleteErasingPhone || self == .erasePhone }
      var deletesAccount: Bool { self == .deleteKeepingPhone || self == .deleteErasingPhone }

      @MainActor func run(_ account: any AccountService) async throws {
        switch self {
        case .signOut:
          try await account.signOut()
        case .deleteKeepingPhone, .deleteErasingPhone:
          try await account.deleteAccount(eraseThisIPhone: erasesPhone)
        case .erasePhone:
          try await account.erasePhone()
        }
      }
    }

    @Test(arguments: Exit.allCases, [false, true])
    func accountExitRemovesScopedCheckpoint(exit: Exit, real: Bool) async throws {
      try await SyncPolicy.$realDataOverride.withValue(real) {
        let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = InMemoryMembershipHub()
        var deletions = 0
        let (store, flow) = phone(in: directory, hub: hub) { deletions += 1 }
        let sharing = try SharingJournal.select(directory: directory, realJournal: store.journal)
        let beforeJoin = CareEvent(kind: .note("Archive on this phone"))
        try await sharing.append(beforeJoin)
        let log = await beginJoin(flow, hub: hub, practice: !real)
        await flow.choose(.archive)
        let member = try #require(flow.liveMembership)
        try #require(member.log == log && member.practice == !real)
        let receipt = try await sharing.joinReceipt(
          logID: member.log, joinID: member.join, scope: member.scope)
        try #require(receipt?.completed == true)
        let archived = try await sharing.archivedEvents(logID: member.join)
        try #require(archived.map(\.id) == [beforeJoin.id])

        let retained = CareEvent(kind: .note("Keep unless erased"))
        try await store.journal.append(retained)
        await store.refresh()
        try #require(store.entries.map(\.id) == [retained.id])
        let folder = real ? "CareJournal" : "MembershipPracticeJournal"
        let prefix = real ? "live-real" : "live"
        let checkpoint = directory.appending(
          path: "\(folder)/\(prefix)-\(member.user.uuidString)-\(member.log.uuidString).json")
        let cache = CaregiverMembershipFile(
          directory: directory, project: "test", userID: member.user)
        try #require(try !LocalErase.isAbsent(checkpoint))
        try #require(try cache.read()?.completed == true)

        try await exit.run(flow.account)

        #expect(deletions == (exit.deletesAccount ? 1 : 0))
        #expect(flow.account.state == .signedOut)
        #expect(flow.liveMembership == nil)
        #expect(try LocalErase.isAbsent(checkpoint))
        #expect(try cache.read() == nil)
        if exit.erasesPhone {
          #expect(store.entries.isEmpty)
          try LocalErase.verifyAbsent(try #require(store.accountFiles).storeURLs)
          #expect(try await sharing.archivedLogIDs().isEmpty)
        } else {
          #expect(store.entries.map(\.id) == [retained.id])
          #expect(try await store.journal.load().map(\.id) == [retained.id])
          #expect(try await sharing.archivedEvents(logID: member.join) == archived)
        }
        let remainingReceipt = try await sharing.joinReceipt(
          logID: member.log, joinID: member.join, scope: member.scope)
        // Signing out ends this stretch of sharing, and its answer with it.
        #expect(remainingReceipt?.completed == (exit.erasesPhone || real ? nil : true))
      }
    }

    @Test(arguments: [Exit.signOut, .erasePhone])
    func realAddExclusionsAcrossAccountExit(exit: Exit) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = InMemoryMembershipHub()
        let user = UUID()
        let (store, flow) = phone(in: directory, hub: hub, user: user)
        let original = CareEvent(kind: .note("Removed before sharing"))
        let remove = CareEvent(
          kind: .correction(entryID: original.id, replacement: nil, observed: [original.id]))
        try await store.journal.append(original)
        try await store.journal.append(remove)
        let log = await beginJoin(flow, hub: hub, practice: false)
        await flow.choose(.add)
        let member = try #require(flow.liveMembership)
        try #require(member.user == user && member.log == log && !member.practice)
        let receipt = try await store.journal.joinReceipt(
          logID: log, joinID: member.join, scope: member.scope)
        try #require(receipt?.completed == true && receipt?.choice == .add)

        try await exit.run(flow.account)
        let (reopened, restarted) = phone(
          in: directory, hub: hub, user: user, state: .signedOut)
        let journal = reopened.journal
        #expect(
          try await journal.joinReceipt(logID: log, joinID: member.join, scope: member.scope)
            == nil)
        let transport = UploadRecorder()
        let live = PracticeLiveSync(makeTransport: { scope, author in
          #expect(scope == member.scope && author == member.join)
          return transport
        })
        live.store = reopened
        await restarted.signIn()
        if exit.erasesPhone {
          try LocalErase.verifyAbsent(try #require(reopened.accountFiles).storeURLs)
          try await verifyFreshChoice(
            restarted, journal: journal, hub: hub, member: member,
            transport: transport)
          #expect(await live.fetch(flow: restarted) == .noData)
          #expect(await transport.uploads.isEmpty)
        } else {
          // Nothing new since: sharing resumes, and so does what stays private.
          try #require(restarted.liveMembership == member)
          try await appendUndoAndEdit(
            to: journal, original: original, remove: remove, by: member.join)
          let fresh = CareEvent(kind: .diaper(.wet), by: member.join)
          try await journal.append(fresh)
          _ = await live.fetch(flow: restarted)
          #expect(await transport.uploads == [fresh.id])
        }
        await live.stop()
      }
    }

    private func verifyFreshChoice(
      _ restarted: CaregiverFlow, journal: Journal, hub: InMemoryMembershipHub,
      member: CaregiverFlow.LiveMembership, transport: UploadRecorder
    ) async throws {
      let session = try SyncSession.live(
        journal: journal, transport: transport, scope: member.scope, caregiverID: member.join)
      await #expect(throws: SyncSessionError.realDataBlocked) {
        try await session.synchronize()
      }
      hub.seedInvite(code: Self.invite, expiresAt: .distantFuture, logID: member.log)
      await restarted.scan(Self.invite)
      await restarted.submit(name: "Guest")
      guard case .choice(let summary) = restarted.page else {
        Issue.record("A new join after erase must ask for a history choice")
        return
      }
      #expect(summary.count == 0)
      #expect(restarted.liveMembership == nil)
    }

    private func appendUndoAndEdit(
      to journal: Journal, original: CareEvent, remove: CareEvent, by author: UUID
    ) async throws {
      let restored = Entry.note(date: original.date, text: "Removed before sharing")
      let undo = CareEvent(
        kind: .correction(entryID: original.id, replacement: restored, observed: [remove.id]),
        by: author)
      let edit = CareEvent(
        kind: .correction(
          entryID: original.id, replacement: .note(date: original.date, text: "Still local"),
          observed: [undo.id]), by: author)
      #expect(try await journal.append(undo) == .saved)
      #expect(try await journal.append(edit, expecting: restored) == .saved)
    }

    private func phone(
      in directory: URL, hub: InMemoryMembershipHub = InMemoryMembershipHub(),
      user: UUID = UUID(), state: AccountState = .signedIn,
      deleteRemote: @escaping @MainActor () async throws -> Void = {}
    ) -> (QuickLogStore, CaregiverFlow) {
      let files = AccountJournalFiles(directory: directory)
      let journal = Journal(url: directory.appending(path: "CareJournal/events.jsonl"))
      let store = QuickLogStore(
        source: .local(journal), widgetPublisher: .discarding, accountFiles: files)
      weak var sharing: CaregiverFlow?
      let account = SessionAccountService(
        state: state, authenticate: {}, logout: {}, deleteRemote: deleteRemote,
        cleanup: { try await store.cleanUpAccount(eraseThisIPhone: $0) },
        storeURLs: files.storeURLs, drainWrites: { await sharing?.drainForErase() })
      let flow = CaregiverFlow(
        account: account,
        client: hub.endpoint(userID: user, practice: !SyncPolicy.realDataEnabled),
        directory: directory, project: "test", realJournal: journal, recoveryKey: { id, _, _ in id }
      )
      store.sharing = flow
      sharing = flow
      return (store, flow)
    }

    private static let invite = String(repeating: "A", count: 32)

    private func beginJoin(
      _ flow: CaregiverFlow, hub: InMemoryMembershipHub, practice: Bool, lines: [String] = []
    ) async -> UUID {
      let log = UUID()
      hub.seed(logID: log, practice: practice, ownerID: UUID(), lines: lines)
      hub.seedInvite(code: Self.invite, expiresAt: .distantFuture, logID: log)
      await flow.refresh()
      await flow.scan(Self.invite)
      await flow.submit(name: "Guest")
      return log
    }
  }

  extension SharingDataBoundaryTests {
    /// One iPhone, two accounts. The first answer never covers what the second one left here.
    @Test(arguments: [JoinChoice.add, .archive])
    func anotherAccountsEntriesWaitForANewAnswer(_ answer: JoinChoice) async throws {
      let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let hub = InMemoryMembershipHub()
      let user = UUID()
      let (_, flow) = phone(in: directory, hub: hub, user: user)
      _ = await beginJoin(flow, hub: hub, practice: false)
      await flow.choose(.add)
      let member = try #require(flow.liveMembership)
      try await flow.account.signOut()

      let (_, guest) = phone(in: directory, hub: hub)
      let theirs = CareEvent(kind: .note("Sample note"), by: UUID())
      let line = try #require(String(data: JSONEncoder().encode(theirs), encoding: .utf8))
      _ = await beginJoin(guest, hub: hub, practice: false, lines: [line])
      await guest.choose(.archive)
      #expect(guest.liveMembership != nil)
      try await guest.account.signOut()

      let (store, back) = phone(in: directory, hub: hub, user: user, state: .signedOut)
      await back.signIn()
      // A push can wake the app before anyone sees the question.
      let (_, woken) = phone(in: directory, hub: hub, user: user)
      let transport = UploadRecorder()
      for flow in [back, woken] {
        let live = PracticeLiveSync(makeTransport: { _, _ in transport })
        try await flow.restoreForPush()
        #expect(flow.liveMembership == nil)
        #expect(await live.fetch(flow: flow) == .noData)
        await live.stop()
      }
      #expect(await transport.uploads.isEmpty)
      guard case .choice(let summary) = back.page else {
        Issue.record("Entries from another account need a new answer")
        return
      }
      #expect(summary.count == 1)

      await back.choose(answer)
      #expect(back.liveMembership == member)
      let live = PracticeLiveSync(makeTransport: { _, _ in transport })
      live.store = store
      _ = await live.fetch(flow: back)
      #expect(await transport.uploads == (answer == .add ? [theirs.id] : []))
      #expect(try await store.journal.load().map(\.id) == (answer == .add ? [theirs.id] : []))
      await live.stop()
    }
  }

  private actor UploadRecorder: PracticeListeningTransport {
    private(set) var uploads: [UUID] = []

    func upload(_ lines: [String], scope: SyncScope) throws -> SyncUploadReceipt {
      uploads += try lines.map { try JSONDecoder().decode(CareEvent.self, from: Data($0.utf8)).id }
      return SyncUploadReceipt(scope: scope, storedLines: lines, serverTime: nil)
    }

    func membership(logID: UUID) -> MembershipStatus { .active }
    func leave(logID: UUID, joinID: UUID) {}
    func removeMember(logID: UUID, userID: UUID, joinID: UUID) {}
    func deleteLog(logID: UUID) {}
    func putSummary(_ summary: SyncSummary, scope: SyncScope) {}
    func birthDetails(scope: SyncScope) -> BirthDetailsRow { BirthDetailsRow() }
    func putBirthDetails(
      _ waiting: WaitingBirthDetails, scope: SyncScope
    ) -> BirthDetailsRow { BirthDetailsRow() }

    func read(scope: SyncScope, after: SyncCursor?) -> SyncPage {
      SyncPage(scope: scope, rows: [])
    }

    func listen(
      onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
      onInsert: @escaping @Sendable (SyncScope) async throws -> Void
    ) {}
  }
#endif
