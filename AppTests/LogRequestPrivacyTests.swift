#if DEBUG
  import CryptoKit
  import Foundation
  import Supabase
  import Testing

  @testable import Core

  /// Everything the new code sends, looked at as a whole: address, query, headers and body.
  struct LogRequestPrivacyTests {
    private let server = PretendLogServer()
    private let now = Date(timeIntervalSince1970: 1_798_800_000)
    private let device = UUID()

    private func line(_ event: CareEvent) throws -> String {
      try #require(String(bytes: Journal.line(for: event), encoding: .utf8))
    }

    private func event(_ minutes: Double, _ kind: CareEvent.Kind) -> CareEvent {
      CareEvent(date: now + minutes * 60, kind: kind)
    }

    private var nursing: [CareEvent] {
      let start = event(-50, .nursingStart(side: .left))
      return [
        start, event(-45, .nursingSwitch(startID: start.id, side: .right)),
        event(-40, .nursingStop(startID: start.id)),
      ]
    }

    /// Each kind of entry, a note, an edit and a deletion.
    private var entries: [[CareEvent]] {
      let bottle = event(
        -90, .bottle(amount: Volume(value: 43.21, unit: .milliliters), milk: .breastMilk))
      let pump = event(-80, .pumpStart)
      let stop = event(-70, .pumpStop(startID: pump.id))
      let diaper = event(-60, .diaper(.dirty))
      let growth = GrowthMeasurement(weight: Weight(value: 4321.5, unit: .grams))
      return [
        [
          bottle,
          event(-30, .correction(entryID: bottle.id, replacement: .diaper(date: now, kind: .wet))),
        ],
        [
          pump, stop,
          event(-69, .pumpAmount(stopID: stop.id, amount: Volume(value: 80, unit: .milliliters))),
        ],
        [diaper, event(-20, .correction(entryID: diaper.id, replacement: nil))],
        [event(-65, .pump(amount: Volume(value: 80, unit: .milliliters), duration: 600))],
        [event(-10, .growth(growth))], [event(-5, .note("Slept badly"))], nursing,
        [stop, event(-68, .stopUndone(stopID: stop.id))],
      ]
    }

    private func birthDetails() throws -> String {
      let stamp = CareEvent.HLC(wall: 1_798_800_000_000, counter: 0)
      return try BirthDetailsLine.text(
        for: WaitingBirthDetails(
          birthDate: .init(change: .init(value: BirthDate(text: "2026-08-06"), stamp: stamp)),
          sex: .init(change: .init(value: .female, stamp: stamp))))
    }

    /// Uses every request there is.
    private func everything() async throws -> LogRequests {
      let owner = LogTestPhone(server, device: device)
      let guest = LogTestPhone(server, device: device)
      let started = try await owner.membership.start(name: "Robin", nonce: owner.nonce)
      let (key, logID) = (started.key, started.log.logID)
      let code = LogKeyCode(key: key.key, invite: server.invite(to: logID))
      _ = try await guest.membership.join(code, name: "Sage", nonce: guest.nonce)
      _ = try await guest.membership.takeKey(from: code)

      let lines = try entries.map { try $0.map(line) } + [[try birthDetails()]]
      let content = try #require(
        WidgetContent(events: entries.flatMap(\.self), now: now, calendar: .current))
      var seen: UUID?
      var uploads: [UUID] = []
      for entry in lines {
        let packed = try PackedUploads([entry], with: key)
        #expect(packed.handedBack.isEmpty)
        let upload = try #require(packed.uploads.first)
        let answer = try await owner.requests.add(upload, seen: seen, widget: content, with: key)
        #expect(answer.widgetBox == .taken)
        seen = upload.id
        uploads.append(upload.id)
      }
      let last = try #require(seen)
      _ = try await owner.requests.putWidgetBox(content, through: last, with: key)
      let reading = try await guest.requests.uploads(after: nil, with: key)
      #expect(
        reading.uploads
          == zip(reading.uploads, lines).map { ArrivedUpload(position: $0.position, lines: $1) })
      _ = try await guest.requests.uploads(after: reading.uploads[0].position, with: key)
      _ = try await guest.requests.people(in: logID)
      try await askForTheWidget(key: key.key, user: guest.account)
      #expect(try await owner.membership.end(logID) {} == .ended)
      let ids = [logID, owner.account, guest.account, owner.nonce, guest.nonce] + uploads
      return LogRequests(
        requests: server.requests, key: key.key, device: device,
        ids: Set(ids.map { $0.uuidString.lowercased() }),
        codes: [try #require(code.invite).serverCode])
    }

    private func askForTheWidget(key: LogKey, user: UUID) async throws {
      var access = LogSampleAccess.make(log: key.logID)
      access.widgetValue = key.widgetValue.withUnsafeBytes { Data($0) }
      server.change { $0.widgetKeys[LogSampleAccess.key] = (user, key.logID) }
      let server = server
      let answer = try await WidgetLogRequest.fetch(access) { try await server.fetch($0) }
      #expect(answer.content != nil)
    }

    @Test func requestsSayOnlyWhatTheServerMayRead() async throws {
      let all = try await everything()
      let asked = Set(all.requests.compactMap { $0.url?.lastPathComponent })
      #expect(asked == Set(LogRequests.readable.keys))
      try all.check()
    }

    @Test func noRequestHoldsAKeyOrAnythingTyped() async throws {
      let all = try await everything()
      let needles = all.needles
      for request in all.requests {
        let sent = LogRequests.bytes(request)
        let name = request.url?.lastPathComponent ?? ""
        #expect(!needles.contains { sent.range(of: $0) != nil }, "\(name)")
        // The check value goes out once, when the log starts.
        let holdsCheck = LogRequests.encodings(all.key.check).contains { sent.range(of: $0) != nil }
        #expect(holdsCheck == (name == "start_log"), "\(name)")
      }
      // The search finds what it looks for.
      let check = Data("text \(all.key.bytes.hex) text".utf8)
      #expect(needles.contains { check.range(of: $0) != nil })
    }

    @Test func savesLookTheSameFromOutside() async throws {
      let phone = LogTestPhone(server, device: device)
      let started = try await phone.membership.start(name: "Robin", nonce: phone.nonce)
      let stamp = CareEvent.HLC(wall: 1_798_800_000_000, counter: 0)
      let birthDate = try BirthDetailsLine.text(
        for: WaitingBirthDetails(
          birthDate: .init(change: .init(value: BirthDate(text: "2026-08-06"), stamp: stamp))))
      let saves = [
        [try line(event(-30, .diaper(.wet)))],
        [try line(event(-20, .bottle(amount: Volume(value: 120, unit: .milliliters))))],
        try nursing.map(line), [birthDate],
      ]
      #expect(Set(saves.map { $0.joined().utf8.count }).count == saves.count)
      let content = try #require(WidgetContent(events: nursing, now: now, calendar: .current))
      let sent = server.requests.count
      for save in saves {
        let upload = try #require(
          try PackedUploads([save], with: started.key).uploads.first)
        // Any ID: the length is what counts.
        _ = try await phone.requests.add(
          upload, seen: UUID(), widget: content, with: started.key)
      }
      let requests = server.requests.dropFirst(sent)
      #expect(requests.count == saves.count)
      #expect(Set(requests.map { LogRequests.bytes($0).count }).count == 1)
    }
  }
#endif
