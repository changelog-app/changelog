#if DEBUG
  import Core
  import Foundation
  import Testing

  /// A phone that shared a readable log with an older version: it leaves it once, keeps every entry
  /// and says so once.
  @MainActor
  struct EncryptedSwitchTests {
    let server = PretendLogServer()

    private func membership(_ phone: EncryptedAppPhone) throws -> CaregiverMembershipFile {
      CaregiverMembershipFile(
        directory: phone.directory, project: "test", userID: phone.phone.account)
    }

    /// The files of the last version with readable logs, and an entry.
    private func oldPhone() async throws -> EncryptedAppPhone {
      let phone = EncryptedAppPhone(server)
      try await phone.log()
      let (log, join) = (UUID(), UUID())
      let user = phone.phone.account.uuidString
      let real = phone.directory.appending(path: "CaregiverMembership/test/real")
      try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
      try Data(#"{"completed":true,"joinID":"\#(join)","logID":"\#(log)","wasOwner":true}"#.utf8)
        .write(to: real.appending(path: "\(user).json"))
      let folder = phone.journalFile.deletingLastPathComponent()
      try Data("{}".utf8).write(to: folder.appending(path: "live-real-\(user)-\(log).json"))
      return phone
    }

    private func checkLeft(_ phone: EncryptedAppPhone, entries: Set<UUID>) async throws {
      let file = try membership(phone)
      #expect(!file.hasOldFiles && phone.flow.sharingSwitch == .cleaned)
      #expect(phone.member == nil && phone.flow.record == nil)
      #expect(try await phone.entries() == entries)
      let folder = phone.journalFile.deletingLastPathComponent().path
      let names = try FileManager.default.contentsOfDirectory(atPath: folder)
      #expect(!names.contains { $0.hasPrefix("live-real-") })
    }

    @Test func leavesOnceAndSaysSoOnce() async throws {
      let phone = try await oldPhone()
      let entries = try await phone.entries()
      await phone.flow.refresh()
      try await checkLeft(phone, entries: entries)
      // Unread, the message survives a restart.
      phone.launch()
      await phone.flow.refresh()
      #expect(phone.flow.sharingSwitch == .cleaned)
      phone.flow.acknowledgeSwitch()
      phone.launch()
      await phone.flow.refresh()
      #expect(phone.flow.sharingSwitch == .told)

      // Sharing again takes everything along.
      await phone.create()
      try await phone.sync()
      let guest = EncryptedAppPhone(server)
      try await guest.join(phone)
      #expect(try await guest.entries() == entries)
    }

    /// The app can arrive before the server knows encrypted logs, or while nothing answers.
    @Test(arguments: [404, 503, nil])
    func changesNothingBeforeTheServerAnswers(status: Int?) async throws {
      let phone = try await oldPhone()
      let entries = try await phone.entries()
      let next = server.requests.count + 1
      for number in next...(next + 5) {
        server.fail(number, status.map { .status($0) } ?? .offline)
      }
      await phone.flow.refresh()
      let file = try membership(phone)
      #expect(try file.hasOldFiles && file.readSwitch() == nil)
      #expect(phone.flow.sharingSwitch == nil)
      phone.launch()
      for number in next...(next + 5) where number > server.requests.count {
        _ = try? await server.fetch(URLRequest(url: PretendLogServer.url))
      }
      await phone.flow.refresh()
      try await checkLeft(phone, entries: entries)
    }

    /// Killed after each write of the change.
    @Test(arguments: [0, 1, 2])
    func goesOnAfterAKill(step: Int) async throws {
      let phone = try await oldPhone()
      let entries = try await phone.entries()
      let file = try membership(phone)
      try file.writeSwitch(.cleaning)
      if step > 0 { try await phone.journal.leaveReadableLogs() }
      if step > 1 { try file.removeOldFiles() }
      phone.launch()
      await phone.flow.refresh()
      try await checkLeft(phone, entries: entries)
    }

    /// Nobody who never shared hears about it.
    @Test func newPhoneIsToldNothing() async throws {
      let phone = EncryptedAppPhone(server)
      await phone.flow.refresh()
      #expect(phone.flow.sharingSwitch == nil)
    }
  }
#endif
