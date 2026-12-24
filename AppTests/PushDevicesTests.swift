import Foundation
import Testing

@MainActor
extension PushDevicesTests {
  @Test func widgetTokenStagedBeforeKeyUploadsOnRegistration() async throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: container) }
    let flag = WidgetCredentials.eraseFlag(in: container)
    try Data().write(to: flag)
    try WidgetCredentials.stage(token: Data([1]), in: container)
    try FileManager.default.removeItem(at: flag)
    #expect(try WidgetCredentials.staged(in: container) == nil)

    try WidgetCredentials.stage(token: Data([10, 255]), in: container)
    let staged = try #require(try WidgetCredentials.staged(in: container))
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    var binding: PushDevices.Binding?
    var calls: [String] = []
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 },
      stagedToken: { try WidgetCredentials.staged(in: container) },
      connect: { _ in
        .init(
          register: { _, _ in calls.append("device") }, remove: { _ in },
          registerWidgetKey: { _ in calls.append("key") },
          uploadWidgetToken: { _, token in calls.append(token ?? "missing") })
      })
    try await devices.update(member: member, token: nil, eligible: { member })
    #expect(calls == ["device", "key", "0aff"])
    #expect(binding?.widgetTokenRevision == staged.revision)
  }
}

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
      timersEnabled: { true },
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
}

@MainActor
struct PushToStartTests {
  @Test func offlineClearSurvivesRelaunchAndSameTokenCanRegisterAgain() async throws {
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let device = UUID()
    var binding: PushDevices.Binding? = .init(device: device, member: member)
    var enabled = true
    var online = true
    var writes: [String?] = []
    func launch() -> PushDevices {
      PushDevices(
        load: { binding }, save: { binding = $0 }, timersEnabled: { enabled },
        connect: { user in
          #expect(user == member.user)
          guard online else { throw URLError(.notConnectedToInternet) }
          return .init(
            register: { _, _ in }, remove: { _ in },
            registerTimer: { row, token, _ in
              #expect(row.device == device)
              writes.append(token)
            },
            clearPushToStart: { row in
              #expect(row.device == device && row.member == member)
              writes.append(nil)
            })
        })
    }
    let devices = launch()
    let token = Data([1])
    try await devices.update(member: member, token: token, eligible: { member }, kind: .pushToStart)
    enabled = false
    online = false
    await #expect(throws: URLError.self) { try await devices.clearPushToStart() }
    #expect(binding?.pushToStartClear == .pending)
    online = true
    let reopened = launch()
    try await reopened.clearPushToStart()
    try await reopened.clearPushToStart()
    try await reopened.update(
      member: member, token: token, eligible: { member }, kind: .pushToStart)
    #expect(writes == ["01", nil])
    enabled = true
    try await reopened.update(
      member: member, token: token, eligible: { member }, kind: .pushToStart)
    enabled = false
    try await reopened.clearPushToStart()
    #expect(writes == ["01", nil, "01", nil])
  }

  @Test func settingChangesDuringConnectionCancelStaleWrites() async throws {
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    var binding: PushDevices.Binding? = .init(device: UUID(), member: member)
    var enabled = true
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 }, timersEnabled: { enabled },
      connect: { _ in
        enabled.toggle()
        return .init(
          register: { _, _ in }, remove: { _ in },
          registerTimer: { _, _, _ in Issue.record("Uploaded after Off") },
          clearPushToStart: { _ in Issue.record("Cleared after On") })
      })
    try await devices.update(
      member: member, token: Data([1]), eligible: { member }, kind: .pushToStart)
    #expect(!enabled)
    try await devices.clearPushToStart()
    #expect(enabled)
  }

  @Test func clearDrainsInFlightUpload() async throws {
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    var binding: PushDevices.Binding?
    var enabled = true
    var writes: [String] = []
    let (started, didStart) = AsyncStream<Void>.makeStream()
    let (release, canFinish) = AsyncStream<Void>.makeStream()
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 }, timersEnabled: { enabled },
      connect: { _ in
        .init(
          register: { _, _ in }, remove: { _ in },
          registerTimer: { _, _, _ in
            didStart.yield(())
            for await _ in release {}
            writes.append("upload")
          },
          clearPushToStart: { _ in writes.append("clear") })
      })
    let upload = Task {
      try await devices.update(
        member: member, token: Data([1]), eligible: { member }, kind: .pushToStart)
    }
    var iterator = started.makeAsyncIterator()
    _ = await iterator.next()
    enabled = false
    let clear = Task { try await devices.clearPushToStart() }
    canFinish.finish()
    try await upload.value
    try await clear.value
    #expect(writes == ["upload", "clear"])
  }
}

