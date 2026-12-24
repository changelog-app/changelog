import Core
import Foundation
import Supabase

struct SyncEventRecord: Decodable {
  let id: UUID
  let logID: UUID
  let line: String
  let createdAt: String

  enum CodingKeys: String, CodingKey {
    case id, line
    case logID = "log_id"
    case createdAt = "created_at"
  }

  static func lineID(_ line: String) throws -> UUID {
    struct Header: Decodable { let id: UUID }
    return try JSONDecoder().decode(Header.self, from: Data(line.utf8)).id
  }

  func row(in log: UUID) throws -> SyncRow {
    guard logID == log, try Self.lineID(line) == id,
      let date = try? Date.ISO8601FormatStyle().parse(createdAt)
    else { throw SyncFailure.invalidResponse }
    return SyncRow(cursor: SyncCursor(createdAt: date, id: id), line: line)
  }

  // Postgres timestamps have microsecond precision. Millisecond rounding can skip or replay rows.
  static func timestamp(_ date: Date) -> String {
    let micros = Int64((date.timeIntervalSinceReferenceDate * 1_000_000).rounded())
    let seconds = Int64(floor(Double(micros) / 1_000_000))
    let fraction = micros - seconds * 1_000_000
    let whole = Date(timeIntervalSinceReferenceDate: Double(seconds)).ISO8601Format()
    return whole.dropLast() + String(format: ".%06lldZ", fraction)
  }
}

extension PostgrestClient {
  /// Every row after a cursor, up to the newest one right now. Join and catch-up both read this
  /// way: all of it or an error, never half an entry.
  func events(
    in log: UUID, after start: SyncCursor?, pageSize: Int = 500
  ) async throws -> [SyncRow] {
    let fields = "id,line,log_id,created_at"
    let newest: [SyncEventRecord] = try await from("events").select(fields)
      .eq("log_id", value: log).order("created_at", ascending: false)
      .order("id", ascending: false).limit(1).execute().value
    guard let end = try newest.first?.row(in: log).cursor else { return [] }
    var rows = [SyncRow]()
    while let after = Optional(rows.last?.cursor ?? start), after.map({ $0 < end }) ?? true {
      try Task.checkCancellation()
      var query = from("events").select(fields).eq("log_id", value: log)
        .lte("created_at", value: SyncEventRecord.timestamp(end.createdAt))
      if let after {
        let time = SyncEventRecord.timestamp(after.createdAt)
        query = query.or(
          "created_at.gt.\(time),and(created_at.eq.\(time),id.gt.\(after.id.uuidString))")
      }
      let page: [SyncEventRecord] = try await query.order("created_at").order("id")
        .limit(pageSize).execute().value
      guard !page.isEmpty else { throw SyncFailure.invalidResponse }
      rows += try page.map { try $0.row(in: log) }
    }
    return rows
  }
}
