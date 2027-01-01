#if DEBUG
  import Core
  import Foundation
  import Testing

  /// Every failure of sharing says what to do, and none speaks of locks or errors.
  @MainActor
  struct EncryptedTextTests {
    @Test func failuresSayWhatToDo() throws {
      let codes: [any Error] = [
        LogMembership.Failure.codeDoesNotFit, LogMembership.Failure.codeWithoutInvite,
        LogMembership.Failure.inAnotherLog, MembershipError.invalidInvite,
      ]
      let others: [any Error] = [
        LogMembership.Failure.keyNotSaved, LogMembership.Failure.catchUpFailed,
        SyncFailure.keyMissing, SyncFailure.needsUpdate, SyncFailure.limitReached,
      ]
      var texts = [CaregiverFlow.switchMessage]
      for code in codes { texts.append(try #require(CaregiverFlow.codeRefusal(code))) }
      for other in others {
        #expect(CaregiverFlow.codeRefusal(other) == nil)
        texts.append(try #require(CaregiverFlow.explanation(other)))
      }
      for text in texts {
        #expect(text.hasSuffix(".") && !text.lowercased().contains("locked"))
        #expect(!text.lowercased().contains("error"))
      }
      #expect(CaregiverFlow.switchMessage.contains("deleted after 30 days"))
      #expect(CaregiverFlow.explanation(SyncFailure.offline) == nil)
    }

    /// ADR 0028, "When a phone has no key or a wrong one", and what the plan says at Create, Remove,
    /// End sharing and after the switch.
    @Test func textsAreTheAgreedOnes() throws {
      #expect(
        "\(SharingTexts.needsKeyTitle) \(SharingTexts.needsKeyDetail)"
          == "Your log is encrypted, and its key isn’t on this iPhone yet. Scan a code from another "
          + "iPhone in the log. With iCloud Keychain on, the key can also come by itself.")
      #expect(
        CaregiverFlow.explanation(SyncFailure.keyMissing)
          == "This iPhone lost the key to your log. Scan a code from another iPhone in the log. "
          + "Until then new entries stay here. Afterwards they’re sent.")
      #expect(
        CaregiverFlow.codeRefusal(LogMembership.Failure.codeDoesNotFit)
          == "This code doesn’t fit. Show a new one on the other iPhone.")
      #expect(
        CaregiverFlow.codeRefusal(LogMembership.Failure.codeWithoutInvite)
          == "This code only works for someone who’s already in the log. "
          + "Ask the log’s owner for an invite.")
      #expect(
        CaregiverFlow.explanation(LogMembership.Failure.keyNotSaved)
          == "Couldn’t save the key on this iPhone. Sharing hasn’t started.")
      #expect(
        CaregiverFlow.explanation(SyncFailure.needsUpdate)
          == "Update Changelog to keep sharing. New entries stay on this iPhone until then.")
      #expect(
        CaregiverFlow.codeRefusal(MembershipError.invalidInvite)
          == "This invite can’t be used. Ask your partner for a new code.")
      #expect(
        SharingTexts.create
          == "Only iPhones in this log can read it. A new iPhone gets the key from another iPhone "
          + "in the log. If every iPhone with this log and every backup is gone, nobody can get it "
          + "back.")
      #expect(
        CaregiverFlow.removedMessage("Sage")
          == "Sage keeps what’s already on their iPhones and gets nothing new. For a new key, end "
          + "sharing and share again.")
      #expect(
        CaregiverFlow.switchMessage
          == "Shared logs are now encrypted, so only your iPhones can read them. Share yours again: "
          + "one of you starts it, the other scans the code. All your entries are on this iPhone. "
          + "The old copy on the server isn’t encrypted. It’s deleted after 30 days.")
    }

    @Test func endAsksAndAnOldCodeIsExplained() async throws {
      #expect(
        SharingTexts.end
          == "Every iPhone stops syncing and keeps its entries. The copy on the server is deleted "
          + "and can’t be brought back. Entries another iPhone hasn’t sent yet stay on that iPhone.")
      let guest = EncryptedAppPhone(PretendLogServer())
      await guest.scan(String(repeating: "a1", count: 16))
      #expect(
        guest.flow.message
          == "That iPhone has an older version of Changelog. Update it, then show a new code.")
    }

    /// VoiceOver hears all that the row shows, each as a sentence of its own.
    @Test func problemsAreSpoken() {
      func spoken(_ diagnostics: SyncDiagnostics) -> String {
        let status = SharingStatus(
          phase: .active,
          roster: [
            .init(displayName: "Robin", isSelf: true, isOwner: true),
            .init(displayName: "Sage", isSelf: false, isOwner: false),
          ], diagnostics: diagnostics)
        return status.spokenValue
      }
      let problems: [(SyncDiagnostics, [String])] = [
        (
          SyncDiagnostics(lastSync: .now, integrityConflictCount: 1, status: .synced),
          ["Shared with Sage · Sync conflict. ", "1 conflict · This iPhone kept its copy."]
        ),
        (
          SyncDiagnostics(lastSync: .now, unreadableCount: 1, status: .synced),
          ["Shared with Sage", ". 1 save from the shared log can’t be read on this iPhone."]
        ),
        (
          SyncDiagnostics(
            lastSync: .now, pendingCount: 2, lastErrorCode: SyncFailure.keyMissing.rawValue,
            status: .failed),
          ["Shared with Sage · Couldn’t sync. ", "2 entries waiting"]
        ),
      ]
      for (diagnostics, parts) in problems {
        let text = spoken(diagnostics)
        for part in parts { #expect(text.contains(part), "\(text)") }
        #expect(!text.lowercased().contains("locked") && !text.contains("\n"))
      }
    }

    /// What is announced while a log comes back is what the page says.
    @Test func returnWithoutTheKeySaysSo() async throws {
      let server = PretendLogServer()
      let owner = EncryptedAppPhone(server)
      await owner.create()
      let phone = EncryptedAppPhone(server, account: owner.phone.account)
      let log = try #require(owner.member).log
      phone.phone.keep(owner.phone.key(of: log), for: log)
      await phone.flow.refresh()
      let offered = try #require(phone.flow.offeredLogs.first)
      phone.phone.keep(nil, for: log)
      await phone.flow.useLog(offered)
      #expect(phone.member == nil && phone.flow.logReturn.problem == .keyMissing)
      #expect(phone.flow.logReturn.event?.message == "Loading paused")
      #expect(phone.flow.message == nil || phone.flow.message == CaregiverFlow.lostKeyMessage)
    }
  }
#endif
