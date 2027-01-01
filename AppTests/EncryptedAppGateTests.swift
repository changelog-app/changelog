#if DEBUG
  import Core
  import Foundation
  import Testing

  /// What another phone sends is checked before it reaches the journal, whichever way it comes.
  @MainActor
  struct EncryptedAppGateTests {
    enum Way: CaseIterable { case catchUp, join, otherPhone }

    @Test(arguments: Way.allCases)
    func refusedLineNeverReachesTheJournal(_ way: Way) async throws {
      let server = PretendLogServer()
      let owner = EncryptedAppPhone(server)
      await owner.create()
      let log = try #require(owner.member).log
      let bytes = try #require(owner.phone.key(of: log))
      let key = try #require(LogKey(logID: log, bytes: bytes))
      let (good, bad) = (UUID(), UUID())
      let lines = [
        LogSampleLines.diaper(good), LogSampleLines.line(bad, #""type":"diaper","diaper":7"#),
      ]
      let content = LogBox.content(of: lines)
      let id = key.uploadID(of: content)
      _ = server.store(try LogBox.seal(content, as: .upload(id: id), with: key), id: id, in: log)

      let phone: EncryptedAppPhone
      switch way {
      case .catchUp:
        phone = owner
        try await owner.sync()
      case .join:
        phone = EncryptedAppPhone(server)
        try await phone.join(owner)
      case .otherPhone:
        phone = EncryptedAppPhone(server, account: owner.phone.account)
        phone.phone.keep(bytes, for: log)
        await phone.flow.refresh()
        await phone.flow.useLog(try #require(phone.flow.offeredLogs.first))
      }
      #expect(phone.member != nil)
      #expect(try await phone.entries() == [good])
      let text = try String(contentsOf: phone.journalFile, encoding: .utf8)
      #expect(!text.lowercased().contains(bad.uuidString.lowercased()))
      // And nothing of it goes back up.
      try await phone.sync()
      #expect(server.state.logs[log]?.uploads.count == 1)
    }
  }
#endif
