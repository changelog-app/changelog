#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// What a phone makes of uploads it can read only in part.
  struct ArrivedUploadTests {
    private let store = RealStore()

    enum Way: CaseIterable { case catchUp, join, comeBack }

    private func line(_ event: CareEvent) throws -> String {
      try #require(String(data: Journal.line(for: event), encoding: .utf8))
    }

    @Test func eachLineIsJudgedAlone() throws {
      let position = SyncCursor(createdAt: .now, id: UUID())
      let (one, two) = (CareEvent(kind: .diaper(.wet)), CareEvent(kind: .diaper(.dirty)))
      let upload = ArrivedUpload(
        position: position, lines: [try line(one), nil, "not an entry", try line(two)])
      #expect(upload.entries.compactMap(Journal.remoteID) == [one.id, two.id])
      #expect(upload.refused == 2 && !upload.isWhole && !upload.isUnreadable)
      #expect(ArrivedUpload(position: position, lines: [try line(one)]).isWhole)
      let closed = ArrivedUpload(unreadableAt: position)
      #expect(closed.isUnreadable && !closed.isWhole && closed.refused == 0)
    }

    /// Good, bad, good. Each bad upload counts once, however often it's read.
    @Test(arguments: Way.allCases)
    func badUploadsCountOnceAndStopNothing(_ way: Way) async throws {
      try await withJournalFile { url in
        let good = (0..<4).map { _ in CareEvent(kind: .diaper(.wet), by: UUID()) }
        func fill() async throws {
          try await store.add([good[0]])
          await store.add(nil)
          await store.add([try line(good[1]), "not an entry", "nor this", try line(good[2])])
          try await store.add([good[3]])
        }
        if way == .join { try await fill() }
        let phone = try await SharedPhone(at: url, store: store, logID: UUID())
        if way != .join { try await fill() }
        if way == .comeBack {
          try await phone.live.synchronize()
          try await phone.journal.stopSharing()
          let arrived = await store.arrived
          #expect(
            try await phone.journal.returnToLog(
              joinID: phone.join, scope: phone.scope, arrived: arrived) == .resumed)
        }
        for _ in 0..<2 {
          let (journal, live) = try phone.restarted(store)
          for _ in 0..<2 {
            try await live.synchronize()
            #expect(try await live.diagnostics().unreadableCount == 2)
          }
          #expect(try await Set(journal.load().map(\.id)) == Set(good.map(\.id)))
          #expect(try await journal.load().count == good.count)
        }
        #expect(await store.sent.isEmpty)
      }
    }

    /// Nothing behind an upload from a newer version is read, and nothing goes up.
    @Test func newerVersionWaitsForTheUpdate() async throws {
      try await withJournalFile { url in
        let phone = try await SharedPhone(at: url, store: store, logID: UUID())
        let (before, after) = (CareEvent(kind: .diaper(.wet)), CareEvent(kind: .diaper(.dirty)))
        try await store.add([before])
        await store.add([], isNewer: true)
        try await store.add([after])
        let own = try await phone.log(0, .diaper(.mixed))
        for _ in 0..<2 {
          let (journal, live) = try phone.restarted(store)
          try await live.synchronize()
          let diagnostics = try await live.diagnostics()
          #expect(diagnostics.lastErrorCode == SyncFailure.needsUpdate.rawValue)
          #expect(diagnostics.unreadableCount == 0 && diagnostics.pendingCount == 1)
          #expect(try await Set(journal.load().map(\.id)) == [before.id, own])
        }
        #expect(await store.sent.isEmpty)
      }
    }
  }
#endif
