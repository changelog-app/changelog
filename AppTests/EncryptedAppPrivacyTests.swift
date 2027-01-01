#if DEBUG
  import CryptoKit
  import Foundation
  import Testing

  @testable import Core

  /// The whole app, from the first log to the last: what its requests and files give away.
  @MainActor
  struct EncryptedAppPrivacyTests {
    let server = PretendLogServer()

    /// The key, as the forms something could write it in.
    private func forms(_ key: Data) -> [String] {
      [
        key.map { String(format: "%02x", $0) }.joined(), key.base64EncodedString(),
        key.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_")
          .replacing("=", with: ""),
      ]
    }

    @Test func nothingReadableLeavesThePhones() async throws {
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      try await owner.journal.changeBirthDetails(.birthDate(BirthDate(text: "2025-11-06")))
      await owner.create()
      await owner.flow.answerDetails(including: true)
      try await guest.join(owner)
      try await owner.log(.note("Slept badly"))
      try await owner.log(.bottle(amount: nil))
      try await owner.sync()
      try await guest.sync()
      _ = try await owner.inviteCode()
      #expect(try await guest.entries() == owner.entries())

      let log = try #require(owner.member).log
      let key = try #require(owner.phone.key(of: log))
      let words = [
        "Robin", "Sage", "Slept badly", "2025-11-06", "bottle", "birthDetails", "hlc",
      ]
      for secret in words + forms(key) { #expect(!server.carries(secret), "Sent \(secret)") }
      // The key is in the Keychain only.
      for phone in [owner, guest] {
        let files = FileManager.default.enumerator(
          at: phone.directory, includingPropertiesForKeys: nil)
        for file in try #require(files).compactMap({ $0 as? URL }) {
          guard let bytes = try? Data(contentsOf: file) else { continue }
          #expect(bytes.range(of: key) == nil)
          for form in forms(key) { #expect(bytes.range(of: Data(form.utf8)) == nil) }
        }
      }
    }

    /// Every kind of entry, edited, deleted and resumed.
    private func everyKind(by author: UUID) -> [CareEvent] {
      func event(_ minutes: Double, _ kind: CareEvent.Kind) -> CareEvent {
        CareEvent(date: .now + (minutes - 100) * 60, kind: kind, by: author)
      }
      let bottle = event(
        0, .bottle(amount: Volume(value: 43.21, unit: .milliliters), milk: .breastMilk))
      let (pump, feed) = (event(1, .pumpStart), event(10, .nursingStart(side: .left)))
      let (pumped, fed) = (
        event(5, .pumpStop(startID: pump.id)), event(20, .nursingStop(startID: feed.id))
      )
      let diaper = event(30, .diaper(.dirty))
      let growth = GrowthMeasurement(weight: Weight(value: 4321.5, unit: .grams))
      let amount = Volume(value: 80, unit: .milliliters)
      return [
        bottle, pump, pumped, event(6, .pumpAmount(stopID: pumped.id, amount: amount)),
        event(7, .pump(amount: amount, duration: 600)), feed,
        event(15, .nursingSwitch(startID: feed.id, side: .right)), fed,
        event(21, .stopUndone(stopID: fed.id)), event(25, .nursingStop(startID: feed.id)),
        diaper, event(40, .growth(growth)), event(41, .note("Slept badly")),
        event(
          50, .correction(entryID: bottle.id, replacement: .diaper(date: .now - 6_000, kind: .wet))),
        event(51, .correction(entryID: diaper.id, replacement: nil)),
      ]
    }

    private func registerForPushes(
      _ member: CaregiverFlow.LiveMembership, _ access: WidgetCredentials.Access
    ) async throws {
      let connection = PushDevices.connection(
        user: member.user, token: member.user.uuidString.lowercased(), url: PretendLogServer.url,
        key: "sb_publishable_synthetic", provision: { _, _ in access },
        fetch: { [server] request in
          // The pretend server knows no pushes. It only keeps what was sent.
          let (_, answer) = try await server.fetch(request)
          let url = try #require(answer.url)
          return (
            Data("{}".utf8),
            try #require(
              HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
          )
        })
      let binding = PushDevices.Binding(
        device: access.device, member: .init(user: member.user, log: member.log, join: member.join))
      try await connection.register(binding, "synthetic-push-token")
      try await connection.registerWidgetKey(binding)
      try await connection.uploadWidgetToken(binding, "synthetic-widget-token")
    }

    private func expectLines(of entries: [CareEvent], on phone: EncryptedAppPhone) throws {
      let lines = try String(contentsOf: phone.journalFile, encoding: .utf8).lowercased()
      for entry in entries { #expect(lines.contains(entry.id.uuidString.lowercased())) }
    }

    /// From Create to End sharing, each request as the app builds it.
    @Test func requestsSayOnlyWhatTheServerMayRead() async throws {
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      try await owner.journal.changeBirthDetails(.birthDate(BirthDate(text: "2026-08-06")))
      await owner.create()
      await owner.flow.answerDetails(including: true)
      try await guest.join(owner)
      let (member, partner) = (try #require(owner.member), try #require(guest.member))
      let entries = everyKind(by: member.join)
      // Sent before its deletion: otherwise neither leaves the phone.
      for entry in entries.dropLast() { try await owner.journal.appendUnchecked(entry) }
      try await owner.sync()
      try await owner.journal.appendUnchecked(try #require(entries.last))
      try await guest.journal.changeBirthDetails(.sex(.female))
      for phone in [owner, guest, owner] { try await phone.sync() }
      #expect(try await guest.entries() == owner.entries())
      try expectLines(of: entries, on: guest)
      #expect(
        try await owner.journal.birthDetails().details.values
          == BirthDetailValues(birthDate: BirthDate(text: "2026-08-06"), sex: .female))

      let bytes = try #require(owner.phone.key(of: member.log))
      let key = try #require(LogKey(logID: member.log, bytes: bytes))
      var access = LogSampleAccess.make(log: member.log)
      access.widgetValue = key.widgetValue.withUnsafeBytes { Data($0) }
      try await registerForPushes(member, access)
      server.change { $0.widgetKeys[LogSampleAccess.key] = (member.user, member.log) }
      let shown = try await WidgetLogRequest.fetch(access) { [server] in try await server.fetch($0) }
      #expect(shown.content != nil)

      let codes = Set(server.state.invites.keys)
      let uploads = server.state.logs[member.log]?.uploads.map(\.id) ?? []
      let nonces = server.state.phones.map(\.nonce)
      await owner.flow.confirm(.end, enrollment: try #require(owner.flow.enrollment))
      await guest.flow.refresh()
      #expect(owner.member == nil && guest.member == nil && server.state.logs.isEmpty)

      let ids =
        [member.log, member.user, member.join, partner.user, partner.join, access.device] + uploads
        + nonces
      let all = LogRequests(
        requests: server.requests, key: key,
        ids: Set(ids.map { $0.uuidString.lowercased() }), codes: codes,
        tokens: [
          "synthetic-push-token", "synthetic-widget-token",
          "\\x" + Data(CryptoKit.SHA256.hash(data: access.key)).hex,
        ])
      let needed = ["start_log", "join_log", "add_upload", "uploads", "logs", "widget-summary"]
      #expect(Set(server.calls).isSuperset(of: needed + LogRequests.pushes.keys))
      try all.check()
      let needles = all.needles
      for request in all.requests {
        let sent = LogRequests.bytes(request)
        #expect(!needles.contains { sent.range(of: $0) != nil }, "\(request.url?.path ?? "")")
      }
    }

    /// Whatever was saved, a pass asks as often and sends as much.
    @Test func savesLookTheSameFromOutside() async throws {
      let owner = EncryptedAppPhone(server)
      await owner.create()
      let member = try #require(owner.member)
      try await owner.log()
      try await owner.sync()
      let feed = CareEvent(kind: .nursingStart(side: .left), by: member.join)
      let saves: [[CareEvent.Kind]] = [
        [.diaper(.wet)], [.bottle(amount: Volume(value: 120, unit: .milliliters))],
        [.nursingSwitch(startID: feed.id, side: .right), .nursingStop(startID: feed.id)], [],
      ]
      var passes: [[Int]] = []
      for save in saves {
        switch save.count {
        case 0:
          try await owner.journal.changeBirthDetails(.birthDate(BirthDate(text: "2026-08-06")))
        case 2: try await owner.journal.append(feed)
        default: break
        }
        for kind in save { try await owner.log(kind) }
        let uploads = server.boxes(in: member.log).count
        let sent = server.requests.count
        try await owner.sync()
        #expect(server.boxes(in: member.log).count == uploads + 1)
        passes.append(server.requests.dropFirst(sent).map { LogRequests.bytes($0).count })
      }
      #expect(Set(passes).count == 1, "\(passes)")
    }
  }
#endif
