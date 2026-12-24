import Foundation
import Testing

@testable import Core

struct SyncTransportTests {
  @Test func exitRequiresMatchingRoleLogAndEnrollment() async throws {
    let hub = InMemorySyncHub()
    let owner = hub.endpoint(phone: SyncSession.youID)
    let guest = hub.endpoint(phone: SyncSession.partnerID)
    let log = hub.logID
    await #expect(throws: SyncFailure.unauthorized) {
      try await owner.leave(logID: log, joinID: SyncSession.youID)
    }
    await #expect(throws: SyncFailure.unauthorized) {
      try await guest.removeMember(logID: log, userID: SyncSession.youID, joinID: SyncSession.youID)
    }
    await #expect(throws: SyncFailure.unauthorized) {
      try await owner.removeMember(logID: log, userID: SyncSession.partnerID, joinID: UUID())
    }
    await #expect(throws: SyncFailure.unauthorized) { try await guest.deleteLog(logID: log) }
    await #expect(throws: SyncFailure.unauthorized) { try await owner.deleteLog(logID: UUID()) }
    #expect(try await owner.membership(logID: log) == .owner)
    #expect(try await guest.membership(logID: log) == .active)
    await #expect(throws: SyncFailure.unauthorized) { try await guest.endSharing(logID: log) }
    try await owner.endSharing(logID: log)
    try await owner.endSharing(logID: log)
    for phone in [owner, guest] {
      #expect(try await phone.membership(logID: log) == .none)
      await #expect(throws: SyncFailure.unauthorized) { try await phone.upload([]) }
      await #expect(throws: SyncFailure.unauthorized) { try await phone.catchUp(after: nil) }
    }
    try await owner.deleteLog(logID: log)
    await #expect(throws: SyncFailure.unauthorized) { try await owner.endSharing(logID: log) }
  }

  @Test func phonesConvergeWithoutEchoingOrDuplicatingRecords() async throws {
    try await withJournalFile { url in
      let hub = InMemorySyncHub()
      let first = hub.endpoint(phone: SyncSession.youID)
      let second = hub.endpoint(phone: SyncSession.partnerID)
      let directory = url.deletingLastPathComponent()
      let local = try SyncSession.practice(directory: directory, transport: first)
      let partner = try SyncSession.practice(
        directory: directory.appendingPathComponent("second"), transport: second,
        caregiverID: SyncSession.partnerID)
      try await local.prepare()
      try await partner.prepare()
      let milk = CareEvent(kind: .bottle(amount: nil), by: local.caregiverID)
      try await local.journal.append(milk)
      try await local.synchronize()
      let lines = try await second.catchUp(after: nil)
      #expect(try await second.upload(lines.lines).contains(milk.id))
      #expect(try await first.catchUp(after: lines.cursor).lines.isEmpty)
      let dirty = CareEvent(kind: .diaper(.dirty), by: partner.caregiverID)
      try await partner.journal.append(dirty)
      #expect(try await partner.synchronize().status(for: milk.id) == .synced)
      #expect(try await local.synchronize().status(for: dirty.id) == .synced)
      let events = try await local.journal.load()
      #expect(
        try await Timeline(events: partner.journal.load()).entries
          == Timeline(events: events).entries)
      let all = try await second.catchUp(after: nil).lines
      #expect(all.count == events.count)
      #expect(try await local.journal.merge(all) == MergeResult(duplicates: all.count))
    }
  }

  @Test func opaquePendingRecordsKeepTheirBytesAndResumeAfterRelaunch() async throws {
    try await withJournalFile { url in
      let hub = InMemorySyncHub()
      let endpoint = hub.endpoint(phone: SyncSession.youID)
      let directory = url.deletingLastPathComponent()
      let session = try SyncSession.practice(directory: directory, transport: endpoint)
      try await session.synchronize()
      let cursor = try await endpoint.catchUp(after: nil).cursor
      let line =
        #"{ "v":2,"id":"00000000-0000-4000-8000-000000000033","type":"future","by":null,"hlc":[2,0],"at":2 }"#
      #expect(try await session.journal.merge([line]).unknownKept == 1)
      let reopened = try SyncSession.practice(directory: directory, transport: endpoint)
      let pending = try await reopened.snapshot().pendingIDs
      #expect(pending.count == 1)
      #expect(try await reopened.synchronize(only: []).pendingIDs == pending)
      #expect(try await reopened.synchronize(only: pending).pendingCount == 0)
      #expect(try await endpoint.catchUp(after: cursor).lines == [line])
    }
  }
}

struct SyncStatusTests {
  @Test func catchUpDoesNotConfirmConflictingLocalBytes() async throws {
    try await withJournalFile { url in
      let hub = InMemorySyncHub()
      let spy = hub.endpoint(phone: SyncSession.partnerID)
      let session = try SyncSession.practice(
        directory: url.deletingLastPathComponent(),
        transport: hub.endpoint(phone: SyncSession.youID))
      try await session.synchronize()
      let local = CareEvent(kind: .diaper(.wet))
      let remote = CareEvent(id: local.id, kind: .diaper(.dirty))
      try await session.journal.append(local)
      let line = try #require(String(data: try Journal.line(for: remote), encoding: .utf8))
      _ = try await spy.upload([line])
      let state = try await session.synchronize(only: [])
      #expect(state.status(for: local.id) == .waiting)
      #expect(try await session.journal.integrityConflictCount() == 1)
    }
  }

