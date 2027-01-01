#if DEBUG
  import Core
  import Foundation
  import Testing

  /// A new start without the key: the owner ends the old log, a partner leaves it.
  @MainActor
  struct GiveUpLogTests {
    /// Where the phone stands when its person gives up.
    enum Stand: CaseIterable { case offered, chosen, sharing }

    private struct Case {
      let all: KeylessPhone
      let phone: EncryptedAppPhone
      let wait: KeyWait
      let entries: Data?
      /// A log of someone else that must stay as it is.
      let other: UUID

      @MainActor var gone: Bool {
        let log = all.server.state.logs[all.log]
        return log?.members.contains { $0.user == phone.phone.account } != true
      }
      @MainActor var untouched: Bool {
        (try? Data(contentsOf: phone.journalFile)) == entries
          && all.server.state.logs[other]?.members.count == 1
      }
    }

    private func make(_ stand: Stand, owns: Bool) async throws -> Case {
      let all = try await KeylessPhone(ownersPhone: owns)
      let someone = EncryptedAppPhone(all.server)
      await someone.create(name: "Alex")
      var phone = all.phone
      switch stand {
      case .offered: try await phone.log()
      case .chosen: try await all.choose()
      case .sharing:
        phone = owns ? all.owner : all.partner
        all.loseKey(on: phone)
      }
      let wait = try stand == .sharing ? #require(phone.flow.sharingKeyWait) : all.wait()
      return Case(
        all: all, phone: phone, wait: wait, entries: try? Data(contentsOf: phone.journalFile),
        other: try #require(someone.member).log)
    }

    @Test(arguments: Stand.allCases, [true, false])
    func endsOrLeavesAndOpensCreate(_ stand: Stand, _ owns: Bool) async throws {
      let one = try await make(stand, owns: owns)
      let flow = one.phone.flow
      let question = try #require(await flow.askGiveUp(one.wait))
      #expect(question.owns == owns && !one.gone)
      #expect(await flow.giveUp(question) == .done)
      #expect(one.gone && one.untouched && flow.startsNewLog)
      #expect((one.all.server.state.logs[one.all.log] == nil) == owns)
      #expect(flow.pendingReturn == nil && one.phone.member == nil)
      await flow.submit(name: "Robin")
      #expect(one.phone.member != nil && one.phone.member?.log != one.all.log)
    }

    @Test(arguments: ["log_status", "my_logs", "members"], Stand.allCases)
    func offlineChangesNothing(_ function: String, _ stand: Stand) async throws {
      let one = try await make(stand, owns: false)
      let flow = one.phone.flow
      let question = try #require(await flow.askGiveUp(one.wait))
      one.phone.wire.before[function] = { throw URLError(.notConnectedToInternet) }
      #expect(await flow.giveUp(question) == .stopped)
      #expect(!one.gone && one.untouched && !flow.startsNewLog)
      let text = try #require(flow.logReturn.notice?.text)
      #expect((text == SharingTexts.giveUpUnsure) == (function == "members"))
      one.phone.wire.before = [:]
      #expect(await flow.giveUp(try #require(await flow.askGiveUp(one.wait))) == .done)
    }

    /// The request arrived, and only its answer got lost.
    @Test(arguments: [true, false], Stand.allCases)
    func lostAnswerStillCounts(_ owns: Bool, _ stand: Stand) async throws {
      let one = try await make(stand, owns: owns)
      let flow = one.phone.flow
      let question = try #require(await flow.askGiveUp(one.wait))
      one.phone.wire.after[owns ? "logs" : "members"] = {
        throw URLError(.networkConnectionLost)
      }
      #expect(await flow.giveUp(question) == .done)
      #expect(one.gone && one.untouched)
    }

    /// The app ends around each request. The next launch shows what the server has.
    @Test(arguments: [true, false], Stand.allCases)
    func killedAnywhereIsConsistent(_ owns: Bool, _ stand: Stand) async throws {
      for (step, arrives) in (1...4).flatMap({ [($0, false), ($0, true)] }) {
        let one = try await make(stand, owns: owns)
        let question = try #require(await one.phone.flow.askGiveUp(one.wait))
        one.phone.wire.relaunch()
        one.phone.wire.end = (step, arrives)
        _ = await one.phone.flow.giveUp(question)
        one.phone.launch()
        await one.phone.flow.refresh()
        let flow = one.phone.flow
        #expect(one.untouched, "Step \(step)")
        if one.gone {
          #expect(one.phone.member == nil && flow.offeredLogs.isEmpty, "Step \(step)")
          #expect(flow.pendingReturn == nil, "Step \(step)")
        } else {
          let waits = flow.waitsForKey || flow.sharingKeyWait != nil || !flow.offeredLogs.isEmpty
          #expect(waits, "Step \(step)")
        }
      }
    }

    @Test(arguments: Stand.allCases)
    func keyThatArrivesJustBeforeStopsIt(_ stand: Stand) async throws {
      let one = try await make(stand, owns: true)
      let flow = one.phone.flow
      let question = try #require(await flow.askGiveUp(one.wait))
      one.phone.wire.before["log_status"] = {
        one.phone.phone.keep(one.all.key, for: one.all.log, in: "iCloud")
      }
      #expect(await flow.giveUp(question) == .stopped)
      #expect(!one.gone && !flow.startsNewLog)
      switch stand {
      case .offered: #expect(flow.offeredLogs.map(\.key) == [.here])
      case .chosen: #expect(one.phone.member?.log == one.all.log)
      case .sharing: #expect(flow.message == "The key is on this iPhone.")
      }
    }

    @Test func unreadableKeychainStopsIt() async throws {
      let one = try await make(.offered, owns: true)
      let flow = one.phone.flow
      let question = try #require(await flow.askGiveUp(one.wait))
      one.phone.phone.lock()
      #expect(await flow.giveUp(question) == .stopped)
      #expect(!one.gone && flow.logReturn.notice?.text == SharingTexts.keyUnreadable)
      #expect(await flow.askGiveUp(one.wait) == nil)
      #expect(!one.all.server.calls.contains("logs"))
    }

    @Test func changedRoleAsksAgain() async throws {
      let one = try await make(.offered, owns: false)
      let flow = one.phone.flow
      let asked = try #require(await flow.askGiveUp(one.wait))
      let wrong = CaregiverFlow.GiveUp(log: asked.log, owns: true)
      #expect(await flow.giveUp(wrong) == .asks(asked))
      #expect(!one.gone && !one.all.server.calls.contains("logs"))
    }

    /// Someone else ended the log already.
    @Test func goneLogOpensNothingToGiveUp() async throws {
      let one = try await make(.chosen, owns: false)
      one.all.server.remove(one.phone.phone.account, from: one.all.log)
      #expect(await one.phone.flow.askGiveUp(one.wait) == nil)
      #expect(one.phone.flow.pendingReturn == nil && one.untouched)
      #expect(one.phone.flow.offeredLogs.isEmpty)
    }

    /// Another account, or none, between the question and the answer.
    @Test(arguments: [nil, UUID()])
    func otherAccountGivesUpNothing(_ account: UUID?) async throws {
      let one = try await make(.offered, owns: true)
      let flow = one.phone.flow
      let question = try #require(await flow.askGiveUp(one.wait))
      one.phone.wire.account = account
      let calls = one.all.server.calls.count
      #expect(await flow.giveUp(question) == .stopped)
      #expect(one.all.server.calls.count == calls)

      one.phone.wire.account = one.phone.phone.account
      await flow.refresh()
      one.phone.wire.before["log_status"] = { one.phone.wire.account = account }
      #expect(await flow.giveUp(question) == .stopped)
      #expect(!one.all.server.calls.contains("logs"))
    }
  }
#endif
