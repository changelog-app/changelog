#if DEBUG
  import Core
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    func checkSecondDeviceRole(
      _ flow: CaregiverFlow, owner: Bool, enrollment: CaregiverFlow.Enrollment
    ) async {
      #expect(flow.isOwner == owner)
      if owner {
        await flow.confirm(.leave, enrollment: enrollment)
        #expect(flow.enrollment == enrollment && !flow.sharingEnded)
      }
    }

    @Test(arguments: [JoinChoice.add, .archive])
    func interruptedFetchResumesOnlyConfirmedChoice(_ choice: JoinChoice) async throws {
      let setup = try HistorySetup()
      defer { setup.cleanUp() }
      let guest = try await setup.join()
      let journal = guest.selectedJournal()
      let original = try await journal.load()
      let summary = try await journal.joinSummary()
      setup.client.beforeFetch = { throw MembershipError.unavailable }
      await guest.choose(choice)
      #expect(guest.message != nil && guest.liveMembership == nil)
      #expect(try await journal.load() == original)
      setup.client.beforeFetch = {}

      let resumed = setup.launch()
      await resumed.refresh()
      guard case .resuming(let saved) = resumed.page else {
        Issue.record("Missing saved choice")
        return
      }
      #expect(saved == choice && resumed.record?.summary == summary)
      await resumed.choose(choice == .add ? .archive : .add)
      #expect(resumed.liveMembership == nil)
      await resumed.choose(choice)
      let member = try #require(resumed.liveMembership)
      #expect(try await journal.load() == (choice == .add ? original : []))
      if choice == .archive {
        #expect(try await journal.archivedEvents(logID: member.join) == original)
      }
    }

    enum HistoryChange: CaseIterable {
      case beforeChoice, duringFetch, beforeContinue, beforeRelaunch, datesOnly, missingSummary
    }

    @Test(arguments: HistoryChange.allCases, [JoinChoice.add, .archive])
    func changedHistoryNeedsNewChoice(_ change: HistoryChange, _ choice: JoinChoice) async throws {
      let setup = try HistorySetup()
      defer { setup.cleanUp() }
      var guest = try await setup.join()
      let journal = guest.selectedJournal()
      let original = try await journal.joinSummary()
      let addEntry: @MainActor () async throws -> Void = {
        _ = try await journal.append(CareEvent(kind: .note("New sample")))
      }
      switch change {
      case .beforeChoice:
        try await addEntry()
        await guest.choose(choice)
      case .duringFetch:
        setup.client.beforeFetch = addEntry
        await guest.choose(choice)
      default:
        setup.client.beforeFetch = { throw MembershipError.unavailable }
        await guest.choose(choice)
        #expect(guest.record?.summary == original)
        if change == .missingSummary {
          let file = try guest.scope().file
          var saved = try #require(try file.read())
          saved.summary = nil
          try file.write(saved)
        } else if change == .datesOnly {
          let event = try #require(try await journal.load().first)
          let earlier = Entry.bottle(date: event.date.addingTimeInterval(-172_800), amount: nil)
          _ = try await journal.append(
            CareEvent(kind: .correction(entryID: event.id, replacement: earlier)))
        } else {
          try await addEntry()
        }
        setup.client.beforeFetch = {}
        if change == .beforeContinue {
          await guest.choose(choice)
        } else {
          guest = setup.launch()
          await guest.refresh()
        }
      }
      let latest = try await journal.joinSummary()
      let unchangedCount = change == .datesOnly || change == .missingSummary
      #expect(latest.count == original.count + (unchangedCount ? 0 : 1))
      if change == .datesOnly { #expect(latest.firstDay != original.firstDay) }
      try expectFreshChoice(guest, latest)
      #expect(try await journal.archivedLogIDs().isEmpty)
      setup.client.beforeFetch = {}
      await guest.choose(choice == .add ? .archive : .add)
      #expect(guest.liveMembership != nil)
    }

    private func expectFreshChoice(_ guest: CaregiverFlow, _ latest: JoinSummary) throws {
      guard case .choice(let shown) = guest.page else {
        Issue.record("Missing fresh history choice")
        return
      }
      #expect(shown == latest && guest.liveMembership == nil)
      let saved = try #require(try guest.scope().file.read())
      #expect(saved.choice == nil && saved.summary == nil && !saved.completed)
    }

    @Test(arguments: [ExitPath.leave, .remove], [true, false])
    func rejoinAsksOnlyAboutNewEntries(_ path: ExitPath, _ logs: Bool) async throws {
      let setup = try HistorySetup()
      defer { setup.cleanUp() }
      let guest = try await setup.join()
      await guest.choose(.archive)
      let first = try #require(guest.liveMembership)
      if path == .leave {
        await guest.confirm(.leave, enrollment: first.enrollment)
      } else {
        try await setup.owner.removeMember(logID: first.log, userID: first.user, joinID: first.join)
        await guest.checkMembership()
      }
      #expect(guest.sharingEnded)
      let journal = guest.selectedJournal()
      if logs { try await journal.append(CareEvent(kind: .bottle(amount: nil))) }
      try await setup.scan(guest)
      if logs {
        try expectFreshChoice(guest, try await journal.joinSummary())
        await guest.choose(.add)
      }
      let second = try #require(guest.liveMembership)
      #expect(second.join != first.join && second.log == first.log)
      #expect(try await journal.archivedLogIDs() == [first.join])
    }

    @Test(arguments: [true, false])
    func replacedEnrollmentEndsLocallyUntilFreshScan(relaunch: Bool) async throws {
      let setup = try HistorySetup()
      defer { setup.cleanUp() }
      var guest = try await setup.join()
      await guest.choose(.archive)
      let first = try #require(guest.liveMembership)
      let journal = guest.selectedJournal()
      _ = try await journal.append(CareEvent(kind: .note("Keep this sample")))
      let original = try await journal.load()
      try await setup.client.base.leave(logID: first.log, joinID: first.join)
      let invite = try await setup.owner.createInvite(logID: first.log)
      let otherDevice = UUID()
      _ = try await setup.client.acceptInvite(
        code: invite.code, displayName: "Guest", caregiverID: otherDevice)
      let replacement = try #require(try await setup.client.recoverLog(caregiverID: otherDevice))
      #expect(replacement.joinID != first.join)
      if relaunch {
        guest = setup.launch()
        await guest.refresh()
      } else {
        await guest.checkMembership()
      }
      guard case .ended = guest.page else {
        Issue.record("Replaced enrollment must end locally")
        return
      }
      #expect(guest.record == nil && guest.liveMembership == nil && guest.roster == nil)
      #expect(try guest.scope().file.read() == nil)
      #expect(!setup.client.calledLeave)
      #expect(try await setup.client.recoverLog(caregiverID: otherDevice) == replacement)
      #expect(try await journal.load() == original)
      #expect(try await journal.archivedLogIDs() == [first.join])
      _ = try await journal.append(CareEvent(kind: .note("Logged after sharing ended")))
      try await setup.scan(guest)
      try expectFreshChoice(guest, try await journal.joinSummary())
      await guest.choose(.add)
      #expect(guest.liveMembership?.join == replacement.joinID)
    }

    @Test(arguments: [JoinChoice.add, .archive], [JoinChoice.add, .archive])
    func nextLogUnderTheSameCaregiverIDAsksAgain(
      _ first: JoinChoice, _ second: JoinChoice
    ) async throws {
      let setup = try HistorySetup(joinID: UUID())
      defer { setup.cleanUp() }
      let guest = try await setup.join()
      await guest.choose(first)
      let one = try #require(guest.liveMembership)
      await guest.confirm(.leave, enrollment: one.enrollment)
      #expect(guest.sharingEnded)
      let journal = guest.selectedJournal()
      try await journal.append(CareEvent(kind: .diaper(.wet)))

      setup.startNextLog()
      try await setup.scan(guest)
      try expectFreshChoice(guest, try await journal.joinSummary())
      let relaunched = setup.launch()
      await relaunched.refresh()
      try expectFreshChoice(relaunched, try await journal.joinSummary())
      await relaunched.choose(second)
      let two = try #require(relaunched.liveMembership)
      #expect(two.join == one.join && two.log == setup.log && two.log != one.log)
      #expect(try await journal.load().isEmpty == (second == .archive))
      let archives = [first, second].filter { $0 == .archive }.count
      #expect(try await journal.archivedLogIDs().count == archives)
    }

    @Test(arguments: [false, true])
    func missingNonceWithoutProofOfReplacementKeepsRetry(rosterFails: Bool) async throws {
      let setup = try HistorySetup()
      defer { setup.cleanUp() }
      let guest = try await setup.join()
      let saved = try #require(guest.record)
      setup.client.failRoster = rosterFails
      let relaunched = setup.launch(recoveryOverride: UUID())
      await relaunched.refresh()
      let live = PracticeLiveSync { _, _ in nil }
      #expect(relaunched.sharingStatus(live: live).retry == .membership)
      #expect(!relaunched.sharingEnded)
      #expect(try relaunched.scope().file.read() == saved)
    }
  }

  @MainActor
  private final class HistorySetup {
    let directory: URL
    private(set) var log = UUID()
    let client: HistoryClient
    let owner: any MembershipClient
    private let hub: InMemoryMembershipHub
    private let ownerID = UUID()

    /// - Parameter joinID: The caregiver ID everyone keeps in every log.
    init(joinID: UUID? = nil) throws {
      directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      hub = InMemoryMembershipHub(makeJoinID: { joinID ?? UUID() })
      hub.seed(logID: log, ownerID: ownerID)
      owner = hub.endpoint(userID: ownerID)
      client = HistoryClient(hub.endpoint(userID: UUID()))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    func startNextLog() {
      log = UUID()
      hub.seed(logID: log, ownerID: ownerID)
    }

    func launch(recoveryOverride: UUID? = nil) -> CaregiverFlow {
      CaregiverFlow(
        account: SessionAccountService(
          state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in }),
        client: client, directory: directory, project: "test",
        realJournal: Journal(url: directory.appending(path: "private/events.jsonl")),
        recoveryKey: { marker, _, _ in recoveryOverride ?? marker })
    }

    func join() async throws -> CaregiverFlow {
      let guest = launch()
      try await guest.selectedJournal().append(CareEvent(kind: .bottle(amount: nil)))
      await guest.refresh()
      try await scan(guest)
      return guest
    }

    func scan(_ guest: CaregiverFlow) async throws {
      let invite = try await owner.createInvite(logID: log)
      await guest.scan(invite.code)
      await guest.submit(name: "Guest")
    }
  }

  @MainActor
  final class HistoryClient: MembershipClient {
    var base: any MembershipClient
    var beforeFetch: @MainActor () async throws -> Void = {}
    var afterCreate: @MainActor () async throws -> Void = {}
    var failRoster = false
    var failDetails = false
    var calledLeave = false
    var beforeExit: () throws -> Void = {}
    var afterExit: @MainActor () async throws -> Void = {}
    var userID: UUID? { base.userID }

    init(_ base: any MembershipClient) { self.base = base }

    func pinned(to userID: UUID) throws -> any MembershipClient {
      _ = try base.pinned(to: userID)
      return self
    }

    func birthDetails(logID: UUID) async throws -> BirthDetailsRow {
      if failDetails { throw MembershipError.unavailable }
      return try await base.birthDetails(logID: logID)
    }

    func fetchLines(logID: UUID) async throws -> [String] {
      try await beforeFetch()
      return try await base.fetchLines(logID: logID)
    }

    func roster(logID: UUID) async throws -> [RosterEntry] {
      if failRoster { throw MembershipError.unavailable }
      return try await base.roster(logID: logID)
    }

    func membership(logID: UUID) async throws -> MembershipStatus {
      try await base.membership(logID: logID)
    }

    func recoverLog(caregiverID: UUID) async throws -> RecoveredMembership? {
      try await base.recoverLog(caregiverID: caregiverID)
    }

    func inviteMemberName(code: String) async throws -> String? {
      try await base.inviteMemberName(code: code)
    }

    func acceptInvite(code: String, displayName: String, caregiverID: UUID) async throws -> UUID {
      try await base.acceptInvite(code: code, displayName: displayName, caregiverID: caregiverID)
    }

    func leave(logID: UUID, joinID: UUID) async throws {
      calledLeave = true
      try beforeExit()
      try await base.leave(logID: logID, joinID: joinID)
      try await afterExit()
    }

    func accountLogs() async throws -> AccountLogs { try await base.accountLogs() }

    func returnToLog(logID: UUID, caregiverID: UUID) async throws -> UUID {
      try await base.returnToLog(logID: logID, caregiverID: caregiverID)
    }

    func membersOnSeveralDevices(logID: UUID) async throws -> Set<UUID> {
      try await base.membersOnSeveralDevices(logID: logID)
    }

    func createLog(displayName: String, caregiverID: UUID) async throws -> UUID {
      let id = try await base.createLog(displayName: displayName, caregiverID: caregiverID)
      try await afterCreate()
      return id
    }

    func createInvite(logID: UUID) async throws -> MembershipInvite {
      try await base.createInvite(logID: logID)
    }

    func removeMember(logID: UUID, userID: UUID, joinID: UUID) async throws {
      try beforeExit()
      try await base.removeMember(logID: logID, userID: userID, joinID: joinID)
      try await afterExit()
    }

    func endSharing(logID: UUID) async throws {
      try beforeExit()
      try await base.endSharing(logID: logID)
      try await afterExit()
    }

    func leftoverLogs() async throws -> [LeftoverLog] {
      try await base.leftoverLogs()
    }

    func deleteLeftoverLog(logID: UUID) throws { throw MembershipError.forbidden }
    func deleteLog(logID: UUID) throws {
      Issue.record("An exit must not delete the log")
      throw MembershipError.forbidden
    }
  }
#endif
