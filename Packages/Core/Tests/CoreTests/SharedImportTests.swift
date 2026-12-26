#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private let noon = Date(timeIntervalSince1970: 1_767_614_400)

  /// Both parents import the same Huckleberry file, each on their own phone, then share a log (#745).
  struct SharedImportTests {
    private let store = RealStore()
    private let logID = UUID()
    private static let header =
      "Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By"
    private static let rows = [
      "Feed,2026-01-05 08:00,2026-01-05 08:20,00:20,00:20R,Breast,,,",
      "Feed,2026-01-05 09:00,,,Formula,Bottle,90ml,,",
      "Diaper,2026-01-05 09:30,,,,,Pee:large,,",
      "Pump,2026-01-05 10:00,2026-01-05 10:15,00:15,60ml,,60ml,,",
      "Growth,2026-01-05 11:00,,,7.85lbs.oz,,,A synthetic note,",
    ]

    private func file(
      _ rows: [String] = rows, timeZone: TimeZone = .gmt
    ) throws -> HuckleberryFile {
      try HuckleberryCSV.parse(
        Data(([Self.header] + rows).joined(separator: "\n").utf8), timeZone: timeZone)
    }

    private func add(_ file: HuckleberryFile, to journal: Journal) async throws {
      #expect(
        try await journal.confirmImport(journal.previewImport(file)) == file.entries.count)
    }

    /// `owner` starts the log. Their phones' clocks differ, so their records do too.
    private func withPhones(
      ownerFirst: Bool = true, partnersRows: [String] = rows, partnersZone: TimeZone = .gmt,
      before: @escaping @Sendable (_ partner: Journal) async throws -> Void = { _ in },
      _ body:
        @escaping @Sendable (_ owner: SharedPhone, _ partner: SharedPhone) async throws ->
        Void
    ) async throws {
      let file = try file()
      let partnersFile = try self.file(partnersRows, timeZone: partnersZone)
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { first in
          try await withJournalFile { second in
            let owner = try await SharedPhone(
              at: first, store: store, logID: logID, clock: noon + (ownerFirst ? 0 : 7200)
            ) { try await add(file, to: $0) }
            try await owner.live.synchronize()
            let partner = try await SharedPhone(
              at: second, store: store, logID: logID, clock: noon + 3600
            ) {
              try await add(partnersFile, to: $0)
              try await before($0)
            }
            try await body(owner, partner)
          }
        }
      }
    }

    private func id(_ role: ImportKind) throws -> UUID {
      try #require(try file().entries.first { $0.kind == role }?.events.first?.id)
    }

    private func change(_ entry: UUID, to value: Entry?, on phone: SharedPhone) async throws {
      let seen = try await Timeline.observedIDs(for: entry, in: phone.journal.load())
      try await phone.log(180, .correction(entryID: entry, replacement: value, observed: seen))
    }

    private func value(_ entry: UUID, on phone: SharedPhone) async throws -> Entry? {
      try await Timeline(events: phone.journal.load()).entries.first { $0.id == entry }?.value
    }

    private func bottle(_ amount: Double) -> Entry {
      .bottle(
        date: noon - 3 * 3600, amount: Volume(value: amount, unit: .milliliters), milk: .formula)
    }

    private func expectSame(_ phones: SharedPhone...) async throws {
      var seen: [[TimelineEntry]] = []
      for phone in phones {
        try await phone.live.synchronize()
        try await phones[0].live.synchronize()
        seen.append(try await Timeline(events: phone.journal.load()).entries)
      }
      seen[0] = try await Timeline(events: phones[0].journal.load()).entries
      #expect(seen[0] == seen[1])
    }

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

    @Test(arguments: [true, false])
    func oneSetOfEntriesWhoeverStartsTheLog(ownerFirst: Bool) async throws {
      let (feed, milk, diaper) = try (id(.nursing), id(.bottle), id(.diaper))
      try await withPhones(ownerFirst: ownerFirst) { owner, partner in
        let sent = await store.uploads
        #expect(sent.count == 7)
        try await partner.live.synchronize()
        let report = try await partner.live.diagnostics()
        #expect(report.integrityConflictCount == 0 && report.status == .synced)
        #expect(await store.uploads == sent)
        #expect(try await partner.receipt().conflictCount == 0)
        #expect(try await partner.journal.load().count == 7)

        // Edits, deletions and Undo from both sides.
        try await change(milk, to: bottle(120), on: partner)
        try await change(diaper, to: nil, on: partner)
        try await change(feed, to: nil, on: owner)
        try await expectSame(owner, partner)
        #expect(try await value(milk, on: owner) == bottle(120))
        #expect(try await value(diaper, on: owner) == nil)
        #expect(try await value(feed, on: partner) == nil)
        try await change(diaper, to: .diaper(date: noon - 2.5 * 3600, kind: .wet), on: partner)
        let start = noon - 4 * 3600
        try await change(
          feed, to: .nursing(start: start, end: start + 1200, side: .right), on: owner)
        try await expectSame(owner, partner)
        #expect(try await Timeline(events: owner.journal.load()).entries.count == 6)
      }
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
  }

  extension SharedImportTests {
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

    /// One phone kept the pounds of an older build. Undo restores what it removed on both.
    @Test(arguments: [true, false])
    func undoRestoresAWeightKeptInPounds(poundsUndo: Bool) async throws {
      let weight = try id(.weight)
      let stored = Data(#"{"weight":{"value":7.85,"unit":"pounds"}}"#.utf8)
      let pounds = try JSONDecoder().decode(GrowthMeasurement.self, from: stored)
      let grams = try #require(try file().entries.first { $0.kind == .weight }?.events.first)
      let old = CareEvent(id: grams.id, date: grams.date, kind: .growth(pounds))
      let addOld: @Sendable (Journal) async throws -> Void = {
        let line = String(bytes: try Journal.line(for: old), encoding: .utf8) ?? ""
        #expect(try await $0.merge([line]).appended == 1)
      }
      try await withPhones(partnersRows: Self.rows.dropLast(), before: addOld) { owner, partner in
        try await partner.live.synchronize()
        #expect(try await value(weight, on: partner) != value(weight, on: owner))
        #expect(try await partner.live.diagnostics().integrityConflictCount == 0)
        let phone = poundsUndo ? partner : owner
        let logged = try #require(try await value(weight, on: phone))
        try await change(weight, to: nil, on: phone)
        try await expectSame(owner, partner)
        try await change(weight, to: logged, on: phone)
        for phone in [owner, partner, owner] { try await phone.live.synchronize() }
        #expect(try await value(weight, on: owner) != nil)
        #expect(try await value(weight, on: partner) != nil)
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

    /// Another time zone moves every entry, so people see different ones.
    @Test func sameRowAtAnotherTimeIsStillAConflict() async throws {
      let milk = try id(.bottle)
      let zone = try #require(TimeZone(secondsFromGMT: 3600))
      try await withPhones(partnersZone: zone) { owner, partner in
        try await change(milk, to: bottle(120), on: partner)
        for _ in 0..<2 { try await partner.live.synchronize() }
        #expect(try await partner.live.diagnostics().integrityConflictCount == 7)
        try await owner.live.synchronize()
        #expect(try await value(milk, on: owner) == bottle(90))
        #expect(try await value(milk, on: partner) == bottle(120))
      }
    }

    /// Edits from builds without `observed` saw the whole feed, whatever clock a phone gave it.
    @Test func oldDeletionAndUndoLookTheSameOnBothPhones() async throws {
      let feed = try id(.nursing)
      let start = noon - 4 * 3600
      let value = Entry.nursing(start: start, end: start + 1200, side: .right)
      try await withPhones(ownerFirst: true) { owner, partner in
        let removal = try await owner.log(180, .correction(entryID: feed, replacement: nil))
        try await expectSame(owner, partner)
        try await owner.log(
          181, .correction(entryID: feed, replacement: value, observed: [feed, removal]))
        try await expectSame(owner, partner)
        #expect(try await self.value(feed, on: partner) == value)
      }
    }
  }
#endif
