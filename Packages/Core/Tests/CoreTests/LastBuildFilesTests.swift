#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// Files as the last build without encrypted logs wrote them. Fixed text on purpose: an update
  /// leaves their shared log and keeps what people saved, and that build finds no shared log in
  /// what this one writes.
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

    private func names(beside url: URL) throws -> Set<String> {
      try Set(
        FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path))
    }

    private func share(_ journal: Journal) async throws -> SyncSession {
      try await journal.finishJoin(
        logID: scope.logID, joinID: join, choice: .add, summary: journal.joinSummary(),
        arrived: .init(lines: []), scope: scope)
      let live = try SyncSession.live(
        journal: journal, transport: store, scope: scope, caregiverID: join)
      try await live.synchronize()
      return live
    }

    // MARK: After the update

    @Test(arguments: [nil, JoinChoice.add, .archive])
    func updateLeavesTheReadableLogAndKeepsEveryEntry(interrupted: JoinChoice?) async throws {
      try await withJournalFile { url in
        let archive = "An older archive\n"
        let journal = try phone(
          url,
          [
            Self.receiptName: interrupted.map(Self.interrupted) ?? Self.finishedAdd,
            Self.checkpointName: Self.checkpoint, Self.detailsName: Self.details,
            Self.archiveName: archive,
          ])
        // A kill after any write runs it again.
        for _ in 0..<2 { try await journal.leaveReadableLogs() }
        #expect(try names(beside: url).isDisjoint(with: [Self.receiptName, Self.checkpointName]))
        #expect(try text(url.lastPathComponent, beside: url) == Self.entries)
        #expect(try text(Self.archiveName, beside: url) == archive)
        let birth = try await journal.birthDetails()
        #expect(birth.details.values.birthDate == BirthDate(text: "2025-11-06") && !birth.shared)
        #expect(try await journal.joinAnswer(joinID: join, scope: scope) == nil)
        #expect(await store.requests.isEmpty)

        // Sharing again takes what is here. What was removed before stays private.
        _ = try await share(journal)
        #expect(await store.uploads == [entry])
      }
    }

    // MARK: Going back to the last build

    @Test func lastBuildFindsNoSharedLog() async throws {
      try await withJournalFile { url in
        let journal = try phone(url, [:])
        _ = try await share(journal)
        let old = try names(beside: url).filter {
          $0.hasPrefix("join-") || $0.hasPrefix("live-real-")
        }
        #expect(old.isEmpty)
        #expect(try text(url.lastPathComponent, beside: url) == Self.entries)
      }
    }

    /// That build rewrites a file without what it doesn't know, and signs nothing.
    private func lastBuildRewrites(_ name: String, beside url: URL) throws {
      let file = url.deletingLastPathComponent().appendingPathComponent(name)
      let old = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
      var fields = try #require(old as? [String: Any])
      #expect(fields.removeValue(forKey: "mark") != nil)
      try JSONSerialization.data(withJSONObject: fields).write(to: file)
    }

    @Test(arguments: ["sync-state.json", LastBuildFilesTests.detailsName, nil])
    func whatTheLastBuildSavedIsAskedAbout(rewritten: String?) async throws {
      try await withJournalFile { url in
        let journal = try phone(url, [:])
        let live = try await share(journal)
        #expect(try await !journal.stopAfterOlderBuild())
        let signed = CareEvent(kind: .bottle(amount: nil), by: join)
        try await journal.append(signed)
        try await live.synchronize()
        #expect(try await !journal.stopAfterOlderBuild())

        let unsigned = CareEvent(date: .now + 1, kind: .diaper(.dirty))
        try await journal.append(unsigned)
        if let rewritten { try lastBuildRewrites(rewritten, beside: url) }
        let reopened = Journal(url: url)
        #expect(try await reopened.stopAfterOlderBuild())
        #expect(try await !reopened.stopAfterOlderBuild())
        await #expect(throws: SyncSessionError.realDataBlocked) { try await live.synchronize() }
        #expect(await store.uploads == [entry, signed.id])

        let back = try await reopened.returnToLog(
          joinID: join, scope: scope, arrived: store.arrived)
        guard case .choose(let summary) = back else {
          Issue.record("Uploaded without asking")
          return
        }
        #expect(summary.count == 1)
        #expect(try await reopened.load().contains(unsigned))
      }
    }
  }
#endif