extension PushDevicesTests {
  @Test func logoutDrainsRegistrationAndRejectsLateToken() async throws {
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    var active: PushDevices.Member? = member
    var binding: PushDevices.Binding?
    var calls: [String] = []
    let (started, didStart) = AsyncStream<Void>.makeStream()
    let (release, canFinish) = AsyncStream<Void>.makeStream()
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 },
      clearKey: { id in
        #expect(id == binding?.device)
        calls.append("clear key")
      },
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
            #expect(row.device == binding?.device)
            #expect(row.user == member.user)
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
    #expect(calls == ["register", "delete", "clear key"])
    #expect(binding == nil)
  }

  @Test func failedRemovalKeepsBindingAndBlocksNextAccountRegistration() async throws {
    let old = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let new = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let previous = PushDevices.Binding(device: UUID(), member: old)
    var binding: PushDevices.Binding? = previous
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 },
      clearKey: { _ in Issue.record("Cleared local key before server revocation") },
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

  @Test func widgetTokenRetriesWithoutAppTokenAndPreservesConcurrentRotation() async throws {
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let first = WidgetCredentials.StagedToken(revision: UUID(), token: Data([10, 255]))
    let removed = WidgetCredentials.StagedToken(revision: UUID(), token: nil)
    var staged = first
    var binding: PushDevices.Binding?
    var sent = [String?]()
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 }, stagedToken: { staged },
      connect: { _ in
        .init(
          register: { _, appToken in #expect(appToken == nil) }, remove: { _ in },
          uploadWidgetToken: { row, token in
            #expect(row.device == binding?.device)
            sent.append(token)
            if sent.count == 1 { throw URLError(.notConnectedToInternet) }
            if sent.count == 2 { staged = removed }
          })
      })
    await #expect(throws: URLError.self) {
      try await devices.update(member: member, token: nil, eligible: { member })
    }
    #expect(binding != nil)
    #expect(binding?.widgetTokenRevision == nil)
    try await devices.update(member: member, token: nil, eligible: { member })
    #expect(binding?.widgetTokenRevision == first.revision)
    try await devices.update(member: member, token: nil, eligible: { member })
    try await devices.update(member: member, token: nil, eligible: { member })
    #expect(sent == ["0aff", "0aff", nil])
    #expect(binding?.widgetTokenRevision == removed.revision)
  }

  @Test func explicitRecoveryQuarantinesRevocationBeforeClearingKey() async throws {
    let old = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let new = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let original = PushDevices.Binding(device: UUID(), member: old)
    let target = PushDevices.Revocation(device: original.device, user: old.user)
    var binding: PushDevices.Binding? = original
    var quarantine: PushDevices.Revocation?
    var canRevoke = false
    var hasKey = true
    var calls: [String] = []
    func open() -> PushDevices {
      PushDevices(
        load: { binding }, save: { binding = $0 },
        clearKey: { id in
          #expect(id == original.device && quarantine == target)
          hasKey = false
        }, quarantine: .init(read: { quarantine }, write: { quarantine = $0 }),
        connect: { user in
          if user == old.user && !canRevoke { throw MembershipError.unavailable }
          return .init(
            register: { _, _ in calls.append("register") },
            remove: { row in
              #expect(row == target && user == old.user)
              calls.append("revoke")
            })
        })
    }
    let devices = open()
    await #expect(throws: MembershipError.self) {
      try await devices.update(member: nil, token: nil, eligible: { nil }, recoveringUser: new.user)
    }
    #expect(binding == original && hasKey && quarantine == nil)
    try await devices.update(member: nil, token: nil, eligible: { nil }, recoveringUser: old.user)
    #expect(binding == nil && !hasKey && quarantine == target)
    let reopened = open()
    await #expect(throws: MembershipError.self) {
      try await reopened.update(member: new, token: nil, eligible: { new })
    }
    #expect(calls.isEmpty && binding == nil && quarantine == target)
    canRevoke = true
    try await reopened.update(member: new, token: nil, eligible: { new })
    #expect(calls == ["revoke", "register"])
    #expect(binding?.member == new && quarantine == nil)
  }
}

