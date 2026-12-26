import Core
import Foundation
import Synchronization
import Testing

final class SnapshotProbe: Sendable {
  enum Call: Equatable {
    case write(feed: Date?, diaper: Date?)
    case reload
  }

  private let storage = Mutex<[Call]>([])
  private let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let written = Mutex<WidgetSnapshot?>(nil)
  private let queue = DispatchQueue(label: "SnapshotProbe")
  var calls: [Call] { queue.sync { storage.withLock { $0 } } }
  var snapshot: WidgetSnapshot? { queue.sync { written.withLock { $0 } } }

  deinit { try? FileManager.default.removeItem(at: container) }

  func publisher(failingWrite: Bool = false, suite: String? = nil) -> SnapshotPublisher {
    SnapshotPublisher(
      write: { snapshot in
        self.storage.withLock {
          $0.append(.write(feed: snapshot.lastFeedStart, diaper: snapshot.lastDiaper))
        }
        if failingWrite { throw CocoaError(.fileWriteOutOfSpace) }
        try CareWidgetFile.write(snapshot, in: self.container)
        self.written.withLock { $0 = snapshot }
      },
      reload: {
        do {
          let readable = try #require(try CareWidgetFile.read(in: self.container))
          #expect(readable == self.written.withLock { $0 })
        } catch { Issue.record(error) }
        self.storage.withLock { $0.append(.reload) }
      },
      preferences: {
        SnapshotPublisher.preferences(
          in: suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard)
      }, queue: queue)
  }
}

extension CareWidgetFileTests {
  /// Installed widgets read these files on their own, so the switch must hide the real journal there too.
  @Test func practiceHidesTheRealJournalEvenIfItSavesAgain() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let events = [
      CareEvent(date: .now, kind: .nursingStart(side: .left)),
      CareEvent(date: .now, kind: .diaper(.wet)),
    ]
    let real = WidgetSnapshot(summary: Summary(events: events), generatedAt: .now)
    try CareWidgetFile.select(.real, in: container) {}
    try CareWidgetFile.write(real, in: container)
    #expect(try CareWidgetFile.selectedSnapshot(in: container)?.runningFeedStart != nil)

    var reloads = 0
    try CareWidgetFile.select(.practice, in: container) { reloads += 1 }
    #expect(reloads == 1)
    for _ in 0..<2 {
      let entry = CareWidgetProvider { try CareWidgetFile.selectedSnapshot(in: container) }
        .entry(isPreview: false)
      guard case .ready(let shown) = entry.content else {
        Issue.record("Practice must show its own empty journal")
        return
      }
      #expect(shown.practice == true)
      #expect(
        shown.runningFeedStart == nil && shown.lastFeedStart == nil && shown.lastDiaper == nil)
      try CareWidgetFile.write(real, in: container)
    }
  }
}

struct CareWidgetFileTests {
  private let member = CareWidgetFile.Member(user: UUID(), log: UUID(), join: UUID())

