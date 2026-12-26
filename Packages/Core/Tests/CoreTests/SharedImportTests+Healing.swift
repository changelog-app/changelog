#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private let noon = Date(timeIntervalSince1970: 1_767_614_400)

  /// Phones that a build before #745 left with conflicts.
  extension SharedImportTests {
    /// What builds before #745 left on the partner's phone: every import is a conflict, and the
    /// log's lines are behind the cursor.
    private func leaveConflicts(on phone: SharedPhone, _ imports: Set<UUID>) throws {
      try phone.rewriteState { state in
        let confirmed = (state["confirmed"] as? [String] ?? [])
          .filter { id in !imports.contains { $0.uuidString == id } }
        let old = (state["conflicts"] as? [String] ?? []) + imports.map(\.uuidString)
        state["confirmed"] = confirmed
        state["conflicts"] = old
        state["clashes"] = nil
        state["summaryRevision"] = nil
      }
      try phone.rewriteReceipt { $0["conflictCount"] = imports.count }
    }

    @Test func oldConflictsHealAndWhatWaitedGoesUp() async throws {
      let (milk, diaper, note) = try (id(.bottle), id(.diaper), id(.note))
      let imports = try Set(file().entries.flatMap(\.events).map(\.id))
      try await withPhones { owner, partner in
        // Two that are real: the log has another line under one ID, and refuses one.
        let (other, stranger) = (UUID(), UUID())
        try await store.add([CareEvent(id: other, date: noon, kind: .diaper(.dirty))])
        try await partner.journal.append(CareEvent(id: other, date: noon, kind: .diaper(.wet)))
        // An old start whose stop never came waits, once.
        try await store.add([CareEvent(date: noon - 90, kind: .nursingStart(side: .left))])
        await store.admit(stranger)
        try await partner.journal.append(
          CareEvent(date: noon - 60, kind: .note("Not theirs"), by: stranger))
        try await partner.live.synchronize()
        #expect(try await partner.live.diagnostics().integrityConflictCount == 2)
        try leaveConflicts(on: partner, imports)
        try await change(milk, to: bottle(120), on: partner)
        try await change(diaper, to: nil, on: partner)
        try await change(note, to: .note(date: noon - 3600, text: "Edited later"), on: partner)
        await store.forgetRequests()

        // Interrupted: nothing half done, and the widget doesn't trust the old state.
        await store.disconnect(true)
        try await partner.live.synchronize()
        #expect(await store.uploads.isEmpty)
        #expect(try await partner.live.diagnostics().integrityConflictCount == 9)
        #expect(try await partner.live.knownWidget() == nil)
        await store.disconnect(false)

        try await partner.live.synchronize()
        #expect(await store.uploads.count == 3)
        let report = try await partner.live.diagnostics()
        #expect(report.integrityConflictCount == 2 && report.pendingCount == 0)
        #expect(report.heldCount == 1)
        #expect(try await partner.receipt().conflictCount == 2)
        #expect(try await partner.live.knownWidget() != nil)
        try await owner.live.synchronize()
        #expect(try await value(milk, on: owner) == bottle(120))
        #expect(try await value(diaper, on: owner) == nil)
        #expect(
          try await value(note, on: owner) == .note(date: noon - 3600, text: "Edited later"))
        // Each phone keeps its copy of a real conflict.
        #expect(try await value(other, on: owner) == .diaper(date: noon, kind: .dirty))
        #expect(try await value(other, on: partner) == .diaper(date: noon, kind: .wet))
      }
    }

    /// Two edits of one import while the phones couldn't talk: the later one wins, as always.
    @Test func laterEditWinsAfterHealing() async throws {
      let milk = try id(.bottle)
      let imports = try Set(file().entries.flatMap(\.events).map(\.id))
      try await withPhones { owner, partner in
        try await partner.live.synchronize()
        try leaveConflicts(on: partner, imports)
        try await change(milk, to: bottle(60), on: owner)
        try await change(milk, to: bottle(120), on: partner)
        try await expectSame(owner, partner)
        #expect(try await value(milk, on: owner) == bottle(120))
      }
    }

    @Test func removedBeforeSharingStaysAndRemovedSinceGoesUp() async throws {
      let (milk, diaper) = try (id(.bottle), id(.diaper))
      let imports = try Set(file().entries.flatMap(\.events).map(\.id))
      let removeFirst: @Sendable (Journal) async throws -> Void = {
        try await $0.append(
          CareEvent(kind: .correction(entryID: milk, replacement: nil, observed: [milk])))
      }
      try await withPhones(before: removeFirst) { owner, partner in
        try await partner.live.synchronize()
        try leaveConflicts(on: partner, imports)
        try await change(diaper, to: nil, on: partner)
        let unsent = try await partner.log(170, .diaper(.mixed))
        try await change(unsent, to: nil, on: partner)
        // Coming back while the log seemed to lack all three.
        try partner.rewriteReceipt { receipt in
          receipt["removedRoots"] = [milk, diaper, unsent].map(\.uuidString)
        }
        try await partner.live.synchronize()
        try await owner.live.synchronize()
        #expect(try await partner.receipt().removedRoots == [milk, unsent])
        #expect(try await value(diaper, on: owner) == nil)
        #expect(try await value(milk, on: owner) == bottle(90))
      }
    }

    /// An old build listed the removal as private. This phone comes back through the Add screen.
    @Test func removalListedBeforeComingBackStillGoesUp() async throws {
      let diaper = try id(.diaper)
      try await withPhones { owner, partner in
        try await partner.live.synchronize()
        try await change(diaper, to: nil, on: partner)
        try partner.rewriteReceipt { $0["removedRoots"] = [diaper.uuidString] }
        let journal = partner.journal
        try await journal.stopSharing()
        try await journal.append(CareEvent(date: noon, kind: .diaper(.mixed)))
        let lines = await store.rows.map(\.line)
        let back = try await journal.returnToLog(
          joinID: partner.join, scope: partner.scope, lines: lines)
        guard case .choose(let summary) = back else {
          Issue.record("Expected a question about one entry")
          return
        }
        try await journal.finishJoin(
          logID: logID, joinID: partner.join, choice: .add, summary: summary, lines: lines,
          scope: partner.scope)
        try await expectSame(owner, partner)
        #expect(try await value(diaper, on: owner) == nil)
        #expect(try await partner.receipt().removedRoots == [])
      }
    }

    @Test func comingBackDoesntAskAboutImportsTheLogHas() async throws {
      try await withPhones { _, partner in
        try await partner.live.synchronize()
        try await partner.journal.stopSharing()
        try await partner.journal.append(CareEvent(date: noon, kind: .diaper(.mixed)))
        let lines = await store.rows.map(\.line)
        let back = try await partner.journal.returnToLog(
          joinID: partner.join, scope: partner.scope, lines: lines)
        guard case .choose(let missing) = back else {
          Issue.record("Expected a question about one entry")
          return
        }
        #expect(missing.count == 1)
      }
    }

    /// Until the log has been read, nobody knows which conflicts hide an entry from the totals.
    @Test func noWidgetTotalsBeforeTheLogIsReadAgain() async throws {
      let imports = try Set(file().entries.flatMap(\.events).map(\.id))
      let other = UUID()
      try await store.add([CareEvent(id: other, date: noon, kind: .diaper(.dirty))])
      let addOther: @Sendable (Journal) async throws -> Void = {
        try await $0.append(CareEvent(id: other, date: noon, kind: .diaper(.wet)))
      }
      try await withPhones(before: addOther) { owner, partner in
        func content(_ phone: SharedPhone) async throws -> WidgetContent? {
          try await phone.journal.uploadSummary(phone.scope, sending: [])?.content
        }
        // Just joined: the conflict is known, but no read with a cursor has come in yet.
        #expect(try await content(partner) == nil)
        try await partner.live.synchronize()
        #expect(try await content(partner) == nil)
        #expect(try await content(owner) != nil)
        try leaveConflicts(on: owner, imports)
        #expect(try await content(owner) == nil)
        try await owner.live.synchronize()
        #expect(try await content(owner) != nil)
      }
    }

    @Test func brokenRereadStartsOverAfterARestart() async throws {
      let milk = try id(.bottle)
      let imports = try Set(file().entries.flatMap(\.events).map(\.id))
      try await withPhones { owner, partner in
        try await partner.live.synchronize()
        try leaveConflicts(on: partner, imports)
        try await change(milk, to: bottle(120), on: partner)
        await store.forgetRequests()
        await store.page(by: 3, breakingAfter: 2)
        try await partner.live.synchronize()
        #expect(await store.reads.last?.pages == 2)

        let (journal, live) = try partner.restarted(store)
        #expect(await store.uploads.isEmpty)
        #expect(try await live.diagnostics().integrityConflictCount == 7)
        #expect(try await live.knownWidget() == nil)
        await store.page(by: 3)
        let before = await store.reads.count
        try await live.synchronize()
        let read = await store.reads[before]
        #expect(read.after == nil && read.pages == 3)
        #expect(try await live.diagnostics().integrityConflictCount == 0)
        #expect(await store.uploads.count == 1)
        // Once is enough.
        try await live.synchronize()
        #expect(await store.reads.last?.after != nil)
        try await owner.live.synchronize()
        #expect(try await value(milk, on: owner) == bottle(120))
        #expect(try await journal.load().count == 8)
      }
    }
  }
#endif