@MainActor
struct PushDeviceEraseTests {
  @Test(arguments: [false, true])
  func lateRegistrationCannotRecreateKeyOrBinding(duringUpload: Bool) async throws {
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let (started, didStart) = AsyncStream<Void>.makeStream()
    let (release, canFinish) = AsyncStream<Void>.makeStream()
    var binding: PushDevices.Binding?
    var calls: [String] = []
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 },
      stagedToken: { .init(revision: UUID(), token: Data([1])) },
      connect: { _ in
        .init(
          register: { _, _ in
            calls.append("register")
            if !duringUpload {
              didStart.yield(())
              for await _ in release {}
            }
          }, remove: { _ in },
          registerWidgetKey: { _ in calls.append("key") },
          uploadWidgetToken: { _, _ in
            calls.append("upload")
            didStart.yield(())
            for await _ in release {}
          })
      })
    let registration = Task {
      try await devices.update(member: member, token: nil, eligible: { member })
    }
    var iterator = started.makeAsyncIterator()
    _ = await iterator.next()
    let target = try devices.captureForErase()
    #expect(target?.device == binding?.device && target?.user == member.user)
    binding = nil
    canFinish.finish()
    try await registration.value
    #expect(binding == nil)
    #expect(calls == (duringUpload ? ["register", "key", "upload"] : ["register"]))
  }

  @Test func eraseRevokesOnlyCapturedQuarantineAfterLocalStateIsGone() async throws {
    let target = PushDevices.Revocation(device: UUID(), user: UUID())
    var pending: PushDevices.Revocation? = target
    var removed: [PushDevices.Revocation] = []
    let devices = PushDevices(
      load: { nil }, save: { _ in Issue.record("Changed local binding") },
      quarantine: .init(read: { pending }, write: { _ in Issue.record("Changed retry state") }),
      blocked: { true },
      connect: { user in
        #expect(user == target.user)
        return .init(
          register: { _, _ in Issue.record("Registered") }, remove: { removed.append($0) })
      })
    let member = PushDevices.Member(user: target.user, log: UUID(), join: UUID())
    try await devices.update(member: member, token: nil, eligible: { member })
    let captured = try devices.captureForErase()
    pending = nil
    try await devices.revokeForErase(captured)
    #expect(removed == [target])
  }

  @Test func eraseStopsQueuedPushToStartClear() async throws {
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    var binding: PushDevices.Binding? = .init(device: UUID(), member: member)
    var calls: [String] = []
    let (started, didStart) = AsyncStream<Void>.makeStream()
    let (release, canFinish) = AsyncStream<Void>.makeStream()
    let devices = PushDevices(
      load: { binding }, save: { binding = $0 }, timersEnabled: { false },
      connect: { _ in
        didStart.yield(())
        for await _ in release {}
        return .init(
          register: { _, _ in }, remove: { _ in },
          clearPushToStart: { _ in calls.append("clear") })
      })
    let clear = Task { try await devices.clearPushToStart() }
    var iterator = started.makeAsyncIterator()
    _ = await iterator.next()
    _ = try devices.captureForErase()
    canFinish.finish()
    try await clear.value
    #expect(calls.isEmpty)
    #expect(binding?.pushToStartClear == .pending)
  }
}
