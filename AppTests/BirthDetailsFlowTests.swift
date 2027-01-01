#if DEBUG
  import Core
  import Foundation
  import Testing

  /// A birth date or sex saved here goes to a log only after a yes to exactly these values.
  @MainActor
  struct BirthDetailsFlowTests {
    let server = PretendLogServer()
    private let date = BirthDetailValues(birthDate: BirthDate(text: "2025-11-06"))

    private func phone() async throws -> EncryptedAppPhone {
      let phone = EncryptedAppPhone(server)
      try await phone.journal.changeBirthDetails(.birthDate(date.birthDate))
      return phone
    }

    private func shared(_ phone: EncryptedAppPhone) async throws -> BirthDetailValues? {
      let (details, shared) = try await phone.journal.birthDetails()
      return shared ? details.values : nil
    }

    @Test(arguments: [true, false])
    func createSendsOnlyWithAYes(includes: Bool) async throws {
      let owner = try await phone()
      await owner.create()
      #expect(owner.flow.detailsQuestion?.values == date)
      #expect(owner.member == nil && server.state.logs.isEmpty)
      await owner.flow.answerDetails(including: includes)
      #expect(owner.member != nil && owner.flow.detailsQuestion == nil)
      #expect(try await shared(owner) == (includes ? date : BirthDetailValues()))
      try await owner.sync()
      let guest = EncryptedAppPhone(server)
      try await guest.join(owner)
      try await guest.sync()
      #expect(try await shared(guest) == (includes ? date : BirthDetailValues()))
      #expect(!server.carries("2025-11-06"))
    }

    @Test func cancelCreatesNothing() async throws {
      let owner = try await phone()
      await owner.create()
      owner.flow.cancelProfile()
      #expect(owner.flow.detailsQuestion == nil && owner.flow.record == nil)
      #expect(server.state.logs.isEmpty)
    }

    @Test func changedValuesAskAgain() async throws {
      let owner = try await phone()
      await owner.create()
      try await owner.journal.changeBirthDetails(.sex(.female))
      await owner.flow.answerDetails(including: true)
      #expect(owner.flow.detailsQuestion?.changed == true && server.state.logs.isEmpty)
      await owner.flow.answerDetails(including: true)
      #expect(try await shared(owner)?.sex == .female)
    }

    @Test(arguments: [JoinChoice.add, .archive])
    func joinAsksOnlyWhenAdding(_ choice: JoinChoice) async throws {
      let owner = EncryptedAppPhone(server)
      await owner.create()
      let guest = try await phone()
      try await guest.log()
      try await guest.join(owner, choice: choice)
      #expect((guest.flow.detailsQuestion != nil) == (choice == .add))
      if choice == .add { await guest.flow.answerDetails(including: false) }
      #expect(guest.member != nil)
      try await guest.sync()
      #expect(try await shared(guest) == BirthDetailValues())
    }
  }
#endif