  @Test(arguments: [true, false])
  func eraseDropsBoundSelectionButKeepsIsolatedDemo(practice: Bool) throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    _ = try CareWidgetFile.selectMember(
      member, practice: practice, in: container, normalLaunch: true)
    try CareWidgetFile.erase(in: container)
    #expect(try CareWidgetFile.selection(in: container) == nil)
    try CareWidgetFile.select(.practice, in: container) {}
    try CareWidgetFile.erase(in: container)
    #expect(try CareWidgetFile.selection(in: container)?.mode == .practice)
  }

  @Test func missingAppGroupIsUnavailable() {
    let entry = CareWidgetProvider { try CareWidgetFile.selectedSnapshot(in: nil) }
      .entry(isPreview: false)
    guard case .unavailable = entry.content else {
      Issue.record("Missing App Group must not look like an empty journal")
      return
    }
    #expect(entry.retryDate != nil)
  }

  @Test func coldPublicationRequiresExistingNormalSelection() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    func select(_ mode: CareWidgetFile.Mode, normalLaunch: Bool = false) throws -> Bool {
      try CareWidgetFile.selectForPublication(mode, in: container, normalLaunch: normalLaunch)
    }

    #expect(try !select(.real))
    #expect(try !select(.membershipPractice))
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == nil)
    try CareWidgetFile.select(.practice, in: container) {}
    #expect(try !select(.real))
    #expect(try !select(.membershipPractice))
    #expect(try CareWidgetFile.selectedSnapshot(in: container)?.practice == true)

    #expect(try select(.real, normalLaunch: true))
    #expect(try select(.membershipPractice))
    #expect(try !select(.membershipPractice))
    #expect(try select(.real))
    #expect(try !select(.practice))

    let url = container.appending(path: "Library/Application Support/WidgetMode/mode.json")
    let corrupt = Data("invalid".utf8)
    try corrupt.write(to: url)
    #expect(throws: DecodingError.self) { try select(.real) }
    #expect(throws: DecodingError.self) { try select(.membershipPractice) }
    #expect(try Data(contentsOf: url) == corrupt)
    #expect(try select(.membershipPractice, normalLaunch: true))
    try FileManager.default.removeItem(at: url)
    #expect(try select(.real, normalLaunch: true))
  }

  @Test(.practiceSync) func practiceWidgetHoldsFutureCorrectionUntilEligible() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let now = Date(timeIntervalSince1970: 1_767_582_000)
    let diaper = CareEvent(date: now, kind: .diaper(.wet))
    let corrected = now.addingTimeInterval(-300)
    let future = CareEvent(
      date: now,
      kind: .correction(
        entryID: diaper.id, replacement: .diaper(date: corrected, kind: .wet), observed: [diaper.id]
      ),
      hlc: .init(wall: 1_767_582_000_000 + 25 * 3_600_000, counter: 0))
    let events = [diaper, future]
    _ = try CareWidgetFile.selectMember(member, in: container, normalLaunch: true)
    func write(_ time: Date) throws -> Bool {
      try CareWidgetFile.writePractice(
        events, for: member, hasPendingUploads: false, in: container, now: time)
    }
    #expect(try write(now))
    #expect(try CareWidgetFile.selectedSnapshot(in: container)?.lastDiaper == now)
    #expect(try !write(now + 60))
    #expect(try write(now + 26 * 3_600))
    #expect(try CareWidgetFile.selectedSnapshot(in: container)?.lastDiaper == corrected)
  }

  private func knownTimes(_ member: CareWidgetFile.Member) -> CareWidgetFile.Known {
    let times = WidgetSnapshot(
      practiceRunningFeedStart: nil, lastFeedStart: .now, lastDiaper: nil, generatedAt: .now,
      practice: false)
    return CareWidgetFile.Known(member: member, times: times, shared: UUID())
  }

  @Test(.practiceSync) func onlyMembershipModeReadsPushedTimes() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let local = WidgetSnapshot(summary: Summary(events: []), generatedAt: .distantPast)
    let now = Date(timeIntervalSince1970: 1_767_582_000)
    let feed = CareEvent(date: now, kind: .nursingStart(side: .left))
    try CareWidgetFile.write(local, in: container)
    #expect(
      try CareWidgetFile.writePractice(
        [feed], for: member, hasPendingUploads: true, in: container, now: now))
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == nil)
    try CareWidgetFile.select(.real, in: container) {}
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == local)

    _ = try CareWidgetFile.selectMember(member, in: container)
    let practice = try #require(try CareWidgetFile.selectedSnapshot(in: container))
    #expect(practice.practice == true)
    #expect(practice.runningFeedStart == now)
    let url = container.appending(path: "Library/Application Support/WidgetSnapshot/practice.json")
    let fields = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let times = try #require(fields["snapshot"] as? [String: Any])
    #expect(Set(times.keys) == ["practice", "runningFeedStart", "lastFeedStart", "generatedAt"])
    #expect(fields["hasPendingUploads"] as? Bool == true)
    for other in [
      CareWidgetFile.Member(user: UUID(), log: member.log, join: member.join),
      CareWidgetFile.Member(user: member.user, log: UUID(), join: member.join),
      CareWidgetFile.Member(user: member.user, log: member.log, join: UUID()),
    ] {
      _ = try CareWidgetFile.selectMember(other, in: container)
      #expect(try CareWidgetFile.selectedSnapshot(in: container) == nil)
    }
    _ = try CareWidgetFile.selectMember(member, in: container)

    try Data("invalid".utf8).write(to: url)
    #expect(throws: DecodingError.self) { try CareWidgetFile.selectedSnapshot(in: container) }
    try CareWidgetFile.select(.practice, in: container) {}
    let demo = try #require(try CareWidgetFile.selectedSnapshot(in: container))
    #expect(demo.practice == true && demo.lastFeedStart == nil)

    _ = try CareWidgetFile.selectMember(member, in: container, normalLaunch: true)
    let known = knownTimes(member)
    let other = CareWidgetFile.Member(user: member.user, log: member.log, join: UUID())
    #expect(try CareWidgetFile.writeKnown(known, in: container))
    #expect(try !CareWidgetFile.writeKnown(known, in: container))
    #expect(try CareWidgetFile.known(for: member, in: container) == known)
    #expect(try CareWidgetFile.known(for: other, in: container) == nil)
    #expect(try CareWidgetFile.clearShared(in: container))
    #expect(try CareWidgetFile.known(for: member, in: container) == nil)
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == nil)
    try CareWidgetFile.select(.real, in: container) {}
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == local)
  }

  @MainActor
  @Test func saveReturnsWhileWidgetWriterIsBlocked() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    let release = DispatchSemaphore(value: 0)
    let didWrite = Mutex(false)
    let publisher = SnapshotPublisher(
      write: { snapshot in
        guard snapshot.lastDiaper != nil else { return }
        #expect(!Thread.isMainThread)
        #expect(release.wait(timeout: .now() + 5) == .success)
        didWrite.withLock { $0 = true }
      }, reload: {})
    let store = QuickLogStore(journal: journal, publisher: publisher)
    await store.refresh()
    #expect(await store.save(.diaper(.wet)))
    #expect(!didWrite.withLock { $0 })
    release.signal()
    publisher.queue.sync {}
    #expect(didWrite.withLock { $0 })
  }

  @Test func practiceSwitchHidesSeededSnapshotWithoutAJournalWrite() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let event = CareEvent(kind: .diaper(.wet))
    let real = WidgetSnapshot(summary: Summary(events: [event]), generatedAt: .now)
    try CareWidgetFile.write(real, in: container)
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == nil)
    var reloads = 0
    try CareWidgetFile.select(.real, in: container) { reloads += 1 }
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == real)
    try CareWidgetFile.select(.practice, in: container) { reloads += 1 }
    try CareWidgetFile.select(.practice, in: container) { reloads += 1 }

    let entry = CareWidgetProvider {
      try CareWidgetFile.selectedSnapshot(in: container) { _ in
        Issue.record("Practice read the real snapshot")
        return real
      }
    }.entry(isPreview: false)
    guard case .ready(let practice) = entry.content else {
      Issue.record("Practice must have a label before the first save")
      return
    }
    #expect(practice.practice == true)
    #expect(practice.lastDiaper == nil)
    #expect(entry.isEmptyPractice)
    #expect(entry.timeline.entries.count == 1)

    try CareWidgetFile.select(.real, in: container) { reloads += 1 }
    #expect(reloads == 3)
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == real)
  }

  @Test func missingOrCorruptModeNeverAuthorizesRealReads() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let directory = container.appending(path: "Library/Application Support/WidgetSnapshot")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let legacy = Data(#"{"lastDiaper":60,"generatedAt":120}"#.utf8)
    try legacy.write(to: directory.appending(path: "snapshot.json"))
    func readSelected() throws -> WidgetSnapshot? {
      try CareWidgetFile.selectedSnapshot(in: container) { _ in
        Issue.record("Unknown mode read the real snapshot")
        return nil
      }
    }
    #expect(try readSelected() == nil)
    try CareWidgetFile.select(.practice, in: container) {}
    let url = container.appending(path: "Library/Application Support/WidgetMode/mode.json")
    try FileManager.default.removeItem(at: url)
    #expect(try readSelected() == nil)
    try Data("invalid".utf8).write(to: url)
    #expect(throws: DecodingError.self) { try readSelected() }
    try FileManager.default.removeItem(at: url.deletingLastPathComponent())
    #expect(try readSelected() == nil)
    try CareWidgetFile.select(.real, in: container) {}
    #expect(
      try CareWidgetFile.selectedSnapshot(in: container)?.lastDiaper
        == Date(timeIntervalSinceReferenceDate: 60))
  }

  @Test func missingSnapshotIsEmptyButCorruptSnapshotIsUnavailable() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    #expect(try CareWidgetFile.read(in: nil) == nil)
    #expect(try CareWidgetFile.read(in: container) == nil)

    let snapshot = WidgetSnapshot(summary: Summary(events: []), generatedAt: .now)
    try CareWidgetFile.write(snapshot, in: container)
    #expect(try CareWidgetFile.read(in: container) == snapshot)
    let directory = container.appending(path: "Library/Application Support/WidgetSnapshot")
    #expect(
      try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    )
    try Data("invalid".utf8).write(to: directory.appending(path: "snapshot.json"))
    #expect(throws: DecodingError.self) { try CareWidgetFile.read(in: container) }
  }

  @Test func replacingSnapshotKeepsFileProtection() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let start = CareEvent(kind: .nursingStart(side: nil))
    try CareWidgetFile.write(
      WidgetSnapshot(summary: Summary(events: [start]), generatedAt: .now), in: container)
    let empty = WidgetSnapshot(summary: Summary(events: []), generatedAt: .now)
    try CareWidgetFile.write(empty, in: container)
    #expect(try CareWidgetFile.read(in: container) == empty)
    let url = container.appending(path: "Library/Application Support/WidgetSnapshot/snapshot.json")
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    #if targetEnvironment(simulator)
      if attributes[.protectionKey] == nil { return }
    #endif
    #expect(
      attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication)
  }
}

