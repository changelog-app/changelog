#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private let noon = Date(timeIntervalSince1970: 1_767_614_400)

  /// Both parents import the same Huckleberry file, each on their own phone, then share a log (#745).
  struct SharedImportTests {
    let store = RealStore()
    let logID = UUID()
    private static let header =
      "Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By"
    private static let rows = [
      "Feed,2026-01-05 08:00,2026-01-05 08:20,00:20,00:20R,Breast,,,",
      "Feed,2026-01-05 09:00,,,Formula,Bottle,90ml,,",
      "Diaper,2026-01-05 09:30,,,,,Pee:large,,",
      "Pump,2026-01-05 10:00,2026-01-05 10:15,00:15,60ml,,60ml,,",
      "Growth,2026-01-05 11:00,,,7.85lbs.oz,,,A synthetic note,",
    ]

    func file(
      _ rows: [String] = rows, timeZone: TimeZone = .gmt
    ) throws -> HuckleberryFile {
      try HuckleberryCSV.parse(
        Data(([Self.header] + rows).joined(separator: "\n").utf8), timeZone: timeZone)
    }

    func add(_ file: HuckleberryFile, to journal: Journal) async throws {
      #expect(
        try await journal.confirmImport(journal.previewImport(file)) == file.entries.count)
    }

    /// `owner` starts the log. Their phones' clocks differ, so their records do too.
    func withPhones(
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

    func id(_ role: ImportKind) throws -> UUID {
      try #require(try file().entries.first { $0.kind == role }?.events.first?.id)
    }

    func change(_ entry: UUID, to value: Entry?, on phone: SharedPhone) async throws {
      let seen = try await Timeline.observedIDs(for: entry, in: phone.journal.load())
      try await phone.log(180, .correction(entryID: entry, replacement: value, observed: seen))
    }

    func value(_ entry: UUID, on phone: SharedPhone) async throws -> Entry? {
      try await Timeline(events: phone.journal.load()).entries.first { $0.id == entry }?.value
    }

    func bottle(_ amount: Double) -> Entry {
      .bottle(
        date: noon - 3 * 3600, amount: Volume(value: amount, unit: .milliliters), milk: .formula)
    }

    func expectSame(_ phones: SharedPhone...) async throws {
      var seen: [[TimelineEntry]] = []
      for phone in phones {
        try await phone.live.synchronize()
        try await phones[0].live.synchronize()
        seen.append(try await Timeline(events: phone.journal.load()).entries)
      }
      seen[0] = try await Timeline(events: phones[0].journal.load()).entries
      #expect(seen[0] == seen[1])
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

    /// Same row, same time, but the phones show something else. Both keep their copy.
    @Test func differentContentIsStillAConflict() async throws {
      let events = try file().entries.flatMap(\.events)
      let (milk, note) = try (id(.bottle), id(.note))
      let changed = events.compactMap { event -> CareEvent? in
        let kind: CareEvent.Kind
        switch event.kind {
        case .bottle: kind = .bottle(amount: Volume(value: 60, unit: .milliliters), milk: .formula)
        case .note: kind = .note("Another synthetic note")
        default: return nil
        }
        return CareEvent(id: event.id, date: event.date, kind: kind)
      }
      let addChanged: @Sendable (Journal) async throws -> Void = { journal in
        for event in changed { try await journal.append(event) }
      }
      try await withPhones(partnersRows: [], before: addChanged) { owner, partner in
        try await change(milk, to: nil, on: partner)
        for _ in 0..<2 { try await partner.live.synchronize() }
        #expect(try await partner.live.diagnostics().integrityConflictCount == 2)
        try await owner.live.synchronize()
        #expect(try await value(milk, on: owner) == bottle(90))
        #expect(
          try await value(note, on: owner)
            == .note(date: noon - 3600, text: "A synthetic note"))
        #expect(
          try await value(note, on: partner)
            == .note(date: noon - 3600, text: "Another synthetic note"))
      }
      // An import has no author. Anything else must agree to the clock.
      let own = CareEvent(id: milk, date: noon, kind: .diaper(.wet), by: UUID())
      #expect(!HuckleberryID.matchesIndependentImport(own, own))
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
