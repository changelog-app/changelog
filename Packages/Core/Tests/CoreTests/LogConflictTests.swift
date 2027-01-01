#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// Two phones hold different text under one ID. Each keeps its own, and the log has both.
  struct LogConflictTests {
    private let store = RealStore()
    private let log = UUID()
    private let id = UUID()
    private let date = Date(timeIntervalSince1970: 1_767_614_400)

    enum Order: CaseIterable { case secondReadsFirst, neitherHasRead }

    private func withConflict(
      _ order: Order, _ body: ([(phone: SharedPhone, own: DiaperKind)]) async throws -> Void
    ) async throws {
      try await withJournalFile { one in
        try await withJournalFile { two in
          var phones: [(phone: SharedPhone, own: DiaperKind)] = []
          for (url, kind) in [(one, DiaperKind.wet), (two, .dirty)] {
            let event = CareEvent(id: id, date: date, kind: .diaper(kind))
            let phone = try await SharedPhone(at: url, store: store, logID: log) {
              try await $0.append(event)
            }
            phones.append((phone, kind))
          }
          let (first, second) = (phones[0].phone, phones[1].phone)
          switch order {
          case .secondReadsFirst: try await first.live.synchronize()
          case .neitherHasRead:
            await store.beforeUpload { try await first.live.synchronize() }
          }
          try await second.live.synchronize()
          try await first.live.synchronize()
          try await body(phones)
        }
      }
    }

    private func expectConflict(
      _ journal: Journal, _ live: SyncSession, _ own: DiaperKind,
      sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
      let snapshot = try await live.synchronize()
      #expect(!snapshot.confirmed.contains(id), sourceLocation: sourceLocation)
      #expect(snapshot.failed == [id], sourceLocation: sourceLocation)
      let diagnostics = try await live.diagnostics()
      #expect(diagnostics.integrityConflictCount == 1, sourceLocation: sourceLocation)
      #expect(diagnostics.pendingCount == 0, sourceLocation: sourceLocation)
      #expect(
        try await journal.load().map(\.kind) == [.diaper(own)], sourceLocation: sourceLocation)
    }

    /// Nor does a later copy settle it, whichever version it has, or a relaunch.
    @Test(arguments: Order.allCases)
    func bothVersionsStay(_ order: Order) async throws {
      try await withConflict(order) { phones in
        let versions = await store.rows
        #expect(versions.count == 2 && Set(versions.map(\.line)).count == 2)
        for (phone, own) in phones { try await expectConflict(phone.journal, phone.live, own) }
        for version in versions {
          await store.add([version.line])
          for (phone, own) in phones {
            try await expectConflict(phone.journal, phone.live, own)
            let (journal, live) = try phone.restarted(store)
            try await expectConflict(journal, live, own)
          }
        }
        #expect(await store.uploads == [id, id])
      }
    }

    /// Coming back reads the log from its start and finds both versions again.
    @Test(arguments: Order.allCases, [true, false])
    func staysAfterComingBack(_ order: Order, savedMeanwhile: Bool) async throws {
      try await withConflict(order) { phones in
        for (phone, own) in phones {
          let (journal, scope) = (phone.journal, phone.scope)
          try await journal.stopSharing()
          let note = CareEvent(date: date, kind: .note("Sample note"))
          if savedMeanwhile { try await journal.append(note) }
          let arrived = await store.arrived
          let back = try await journal.returnToLog(
            joinID: phone.join, scope: scope, arrived: arrived)
          if case .choose(let summary) = back {
            try await journal.finishJoin(
              logID: log, joinID: phone.join, choice: .add, summary: summary, arrived: arrived,
              scope: scope)
          }
          let (_, live) = try phone.restarted(store)
          for _ in 0..<2 {
            let snapshot = try await live.synchronize()
            #expect(!snapshot.confirmed.contains(id) && snapshot.failed == [id])
            #expect(try await live.diagnostics().integrityConflictCount == 1)
          }
          #expect(try await journal.load().first { $0.id == id }?.kind == .diaper(own))
        }
        #expect(await store.uploads.filter { $0 == id }.count == 2)
      }
    }
  }
#endif
