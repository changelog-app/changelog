import Core
import Foundation
import Testing

#if DEBUG
  @MainActor
  struct QuickLogUndoBoundaryTests {
    enum Boundary: CaseIterable {
      case join, leave, end, switchLog, switchAccount, erase
    }

    @Test(arguments: Boundary.allCases)
    func staleOfferAndRetryNeverWriteAfterBoundary(_ boundary: Boundary) async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let url = directory.appending(path: "CareJournal/events.jsonl")
      let journal = Journal(url: url)
      let store = QuickLogStore(
        source: .local(journal), widgetPublisher: .discarding,
        accountFiles: AccountJournalFiles(directory: directory),
        undoClock: .init(now: { .zero }, sleep: { _ in try await Task.sleep(for: .seconds(60)) }))
      let (flow, member) = makeFlow(store, directory: directory)
      if boundary != .join { flow.eligibleMembership = member }
      await store.refresh()
      let entry = try await logDiaper(store)
      try #require(await store.correct(entry.id, replacement: nil, expecting: entry.value))
      let offer = try #require(store.activeUndo)
      let bytes = try Data(contentsOf: url)
      try Data("invalid\n".utf8).write(to: url)
      try #require(await !store.undo())
      let pending = try #require(store.failures.first)
      try bytes.write(to: url)
      await store.refresh()

      var currentFlow = flow
      switch boundary {
      case .join: flow.eligibleMembership = member
      case .leave: flow.reset()
      case .end: await flow.finishEndedMembership(member)
      case .switchLog:
        flow.eligibleMembership = .init(user: member.user, log: UUID(), join: UUID())
      case .switchAccount:
        try await flow.account.signOut()
        currentFlow = makeFlow(store, directory: directory).0
        #expect(currentFlow.currentUser != member.user)
      case .erase:
        try await store.cleanUpAccount(eraseThisIPhone: true)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try await journal.append(CareEvent(kind: .diaper(.dirty)))
      }

      let currentBytes = try Data(contentsOf: url)
      #expect(store.sharing === currentFlow)
      if boundary != .erase { #expect(currentBytes == bytes) }
      #expect(store.undoEntry == nil)
      #expect(await !store.undo(offerID: offer.id))
      #expect(await !store.retry(pending.id))
      #expect(try Data(contentsOf: url) == currentBytes)
    }

    @Test(arguments: [false, true])
    func suspendedRemovalAcrossMembershipRoundTrip(landsFirst: Bool) async throws {
      try await CareShortcutsTests.withEnvironment { _, url in
        let directory = url.deletingLastPathComponent()
        let hub = InMemorySyncHub()
        let session = try SyncSession.practice(
          directory: directory, transport: hub.endpoint(phone: SyncSession.youID))
        let store = QuickLogStore(session: session)
        let (flow, member) = makeFlow(store, directory: directory)
        flow.eligibleMembership = member
        await store.refresh()
        let entry = try await logDiaper(store)
        await store.syncTask?.value
        let journalURL = directory.appending(path: "PracticeJournal/events.jsonl")
        let bytes = try Data(contentsOf: journalURL)
        let (waiting, entered) = AsyncStream<Void>.makeStream()
        let (suspended, resume) = AsyncStream<Void>.makeStream()
        store.testRemovalCommitBoundary = { afterWrite in
          guard afterWrite == landsFirst else { return }
          entered.yield()
          for await _ in suspended { break }
        }
        let deletion = Task {
          defer { entered.finish() }
          return await store.correct(entry.id, replacement: nil, expecting: entry.value)
        }
        for await _ in waiting { break }
        flow.eligibleMembership = nil
        flow.eligibleMembership = member
        resume.finish()
        #expect(await deletion.value == landsFirst)
        await store.syncTask?.value
        #expect(store.undoEntry == nil)
        #expect(store.entries.contains(entry) != landsFirst)
        #expect((try Data(contentsOf: journalURL) != bytes) == landsFirst)
        #expect(store.savedCount == (landsFirst ? 2 : 1))
        let peer = try SyncSession.practice(
          directory: directory.appending(path: "peer"),
          transport: hub.endpoint(phone: SyncSession.partnerID), caregiverID: SyncSession.partnerID)
        let partner = QuickLogStore(session: peer)
        await partner.refresh()
        #expect(partner.entries.contains(entry) != landsFirst)
      }
    }

    @Test func onlyAnEraseThatBeginsDuringTheWriteStopsARemoval() async throws {
      try await CareShortcutsTests.withEnvironment { env, url in
        let marker = url.deletingLastPathComponent().appending(path: "PhoneErase")
        let store = QuickLogStore(source: .local(env.journal), widgetPublisher: .discarding)
        await store.refresh()
        let entry = try await logDiaper(store)
        try await PhoneErase.recordDirectory.withValue(marker) {
          store.testRemovalCommitBoundary = { afterWrite in
            guard !afterWrite else { return }
            try? FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
          }
          let stopped = await !store.correct(entry.id, replacement: nil, expecting: entry.value)
          #expect(stopped && PhoneErase.blocked)
          #expect(store.entries.contains(entry) && store.phase == .ready)

          #expect(await store.correct(entry.id, replacement: nil, expecting: entry.value))
          #expect(!store.entries.contains(entry))
          #expect(await store.undo())
          #expect(store.entries.contains(entry))
          _ = try await logDiaper(store)
        }
      }
    }

    private func makeFlow(
      _ store: QuickLogStore, directory: URL
    ) -> (CaregiverFlow, CaregiverFlow.LiveMembership) {
      let user = UUID()
      let account = SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {},
        cleanup: { _ in }, stopSync: { [weak store] in store?.invalidateRemovalUndo() })
      let flow = CaregiverFlow(
        account: account, client: InMemoryMembershipHub().endpoint(userID: user),
        directory: directory, project: "test", realJournal: store.journal,
        recoveryKey: { id, _, _ in id })
      store.sharing = flow
      return (flow, .init(user: user, log: UUID(), join: UUID()))
    }

    private func logDiaper(_ store: QuickLogStore) async throws -> TimelineEntry {
      let event = CareEvent(kind: .diaper(.wet))
      try #require(await store.save(event))
      return try #require(store.entries.first { $0.id == event.id })
    }
  }
#endif
