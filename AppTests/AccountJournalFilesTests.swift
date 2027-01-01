import Foundation
import Testing

@testable import Core

@MainActor
struct AccountJournalFilesTests {
  @Test func standaloneEraseLeavesWidgetAndJournalAbsentAfterRefresh() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let folder = directory.appending(path: "CareJournal")
    let push = directory.appending(path: "PushDevice")
    try FileManager.default.createDirectory(at: push, withIntermediateDirectories: true)
    try Data("synthetic".utf8).write(to: push.appending(path: "test.json"))
    let url = folder.appending(path: "events.jsonl")
    let widget = directory.appending(path: "group")
    let files = AccountJournalFiles(directory: directory) { try CareWidgetFile.erase(in: widget) }
    let publisher = SnapshotPublisher(
      write: { try CareWidgetFile.write($0, in: widget) }, reload: {})
    func open() -> QuickLogStore {
      QuickLogStore(
        source: .local(Journal(url: url)), widgetPublisher: publisher, accountFiles: files)
    }
    let original = open()
    await original.refresh()
    #expect(await original.save(.diaper(.wet)))
    await publisher.finishPublication()
    #expect(try CareWidgetFile.read(in: widget) != nil)
    let leftover = widget.appending(
      path: "Library/Application Support/WidgetSnapshot/practice.json")
    try Data("{}".utf8).write(to: leftover)
    let offline = UnconfiguredAccountService {
      try await original.cleanUpAccount(eraseThisIPhone: true)
    }
    try await offline.erasePhone()
    #expect(original.entries.isEmpty)
    let reopened = open()
    await reopened.refresh()
    #expect(reopened.entries.isEmpty)
    #expect(reopened.phase == .ready)
    try LocalErase.verifyAbsent([folder, push])
    await publisher.finishPublication()
    #expect(try CareWidgetFile.read(in: widget) == nil)
    #expect(!FileManager.default.fileExists(atPath: leftover.path))
    #expect(await reopened.save(.diaper(.dirty)))
    #expect(reopened.entries.count == 1)
    await publisher.finishPublication()
    #expect(try CareWidgetFile.read(in: widget) != nil)
  }

  @Test(arguments: [true, false])
  func eraseAlsoDropsTheLogFromMemory(erase: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "CareJournal/events.jsonl"))
    let store = QuickLogStore(
      source: .local(journal), widgetPublisher: .discarding,
      accountFiles: AccountJournalFiles(directory: directory) {})
    await store.refresh()
    #expect(await store.save(.diaper(.wet)))
    #expect(await journal.replayCache?.history.events.count == 1)
    try await store.cleanUpAccount(eraseThisIPhone: erase)
    #expect(await (journal.replayCache == nil) == erase)
    #expect(await (journal.foldCache == nil) == erase)
    #expect(store.entries.isEmpty == erase)
  }

  @Test func eraseDrainsQueuedWidgetWritesAndRejectsLatePublication() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let widget = directory.appending(path: "group")
    let publisher = SnapshotPublisher(
      write: { try CareWidgetFile.write($0, in: widget) }, reload: {})
    let events = [CareEvent(kind: .diaper(.wet))]
    try CareWidgetFile.write(
      WidgetSnapshot(summary: Summary(events: []), generatedAt: .now), in: widget)
    let files = AccountJournalFiles(directory: directory) {
      #expect(try CareWidgetFile.read(in: widget) != nil)
      try CareWidgetFile.erase(in: widget)
      publisher.publish(events)
    }
    let store = QuickLogStore(
      source: .local(Journal(url: directory.appending(path: "CareJournal/events.jsonl"))),
      widgetPublisher: publisher, accountFiles: files)

    publisher.publish(events)
    try await store.cleanUpAccount(eraseThisIPhone: true)
    await publisher.finishPublication()
    #expect(try CareWidgetFile.read(in: widget) == nil)
  }

  enum Exit: CaseIterable { case signOut, cancel, failure, keep, erase }

  private func account(leaving store: QuickLogStore, _ exit: Exit) -> SessionAccountService {
    SessionAccountService(
      state: .signedIn, authenticate: {}, logout: {},
      deleteRemote: {
        if exit == .failure { throw AccountRequestError.deletionStatus(502) }
      }, cleanup: { try await store.cleanUpAccount(eraseThisIPhone: $0) },
      cancelAuthorization: exit == .cancel)
  }

  @Test(arguments: Exit.allCases)
  func journalsAfterAccountExit(exit: Exit) async throws {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? manager.removeItem(at: directory) }
    let widget = directory.appending(path: "group")
    let files = AccountJournalFiles(directory: directory) { try CareWidgetFile.erase(in: widget) }
    let realURL = directory.appending(path: "CareJournal/events.jsonl")
    let practiceURL = directory.appending(path: "PracticeJournal/events.jsonl")
    let real = Journal(url: realURL)
    let practice = Journal(url: practiceURL)
    let event = CareEvent(kind: .diaper(.wet))
    try await real.append(event)
    try await practice.append(event)
    try await real.changeBirthDetails(.sex(.female))
    try CareWidgetFile.write(
      WidgetSnapshot(summary: Summary(events: [event]), generatedAt: .now), in: widget)
    let store = QuickLogStore(
      source: .local(real), widgetPublisher: .discarding, accountFiles: files)
    await store.refresh()
    let confirmed = realURL.deletingLastPathComponent().appending(path: "confirmed-ids.json")
    try JSONEncoder().encode([event.id.uuidString]).write(to: confirmed)
    let clock = realURL.deletingLastPathComponent().appending(path: "sync-state.json")
    let checkpoint = realURL.deletingLastPathComponent().appending(path: "live-real-test.json")
    try manager.copyItem(at: clock, to: checkpoint)
    let upgrade = realURL.deletingLastPathComponent().appending(path: "v1-history-copy")
    try manager.copyItem(at: realURL, to: upgrade)

    let account = account(leaving: store, exit)
    switch exit {
    case .signOut:
      try await account.signOut()
    case .cancel, .failure:
      await #expect(throws: (any Error).self) {
        try await account.deleteAccount(eraseThisIPhone: true)
      }
    case .keep, .erase:
      try await account.deleteAccount(eraseThisIPhone: exit == .erase)
    }

    let erase = exit == .erase
    #expect((try CareWidgetFile.read(in: widget) == nil) == erase)
    #expect(store.entries.isEmpty == erase)
    #expect(store.birth.values.sex == (erase ? nil : .female))
    #expect(try await Journal(url: realURL).birthDetails().details.isUntouched == erase)
    for url in [confirmed, clock, checkpoint] {
      #expect(manager.fileExists(atPath: url.path) == (exit == .cancel || exit == .failure))
    }
    #expect(manager.fileExists(atPath: upgrade.path) != erase)
    for url in [realURL, practiceURL] {
      #expect(try await Journal(url: url).load().map(\.id) == (erase ? [] : [event.id]))
    }
  }

  @Test(arguments: [false, true])
  func eraseControlsArchiveRetention(erase: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let real = Journal(url: directory.appending(path: "CareJournal/events.jsonl"))
    let joinID = UUID()
    let scope = SyncScope(accountID: UUID(), logID: UUID())
    try await real.append(CareEvent(kind: .diaper(.wet)))
    _ = try await real.prepareSharing()
    try await real.finishJoin(
      logID: scope.logID, joinID: joinID, choice: .archive, summary: real.joinSummary(),
      arrived: ArrivedUploads(lines: []),
      scope: scope)
    let checkpoint = directory.appending(path: "CareJournal", directoryHint: .isDirectory)
      .appending(path: "live-real-\(scope.accountID.uuidString)-\(scope.logID.uuidString).json")
    try Data("{}".utf8).write(to: checkpoint)
    let cache = directory.appending(path: "CaregiverMembership")
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    try await AccountJournalFiles(directory: directory).cleanUp(
      erase: erase, journal: real, widgetPublisher: .disabled)
    #expect(!FileManager.default.fileExists(atPath: cache.path))
    #expect(!FileManager.default.fileExists(atPath: checkpoint.path))
    #expect(try await real.archivedLogIDs() == (erase ? [] : [joinID]))
  }

  /// Practice sharing is gone. What it left stays hidden on the phone until someone erases it.
  @Test(arguments: [false, true])
  func leftoverPracticeSharingFilesGoOnlyWithErase(erase: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let real = Journal(url: directory.appending(path: "CareJournal/events.jsonl"))
    let entry = CareEvent(kind: .diaper(.wet))
    try await real.append(entry)
    let folder = directory.appending(path: "MembershipPracticeJournal")
    let leftover = Journal(practiceURL: folder.appending(path: "events.jsonl"), readBack: nil)
    let typed = CareEvent(kind: .note("Typed while practicing"))
    try await leftover.append(typed)
    try await AccountJournalFiles(directory: directory).cleanUp(
      erase: erase, journal: real, widgetPublisher: .disabled)
    #expect(try await real.load().map(\.id) == (erase ? [] : [entry.id]))
    #expect(FileManager.default.fileExists(atPath: folder.path) == !erase)
    if !erase { #expect(try await leftover.load().map(\.id) == [typed.id]) }
  }

  @Test(arguments: [false, true])
  func eraseResetsCustomizeWithoutChangingUnrelatedDefaults(erase: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let groupName = UUID().uuidString
    let localName = UUID().uuidString
    let group = try #require(UserDefaults(suiteName: groupName))
    let local = try #require(UserDefaults(suiteName: localName))
    defer {
      group.removePersistentDomain(forName: groupName)
      local.removePersistentDomain(forName: localName)
    }
    group.set(try LogButtonPreferences(hidden: [.pump]).encoded(), forKey: LogButtonDefaults.key)
    group.set(true, forKey: "nursingRunning")
    group.set("keep", forKey: "otherGroupPreference")
    local.set("1,2,5", forKey: LogButtonDefaults.shortcutKey)
    local.set(false, forKey: LogButtonDefaults.ringKey)
    local.set("80,100,120", forKey: LogButtonDefaults.bottleMillilitersKey)
    local.set("2.5,4,5", forKey: LogButtonDefaults.bottleOuncesKey)
    local.set("night", forKey: "otherPreference")
    let files = AccountJournalFiles(directory: directory) {
      try AccountJournalFiles.removeLegacyNursingFlag(in: UserDefaults(suiteName: groupName))
      try LogButtonDefaults.erase(
        logButtons: UserDefaults(suiteName: groupName),
        shortcuts: #require(UserDefaults(suiteName: localName)))
    }
    let journal = Journal(url: directory.appending(path: "CareJournal/events.jsonl"))
    try await files.cleanUp(erase: erase, journal: journal, widgetPublisher: .disabled)
    #expect((group.object(forKey: LogButtonDefaults.key) == nil) == erase)
    #expect((group.object(forKey: "nursingRunning") == nil) == erase)
    #expect(group.string(forKey: "otherGroupPreference") == "keep")
    #expect((local.object(forKey: LogButtonDefaults.shortcutKey) == nil) == erase)
    #expect((local.object(forKey: LogButtonDefaults.ringKey) == nil) == erase)
    #expect((local.object(forKey: LogButtonDefaults.bottleMillilitersKey) == nil) == erase)
    #expect((local.object(forKey: LogButtonDefaults.bottleOuncesKey) == nil) == erase)
    #expect(local.string(forKey: "otherPreference") == "night")
  }
}
