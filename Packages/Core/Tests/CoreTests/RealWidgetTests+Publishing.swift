#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  private let noon = Date(timeIntervalSince1970: 1_767_614_400)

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
        if fromOlderBuild { try phone.rewriteState { $0["clashes"] = nil } }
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

    /// What doesn't fit the line, isn't due yet or this build can't read could wait here unnoticed.
    @Test func sharedOnlyIfNothingWaitsOutOfView() async throws {
      try await withPhones { phone, _ in
        func isShared() async throws -> Bool { try await phone.live.knownWidget()?.shared != nil }
        // The last feed shows its amount, however long ago it was.
        let feed = try await phone.log(-13 * 60, .bottle(amount: nil))
        try await phone.live.synchronize()
        #expect(try await isShared())
        let amount = Volume(value: 60, unit: .milliliters)
        try await phone.log(
          -50,
          .correction(
            entryID: feed, replacement: .bottle(date: noon - 13 * 3600, amount: amount)))
        #expect(try await !isShared())
        // In western time zones, content has no trace of this one.
        let oldest = try await phone.log(-690, .diaper(.wet))
        for minute in 1...48 { try await phone.log(-Double(minute), .diaper(.wet)) }
        try await phone.log(5, .bottle(amount: nil))
        try await phone.live.synchronize()
        // The others' entries still arrive with their details. Totals wait.
        #expect(try await store.widget().content?.complete == nil)
        #expect(try await isShared())
        try await phone.log(
          0,
          .correction(
            entryID: oldest, replacement: .diaper(date: noon - 690 * 60, kind: .dirty)))
        #expect(try await !isShared())
        try await phone.live.synchronize()
        #expect(try await isShared())
        try await phone.log(6, .bottle(amount: nil))
        #expect(try await !isShared())
        try await phone.live.synchronize()
        let line =
          #"{"v":2,"id":"\#(UUID().uuidString.lowercased())","at":1,"by":null,"hlc":[1,0],"#
          + #""type":"diaper","diaper":"future"}"#
        #expect(try await isShared())
        #expect(try await phone.journal.merge([line]).unknownKept == 1)
        #expect(try await !isShared())
        // Nor does this phone tell the others that it has everything: it sends the times alone.
        #expect(try await store.widget().content != nil)
        try await phone.log(-1, .diaper(.wet))
        try await phone.live.synchronize()
        let reply = try await store.widget()
        #expect(reply.lastDiaper != nil && reply.content == nil)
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
            shared: left.known?.shared, local: local, phone: left.phone)
          #expect(shown.lastFeed?.amount == 80 && shown.totals(now: noon)?.feeds == 1)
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
