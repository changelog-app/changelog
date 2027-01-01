#if DEBUG
  import Core
  import Foundation
  import Testing

  /// Removed, then the account is invited again on another iPhone. The server lets the account in,
  /// but the old iPhone stays out of the log.
  @MainActor
  struct RemovedPhoneTests {
    enum Start: CaseIterable { case pushed, opened, refreshed }

    let server = PretendLogServer()

    /// - Returns: The old iPhone with an entry it never sent, closed since before it was removed.
    private func removed() async throws -> EncryptedAppPhone {
      let (owner, old) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await old.join(owner)
      try await old.sync()
      try await old.log()
      let target = try #require(owner.flow.roster?.compactMap(\.removalTarget).first)
      await owner.flow.confirm(.remove(target), enrollment: try #require(owner.flow.enrollment))
      let new = EncryptedAppPhone(server, account: old.phone.account)
      try await new.join(owner)
      try await new.sync()
      try await owner.log()
      try await owner.sync()
      #expect(new.member?.log == old.member?.log && new.member?.join != old.member?.join)
      old.launch()
      return old
    }

    @Test(arguments: Start.allCases)
    func oldPhoneStaysOut(_ start: Start) async throws {
      let old = try await removed()
      let (entries, calls) = (try await old.entries(), server.calls.count)
      if start == .refreshed {
        await old.flow.refresh()
      } else {
        try await old.flow.restoreForPush()
        let member = try #require(old.member)
        if start == .pushed {
          #expect(await old.live.fetch(flow: old.flow) == .noData)
        } else {
          await old.live.start(flow: old.flow, member: member)
          let limit = ContinuousClock.now + .seconds(30)
          while !old.flow.sharingEnded, ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(5))
          }
        }
        #expect(server.calls.dropFirst(calls).allSatisfy { $0 == "my_log_by_nonce" })
      }
      #expect(old.flow.sharingEnded && old.member == nil)
      #expect(Set(server.calls.dropFirst(calls)).isDisjoint(with: ["uploads", "add_upload"]))
      #expect(try await old.entries() == entries && entries.count == 1)
      await old.live.stop()
    }

    @Test func lostConnectionEndsNothing() async throws {
      let old = try await removed()
      try await old.flow.restoreForPush()
      let (member, calls) = (try #require(old.member), server.calls.count)
      old.wire.before["my_log_by_nonce"] = { throw URLError(.notConnectedToInternet) }
      #expect(await old.live.fetch(flow: old.flow) == .failed)
      #expect(old.member == member && !old.flow.sharingEnded && server.calls.count == calls)
    }
  }
#endif
