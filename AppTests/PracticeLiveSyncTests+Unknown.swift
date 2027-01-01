#if DEBUG
  import Core
  import Foundation
  import Testing

  extension PracticeLiveSyncTests {
    enum Misread: CaseIterable { case pass, widgetBox }

    /// An answer in a form this app doesn't know: no timer asks again, Retry does.
    @Test(arguments: Misread.allCases)
    func unknownAnswerWaitsForSomeone(_ kind: Misread) async throws {
      let directory = URL.cachesDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let probe = ListenerProbe()
      let live = PracticeLiveSync { _, _ in probe }
      var pauses = 0
      live.pause = { _ in
        pauses += 1
        try await Task.sleep(for: .milliseconds(5))
      }
      let flow = makeFlow(live, directory: directory, user: UUID())
      let store = QuickLogStore(journal: flow.selectedJournal(), publisher: .discarding)
      live.store = store
      await store.refresh()
      flow.startCreate()
      await flow.submit(name: "Robin")
      let member = try #require(flow.liveMembership)
      await live.start(flow: flow, member: member)
      try await wait { probe.callbacks != nil && live.diagnostics?.lastSync != nil }
      try await #require(probe.callbacks).subscribed(member.scope)
      try await Task.sleep(for: .milliseconds(200))

      let asked = { kind == .pass ? probe.pages : probe.boxes }
      let before = asked()
      if kind == .pass { probe.pageFailure = .invalidResponse }
      if kind == .widgetBox { probe.boxFailure = .invalidResponse }
      #expect(await store.save(.diaper(.wet)))
      try await wait { asked() > before }
      try await Task.sleep(for: .milliseconds(200))
      let (stopped, paused) = (asked(), pauses)
      try await Task.sleep(for: .milliseconds(200))
      #expect(asked() == stopped && pauses == paused)
      let error = live.diagnostics?.lastErrorCode
      #expect(error == (kind == .pass ? SyncFailure.invalidResponse.rawValue : nil))

      (probe.pageFailure, probe.boxFailure) = (nil, nil)
      await live.retry()
      try await wait { asked() > stopped && live.diagnostics?.lastErrorCode == nil }
      await live.stop()
    }
  }
#endif
