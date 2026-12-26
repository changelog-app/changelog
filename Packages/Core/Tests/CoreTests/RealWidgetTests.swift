#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private let noon = Date(timeIntervalSince1970: 1_767_614_400)

  private struct Phone {
    let url: URL
    let journal: Journal
    let live: SyncSession
    let join = UUID()

    init(at url: URL, store: RealStore, logID: UUID) async throws {
      self.url = url
      journal = Journal(url: url, now: { noon })
      let scope = SyncScope(accountID: UUID(), logID: logID, practice: false)
      live = try .live(journal: journal, transport: store, scope: scope, caregiverID: join)
      let summary = try await journal.joinSummary()
      try await journal.finishJoin(
        logID: logID, joinID: join, choice: .add, summary: summary, lines: [], scope: scope)
    }

    @discardableResult
    func log(_ minutes: Double, _ kind: CareEvent.Kind) async throws -> UUID {
      let event = CareEvent(date: noon + minutes * 60, kind: kind, by: join)
      #expect(try await journal.append(event) == .saved)
      return event.id
    }

    /// The sync record as an older build left it.
    func rewriteState(_ change: (inout [String: Any]) -> Void) throws {
      let folder = url.deletingLastPathComponent()
      let name = try #require(
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
          .first { $0.hasPrefix("live-real-") })
      let file = folder.appendingPathComponent(name)
      var state = try #require(
        try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
      change(&state)
      try JSONSerialization.data(withJSONObject: state).write(to: file)
    }

    func snapshot(_ preference: EstimatePreference) async throws -> WidgetSnapshot {
      WidgetSnapshot(
        summary: Summary(events: try await journal.load()), generatedAt: noon,
        preference: preference, calendar: .current, volumeUnit: .fluidOunces)
    }

    /// What the app leaves for its widget: written with each snapshot, and after a sync.
    func saved(
      _ preference: EstimatePreference
    ) async throws -> (phone: PhoneWidgetState, known: (times: WidgetSnapshot, shared: UUID?)?) {
      let events = try await journal.load()
      let phone = PhoneWidgetState(
        summary: Summary(events: events), revision: events.revision, estimate: preference,
        volumeUnit: .fluidOunces)
      return (phone, try await live.knownWidget())
    }
  }

  /// All a widget draws. `recent` only stands in for missing marks.
  private struct Drawn: Equatable {
    let running: [Date?]
    let side: Side?
    let lastFeed: WidgetSnapshot.LastFeed?
    let times: [Date?]
    let diaper: DiaperKind?
    let marks: [WidgetSnapshot.Mark]
    let estimate: Date?
    let today: WidgetSnapshot.Today?
    let unit: VolumeUnit?

    init(_ snapshot: WidgetSnapshot) {
      running = [snapshot.runningFeedStart, snapshot.runningPumpStart]
      side = snapshot.runningFeedSide
      lastFeed = snapshot.lastFeed
      times = [snapshot.lastFeedStart, snapshot.lastDiaper]
      diaper = snapshot.lastDiaperKind
      marks = snapshot.visibleMarks(now: noon)
      estimate = snapshot.nextFeedAround
      today = snapshot.today(on: noon)
      unit = snapshot.volumeUnit
    }
  }

  /// Two phones and the server's rules. The reader's app stays closed: its widget has only what the
  /// app left after the last sync, and the server's reply.
  struct RealWidgetTests {
    private let store = RealStore()
    private let logID = UUID()

    private func withPhones(
      _ body: @Sendable (_ writer: Phone, _ reader: Phone) async throws -> Void
    ) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { first in
          try await withJournalFile { second in
            try await body(
              Phone(at: first, store: store, logID: logID),
              Phone(at: second, store: store, logID: logID))
          }
        }
      }
    }

    /// A day of feeds, enough for the automatic estimate to learn.
    private func logDay(_ phone: Phone) async throws -> (bottle: UUID, diaper: UUID) {
      for hour in stride(from: -26.0, through: -8, by: 3) {
        let feed = try await phone.log(hour * 60, .nursingStart(side: .left))
        try await phone.log(hour * 60 + 12, .nursingStop(startID: feed))
      }
      let bottle = try await phone.log(
        -300, .bottle(amount: Volume(value: 90, unit: .milliliters), milk: .formula))
      return (bottle, try await phone.log(-200, .diaper(.wet)))
    }

    enum Change: CaseIterable { case nursing, bottle, diaper, edit, delete, undo, note }

    @Test(
      arguments: Change.allCases,
      [
        EstimatePreference.off, .fixed(150), .automatic(fallbackMinutes: 170),
        .automatic(fallbackMinutes: 60),
      ])
    func closedPhoneShowsWhatItsAppWould(
      after change: Change, estimate: EstimatePreference
    ) async throws {
      try await withPhones { writer, reader in
        let (bottle, diaper) = try await logDay(writer)
        let removal = CareEvent.Kind.correction(entryID: bottle, replacement: nil)
        let removed = change == .undo ? try await writer.log(-190, removal) : nil
        try await writer.live.synchronize()
        // Updated from an older build in between, without any conflict.
        try writer.rewriteState { $0["collisions"] = nil }
        // Timers here stay here, in the entries and on the widget.
        if estimate == .off { try await reader.log(-20, .nursingStart(side: .right)) }
        try await reader.log(-15, .pumpStart)
        try await reader.live.synchronize()
        let local = try await reader.snapshot(estimate)
        let left = try await reader.saved(estimate)
        #expect(left.known?.shared == left.phone.revision)

        switch change {
        case .nursing:
          let feed = try await writer.log(-60, .nursingStart(side: .right))
          try await writer.log(-40, .nursingStop(startID: feed))
        case .bottle:
          try await writer.log(-60, .bottle(amount: Volume(value: 4, unit: .fluidOunces)))
        case .diaper: try await writer.log(-60, .diaper(.mixed))
        case .edit:
          let amount = Volume(value: 120, unit: .milliliters)
          try await writer.log(
            -60,
            .correction(
              entryID: bottle, replacement: .bottle(date: noon - 290 * 60, amount: amount)))
        case .delete: try await writer.log(-60, .correction(entryID: diaper, replacement: nil))
        case .undo:
          let amount = Volume(value: 90, unit: .milliliters)
          try await writer.log(
            -60,
            .correction(
              entryID: bottle,
              replacement: .bottle(date: noon - 300 * 60, amount: amount, milk: .formula),
              observed: [bottle, #require(removed)]))
        case .note: try await writer.log(-60, .note("A synthetic note"))
        }
        try await writer.live.synchronize()

        let reply = try await store.widget()
        #expect(reply.content != nil)
        try await reader.live.synchronize()
        let opened = try await reader.snapshot(estimate)
        for local in [local, nil] {
          let shown = WidgetSnapshot.showing(
            server: reply, known: left.known?.times, shared: left.known?.shared, local: local,
            phone: left.phone, now: noon)
          #expect(Drawn(shown) == Drawn(opened))
          #expect(shown.practice == false && shown.countsAreCurrent)
        }
      }
    }

    @Test func entriesAndContentGoUpInOneRequest() async throws {
      try await withPhones { writer, reader in
        try await writer.log(-90, .diaper(.wet))
        try await writer.live.synchronize()
        try await reader.live.synchronize()
        let left = try await reader.saved(.off)
        await store.forgetRequests()
        // iOS ends the app right after the server stored the request. The reply never arrives.
        try await writer.log(-30, .bottle(amount: Volume(value: 80, unit: .milliliters)))
        await store.afterUpload { [store] in
          await store.failSummary(true)
          throw CancellationError()
        }
        _ = try? await writer.live.synchronize()
        #expect(await store.requests.count == 1)
        #expect(await store.summaries.count == 1)
        let shown = WidgetSnapshot.showing(
          server: try await store.widget(), known: left.known?.times, shared: left.known?.shared,
          local: nil, phone: left.phone, now: noon)
        #expect(shown.lastFeed?.amount == 80 && shown.marks?.count == 2)
      }
    }

    @Test func contentWaitsUntilThePhoneHasTheWholeLog() async throws {
      try await withPhones { writer, reader in
        try await writer.log(-90, .diaper(.wet))
        try await writer.live.synchronize()
        try await reader.live.synchronize()
        // Both save before either has the other's entry.
        try await reader.log(-60, .bottle(amount: nil))
        await store.afterUpload { [store] in
          await store.failSummary(true)
          throw CancellationError()
        }
        _ = try? await reader.live.synchronize()
        #expect(try await store.widget().content?.feeds == 1)
        try await store.add([CareEvent(date: noon - 3000, kind: .bottle(amount: nil))])
        #expect(try await store.widget().content == nil)
        await store.failSummary(false)
        try await writer.log(-30, .diaper(.dirty))
        try await writer.live.synchronize()
        let content = try #require(try await store.widget().content)
        #expect(content.feeds == 2 && content.wet == 1 && content.dirty == 1)
      }
    }

    @Test func sharedOnlyWhileTheServerHasAllTheWidgetShows() async throws {
      try await withPhones { phone, _ in
        func isShared() async throws -> Bool {
          let left = try await phone.saved(.off)
          return left.known?.shared != nil && left.known?.shared == left.phone.revision
        }
        let bottle = try await phone.log(-90, .bottle(amount: nil))
        try await phone.live.synchronize()
        #expect(try await isShared())
        // A widget shows no note, and a timer running here is on this phone's own widget.
        try await phone.log(-80, .note("A synthetic note"))
        let feed = try await phone.log(-70, .nursingStart(side: .left))
        #expect(try await isShared())
        // A finished session goes up. Its undone stop doesn't, so the others still show it.
        let stop = try await phone.log(-60, .nursingStop(startID: feed))
        #expect(try await !isShared())
        try await phone.live.synchronize()
        #expect(try await isShared())
        try await phone.log(-59, .stopUndone(stopID: stop))
        try await phone.live.synchronize()
        #expect(try await !isShared())
        try await phone.log(-50, .nursingStop(startID: feed))
        try await phone.live.synchronize()
        #expect(try await isShared())
        // The log refuses this edit. It stays here, so this widget must not show the others' total.
        await store.admit(phone.join)
        let amount = Volume(value: 60, unit: .milliliters)
        try await phone.log(
          -40,
          .correction(
            entryID: bottle, replacement: .bottle(date: noon - 90 * 60, amount: amount)))
        try await phone.live.synchronize()
        #expect(try await phone.live.diagnostics().integrityConflictCount == 1)
        #expect(try await !isShared())
      }
    }

  }

  /// What may go out, and when this phone's own widget may trust it.
  extension RealWidgetTests {
    /// Another line has the ID of an entry here. The totals would miss the log's one.
    @Test(arguments: [false, true])
    func collisionLeavesOnlyTimesUntilTheLogAgrees(fromOlderBuild: Bool) async throws {
      try await withPhones { phone, _ in
        let id = UUID()
        func bottle(_ amount: Double) -> CareEvent {
          CareEvent(
            id: id, date: noon - 3600,
            kind: .bottle(amount: Volume(value: amount, unit: .milliliters)), by: UUID())
        }
        try await store.add([bottle(120)])
        try await phone.journal.append(bottle(90))
        try await phone.live.synchronize()
        #expect(try await phone.live.diagnostics().integrityConflictCount == 1)
        if fromOlderBuild { try phone.rewriteState { $0["collisions"] = nil } }
        try await phone.log(-30, .diaper(.wet))
        try await phone.live.synchronize()
        let reply = try await store.widget()
        #expect(reply.lastDiaper != nil && reply.content == nil)
      }
    }

    /// The log refuses an entry someone else left on this phone. Nobody else misses it.
    @Test func refusedEntryStillPublishesTheRest() async throws {
      try await withPhones { phone, _ in
        let other = UUID()
        await store.admit(other)
        try await phone.journal.append(
          CareEvent(date: noon - 3600, kind: .bottle(amount: nil), by: other))
        try await phone.log(-30, .diaper(.wet))
        try await phone.live.synchronize()
        #expect(try await phone.live.diagnostics().integrityConflictCount == 1)
        let content = try #require(try await store.widget().content)
        #expect(content.feeds == 0 && content.wet == 1)
        #expect(try await phone.live.knownWidget()?.shared == nil)
      }
    }

    @Test func firstEntryOfAnEmptyLogArrivesWhole() async throws {
      try await withPhones { writer, reader in
        try await reader.live.synchronize()
        let left = try await reader.saved(.off)
        try await writer.log(-30, .bottle(amount: Volume(value: 80, unit: .milliliters)))
        try await writer.live.synchronize()
        for local in [try await reader.snapshot(.off), nil] {
          let shown = WidgetSnapshot.showing(
            server: try await store.widget(), known: left.known?.times,
            shared: left.known?.shared, local: local, phone: left.phone, now: noon)
          #expect(shown.lastFeed?.amount == 80 && shown.today?.feeds == 1)
        }
      }
    }

    /// The app applies a correction from a clock far ahead. So does what its widget is compared to.
    @Test func correctionFromAFastClockIsNotShared() async throws {
      try await withPhones { phone, _ in
        let bottle = try await phone.log(
          -90, .bottle(amount: Volume(value: 90, unit: .milliliters)))
        try await phone.live.synchronize()
        #expect(try await phone.live.knownWidget()?.shared != nil)
        await store.admit(phone.join)
        let amount = Volume(value: 120, unit: .milliliters)
        // Its clock ran 30 hours ahead for this one save.
        let ahead = Journal(url: phone.url, now: { noon + 30 * 3600 })
        try await ahead.append(
          CareEvent(
            date: noon,
            kind: .correction(
              entryID: bottle, replacement: .bottle(date: noon - 90 * 60, amount: amount)),
            by: phone.join))
        #expect(try await phone.snapshot(.off).lastFeed?.amount == 120)
        try await phone.live.synchronize()
        #expect(try await phone.live.knownWidget()?.shared == nil)
      }
    }

    @Test func manyEntriesPublishOnceReadBack() async throws {
      try await withPhones { phone, _ in
        let events = (0..<150).map {
          CareEvent(date: noon - Double($0) * 60, kind: .diaper(.wet), by: phone.join)
        }
        for event in events { try await phone.journal.append(event) }
        try await phone.live.synchronize()
        #expect(await store.requests.count == 2)
        #expect(await store.summaries.count == 1)
        #expect(try await store.widget().content?.marks.count == 48)
      }
    }

    @Test func unreadableEntriesLeaveOnlyTimes() async throws {
      try await withPhones { phone, _ in
        let id = UUID()
        await store.add(
          id: id,
          #"{"v":2,"id":"\#(id.uuidString.lowercased())","type":"future","at":1767610000000,"by":null,"#
            + #""hlc":[1767610000000,0]}"#)
        try await phone.live.synchronize()
        try await phone.log(-30, .bottle(amount: nil))
        try await phone.live.synchronize()
        let reply = try await store.widget()
        #expect(reply.lastFeed != nil && reply.content == nil)
      }
    }
  }
#endif
