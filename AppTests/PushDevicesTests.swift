import Foundation
import Testing

@MainActor
struct PushDevicesTests {
  @Test func timerRotationSharesDeviceBindingAndRejectsIneligibleSession() async throws {
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let session = UUID()
    var binding: PushDevices.Binding?
    var rows: [PushDevices.Binding] = []
    var tokens: [String] = []
    var sessions: [UUID?] = []
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 },
      connect: { _ in
        .init(
          register: { _, _ in Issue.record("Used notification registration for a timer") },
          remove: { _ in },
          registerTimer: { row, hex, sessionID in
            rows.append(row)
            tokens.append(hex)
            sessions.append(sessionID)
          })
      })
    try await devices.update(
      member: member, token: Data([1]), eligible: { member }, kind: .pushToStart)
    try await devices.update(
      member: member, token: Data([2]), eligible: { nil }, kind: .activity(UUID()))
    try await devices.update(
      member: member, token: Data([3]), eligible: { member }, kind: .activity(session))
    try await devices.update(
      member: member, token: Data([4]), eligible: { member }, kind: .activity(session))
    #expect(tokens == ["01", "03", "04"])
    #expect(sessions == [nil, session, session])
    #expect(rows.count == 3 && rows.allSatisfy { $0 == binding })
  }

  @Test func logoutDrainsRegistrationAndRejectsLateToken() async throws {
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    var active: PushDevices.Member? = member
    var binding: PushDevices.Binding?
    var calls: [String] = []
    let (started, didStart) = AsyncStream<Void>.makeStream()
    let (release, canFinish) = AsyncStream<Void>.makeStream()
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 },
      connect: { user in
        #expect(user == member.user)
        return PushDevices.Connection(
          register: { row, token in
            #expect(row == binding)
            #expect(token == "000aff")
            didStart.yield(())
            for await _ in release {}
            calls.append("register")
          },
          remove: { row in
            #expect(row == binding)
            calls.append("delete")
          })
      })
    let register = Task {
      try await devices.update(member: member, token: Data([0, 10, 255]), eligible: { active })
    }
    var iterator = started.makeAsyncIterator()
    _ = await iterator.next()
    active = nil
    let cleanup = Task {
      try await devices.update(member: nil, token: nil, eligible: { active })
    }
    canFinish.finish()
    try await register.value
    try await cleanup.value
    try await devices.update(member: member, token: Data([255]), eligible: { active })
    #expect(calls == ["register", "delete"])
    #expect(binding == nil)
  }

  @Test func failedRemovalKeepsBindingAndBlocksNextAccountRegistration() async throws {
    let old = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let new = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let previous = PushDevices.Binding(device: UUID(), member: old)
    var binding: PushDevices.Binding? = previous
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 },
      connect: { user in
        #expect(user == old.user)
        return PushDevices.Connection(
          register: { _, _ in Issue.record("Registered before previous binding was removed") },
          remove: { _ in throw MembershipError.unavailable })
      })
    await #expect(throws: MembershipError.self) {
      try await devices.update(member: new, token: Data([1]), eligible: { new })
    }
    #expect(binding == previous)
  }
}
