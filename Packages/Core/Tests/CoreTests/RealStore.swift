#if DEBUG
  import Foundation

  @testable import Core

  /// A shared log like the server's: every row lands after the last one, a request is stored whole
  /// or not at all, and the first text under an ID stays.
  actor RealStore: LiveSyncTransport {
    var requests: [[UUID]] = []
    var uploads: [UUID] { requests.flatMap(\.self) }
    var rows: [SyncRow] = []
    var offline = false
    var pageSize = 500
    /// The connection breaks after this many pages of one read.
    var pagesPerRead = Int.max
    var reads: [(after: SyncCursor?, pages: Int)] = []
    var summaryFails = false
    var status = MembershipStatus.owner
    /// Someone else in the log now. New lines under this ID are refused.
    var member: UUID?
    private var onUpload: (@Sendable () async throws -> Void)?
    /// What the phones published, with an upload or alone.
    var summaries: [SyncSummary] = []
    private var shown: (summary: SyncSummary, through: UUID?)?

    func membership(logID: UUID) -> MembershipStatus { status }
    func leave(logID: UUID, joinID: UUID) { status = .none }
    func removeMember(logID: UUID, userID: UUID, joinID: UUID) {}
    func deleteLog(logID: UUID) {}
    func putSummary(_ summary: SyncSummary, scope: SyncScope) throws {
      if summaryFails { throw SyncFailure.unavailable }
      publish(summary, through: summary.through)
    }

    private var detailsServer = BirthDetailsServer()
    var details: BirthDetailsRow { detailsServer.row }
    /// What the phones sent.
    var detailRequests: [WaitingBirthDetails] = []
    private var detailsFail = false
    private var detailsReplyLost = false
    private var detailsHang = false
    private var onDetailsRead: (@Sendable () async throws -> Void)?

    func failDetails(_ value: Bool) { detailsFail = value }
    func loseDetailsReply() { detailsReplyLost = true }
    func hangDetails(_ value: Bool) { detailsHang = value }
    func setDetails(_ value: BirthDetailsRow) { detailsServer = BirthDetailsServer(row: value) }
    func afterDetailsRead(_ action: @escaping @Sendable () async throws -> Void) {
      onDetailsRead = action
    }

    func birthDetails(scope: SyncScope) async throws -> BirthDetailsRow {
      if detailsFail { throw SyncFailure.unavailable }
      if detailsHang { try await Task.sleep(for: .seconds(3600)) }
      let row = details
      let action = onDetailsRead
      onDetailsRead = nil
      try await action?()
      return row
    }

    func putBirthDetails(
      _ waiting: WaitingBirthDetails, scope: SyncScope
    ) throws -> BirthDetailsRow {
      detailRequests.append(waiting)
      let row = detailsServer.put(waiting)
      if detailsReplyLost {
        detailsReplyLost = false
        throw SyncFailure.unavailable
      }
      return row
    }

    private func publish(_ summary: SyncSummary, through: UUID?) {
      summaries.append(summary)
      let newest = rows.last?.cursor.id
      let covered = shown?.summary.content != nil && shown?.through == newest
      guard !covered, summary.content == nil || through == newest else { return }
      shown = (summary, newest)
    }

    /// What a widget's request gets.
    func widget() throws -> PracticeWidgetTimes {
      func text(_ value: Int64?) -> String { value.map(String.init) ?? "null" }
      let changed = (rows.last?.cursor.createdAt.timeIntervalSince1970 ?? 0) * 1000
      var fields = [
        "\"last_feed_at_ms\":\(text(shown?.summary.lastFeedAtMs))",
        "\"last_diaper_at_ms\":\(text(shown?.summary.lastDiaperAtMs))",
        "\"nursing_since_ms\":null", "\"updated_at_ms\":\(Int64(changed.rounded(.down)))",
      ]
      if let content = shown?.summary.content, shown?.through == rows.last?.cursor.id {
        let json = try JSONEncoder().encode(content)
        fields.append("\"content\":" + (String(bytes: json, encoding: .utf8) ?? ""))
      }
      let reply = "{" + fields.joined(separator: ",") + "}"
      return try JSONDecoder().decode(PracticeWidgetTimes.self, from: Data(reply.utf8))
    }

    func forgetRequests() { (requests, summaries) = ([], []) }
    func failSummary(_ value: Bool) { summaryFails = value }
    func disconnect(_ value: Bool) { offline = value }
    func page(by size: Int, breakingAfter pages: Int = .max) {
      (pageSize, pagesPerRead) = (size, pages)
    }
    func admit(_ value: UUID) { member = value }
    func afterUpload(_ action: @escaping @Sendable () async throws -> Void) { onUpload = action }

    /// Someone else's upload.
    func add(_ events: [CareEvent]) throws {
      for event in events {
        add(id: event.id, String(bytes: try Journal.line(for: event), encoding: .utf8) ?? "")
      }
    }

    func add(id: UUID, _ line: String) {
      let last = rows.last?.cursor.createdAt ?? Date(timeIntervalSince1970: 1_767_614_400.1234)
      rows.append(
        .init(cursor: SyncCursor(createdAt: last + 1.0005, id: id), line: line))
    }

    /// Entries and what widgets show after them, together or not at all.
    func upload(
      _ lines: [String], scope: SyncScope, summary: SyncSummary
    ) async throws -> SyncUploadReceipt {
      let lost = onUpload
      onUpload = nil
      let receipt = try await upload(lines, scope: scope)
      let ids = Set(lines.compactMap(Journal.remoteID))
      let since = rows.firstIndex { $0.cursor.id == summary.through }.map { $0 + 1 } ?? 0
      if rows[since...].allSatisfy({ ids.contains($0.cursor.id) }) {
        publish(summary, through: rows.last?.cursor.id)
      }
      try await lost?()
      return receipt
    }

    func upload(_ lines: [String], scope: SyncScope) async throws -> SyncUploadReceipt {
      let ids = lines.compactMap(Journal.remoteID)
      requests.append(ids)
      func stored() -> [String] {
        ids.compactMap { id in rows.first { $0.cursor.id == id }?.line }
      }
      let new = zip(ids, lines).filter { id, _ in !rows.contains { $0.cursor.id == id } }
      for (_, line) in new {
        let author = try JSONDecoder().decode(CareEvent.self, from: Data(line.utf8)).by
        if author != nil, author == member { throw SyncFailure.refused }
      }
      if new.count + stored().filter(lines.contains).count == lines.count {
        for (id, line) in new { add(id: id, line) }
      }
      let receipt = SyncUploadReceipt(scope: scope, storedLines: stored(), serverTime: nil)
      let action = onUpload
      onUpload = nil
      try await action?()
      return receipt
    }

    func read(scope: SyncScope, after: SyncCursor?) throws -> SyncPage {
      guard !offline else { throw SyncFailure.offline }
      let new = rows.filter { row in after.map { $0 < row.cursor } ?? true }
      // Page by page like the real transport, which returns all of them or fails.
      reads.append((after, 0))
      for _ in stride(from: 0, to: new.count, by: pageSize) {
        guard reads[reads.count - 1].pages < pagesPerRead else { throw SyncFailure.offline }
        reads[reads.count - 1].pages += 1
      }
      return SyncPage(scope: scope, rows: new)
    }
  }
#endif