extension CareWidgetFileTests {
  @Test func phoneFromPracticeSharingShowsItsOwnEntries() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let own = WidgetSnapshot(
      summary: Summary(events: [CareEvent(kind: .diaper(.wet))]), generatedAt: .now)
    try CareWidgetFile.write(own, in: container)
    _ = try CareWidgetFile.writePractice([], for: member, hasPendingUploads: false, in: container)
    _ = try CareWidgetFile.selectMember(member, in: container, normalLaunch: true)
    #expect(try CareWidgetFile.selection(in: container) == .init(mode: .real))
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == own)

    // A background wake drops the old log and account from disk.
    #expect(try CareWidgetFile.selectForPublication(.real, in: container))
    let url = container.appending(path: "Library/Application Support/WidgetMode/mode.json")
    #expect(try !String(contentsOf: url, encoding: .utf8).contains(member.log.uuidString))
    #expect(try CareWidgetFile.selectedSnapshot(in: container) == own)
  }
}

extension CareWidgetFileTests {
  /// The record of an older build stands for the times alone.
  @Test func recordsSurviveAnUpdateAndGoWithAnErase() throws {
    let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: container) }
    let folder = container.appending(path: "Library/Application Support/WidgetSnapshot")
    #expect(try CareWidgetFile.writeKnown(knownTimes(member), in: container))
    let file = folder.appending(path: "shared.json")
    var fields = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    // Builds through 2836 didn't compare amounts and diaper kinds.
    let proof = fields.removeValue(forKey: "sharedInFull")
    fields["shared"] = try #require(proof)
    fields["automaticEstimate"] = false
    try JSONSerialization.data(withJSONObject: fields).write(to: file)
    let old = try #require(try CareWidgetFile.known(for: member, in: container))
    #expect(old.shared == nil && old.times.lastFeedStart != nil)

    let events = [CareEvent(kind: .diaper(.wet))]
    let phone = PhoneWidgetState(
      summary: Summary(events: events), revision: events.revision, estimate: .fixed(150),
      volumeUnit: .fluidOunces)
    try CareWidgetFile.write(phone, in: container)
    #expect(try CareWidgetFile.phone(in: container) == phone)
    // Leaving a log forgets the server, not this phone.
    try CareWidgetFile.clearShared(in: container)
    #expect(try CareWidgetFile.phone(in: container) == phone)
    _ = try CareWidgetFile.selectMember(
      member, practice: false, in: container, normalLaunch: true)
    try CareWidgetFile.erase(in: container)
    #expect(try CareWidgetFile.phone(in: container) == nil)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }
}
