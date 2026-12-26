#if DEBUG
  import Foundation
  import Synchronization
  import Testing

  @testable import Core

  /// A push, the time iOS gives, and what goes up when either runs out.
  extension PracticeLiveSyncTests {
    @Test func interruptedEraseKeepsLiveWidgetDataFromReturning() throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let marker = directory.appending(path: "PhoneErase")
      try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
      let container = directory.appending(path: "widget")
      let member = SyncPolicy.$realDataOverride.withValue(false) {
        PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
      }
      let events = [CareEvent(kind: .diaper(.wet))]
      let times = WidgetSnapshot(summary: Core.Summary(events: events), generatedAt: .now)
      let known = (times: times, shared: UUID())
      try PhoneErase.recordDirectory.withValue(marker) {
        let published = try PracticeWidgetPublication.publish(
          events, member: member, pending: false, in: container,
          reload: { Issue.record("Reloaded after interrupted erase") })
        let publishedKnown = try PracticeWidgetPublication.publishKnown(
          known, member: member, in: container)
        let containerAbsent = try LocalErase.isAbsent(container)
        #expect(!published)
        #expect(!publishedKnown)
        #expect(containerAbsent)
      }
      #expect(
        try PracticeWidgetPublication.publish(
          events, member: member, pending: false, in: container, reload: {}))
      #expect(try PracticeWidgetPublication.publishKnown(known, member: member, in: container))
      let scope = CareWidgetFile.Member(user: member.user, log: member.log, join: member.join)
      #expect(try CareWidgetFile.known(for: scope, in: container)?.shared == known.shared)
    }

    @Test func eraseWarningUsesOnlyCurrentMembershipRole() throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let user = UUID()
      let flow = makeFlow(PracticeLiveSync { _, _ in nil }, directory: directory, user: user)
      flow.page = .home
      #expect(flow.ownerBeforeErase == nil)
      flow.page = .owner
      #expect(flow.ownerBeforeErase == true)
      flow.page = .joined(conflicts: nil)
      #expect(flow.ownerBeforeErase == false)
      flow.page = .home
      try flow.scope().file.write(
        CaregiverMembershipRecord(logID: UUID(), joinID: UUID(), completed: true, wasOwner: true))
      #expect(flow.ownerBeforeErase == true)
      flow.sharingEnded = true
      #expect(flow.ownerBeforeErase == nil)
      flow.sharingEnded = false
      flow.recordedUser = UUID()
      #expect(flow.ownerBeforeErase == nil)
    }

    @Test func wakeUploadsWhatWasSavedOfflineAndTimersOnlyOnceStopped() async throws {
      try await withSharedPhone { member, directory, server in
        server.pageFailure = .offline
        let phone = try launch(member, in: directory, server: server)
        let diaper = try await phone.save(.dirty, in: directory)
        try await wait { phone.time.givenBack == 1 }
        let timer = try await phone.save(.startNursing, in: directory)
        try await wait { phone.time.givenBack == 2 }
        #expect(server.uploads.isEmpty)
        #expect(try await notSent(phone, member, server) == [diaper])
        await phone.live.stop()

        server.pageFailure = nil
        let woken = try launch(member, in: directory, server: server)
        try await woken.wake()
        #expect(server.uploads == [diaper])
        #expect(try await woken.store.journal.load().map(\.id) == [diaper, timer])
        // Stopped, the session goes up whole.
        let stop = try await woken.save(.stopNursing, in: directory)
        try await wait { woken.time.givenBack == 1 }
        #expect(server.uploads == [diaper, timer, stop])
        await woken.live.stop()
      }
    }

    @Test func wakeUploadsNothingOnceSharingEndedOrAnEraseIsUnfinished() async throws {
      try await withSharedPhone { member, directory, server in
        server.pageFailure = .offline
        let phone = try launch(member, in: directory, server: server)
        _ = try await phone.save(.wet, in: directory)
        try await wait { phone.time.givenBack == 1 }
        await phone.live.stop()

        // An unfinished erase hides the account, as LiveMembershipClient does.
        server.pageFailure = nil
        let pages = server.pages
        let hidden = try launch(member, in: directory, server: server, signedIn: false)
        try await hidden.wake()
        // Its mark alone is enough: not even a membership check, whatever the account says.
        let marked = try launch(member, in: directory, server: server)
        server.checkingMembership = false
        let marker = directory.appending(path: "PhoneErase")
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
        try Data([0]).write(to: marker.appending(path: "pending.json"))
        try await PhoneErase.recordDirectory.withValue(marker) {
          try await marked.wake()
          #expect(marked.flow.liveMembership == nil)
          try await marked.flow.restoreForPush()
          await marked.live.start(flow: marked.flow, member: member)
          #expect(!marked.live.isReady(for: marked.flow))
          #expect(await marked.live.fetch(flow: marked.flow) == .noData)
        }
        #expect(marked.flow.liveMembership == member && !server.checkingMembership)
        #expect(server.pages == pages && server.uploads.isEmpty)

        server.pageFailure = .unauthorized
        server.status = .success(.none)
        let ended = try launch(member, in: directory, server: server)
        try await ended.wake()
        #expect(server.uploads.isEmpty)

        // Sharing stopped on this phone: the server is back, the answer is gone.
        server.pageFailure = nil
        server.status = .success(.active)
        try await ended.store.journal.stopSharing()
        let left = try launch(member, in: directory, server: server)
        try await left.wake()
        #expect(left.flow.liveMembership == nil && server.uploads.isEmpty)
      }
    }

    @Test func offlineShortcutSaveCountsAsWaitingAtOnce() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        try await phone.open()
        try await wait { phone.live.diagnostics?.lastSync != nil && server.callbacks != nil }
        #expect(phone.store.aggregateSyncStatus == .synced)
        // A partner's entry just came down, the Timeline hasn't read it yet. It isn't waiting.
        server.rows = [try row()]
        try await SyncSession.live(
          journal: phone.store.journal, transport: server, scope: member.scope,
          caregiverID: member.join
        ).synchronize(only: [])
        #expect(phone.store.events.isEmpty)
        var online: CheckedContinuation<Void, Never>?
        server.beforeMembership = {
          guard online == nil else { return }
          await withCheckedContinuation { online = $0 }
        }
        server.pageFailure = .offline
        let id = try await phone.save(.wet, in: directory)
        try await wait { online != nil }
        @MainActor func isWaiting() -> Bool {
          phone.store.pendingSyncCount == 1 && phone.store.syncStatus(for: id) == .waiting
            && phone.store.aggregateSyncStatus == .waiting
        }
        #expect(isWaiting() && phone.store.unsentEntry(id).savedAt != nil)
        online?.resume()
        try await wait { phone.time.givenBack == 1 }
        #expect(isWaiting() && server.uploads.isEmpty)
        server.pageFailure = nil
        try await phone.wake()
        #expect(server.uploads == [id] && phone.store.pendingSyncCount == 0)
        #expect(phone.store.aggregateSyncStatus == .synced)
        await phone.live.stop()
      }
    }

    @Test func refusedTimeStillTriesTheUpload() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        // UIKit answers `.invalid` and never calls back.
        var asked = 0
        phone.live.uploadTime = { _ in
          asked += 1
          return {}
        }
        let id = try await phone.save(.wet, in: directory)
        try await wait { server.uploads == [id] }
        #expect(asked == 1)
        await phone.live.stop()
      }
    }

    /// The server has the row, the phone never heard. The next wake sends it again and it stays one.
    @Test func timeOutAfterTheServerStoredTheRowLeavesOneRow() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        var canceled = false
        server.afterUpload = {
          defer { canceled = Task.isCancelled }
          try await Task.sleep(for: .seconds(60))
        }
        let id = try await phone.save(.wet, in: directory)
        try await wait { server.uploads == [id] }
        phone.time.runOut?()
        try await wait { canceled }
        #expect(try await notSent(phone, member, server) == [id])

        server.afterUpload = nil
        let woken = try launch(member, in: directory, server: server)
        try await woken.wake()
        #expect(server.uploads == [id, id] && server.stored == [id])
        #expect(try await notSent(woken, member, server).isEmpty)
        #expect(try await woken.store.journal.load().map(\.id) == [id])
        await woken.live.stop()
      }
    }

    @Test func expiryRacingCompletionGivesTheTimeBackOnce() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        server.afterUpload = { await phone.time.runOut?() }
        _ = try await phone.save(.wet, in: directory)
        try await wait { phone.time.givenBack == 1 }
        try await Task.sleep(for: .milliseconds(50))
        phone.time.runOut?()
        #expect(phone.time.asked == 1 && phone.time.givenBack == 1)
        await phone.live.stop()
      }
    }

    @Test func expiredSaveLeavesTheNextSaveAndTheWakeRunning() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        var hanging = false
        server.beforeUpload = {
          guard !hanging else { return }
          hanging = true
          try await Task.sleep(for: .seconds(60))
        }
        let first = try await phone.save(.wet, in: directory)
        let expire = try #require(phone.time.runOut)
        try await wait { hanging }
        let second = try await phone.save(.dirty, in: directory)
        let push = Task { try await phone.wake() }
        try await Task.sleep(for: .milliseconds(20))
        expire()
        try await push.value
        try await wait { phone.time.givenBack == 2 }
        #expect(phone.time.asked == 2 && server.uploads.sorted() == [first, second].sorted())
        await phone.live.stop()
      }
    }

    /// "Couldn't save" holds in this run. After a restart the entry is in the log on disk, as in the
    /// reopened app.
    @Test func unverifiedSaveWaitsForARestart() async throws {
      try await withSharedPhone { member, directory, server in
        let broken = Mutex(false)
        let url = directory.appending(path: "private/events.jsonl")
        let journal = Journal(url: url) { url, offset in
          if broken.withLock({ $0 }) { return Data() }
          let file = try FileHandle(forReadingFrom: url)
          defer { try? file.close() }
          try file.seek(toOffset: offset)
          return try file.readToEnd() ?? Data()
        }
        let phone = try launch(member, in: directory, server: server, journal: journal)
        await phone.store.refresh()
        broken.withLock { $0 = true }
        #expect(await !phone.store.save(.diaper(.wet)))
        broken.withLock { $0 = false }
        let unsure = try #require(phone.store.failures.first).id
        let sure = try await phone.save(.dirty, in: directory)
        try await wait { phone.time.givenBack == 1 }
        try await phone.wake()
        #expect(server.uploads == [sure])
        await phone.live.stop()

        let woken = try launch(member, in: directory, server: server)
        try await woken.wake()
        #expect(server.uploads == [sure, unsure])
        await woken.live.stop()
        let reopened = try launch(member, in: directory, server: server)
        await reopened.store.refresh()
        #expect(reopened.store.verifiedLiveIDs == [sure, unsure])
      }
    }

    /// The save landed, reading it back into the store failed. The store's list is old then.
    @Test func wakeSendsWhatAnUnreadableStoreMissed() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        await phone.store.refresh()
        let event = CareEvent(kind: .diaper(.wet), by: member.join)
        try await phone.store.journal.append(event)
        phone.store.unavailable()
        try await phone.wake()
        #expect(server.uploads == [event.id])
        await phone.live.stop()
      }
    }

    /// An entry from a newer app is counted, never sent back. What waits here still goes up.
    @Test func wakeCountsAnUnreadableEntryAndStillUploads() async throws {
      try await withSharedPhone { member, directory, server in
        let sent = try row()
        let line = sent.line.replacingOccurrences(of: "wet", with: "future")
        server.rows = [SyncRow(cursor: sent.cursor, line: line)]
        server.pageFailure = .offline
        let phone = try launch(member, in: directory, server: server)
        let id = try await phone.save(.wet, in: directory)
        try await wait { phone.time.givenBack == 1 }
        server.pageFailure = nil
        try await phone.wake()
        #expect(server.uploads == [id] && phone.store.newerEntries == .count(1))
        server.beforeUpload = { throw SyncFailure.offline }
        _ = try await phone.save(.dirty, in: directory)
        #expect(phone.store.events.count == 2 && phone.store.newerEntries == .count(1))
        await phone.live.stop()
      }
    }

    @Test func wakeSendsNothingWhenTheJournalCannotBePrepared() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        let event = CareEvent(kind: .diaper(.wet), by: member.join)
        try await phone.store.journal.append(event)
        phone.live.prepareJournal = { journal in
          #expect(journal === phone.store.journal)
          throw JournalError.verificationFailed
        }
        #expect(try await phone.live.wake(flow: phone.flow) == .failed)
        #expect(server.pages == 0 && server.uploads.isEmpty)
        #expect(try await notSent(phone, member, server) == [event.id])
        // Sharing ends while it prepares.
        phone.live.prepareJournal = { _ in phone.flow.eligibleMembership = nil }
        #expect(try await phone.live.wake(flow: phone.flow) == .noData)
        #expect(server.pages == 0 && server.uploads.isEmpty)
        phone.live.prepareJournal = { _ in }
        try await phone.wake()
        #expect(server.uploads == [event.id])
        await phone.live.stop()
      }
    }

    /// The line is on disk, the read that verifies it hasn't come back.
    @Test func wakeDuringASaveSendsOnlyTheOlderEntry() async throws {
      try await withSharedPhone { member, directory, server in
        server.pageFailure = .offline
        let phone = try launch(member, in: directory, server: server)
        let older = try await phone.save(.dirty, in: directory)
        try await wait { phone.time.givenBack == 1 }
        // A journal of its own on the same file, so the gate holds the save and not the wake.
        let landed = Mutex(false)
        let verify = DispatchSemaphore(value: 0)
        let gated = Journal(url: directory.appending(path: "private/events.jsonl")) { url, offset in
          landed.withLock { $0 = true }
          _ = verify.wait(timeout: .now() + 5)
          return try Data(Data(contentsOf: url).dropFirst(Int(offset)))
        }
        let store = QuickLogStore(journal: gated, publisher: .discarding)
        store.sharing = phone.flow
        phone.live.store = store
        await store.refresh()
        server.pageFailure = nil
        let save = Task { await store.save(.diaper(.wet)) }
        try await wait { landed.withLock { $0 } }
        let push = Task { try await phone.wake() }
        // Two journals on one folder must not write at once: let the pass finish first.
        try await wait { phone.live.entries.count == 2 }
        #expect(store.phase == .working && server.uploads == [older])
        verify.signal()
        #expect(await save.value)
        try await push.value
        try await phone.wake()
        #expect(server.uploads == [older, try #require(store.events.last).id])
        await phone.live.stop()
      }
    }

    @Test func nothingGoesUpWithoutTheStore() async throws {
      try await withSharedPhone { member, directory, server in
        let phone = try launch(member, in: directory, server: server)
        try await phone.store.journal.append(CareEvent(kind: .diaper(.wet), by: member.join))
        phone.live.store = nil
        try await phone.wake()
        #expect(server.pages > 0 && server.uploads.isEmpty)
        await phone.live.stop()
      }
    }
  }
#endif
