import Foundation
import Testing

@MainActor
struct PushDevicesTests {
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
