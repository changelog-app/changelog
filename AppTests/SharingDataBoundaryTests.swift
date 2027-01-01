import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct SharingDataBoundaryTests {
    @Test func bulkWritesAreRefusedWhileSharing() async throws {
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
      try #require(store.phase == .ready)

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
      #expect(store.phase == .ready)
      #expect(flow.liveMembership == member)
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

    @Test(arguments: Exit.allCases)
    func accountExitRemovesScopedCheckpoint(exit: Exit) async throws {
      let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let owner = EncryptedAppPhone(PretendLogServer())
      let wire = SharingWire(owner.server)
      var deletions = 0
      let (store, flow) = phone(in: directory, wire: wire) { deletions += 1 }
      let sharing = store.journal
      let beforeJoin = CareEvent(kind: .note("Archive on this phone"))
      try await sharing.append(beforeJoin)
      try await join(flow, owner)
      await flow.choose(.archive)
      let member = try #require(flow.liveMembership)
      try #require(member.log == owner.member?.log)
      let receipt = try await sharing.joinAnswer(joinID: member.join, scope: member.scope)
      try #require(receipt?.completed == true)
      let transport = wire.transport(member.scope, check: try #require(flow.record).keyCheck)
      try await SyncSession.live(
        journal: sharing, transport: transport, scope: member.scope, caregiverID: member.join
      ).synchronize()
      let archived = try await sharing.archivedEvents(logID: member.join)
      try #require(archived.map(\.id) == [beforeJoin.id])

      let retained = CareEvent(kind: .note("Keep unless erased"))
      try await store.journal.append(retained)
      await store.refresh()
      try #require(store.entries.map(\.id) == [retained.id])
      let checkpoint = directory.appending(
        path: "CareJournal/live-log-\(member.user.uuidString)-\(member.log.uuidString).json")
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
      let remainingReceipt = try await sharing.joinAnswer(
        joinID: member.join, scope: member.scope)
      // Signing out ends this stretch of sharing, and its answer with it.
      #expect(remainingReceipt == nil)
    }

    private func phone(
      in directory: URL, wire: SharingWire = SharingWire(), state: AccountState = .signedIn,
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
        client: wire.client,
        directory: directory, project: "test", realJournal: journal, recoveryKey: { id, _, _ in id }
      )
      store.sharing = flow
      sharing = flow
      return (store, flow)
    }

    private func join(_ flow: CaregiverFlow, _ owner: EncryptedAppPhone) async throws {
      await owner.create()
      await flow.refresh()
      await flow.scan(try await owner.inviteCode())
      await flow.submit(name: "Guest")
    }
  }
#endif
