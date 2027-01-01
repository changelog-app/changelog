#if DEBUG
  import Core
  import Foundation
  import Testing

  /// The last build with readable logs, after the switch and beside this one: TestFlight build 3570,
  /// commit ca4a0bb242d162a7c699a818d9906baa1737e370.
  @MainActor
  struct OldBuildTests {
    /// Only questions about the account's own logs, and never what somebody saved.
    @Test func itSendsNothingSavedAfterTheSwitch() throws {
      let allowed = [
        "membership_for_caregiver": ["caregiver_id", "practice"],
        "membership_status": ["log_id", "practice"],
        "account_logs": ["practice"],
        "create_log": ["caregiver_id", "display_name", "practice"],
      ]
      for step in OldBuildRequests.all {
        for line in step.sent.split(separator: "\n") {
          let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
          try #require(parts.count == 3 && parts[0] == "POST")
          let body = try #require(
            try JSONSerialization.jsonObject(with: Data(parts[2].utf8)) as? [String: Any])
          let function = parts[1].replacing("rpc/", with: "")
          #expect(body.keys.sorted() == allowed[function], "\(step.name)")
        }
        for saved in ["43.21", "Slept", "2026", "female", "CL1."] {
          #expect(!step.sent.contains(saved), "\(step.name)")
        }
      }
    }

    /// The rule it checks codes by, still here to recognize its own.
    @Test func itTakesNoNewCode() async throws {
      let phone = EncryptedAppPhone(PretendLogServer())
      await phone.create()
      let code = try await phone.inviteCode()
      #expect(!MembershipInvite.validCode(code))
      for part in code.split(separator: ".") {
        #expect(!MembershipInvite.validCode(String(part)))
      }
    }

    /// New, old, new again. The old build finds no log and saves unsigned. This one then asks
    /// before anything of that goes up, and sends it once.
    @Test(arguments: [JoinChoice.add, .archive])
    func whatItSavedInBetweenIsAskedAbout(_ choice: JoinChoice) async throws {
      let server = PretendLogServer()
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await guest.join(owner)
      let (kept, removed) = (try await owner.log(), try await owner.log(.diaper(.dirty)))
      try await owner.sync()
      try await guest.sync()

      let real = owner.directory.appending(path: "CaregiverMembership/test/real")
      #expect(!FileManager.default.fileExists(atPath: real.path))
      let old = Journal(url: owner.journalFile)
      let between = CareEvent(kind: .bottle(amount: nil))
      let removal = CareEvent(
        kind: .correction(entryID: removed.id, replacement: nil, observed: [removed.id]))
      for event in [between, removal] { try await old.append(event) }
      try await old.changeBirthDetails(.sex(.female))

      let uploads = server.calls.count { $0 == "add_upload" }
      owner.launch()
      await owner.flow.refresh()
      if let log = owner.flow.offeredLogs.first { await owner.flow.useLog(log) }
      #expect(owner.member == nil)
      guard case .choice(let summary) = owner.flow.page else {
        Issue.record("Not asked")
        return
      }
      // The new entry, and the one that was removed.
      #expect(summary.count == 2)
      #expect(server.calls.count { $0 == "add_upload" } == uploads)
      await owner.flow.choose(choice)
      #expect((owner.flow.detailsQuestion != nil) == (choice == .add))
      await owner.flow.answerDetails(including: false)
      #expect(owner.member != nil)
      for phone in [owner, guest, owner, guest] { try await phone.sync() }
      let there = try await guest.entries()
      #expect(there.contains(between.id) == (choice == .add))
      #expect(there.isSuperset(of: [kept.id, removed.id]))
      #expect(server.state.logs.values.first?.uploads.count == (choice == .add ? 2 : 1))
      #expect(try await guest.journal.birthDetails().details.values.isEmpty)
      let archived = try await owner.journal.archivedLogIDs()
      #expect(archived.count == (choice == .archive ? 1 : 0))
    }

    /// The old build's sign-out takes the membership and the position along. Its receipt stays and
    /// says the entries were added once. That is no yes to what came later.
    @Test func whatItSavedAfterItsSignOutIsAskedAbout() async throws {
      let server = PretendLogServer()
      let (owner, guest) = (EncryptedAppPhone(server), EncryptedAppPhone(server))
      await owner.create()
      try await guest.join(owner)
      let kept = try await owner.log()
      for phone in [owner, guest] { try await phone.sync() }

      let files = FileManager.default
      try files.removeItem(at: owner.directory.appending(path: "CaregiverMembership"))
      let folder = owner.journalFile.deletingLastPathComponent()
      for name in try files.contentsOfDirectory(atPath: folder.path) where name.hasPrefix("live-") {
        try files.removeItem(at: folder.appending(path: name))
      }
      let note = CareEvent(kind: .note("A synthetic note"))
      try await Journal(url: owner.journalFile).append(note)

      let uploads = server.calls.count { $0 == "add_upload" }
      owner.launch()
      await owner.flow.refresh()
      if let log = owner.flow.offeredLogs.first { await owner.flow.useLog(log) }
      guard case .choice(let summary) = owner.flow.page else {
        Issue.record("Not asked")
        return
      }
      #expect(summary.count == 1 && owner.member == nil)
      #expect(server.calls.count { $0 == "add_upload" } == uploads)
      await owner.flow.choose(.add)
      #expect(owner.member != nil)
      for phone in [owner, guest] { try await phone.sync() }
      #expect(try await guest.entries() == [kept.id, note.id])
      #expect(server.calls.count { $0 == "add_upload" } == uploads + 1)
    }
  }
#endif
