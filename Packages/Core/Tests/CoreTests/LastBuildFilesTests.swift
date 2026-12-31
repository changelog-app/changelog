#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// Files as the last build with practice sharing wrote them. Fixed text on purpose: an update
  /// must read them, and that build must still read what this one writes.
  struct LastBuildFilesTests {
    private static let accountID = "aaaaaaaa-0000-4000-8000-000000000001".uppercased()
    private static let logID = "aaaaaaaa-0000-4000-8000-000000000002".uppercased()
    private static let joinID = "aaaaaaaa-0000-4000-8000-000000000003".uppercased()
    private static let kept = "bbbbbbbb-0000-4000-8000-000000000001".uppercased()
    private static let removed = "bbbbbbbb-0000-4000-8000-000000000002".uppercased()
    private static let removal = "bbbbbbbb-0000-4000-8000-000000000003".uppercased()

    private static let receiptName = "join-\(joinID).json"
    private static let archiveName = "archive-\(joinID).jsonl"
    private static let checkpointName = "live-real-\(accountID)-\(logID).json"
    private static let detailsName = "birth-details.json"

    /// One entry, and one that was removed before sharing.
    private static let entries = """
      {"at":1767600000000,"by":null,"diaper":"wet","hlc":[1767600000000,0],\
      "id":"\(kept.lowercased())","type":"diaper","v":2}
      {"at":1767600060000,"by":null,"diaper":"dirty","hlc":[1767600060000,0],\
      "id":"\(removed.lowercased())","type":"diaper","v":2}
      {"at":1767600120000,"by":null,"entry":"\(removed.lowercased())","hlc":[1767600120000,0],\
      "id":"\(removal.lowercased())","observed":["\(removed.lowercased())"],\
      "replacement":null,"type":"correction","v":2}

      """

    private static let details = """
      {"own":{"birthDate":{"id":"cccccccc-0000-4000-8000-000000000001","value":"2025-11-06",\
      "stamp":{"wall":1767600000000,"counter":0}}},"shared":{"enrollment":{"accountID":\
      "\(accountID)","logID":"\(logID)","id":"\(joinID)"},"row":{"details":{},"revision":0},\
      "waiting":{"birthDate":{"change":{"id":"cccccccc-0000-4000-8000-000000000002",\
      "value":"2025-11-06","stamp":{"wall":1767600060000,"counter":0}},"seen":[],\
      "agreedRevision":0}}}}
      """

    private static let finishedAdd = """
      {"logID":"\(logID)","choice":"add","complete":true,"conflictCount":0,\
      "accountID":"\(accountID)","enrollmentID":"\(joinID)","removedRoots":["\(removed)"],\
      "summary":\(summary)}
      """

    private static let checkpoint = """
      {"confirmed":["\(kept)"],"conflicts":[],"clashes":[],"summaryStamp":{"wall":1767614400000,\
      "counter":0},"lastSync":789307200,"cursor":{"createdAt":789307201.1239,"id":"\(kept)"}}
      """

    private static var summary: String {
      let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_767_600_000))
        .timeIntervalSinceReferenceDate
      return #"{"count":1,"firstDay":\#(day),"lastDay":\#(day)}"#
    }

    private static func interrupted(_ choice: JoinChoice) -> String {
      let removedRoots = choice == .add ? #""\#(removed)""# : ""
      return """
        {"logID":"\(logID)","choice":"\(choice.rawValue)","complete":false,\
        "accountID":"\(accountID)","enrollmentID":"\(joinID)","removedRoots":[\(removedRoots)],\
        "summary":\(summary)}
        """
    }

    private let store = RealStore()
    private let scope: SyncScope
    private let join: UUID
    private let entry: UUID

    init() throws {
      scope = SyncScope(
        accountID: try #require(UUID(uuidString: Self.accountID)),
        logID: try #require(UUID(uuidString: Self.logID)))
      join = try #require(UUID(uuidString: Self.joinID))
      entry = try #require(UUID(uuidString: Self.kept))
    }

    private func phone(_ url: URL, _ files: [String: String]) throws -> Journal {
      let folder = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let marker = "\"dddddddd-0000-4000-8000-000000000001\""
      let all = [url.lastPathComponent: Self.entries, "events.jsonl.sharing-v2": marker]
        .merging(files) { $1 }
      for (name, text) in all {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
      }
      return Journal(url: url)
    }

    private func text(_ name: String, beside url: URL) throws -> String {
      try String(
        contentsOf: url.deletingLastPathComponent().appendingPathComponent(name), encoding: .utf8)
    }

    /// What a retry does. It passes no summary, so a question can't be answered by accident.
    private func finish(_ journal: Journal, _ choice: JoinChoice) async throws {
      try await journal.finishJoin(
        logID: scope.logID, joinID: join, choice: choice, summary: nil,
        lines: store.rows.map(\.line), scope: scope)
    }

    private func synchronize(_ journal: Journal) async throws {
      let live = try SyncSession.live(
        journal: journal, transport: store, scope: scope, caregiverID: join)
      for _ in 0..<2 { try await live.synchronize() }
    }

    @Test func finishedAddGoesOnWithoutAQuestion() async throws {
      try await withJournalFile { url in
        let journal = try phone(
          url, [Self.receiptName: Self.finishedAdd, Self.checkpointName: Self.checkpoint])
        let first = try #require(Self.entries.split(separator: "\n").first)
        await store.add(id: entry, String(first))
        try await journal.stopSharing(except: scope.accountID)
        #expect(
          try await journal.checkJoinHistory(
            logID: scope.logID, joinID: join, summary: nil, scope: scope)?.completed == true)
        try await synchronize(journal)
        #expect(await store.uploads.isEmpty)
        let new = CareEvent(kind: .bottle(amount: nil), by: join)
        try await journal.append(new)
        try await synchronize(journal)
        #expect(await store.uploads == [new.id])
        #expect(try text(Self.receiptName, beside: url) == Self.finishedAdd)

        try await journal.stopSharing()
        #expect(try await journal.returnToLog(joinID: join, scope: scope) == .resumed)
        try await synchronize(journal)
        #expect(await store.uploads == [new.id])
      }
    }

    @Test func interruptedAddFinishesWithItsDetails() async throws {
      try await withJournalFile { url in
        let journal = try phone(
          url, [Self.receiptName: Self.interrupted(.add), Self.detailsName: Self.details])
        #expect(try await journal.hasOpenBirthDetailsAnswer(joinID: join, scope: scope))
        try await finish(journal, .add)
        try await synchronize(journal)
        #expect(await store.uploads == [entry])
        #expect(await store.detailRequests.count == 1)
        #expect(await store.details.details.values.birthDate == BirthDate(text: "2025-11-06"))
      }
    }

    @Test func changedDetailsStillAsk() async throws {
      try await withJournalFile { url in
        let journal = try phone(
          url, [Self.receiptName: Self.interrupted(.add), Self.detailsName: Self.details])
        try await journal.changeBirthDetails(.sex(.female))
        await #expect(throws: BirthDetailsChanged.self) { try await finish(journal, .add) }
        #expect(await store.uploads.isEmpty)
      }
    }

    @Test(arguments: [false, true])
    func archiveInterruptedBeforeTheMove(changed: Bool) async throws {
      try await withJournalFile { url in
        let journal = try phone(url, [Self.receiptName: Self.interrupted(.archive)])
        if changed {
          try await journal.append(CareEvent(kind: .bottle(amount: nil)))
          await #expect(throws: JoinHistoryChanged.self) { try await finish(journal, .archive) }
          #expect(try await journal.archivedLogIDs().isEmpty)
          #expect(try await journal.joinSummary().count == 2)
          return
        }
        try await finish(journal, .archive)
        try await synchronize(journal)
        #expect(try text(Self.archiveName, beside: url) == Self.entries)
        #expect(try await journal.load().isEmpty)
        #expect(await store.uploads.isEmpty)
      }
    }

    @Test func archiveInterruptedAfterTheMove() async throws {
      try await withJournalFile { url in
        let journal = try phone(
          url,
          [
            url.lastPathComponent: "", Self.archiveName: Self.entries,
            Self.receiptName: Self.interrupted(.archive),
          ])
        let new = CareEvent(kind: .bottle(amount: nil))
        try await journal.append(new)
        try await finish(journal, .archive)
        try await synchronize(journal)
        #expect(try await journal.archivedLogIDs() == [join])
        #expect(try text(Self.archiveName, beside: url) == Self.entries)
        #expect(try await journal.load().map(\.id) == [new.id])
        #expect(await store.uploads == [new.id])
      }
    }

    // MARK: Going back to the last build

    private func fields(_ text: String) throws -> Set<String> {
      func paths(_ value: Any, _ path: String) -> [String] {
        guard let object = value as? [String: Any] else { return [path] }
        return object.isEmpty ? [path] : object.flatMap { paths($1, "\(path).\($0)") }
      }
      return Set(paths(try JSONSerialization.jsonObject(with: Data(text.utf8)), ""))
    }

    @Test func filesKeepTheirNamesAndFields() async throws {
      try await withJournalFile { url in
        let journal = try phone(url, [:])
        let birth = try #require(BirthDate(text: "2025-11-06"))
        try await journal.changeBirthDetails(.birthDate(birth))
        #expect(
          try await journal.includeBirthDetails(
            BirthDetailValues(birthDate: birth), seeing: BirthDetailsRow(), joinID: join,
            scope: scope))
        #expect(try fields(text(Self.detailsName, beside: url)) == fields(Self.details))
        try await journal.finishJoin(
          logID: scope.logID, joinID: join, choice: .add, summary: journal.joinSummary(),
          lines: [], scope: scope)
        #expect(try fields(text(Self.receiptName, beside: url)) == fields(Self.finishedAdd))
        try await synchronize(journal)
        #expect(try fields(text(Self.checkpointName, beside: url)) == fields(Self.checkpoint))
        let names = try FileManager.default.contentsOfDirectory(
          atPath: url.deletingLastPathComponent().path)
        #expect(
          Set(names).isSuperset(of: [
            Self.receiptName, Self.checkpointName, Self.detailsName, "events.jsonl.sharing-v2",
          ]))
      }
    }
  }
#endif
