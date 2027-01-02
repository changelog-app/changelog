#if DEBUG
  import Core
  import Foundation
  import Testing

  /// A birth date or sex saved here goes into a log with Create or Add, without a question.
  @MainActor
  struct BirthDetailsFlowTests {
    let server = PretendLogServer()
    nonisolated private static let date = BirthDate(text: "2025-11-06")
    nonisolated private static let sets = [
      BirthDetailValues(), BirthDetailValues(birthDate: date), BirthDetailValues(sex: .female),
      BirthDetailValues(birthDate: date, sex: .female),
    ]
    private let both = Self.sets[3]

    private func phone(
      _ values: BirthDetailValues, account: UUID = UUID()
    ) async throws -> EncryptedAppPhone {
      let phone = EncryptedAppPhone(server, account: account)
      if let date = values.birthDate { try await phone.journal.changeBirthDetails(.birthDate(date)) }
      if let sex = values.sex { try await phone.journal.changeBirthDetails(.sex(sex)) }
      return phone
    }

    private func shared(_ phone: EncryptedAppPhone) async throws -> BirthDetailValues? {
      let (details, shared) = try await phone.journal.birthDetails()
      return shared ? details.values : nil
    }

    @Test(arguments: sets)
    func createSendsWhatIsSet(_ values: BirthDetailValues) async throws {
      let owner = try await phone(values)
      await owner.create()
      #expect(owner.member != nil && owner.flow.message == nil)
      #expect(try await shared(owner) == values)
      try await owner.sync()
      let guest = EncryptedAppPhone(server)
      try await guest.join(owner)
      try await guest.sync()
      #expect(try await shared(guest) == values)
      #expect(!server.carries("2025-11-06"))
    }

    @Test(arguments: sets, [JoinChoice.add, .archive])
    func addSendsThemOnlyToALogWithNeither(
      _ theirs: BirthDetailValues, choice: JoinChoice
    ) async throws {
      let owner = try await phone(theirs)
      await owner.create()
      try await owner.sync()
      let own = BirthDetailValues(birthDate: BirthDate(text: "2025-11-09"), sex: .male)
      let guest = try await phone(own)
      let entry = try await guest.log()
      try await guest.join(owner, choice: choice)
      #expect(guest.member != nil)
      for phone in [guest, owner] { try await phone.sync() }
      let expected = theirs.isEmpty && choice == .add ? own : theirs
      for phone in [guest, owner] { #expect(try await shared(phone) == expected) }
      #expect(try await owner.entries() == (choice == .add ? [entry.id] : []))
      #expect(try await guest.journal.ownBirthDetails().values == own)
    }

    /// The connection ends while the log is read, after the tap. The next try sends what is saved by
    /// then and asks nothing.
    @Test(arguments: [true, false])
    func valuesChangedMeanwhileGoAlongWithoutAQuestion(creates: Bool) async throws {
      let owner = try await phone(creates ? both : BirthDetailValues())
      if !creates { await owner.create() }
      let phone = creates ? owner : try await phone(both)
      try await phone.log()
      if !creates { await phone.scan(try await owner.inviteCode()) }
      phone.wire.before["uploads"] = { throw URLError(.notConnectedToInternet) }
      if creates { await phone.create() } else { await phone.flow.choose(.add) }
      #expect(phone.member == nil)
      let newer = BirthDetailValues(birthDate: BirthDate(text: "2025-11-09"))
      try await phone.journal.changeBirthDetails(.birthDate(newer.birthDate))
      try await phone.journal.changeBirthDetails(.sex(nil))
      phone.wire.before = [:]
      phone.launch()
      await phone.flow.refresh()
      if phone.member == nil { await phone.flow.continueReturn() }
      #expect(phone.member != nil)
      #expect(try await shared(phone) == newer)
      try await phone.sync()
      if !creates {
        try await owner.sync()
        #expect(try await shared(owner) == newer)
      }
    }

    /// Another iPhone of the same account, with no entries the log lacks: nobody tapped Add.
    @Test func returnWithoutAnAnswerSendsNothing() async throws {
      let owner = EncryptedAppPhone(server)
      await owner.create()
      try await owner.sync()
      let log = try #require(owner.member).log
      let second = try await phone(both, account: owner.phone.account)
      second.phone.keep(owner.phone.key(of: log), for: log)
      await second.flow.refresh()
      await second.flow.useLog(try #require(second.flow.offeredLogs.first))
      #expect(second.member?.log == log)
      try await second.sync()
      #expect(server.boxes(in: log).isEmpty)
      #expect(try await shared(second) == BirthDetailValues())
      #expect(try await second.journal.ownBirthDetails().values == both)
    }

    /// What can't be read may hold a birth date already. The entries are added all the same.
    @Test(arguments: [true, false])
    func nothingIsSentOverAGap(beforeJoining: Bool) async throws {
      let owner = EncryptedAppPhone(server)
      await owner.create()
      let log = try #require(owner.member).log
      let guest = try await phone(both)
      let entry = try await guest.log()
      let addGap = { [server] in _ = server.store(Data([1]) + Data(count: 2_076), in: log) }
      if beforeJoining { addGap() }
      try await guest.join(owner)
      #expect(guest.member != nil && guest.flow.message == nil)
      if !beforeJoining { addGap() }
      for phone in [guest, owner] { try await phone.sync() }
      #expect(server.boxes(in: log).count == 2)
      #expect(try await owner.entries() == [entry.id])
      #expect(try await shared(owner) == BirthDetailValues())
      #expect(try await guest.journal.ownBirthDetails().values == both)
    }

    @Test func changesWhileSharingReachBothPhones() async throws {
      let (owner, guest) = (try await phone(both), EncryptedAppPhone(server))
      await owner.create()
      try await owner.sync()
      try await guest.join(owner)
      try await guest.sync()
      let later = BirthDate(text: "2025-11-09")
      var expected = both
      let steps: [(EncryptedAppPhone, BirthDetailChange)] = [
        (guest, .birthDate(later)), (owner, .sex(.male)), (guest, .sex(nil)),
        (owner, .birthDate(nil)), (owner, .sex(.female)), (guest, .birthDate(Self.date)),
      ]
      for (author, change) in steps {
        switch change {
        case .birthDate(let date): expected.birthDate = date
        case .sex(let sex): expected.sex = sex
        }
        try await author.journal.changeBirthDetails(change)
        for phone in [author, owner, guest] { try await phone.sync() }
        for phone in [owner, guest] { #expect(try await shared(phone) == expected) }
      }
    }

    /// Open Today in the introduction, on an iPhone that shares already.
    @Test(arguments: sets)
    func introductionAddsOnlyWhatIsMissing(_ theirs: BirthDetailValues) async throws {
      let owner = try await phone(theirs)
      await owner.create()
      let store = QuickLogStore(journal: owner.journal, publisher: .discarding)
      let chosen = BirthDate(text: "2025-11-09")
      await store.addBirthDetails(BirthDetailValues(birthDate: chosen))
      let expected = BirthDetailValues(birthDate: theirs.birthDate ?? chosen, sex: theirs.sex)
      #expect(store.birth.values == expected && store.birth.shared && !store.birth.saveFailed)
      #expect(try await shared(owner) == expected)
    }
  }
#endif
