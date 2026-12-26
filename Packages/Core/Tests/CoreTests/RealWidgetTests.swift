#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private let noon = Date(timeIntervalSince1970: 1_767_614_400)

  /// Two phones and the server's rules. The reader's app stays closed: its widget has only what the
  /// app left after the last sync, and the server's reply.
  struct RealWidgetTests {
    let store = RealStore()
    private let logID = UUID()

    func withPhones(
      _ body: @Sendable (_ writer: SharedPhone, _ reader: SharedPhone) async throws -> Void
    ) async throws {
      try await SyncPolicy.$realDataOverride.withValue(true) {
        try await withJournalFile { first in
          try await withJournalFile { second in
            try await body(
              SharedPhone(at: first, store: store, logID: logID),
              SharedPhone(at: second, store: store, logID: logID))
          }
        }
      }
    }

    /// A day of feeds, enough for the automatic estimate to learn.
    private func logDay(_ phone: SharedPhone) async throws -> (bottle: UUID, diaper: UUID) {
      for hour in stride(from: -26.0, through: -8, by: 3) {
        let feed = try await phone.log(hour * 60, .nursingStart(side: .left))
        try await phone.log(hour * 60 + 12, .nursingStop(startID: feed))
      }
      let bottle = try await phone.log(
        -300, .bottle(amount: Volume(value: 90, unit: .milliliters), milk: .formula))
      return (bottle, try await phone.log(-200, .diaper(.wet)))
    }

    enum Change: CaseIterable {
      case nursing, topUp, overlap, bottle, diaper, edit, editKind, delete, undo, note
    }

    private func make(
      _ change: Change, by writer: SharedPhone, bottle: UUID, diaper: UUID, removed: UUID?
    ) async throws {
      switch change {
      case .nursing:
        let feed = try await writer.log(-60, .nursingStart(side: .right))
        try await writer.log(-40, .nursingStop(startID: feed))
      case .topUp:
        // Two starts within half an hour count as one feed for the learned estimate only.
        let feed = try await writer.log(-60, .nursingStart(side: .right))
        try await writer.log(-45, .nursingStop(startID: feed))
        try await writer.log(-40, .bottle(amount: nil))
      case .overlap:
        // Both parents logged the same feed. The one that started last ended first.
        for (start, end) in [(-90.0, -30.0), (-80, -60)] {
          let feed = CareEvent(date: noon + start * 60, kind: .nursingStart(side: .right))
          let stop = CareEvent(date: noon + end * 60, kind: .nursingStop(startID: feed.id))
          try await store.add([feed, stop])
        }
      case .bottle:
        try await writer.log(-60, .bottle(amount: Volume(value: 4, unit: .fluidOunces)))
      case .diaper: try await writer.log(-60, .diaper(.mixed))
      case .edit:
        let amount = Volume(value: 120, unit: .milliliters)
        try await writer.log(
          -60,
          .correction(
            entryID: bottle, replacement: .bottle(date: noon - 290 * 60, amount: amount)))
      case .editKind:
        try await writer.log(
          -60,
          .correction(
            entryID: diaper, replacement: .diaper(date: noon - 200 * 60, kind: .dirty)))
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
    }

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
        try writer.rewriteState { $0["clashes"] = nil }
        // Timers here stay here, in the entries and on the widget.
        if estimate == .off { try await reader.log(-20, .nursingStart(side: .right)) }
        try await reader.log(-15, .pumpStart)
        try await reader.live.synchronize()
        let local = try await reader.snapshot(estimate)
        let left = try await reader.saved(estimate)
        #expect(left.known?.shared == left.phone.revision)

        try await make(change, by: writer, bottle: bottle, diaper: diaper, removed: removed)
        try await writer.live.synchronize()

        let reply = try await store.widget()
        #expect(reply.content != nil)
        try await reader.live.synchronize()
        let opened = try await reader.snapshot(estimate)
        for local in [local, nil] {
          let shown = WidgetSnapshot.showing(
            server: reply, known: left.known?.times, shared: left.known?.shared, local: local,
            phone: left.phone)
          let drawn = DrawnWidget(shown)
          #expect(drawn == DrawnWidget(opened) && !drawn.totals.contains(nil))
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
          local: nil, phone: left.phone)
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
        // Older builds sent timers while they ran. Another phone's waits, and nobody reopened ours.
        try await store.add([CareEvent(date: noon - 3000, kind: .nursingStart(side: .left))])
        try await phone.live.synchronize()
        #expect(try await phone.live.diagnostics().heldCount == 1)
        #expect(try await isShared())
        let early = try await phone.log(-49.5, .nursingStart(side: .left))
        try phone.rewriteState {
          $0["confirmed"] = ($0["confirmed"] as? [String] ?? []) + [early.uuidString]
        }
        #expect(try await isShared())
        try await phone.log(-49.2, .nursingStop(startID: early))
        // The others can make a pump a feed. This phone would keep its reopened one.
        let pump = try await phone.log(-49, .pumpStart)
        let end = try await phone.log(-45, .pumpStop(startID: pump))
        try await phone.live.synchronize()
        #expect(try await isShared())
        try await phone.log(-44, .stopUndone(stopID: end))
        #expect(try await !isShared())
        try await phone.log(-43, .pumpStop(startID: pump))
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
#endif
