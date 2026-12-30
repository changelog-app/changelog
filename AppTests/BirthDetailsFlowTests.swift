#if DEBUG
  import Core
  import Foundation
  import Testing

  /// A birth date or sex saved here reaches a shared log only after a yes to exactly what the question showed.
  @MainActor
  struct BirthDetailsFlowTests {
    private let birth = BirthDate(text: "2026-08-06")!
    private var both: BirthDetailValues { BirthDetailValues(birthDate: birth, sex: .female) }

    private func real(_ body: @MainActor (Setup) async throws -> Void) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        let setup = try Setup()
        defer { setup.cleanUp() }
        try await setup.real.changeBirthDetails(.birthDate(birth))
        try await setup.real.changeBirthDetails(.sex(.female))
        try await body(setup)
      }
    }

    private func logDetails(_ flow: CaregiverFlow) async throws -> BirthDetailValues? {
      let (details, shared) = try await flow.selectedJournal().birthDetails()
      return shared ? details.values : nil
    }

    // MARK: Create

    @Test(arguments: [true, false])
    func createSendsOnlyWithAYes(includes: Bool) async throws {
      try await real { setup in
        let flow = setup.launch()
        flow.startCreate()
        await flow.submit(name: "Robin")
        let question = try #require(flow.detailsQuestion)
        #expect(question.values == both && question.log.isEmpty)
        #expect(flow.liveMembership == nil)
        #expect(try await setup.client.leftoverLogs().isEmpty, "Created before the answer")
        await flow.answerDetails(including: includes)
        #expect(flow.liveMembership != nil && flow.detailsQuestion == nil)
        #expect(try await logDetails(flow) == (includes ? both : BirthDetailValues()))
        #expect(try await flow.selectedJournal().ownBirthDetails().values == both)
      }
    }

    @Test func cancelCreatesNothing() async throws {
      try await real { setup in
        let flow = setup.launch()
        flow.startCreate()
        await flow.submit(name: "Robin")
        flow.cancelProfile()
        #expect(flow.detailsQuestion == nil && flow.record == nil)
        let logs = try await setup.client.leftoverLogs()
        #expect(logs.isEmpty)
        #expect(try await logDetails(flow) == nil)
      }
    }

    @Test func changedValuesAskAgain() async throws {
      try await real { setup in
        let flow = setup.launch()
        flow.startCreate()
        await flow.submit(name: "Robin")
        try await setup.real.changeBirthDetails(.sex(.male))
        await flow.answerDetails(including: true)
        let again = try #require(flow.detailsQuestion)
        #expect(again.changed && again.values.sex == .male)
        #expect(try await setup.client.leftoverLogs().isEmpty)
        await flow.answerDetails(including: true)
        #expect(try await logDetails(flow)?.sex == .male)
      }
    }

    @Test func withoutDetailsNothingIsAsked() async throws {
      try await real { setup in
        try await setup.real.changeBirthDetails(.birthDate(nil))
        try await setup.real.changeBirthDetails(.sex(nil))
        let flow = setup.launch()
        flow.startCreate()
        await flow.submit(name: "Robin")
        #expect(flow.detailsQuestion == nil && flow.liveMembership != nil)
      }
    }

    // MARK: Add

    @Test(arguments: [true, false])
    func addSendsOnlyWithAYes(includes: Bool) async throws {
      try await real { setup in
        let flow = try await setup.join()
        await flow.choose(.add)
        #expect(flow.detailsQuestion?.values == both && flow.liveMembership == nil)
        await flow.answerDetails(including: includes)
        #expect(flow.liveMembership != nil && flow.detailsQuestion == nil)
        #expect(try await logDetails(flow) == (includes ? both : BirthDetailValues()))
      }
    }

    @Test func archiveNeverSends() async throws {
      try await real { setup in
        let flow = try await setup.join()
        await flow.choose(.archive)
        #expect(flow.detailsQuestion == nil && flow.liveMembership != nil)
        #expect(try await logDetails(flow) == BirthDetailValues())
      }
    }

    /// The log had details before the question, or got them while it showed.
    @Test(arguments: [true, false])
    func logKeepsItsOwnDetails(meanwhile: Bool) async throws {
      try await real { setup in
        if !meanwhile { setup.seedDetails(BirthDetailValues(sex: .male)) }
        let flow = try await setup.join()
        await flow.choose(.add)
        #expect(flow.detailsQuestion?.log.isEmpty == meanwhile)
        if meanwhile { setup.seedDetails(BirthDetailValues(sex: .male)) }
        await flow.answerDetails(including: true)
        let question = try #require(flow.detailsQuestion)
        #expect(question.changed && question.log.sex == .male)
        #expect(flow.liveMembership == nil)
        await flow.answerDetails(including: false)
        #expect(flow.liveMembership != nil)
        #expect(try await logDetails(flow) == BirthDetailValues(), "Shows what the log answers")
      }
    }

    @Test func restartKeepsAnAnswerAndRepeatsAnOpenQuestion() async throws {
      try await real { setup in
        let first = try await setup.join()
        await first.choose(.add)
        #expect(first.detailsQuestion != nil)

        let second = setup.launch()
        await second.refresh()
        #expect(second.detailsQuestion == nil)
        await second.choose(.add)
        #expect(second.detailsQuestion != nil)
        setup.client.beforeFetch = { throw MembershipError.unavailable }
        await second.answerDetails(including: true)
        #expect(second.liveMembership == nil)
        setup.client.beforeFetch = {}

        let third = setup.launch()
        await third.refresh()
        await third.choose(.add)
        #expect(third.detailsQuestion == nil && third.liveMembership != nil)
        #expect(try await logDetails(third) == both)
      }
    }
  }

  @MainActor
  private final class Setup {
    let directory: URL
    let real: Journal
    let client: HistoryClient
    private let hub = InMemoryMembershipHub()
    private let log = UUID()
    private let owner: any MembershipClient

    init() throws {
      directory = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appending(path: UUID().uuidString)
      real = Journal(url: directory.appending(path: "private/events.jsonl"))
      let ownerID = UUID()
      hub.seed(logID: log, practice: false, ownerID: ownerID)
      owner = hub.endpoint(userID: ownerID, practice: false)
      client = HistoryClient(hub.endpoint(userID: UUID(), practice: false))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    func seedDetails(_ values: BirthDetailValues) {
      let stamp = CareEvent.HLC(wall: 1, counter: 0)
      let details = BirthDetails(
        birthDate: values.birthDate.map { BirthDetail(value: $0, stamp: stamp) },
        sex: values.sex.map { BirthDetail(value: $0, stamp: stamp) })
      hub.seedDetails(BirthDetailsRow(details: details, revision: 1), logID: log)
    }

    func launch() -> CaregiverFlow {
      CaregiverFlow(
        account: SessionAccountService(
          state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in }),
        client: client, directory: directory, project: "test", realJournal: real,
        recoveryKey: { marker, _, _ in marker })
    }

    func join() async throws -> CaregiverFlow {
      let flow = launch()
      try await real.append(CareEvent(kind: .bottle(amount: nil)))
      await flow.refresh()
      let invite = try await owner.createInvite(logID: log)
      await flow.scan(invite.code)
      await flow.submit(name: "Guest")
      return flow
    }
  }
#endif