  @Test func uploadAndCatchUpFaultsStaySeparateAcrossRetry() async throws {
    try await withJournalFile { url in
      let hub = InMemorySyncHub()
      let transport = hub.endpoint(phone: SyncSession.youID)
      let directory = url.deletingLastPathComponent()
      let session = try SyncSession.practice(directory: directory, transport: transport)
      try await session.synchronize()
      let older = try #require(try await session.journal.load().first)
      let local = CareEvent(kind: .diaper(.mixed), by: session.caregiverID)
      try await session.journal.append(local)
      let waiting = try await session.snapshot()
      #expect(waiting.status(for: older.id) == .synced)
      #expect(waiting.status(for: local.id) == .waiting && waiting.aggregate == .waiting)
      await hub.failNextUpload()
      let failed = try await session.synchronize()
      #expect(failed.status(for: older.id) == .synced)
      #expect(failed.status(for: local.id) == .failed && failed.aggregate == .failed)
      #expect(!failed.catchUpFailed)
      await hub.failNextCatchUp()
      let retry = try await session.synchronize()
      #expect(retry.status(for: local.id) == .synced && retry.aggregate == .synced)
      #expect(retry.catchUpFailed)
      let reopened = try SyncSession.practice(directory: directory, transport: transport)
      #expect(try await reopened.snapshot().status(for: local.id) == .synced)
      #expect(try await !session.synchronize().catchUpFailed)
    }
  }
}

struct AttributionTests {
  @Test func identifiesLoggerWithoutInventingLegacyAttribution() {
    let local = UUID()
    let remote = UUID()
    func name(_ author: UUID?) -> String? {
      Attribution.name(for: author, caregiverID: local, names: [remote: "Practice caregiver"])
    }
    #expect(name(local) == "you")
    #expect(name(remote) == "Practice caregiver")
    // An own entry from an earlier log looks the same: say nothing.
    #expect(name(UUID()) == nil)
    #expect(name(nil) == nil)
  }
}

struct SyncPolicyTests {
  @Test func practiceRejectsCSVEvenWhenPreviewedInALocalJournal() async throws {
    try await withJournalFile { url in
      let hub = InMemorySyncHub()
      let practice = try SyncSession.practice(
        directory: url.deletingLastPathComponent(),
        transport: hub.endpoint(phone: SyncSession.youID))
      let csv = """
        Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By
        Diaper,2026-01-05 15:20,,,,,Pee:large,,
        """
      let file = try HuckleberryCSV.parse(Data(csv.utf8), timeZone: .gmt)
      let preview = try await Journal(url: url).previewImport(file)
      await #expect(throws: JournalError.invalidLocation) {
        try await practice.journal.previewImport(file)
      }
      await #expect(throws: JournalError.invalidLocation) {
        try await practice.journal.confirmImport(preview)
      }
    }
  }

  @Test(.practiceSync) func practiceUploadsOnlyItsOwnJournalAndRealSyncIsBlocked() async throws {
    try await withJournalFile { url in
      let directory = url.deletingLastPathComponent()
      let real = Journal(url: directory.appendingPathComponent("CareJournal/events.jsonl"))
      let sentinel = CareEvent(kind: .note("Synthetic sentinel"))
      try await real.append(sentinel)
      let hub = InMemorySyncHub()
      let spy = hub.endpoint(phone: SyncSession.youID)
      #expect(!SyncPolicy.realDataEnabled)
      #expect(throws: SyncSessionError.realDataBlocked) {
        try SyncSession.real(directory: directory, transport: spy)
      }
      let practice = try SyncSession.practice(directory: directory, transport: spy)
      try await practice.prepare()
      let backup = try await real.eventsForBackup()
      await #expect(throws: JournalError.invalidLocation) {
        try await practice.journal.restore(backup)
      }
      let seeds = try await practice.journal.load()
      #expect(!seeds.isEmpty && seeds.allSatisfy { $0.by == SyncSession.partnerID })
      let own = CareEvent(kind: .diaper(.wet), by: practice.caregiverID)
      try await practice.journal.append(own)
      try await practice.synchronize()
      let uploaded = try await spy.catchUp(after: nil).lines
      #expect(Set(uploaded.compactMap(Journal.remoteID)) == Set(seeds.map(\.id) + [own.id]))
      #expect(!uploaded.joined().contains(sentinel.id.uuidString.lowercased()))
      #expect(try await real.pendingIDs() == [sentinel.id])
    }
  }

  enum Alias: CaseIterable { case hardLink, symbolicLink, directoryLink }

  @Test(arguments: Alias.allCases)
  func linkedRealJournalCannotServeAsPracticeUploadSource(alias: Alias) async throws {
    try await withJournalFile { url in
      let manager = FileManager.default
      let directory = url.deletingLastPathComponent()
      let realURL = directory.appendingPathComponent("CareJournal/events.jsonl")
      try await Journal(url: realURL).append(CareEvent(kind: .note("Synthetic sentinel")))
      let practiceDirectory = directory.appendingPathComponent("PracticeJournal")
      if alias == .directoryLink {
        try manager.createSymbolicLink(
          at: practiceDirectory, withDestinationURL: realURL.deletingLastPathComponent())
      } else {
        try manager.createDirectory(at: practiceDirectory, withIntermediateDirectories: false)
        let link = practiceDirectory.appendingPathComponent("events.jsonl")
        if alias == .hardLink {
          try manager.linkItem(at: realURL, to: link)
        } else {
          try manager.createSymbolicLink(at: link, withDestinationURL: realURL)
        }
      }
      let spy = InMemorySyncHub().endpoint(phone: SyncSession.youID)
      let session = try SyncSession.practice(directory: directory, transport: spy)
      await #expect(throws: JournalError.invalidLocation) { try await session.synchronize() }
      #expect(try await spy.catchUp(after: nil).lines.isEmpty)
    }
  }
}
