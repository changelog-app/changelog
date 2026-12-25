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
    var summaryFails = false
    var status = MembershipStatus.owner
    /// Someone else in the log now. New lines under this ID are refused.
    var member: UUID?
    private var onUpload: (@Sendable () async throws -> Void)?

    func membership(logID: UUID) -> MembershipStatus { status }
    func leave(logID: UUID, joinID: UUID) { status = .none }
    func removeMember(logID: UUID, userID: UUID, joinID: UUID) {}
    func deleteLog(logID: UUID) {}
    func putSummary(_ summary: SyncSummary, scope: SyncScope) throws {
      if summaryFails { throw SyncFailure.unavailable }
    }
    func failSummary(_ value: Bool) { summaryFails = value }
    func disconnect(_ value: Bool) { offline = value }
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
        .init(cursor: SyncCursor(createdAt: last + 0.0005, id: id), line: line))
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
      return SyncPage(
        scope: scope, rows: rows.filter { row in after.map { $0 < row.cursor } ?? true })
    }
  }
#endif
