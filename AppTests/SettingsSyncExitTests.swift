#if DEBUG
  import Foundation
  import Testing

  extension CaregiverFlowTests {
    @Test(arguments: [true, false])
    func switchOffRequiresRoleAndConfirmedExit(owner: Bool) async throws {
      let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let hub = InMemoryMembershipHub()
      let creator = exitFlow(UUID(), directory: root, hub: hub) {}
      let partner = exitFlow(UUID(), directory: root, hub: hub) {}
      try await join(creator, partner)
      let flow = owner ? creator : partner
      let member = try #require(flow.liveMembership)
      let setup = SettingsSyncSetup()

      flow.page = .opening
      hub.checkRecovery = { throw MembershipError.unavailable }
      await setup.requestOff(flow)
      #expect(setup.pending == nil && setup.failure != nil)
      #expect(flow.liveMembership == member)

      hub.checkRecovery = {}
      await setup.requestOff(flow)
      #expect(setup.pending?.owner == owner)
      setup.resetExit()
      #expect(flow.liveMembership == member && setup.failure == nil)

      await setup.requestOff(flow)
      let request = try #require(setup.pending)
      #expect(request.member == member && request.owner == owner)
      hub.checkRecovery = {
        #expect(flow.liveMembership == member && flow.busy)
        throw MembershipError.unavailable
      }
      await setup.confirmOff(request, flow: flow)
      #expect(setup.pending == nil && setup.failure != nil)
      #expect(flow.liveMembership == member)

      hub.checkRecovery = {}
      await setup.requestOff(flow)
      #expect(setup.pending == nil && setup.failure == nil)
      #expect(flow.liveMembership == nil && flow.sharingEnded)
    }
  }
#endif
