#if DEBUG
  import Core
  import Foundation
  import Testing

  @MainActor @Suite
  struct CaregiverFlowReturnTests {
    @Test func emptyPhoneLoadsInOneTap() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      await phone.refresh()
      let log = try #require(phone.offeredLogs.first)
      #expect(phone.offeredLogs == [log] && log.others == ["Robin"])
      #expect(phone.liveMembership == nil && phone.sharingPhase == .notEnrolled)
      #expect(try await setup.journal(phone).load().isEmpty)

      await phone.useLog(log)
      guard case .joined = phone.page else {
        Issue.record("Not joined")
        return
      }
      #expect(phone.liveMembership?.log == setup.log && phone.logReturn.phase == nil)
      #expect(phone.liveMembership?.join == log.joinID)
      #expect(phone.logReturn.event?.message == "Your shared log is ready")
      #expect(phone.pendingReturn == nil && phone.offeredLogs.isEmpty)
      #expect(try await setup.journal(phone).load().map(\.id) == [setup.shared.id])

      let relaunched = setup.launch()
      await relaunched.refresh()
      #expect(relaunched.liveMembership == phone.liveMembership && relaunched.record != nil)
    }

    @Test(arguments: [JoinChoice.add, .archive])
    func asksOnlyAboutMissingEntries(_ choice: JoinChoice) async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      let journal = try setup.journal(phone)
      let own = CareEvent(date: .init(timeIntervalSince1970: 1_767_500_000), kind: .diaper(.wet))
      try await journal.merge([setup.line])
      try await journal.append(own)
      await phone.refresh()
      await phone.useLog(try #require(phone.offeredLogs.first))
      guard case .choice(let summary) = phone.page else {
        Issue.record("Missing question")
        return
      }
      #expect(summary.count == 1 && phone.asksHistory && phone.message == nil)
      #expect(phone.liveMembership == nil && phone.sharingPhase == .redeemedUnresolved)
      await phone.refresh()
      #expect(phone.asksHistory)

      await phone.choose(choice)
      #expect(phone.liveMembership != nil && phone.pendingReturn == nil)
      let kept = try await journal.load().map(\.id)
      #expect(Set(kept) == (choice == .add ? [own.id, setup.shared.id] : [setup.shared.id]))
    }

    @Test func entrySavedWhileLoadingIsAskedAbout() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      let journal = try setup.journal(phone)
      setup.client.beforeFetch = {
        try await journal.append(CareEvent(kind: .note("New sample")))
      }
      await phone.refresh()
      await phone.useLog(try #require(phone.offeredLogs.first))
      #expect(phone.asksHistory && phone.liveMembership == nil)

      setup.client.beforeFetch = {}
      try await journal.append(CareEvent(kind: .note("Second sample")))
      await phone.choose(.add)
      #expect(phone.asksHistory && phone.message == CaregiverFlow.changedEntriesMessage)
      await phone.choose(.add)
      #expect(phone.liveMembership != nil)
      #expect(try await journal.load().count == 3)
    }

    enum Stop: CaseIterable { case beforeCall, lostReply, fetch, afterChoice }

    @Test(arguments: Stop.allCases) func stopKeepsEntriesAndResumes(_ stop: Stop) async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      let journal = try setup.journal(phone)
      let offline: @MainActor () throws -> Void = { throw URLError(.notConnectedToInternet) }
      if stop == .afterChoice { try await journal.append(CareEvent(kind: .diaper(.wet))) }
      let before = try await journal.load()
      await phone.refresh()
      let log = try #require(phone.offeredLogs.first)
      switch stop {
      case .beforeCall: setup.hub.beforeReturn = offline
      case .lostReply: setup.hub.didReturn = offline
      case .fetch: setup.client.beforeFetch = offline
      case .afterChoice: break
      }
      await phone.useLog(log)
      if stop == .afterChoice {
        setup.client.beforeFetch = offline
        await phone.choose(.add)
      }
      #expect(phone.logReturn.phase == .paused && phone.membershipFailure == nil)
      #expect(phone.logReturn.event?.message == "Loading paused")
      #expect(phone.liveMembership == nil && phone.record == nil)
      #expect(phone.logReturn.accepted == (stop == .fetch || stop == .afterChoice))
      #expect(try await journal.load() == before)
      let spoken = phone.logReturn.event
      if phone.logReturn.accepted {
        await phone.retryReturn()
        #expect(phone.logReturn.phase == .paused && phone.logReturn.event == spoken)
      }

      setup.hub.beforeReturn = {}
      setup.hub.didReturn = {}
      setup.client.beforeFetch = {}
      let next = setup.launch()
      await next.refresh()
      if stop == .beforeCall {
        #expect(next.offeredLogs == [log] && next.pendingReturn == nil)
        await phone.continueReturn()
        #expect(phone.offeredLogs == [log] || phone.liveMembership != nil)
      } else {
        #expect(next.liveMembership?.join == log.joinID && next.pendingReturn == nil)
        #expect(try await journal.load().count == before.count + 1)
      }
    }

    @Test func continueRetriesNow() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      await phone.refresh()
      setup.hub.beforeReturn = { throw URLError(.notConnectedToInternet) }
      await phone.useLog(try #require(phone.offeredLogs.first))
      #expect(phone.logReturn.phase == .paused)
      setup.hub.beforeReturn = {}
      await phone.continueReturn()
      #expect(phone.liveMembership != nil && phone.logReturn.phase == nil)
    }

    @Test(arguments: [false, true]) func accessLostWhileLoading(_ added: Bool) async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      await phone.refresh()
      setup.client.beforeFetch = {
        try await setup.removePhone()
        if added { try await setup.addPhone() }
      }
      await phone.useLog(try #require(phone.offeredLogs.first))
      #expect(phone.liveMembership == nil && phone.record == nil && phone.pendingReturn == nil)
      #expect(phone.logReturn.phase == nil && phone.lostLog == !added)
      #expect(phone.offeredLogs.count == (added ? 1 : 0))
      #expect(try await setup.journal(phone).load().isEmpty)
      if !added { #expect(phone.logReturn.event?.message == CaregiverFlow.lostLogMessage) }
    }

    @Test func removedWhileAskingDropsTheQuestion() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      try await setup.journal(phone).append(CareEvent(kind: .diaper(.wet)))
      await phone.refresh()
      await phone.useLog(try #require(phone.offeredLogs.first))
      #expect(phone.asksHistory)
      try await setup.removePhone()
      await phone.checkMembership()
      #expect(!phone.asksHistory && phone.lostLog && phone.record == nil)
      #expect(try await setup.journal(phone).load().count == 1)
    }

    @Test func leavingFromTheQuestionEndsSharing() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      try await setup.journal(phone).append(CareEvent(kind: .diaper(.wet)))
      await phone.refresh()
      await phone.useLog(try #require(phone.offeredLogs.first))
      setup.client.beforeExit = { throw URLError(.notConnectedToInternet) }
      await phone.confirm(.leave, enrollment: try #require(phone.enrollment))
      #expect(phone.asksHistory && phone.message == "Sharing is still on. Try again.")
      setup.client.beforeExit = {}
      await phone.confirm(.leave, enrollment: try #require(phone.enrollment))
      #expect(phone.sharingEnded && phone.pendingReturn == nil && phone.record == nil)
      #expect(try await setup.journal(phone).load().count == 1)
    }

    @Test func signingOutWhileLoadingForgetsTheReturn() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      await phone.refresh()
      setup.client.beforeFetch = {
        #expect(phone.logReturn.phase == .loading)
        phone.disconnectingUser = phone.currentUser
        Task { await phone.cancelReturn() }
        try await Task.sleep(for: .seconds(30))
      }
      await phone.useLog(try #require(phone.offeredLogs.first))
      while phone.busy { await Task.yield() }
      #expect(phone.logReturn.phase == nil && phone.logReturn.found == nil)
      #expect(phone.pendingReturn == nil && phone.liveMembership == nil)
      #expect(try await setup.journal(phone).load().isEmpty)
    }

    @Test func anotherAccountWhileLoadingGetsNothing() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      await phone.refresh()
      let mine = setup.client.base
      setup.client.beforeFetch = { setup.client.base = setup.hub.endpoint(userID: UUID()) }
      await phone.useLog(try #require(phone.offeredLogs.first))
      #expect(phone.logReturn.phase == nil && phone.logReturn.found == nil && phone.record == nil)
      await phone.refresh()
      #expect(phone.offeredLogs.isEmpty && !phone.lostLog && phone.pendingReturn == nil)
      #expect(try await setup.journal(phone).load().isEmpty)

      setup.client.beforeFetch = {}
      setup.client.base = mine
      let back = setup.launch()
      await back.refresh()
      #expect(back.pendingReturn == nil)
    }

    @Test func offersEveryLogAndUsesTheChosenOne() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let older = UUID()
      try await setup.addPhone(to: older, ownerName: "Sage", startedAt: .distantPast)
      let phone = setup.launch()
      await phone.refresh()
      #expect(phone.offeredLogs.map(\.id) == [setup.log, older])
      await phone.useLog(try #require(phone.offeredLogs.last))
      #expect(phone.liveMembership?.log == older)
    }

    @Test func lookupStaysQuietWithoutAnAnswerOrAnEarlierLog() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      setup.hub.checkRecovery = { throw URLError(.notConnectedToInternet) }
      await phone.refresh()
      #expect(phone.offeredLogs.isEmpty && !phone.lostLog)
      #expect(phone.message == nil && phone.membershipFailure == nil)
      setup.hub.checkRecovery = {}
      await phone.checkMembership()
      #expect(phone.offeredLogs.count == 1)

      let stranger = setup.launch(as: UUID())
      await stranger.refresh()
      #expect(stranger.logReturn.found != nil && stranger.offeredLogs.isEmpty && !stranger.lostLog)

      try await setup.removePhone()
      await phone.checkMembership()
      #expect(phone.offeredLogs.isEmpty && phone.lostLog)
    }

    @Test func changedDeviceHintKeepsTheInvite() async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let owner = setup.launch(as: UUID())
      await owner.refresh()
      owner.startCreate()
      await owner.submit(name: "Robin")
      let user = try #require(owner.currentUser)
      setup.hub.severalDevices = [user]
      await owner.makeInvite()
      let invite = try #require(owner.invite)
      await owner.checkMembership()
      #expect(owner.logReturn.severalDevices == [user] && owner.invite?.code == invite.code)
      setup.hub.severalDevices = []
      await owner.checkMembership()
      #expect(owner.logReturn.severalDevices.isEmpty && owner.invite?.code == invite.code)
    }
  }

  extension CaregiverFlowReturnTests {
    @Test(arguments: [false, true])
    func unreadablePendingReturnStartsOver(_ registered: Bool) async throws {
      let setup = try await ReturnSetup()
      defer { setup.cleanUp() }
      let phone = setup.launch()
      await phone.refresh()
      let offline: @MainActor () throws -> Void = { throw URLError(.notConnectedToInternet) }
      if registered { setup.client.beforeFetch = offline } else { setup.hub.beforeReturn = offline }
      await phone.useLog(try #require(phone.offeredLogs.first))
      let files = FileManager.default.enumerator(
        at: setup.directory, includingPropertiesForKeys: nil)
      let pending = files?.allObjects.compactMap { $0 as? URL }
        .first { $0.pathExtension == "return" }
      try Data("{".utf8).write(to: try #require(pending))

      setup.client.beforeFetch = {}
      setup.hub.beforeReturn = {}
      let next = setup.launch()
      await next.refresh()
      #expect(next.membershipFailure == nil && next.liveMembership == nil)
      if registered {
        await next.choose(.add)
      } else {
        await next.useLog(try #require(next.offeredLogs.first))
      }
      #expect(next.liveMembership?.log == setup.log)
    }
  }

  @MainActor
  private struct ReturnSetup {
    let directory: URL
    let hub = InMemoryMembershipHub()
    let log = UUID()
    let phoneID = UUID()
    let ownerID = UUID()
    let client: HistoryClient
    let line: String
    let shared = CareEvent(
      date: .init(timeIntervalSince1970: 1_767_400_000), kind: .diaper(.dirty), by: UUID())

    init() async throws {
      directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      client = HistoryClient(hub.endpoint(userID: phoneID))
      line = try #require(String(data: try JSONEncoder().encode(shared), encoding: .utf8))
      hub.seed(logID: log, ownerID: ownerID, ownerName: "Robin", lines: [line])
      try await addPhone()
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    func addPhone() async throws {
      let code = try await hub.endpoint(userID: ownerID).createInvite(logID: log).code
      _ = try await hub.endpoint(userID: phoneID).acceptInvite(
        code: code, displayName: "Guest", caregiverID: UUID())
    }

    func addPhone(to other: UUID, ownerName: String, startedAt: Date) async throws {
      let owner = UUID()
      hub.seed(logID: other, ownerID: owner, ownerName: ownerName, startedAt: startedAt)
      let code = try await hub.endpoint(userID: owner).createInvite(logID: other).code
      _ = try await hub.endpoint(userID: phoneID).acceptInvite(
        code: code, displayName: "Guest", caregiverID: UUID())
    }

    func removePhone() async throws {
      let owner = hub.endpoint(userID: ownerID)
      let member = try #require(
        try await owner.roster(logID: log).first { $0.id == phoneID }?.joinID)
      try await owner.removeMember(logID: log, userID: phoneID, joinID: member)
    }

    /// The same phone after a new start, or another account on a phone of its own.
    func launch(as other: UUID? = nil) -> CaregiverFlow {
      let folder = other.map { directory.appending(path: $0.uuidString) } ?? directory
      let client = other.map { HistoryClient(hub.endpoint(userID: $0)) } ?? client
      return CaregiverFlow(
        account: SessionAccountService(
          state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in }),
        client: client, directory: folder, project: "test",
        realJournal: Journal(url: folder.appending(path: "private/events.jsonl")),
        recoveryKey: { marker, _, _ in marker })
    }

    func journal(_ flow: CaregiverFlow) throws -> Journal { try flow.selectedJournal() }
  }
#endif
