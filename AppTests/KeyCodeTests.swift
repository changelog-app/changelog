#if DEBUG
  import Core
  import Foundation
  import Testing

  /// The code for a new iPhone, shown by any phone in the log.
  @MainActor
  struct KeyCodeTests {
    /// Log and key, no invite, and nobody is asked.
    @Test(arguments: [true, false])
    func showingTheCodeSendsNothing(owner: Bool) async throws {
      let all = try await KeylessPhone()
      let flow = (owner ? all.owner : all.partner).flow
      let calls = all.server.calls.count
      flow.showKeyCode()
      let code = try LogKeyCode(text: try #require(flow.keyCode))
      #expect(code.key.logID == all.log && code.key.bytes == all.key && code.invite == nil)
      flow.hideKeyCode()
      #expect(flow.keyCode == nil && all.server.calls.count == calls)
    }

    @Test func onlyOneCodeIsOpenAndBothAreCovered() async throws {
      let flow = try await KeylessPhone().owner.flow
      #expect(!flow.coversCode(active: false))
      await flow.makeInvite()
      #expect(flow.coversCode(active: false) && !flow.coversCode(active: true))
      flow.showKeyCode()
      #expect(flow.keyCode != nil && flow.invite == nil)
      #expect(flow.coversCode(active: false) && !flow.coversCode(active: true))
      await flow.makeInvite()
      #expect(flow.keyCode == nil && flow.invite != nil)
    }

    enum Gone: CaseIterable { case signOut, otherAccount, end, launch, leave }

    @Test(arguments: Gone.allCases)
    func codeGoesWithTheMembership(_ gone: Gone) async throws {
      let all = try await KeylessPhone()
      let phone = gone == .leave ? all.partner : all.owner
      phone.flow.showKeyCode()
      #expect(phone.flow.keyCode != nil)
      let enrollment = try #require(phone.flow.enrollment)
      switch gone {
      case .signOut:
        phone.wire.account = nil
        await phone.flow.refresh()
      case .otherAccount:
        phone.wire.account = UUID()
        await phone.flow.refresh()
      case .end: await phone.flow.confirm(.end, enrollment: enrollment)
      case .leave: await phone.flow.confirm(.leave, enrollment: enrollment)
      case .launch: phone.launch()
      }
      #expect(phone.flow.keyCode == nil)
      phone.flow.showKeyCode()
      #expect(phone.flow.keyCode == nil)
    }

    @Test func noKeyNoCode() async throws {
      let all = try await KeylessPhone()
      all.partner.phone.lock()
      all.partner.flow.showKeyCode()
      #expect(all.partner.flow.keyCode == nil)
      #expect(all.partner.flow.message?.contains("right now") == true)
      all.partner.phone.lock(false)
      all.loseKey(on: all.partner)
      all.partner.flow.showKeyCode()
      #expect(all.partner.flow.keyCode == nil)
      #expect(all.partner.flow.message == CaregiverFlow.lostKeyMessage)
    }

    /// Someone who isn't in the log keeps nothing of it.
    @Test func strangersAreRefused() async throws {
      let all = try await KeylessPhone()
      let stranger = EncryptedAppPhone(all.server)
      let members = all.server.state.logs[all.log]?.members.map(\.user)
      await stranger.scan(try all.partnersCode())
      #expect(stranger.flow.codeRefusal == SharingTexts.codeWithoutInvite)
      #expect(stranger.phone.key(of: all.log) == nil)
      #expect(stranger.phone.key(of: all.log, in: "iCloud") == nil)
      #expect(stranger.member == nil)
      #expect(all.server.state.logs[all.log]?.members.map(\.user) == members)
    }
  }
#endif
